# 03 · 音频采集、全局快捷键状态机与无感光标注入

> 状态：`v0.2-reviewed`（2026-12-19，覆盖本地硬件交互与跨应用文本注入契约）

---

## 1. 零驻留音频采集与蓝牙音质保护（`AudioCaptureEngine`）

### 1.1 「即用即毁」生命周期（根治 AirPods HFP 音质劣化与橙点常亮）

macOS 上只要进程保留已访问过 `inputNode` 的 `AVAudioEngine` 实例（即使已调用 `engine.stop()`），底层 CoreAudio HAL 输入单元仍处于实例化打开态，足以导致：
1. 蓝牙耳机（AirPods / Sony / Bose）被系统强制锁定在双向通话协议（HFP/SCO 16kHz 单声道低码率），导致 Spotify / Apple Music 系统音质严重劣化；
2. macOS 菜单栏右上角麦克风隐私橙点持续亮起或闪烁。

**Quill 硬性不变量**：
- **空闲态零实例**：`private var engine: AVAudioEngine? = nil`；仅在快捷键按下进入 `listening` 瞬间创建 `AVAudioEngine()`，在松键进入 `refining` 瞬间**立即在串行音频控制面上执行 `removeTap(onBus: 0)` → `engine.stop()` → `engine = nil`**，不等云端识别或 LLM 返回即刻归还音频硬件。
- **不劫持全局系统输出静音**：默认不修改 macOS 全局输出设备的静音或音量状态，彻底规避录音途中切换输出设备改错设备属性、或进程被 `SIGKILL`/断电导致用户电脑永久静音的系统风险。

### 1.2 实时音频线程所有权契约（无锁 SPSC 环）与 Obj-C 异常防护

CoreAudio 的 `AVAudioEngine.inputNode.installTap` 回调运行在**硬实时音频 I/O 线程（Realtime Audio Thread）**。同时，当录音途中摘戴 AirPods 或拔插 USB 声卡导致采样率突变时，`installTap` / `prepare()` / `start()` 可能抛出 Swift `do/catch` 无法捕获的 **Objective-C `NSException`**。

为此确立两层严格隔离契约：

1. **20 行 C/Obj-C 异常桥接（`ObjCAudioExceptionBridge`）**：
   ```objc
   // Sources/ObjCAudioExceptionBridge/include/ObjCAudioExceptionBridge.h
   #import <Foundation/Foundation.h>

   NS_ASSUME_NONNULL_BEGIN
   NSError * _Nullable QuillCatchObjCException(NS_NOESCAPE void (^block)(void));
   NS_ASSUME_NONNULL_END
   ```
   所有 `installTap`、`prepare()`、`start()` 均在单一串行控制队列上经 `QuillCatchObjCException` 包裹调用；遇到过渡态 `format.sampleRate <= 0 || format.channelCount == 0` 跳过挂载，若 `0 Hz` 超过 `600 ms` 未收到后续恢复通知则主动终止采集并在灵动岛提示音频设备异常（绝不留半死状态）。

2. **实时回调「五零」铁律、满环丢新帧与 `finish` / `abort` 双路径世代排空契约（`AudioRingBuffer`）**：
   - `installTap(onBus: 0, bufferSize: 1024, format: nil)` 回调标记为 `nonisolated`，**严禁在回调内加锁、严禁堆内存扩容（`Data.append`）、严禁文件/网络 I/O、严禁 `OSLog`、严禁创建 `Task` 或执行 Swift Actor Hop，且严禁将系统借用的 `AVAudioPCMBuffer` 引用逃逸出回调**；
   - 回调内唯一允许的操作：向预分配固定容量**单生产者单消费者无锁环形缓冲（SPSC Ring Buffer，生产者独占 `writeSeq`、消费者独占 `readSeq`）**按值拷贝有效 `Float32` 样本，并打上 `(seq: UInt64, sessionEpoch: UInt64, engineEpoch: UInt64, sampleRate: Double, channelCount: UInt16)` 帧头；**当环满（`writeSeq - readSeq == capacity`）时，严格丢弃最新到达帧并原子递增 `droppedNewFrames`（Drop-Newest）**，**绝不触碰或覆写消费者持有的未读槽位**，从根源杜绝混帧撕裂读取；
   - **严格区分 `finishCapture()`（正常松键封口排空）与 `abortCapture()`（`Esc` 即刻作废）**：
     1. **`finishCapture()`（正常松键 / 点击停止按钮）**：先在串行音频控制队列上执行 `removeTap(onBus: 0)` → `engine.stop()` → `engine = nil`（归还蓝牙/麦克风硬件并确保最后一个在途实时回调已退出），**保持当前 `sessionEpoch` 有效**并记录该世代最后已发布序号 `sealedWriteSeq = ring.writeSeq`；随后等待非实时消费者将 SPSC 环按序排空至 `readSeq == sealedWriteSeq` → 调用 `LinearPCMResampler.flushTail()` 冲刷不足 `40ms` 的尾数样本 → 执行前置静音判定、原地冻结 44B WAV 头并发起最终 RT `append + commit` → **仅在消费者确认排空完成后**，才推进 `sessionEpoch` 并重置/回收缓冲内存（绝不因提前作废 `sessionEpoch` 丢掉松键前最后一个音节）；
     2. **`abortCapture()`（按下 `Esc` 或单修饰键组合冲突放弃）**：立即原子递增 `sessionEpoch`（及 `sessionGeneration`）作废当前世代，在串行控制队列停机释放 `engine = nil`，消费者看到旧 `sessionEpoch` 立即丢弃环内所有剩余未读帧，保证**零尾片冲刷、零 RT `commit`、零 Batch 上传、零上屏**；
     3. **录制中设备热切换（`engineEpoch` 演进）**：旧引擎在串行控制队列 `removeTap` + `stop()` 后挂载递增 `engineEpoch` 的新引擎；**已入环的前一 `engineEpoch` 有效样本仍属同一 `sessionEpoch` 绝不丢弃**，消费者按 FIFO 序号先按旧 `sampleRate` 消费并冲刷完旧 `engineEpoch` 边界，再平滑重置 `LinearPCMResampler` 插值相位切入新 `sampleRate`。

### 1.3 非实时消费管线：下混、重采样、7 频段 `vDSP` 频谱与死麦检测

由独立非实时音频消费循环从 SPSC 环拉取样本，所有 DSP 算法位于纯 Swift + `Accelerate.framework` 的 `QuillCore` 中：

1. **多声道安全下混（`AudioDownmixer`）**：将回声消除可能产生的无布局多声道流按声道均值折叠为单声道 `Float32`。
2. **跨帧相位连续 `16kHz / Int16LE` 重采样（`LinearPCMResampler`）**：检测到 `engineEpoch` 或 `sampleRate` 变更时自动重置插值相位，输出 `16,000 Hz` 单声道 `Int16LE` 流，按 `40ms`（`1,280 B`）切片写入预留了 44B WAV 头偏移的 `PCMBufferAccumulator`（上限 `5 分钟 = 9.6 MB`）及 `MAI-Transcribe-2-RT` 发送队列。
3. **真实 7 频段 `vDSP.FFT` 语音频谱与死麦琥珀色预警（`SpeechSpectrumAnalyzer`）**：
   - 借鉴 `coucou` 零分配 `Accelerate` `vDSP.FFT`（1024 点 Hann 窗），将语音频段划分为 7 个真实人声频带，并施加 **`+2.2 dB/band` 高频倾斜补偿（Spectral Tilt）**，使低频元音驱动中央声柱饱满起伏，英文代码标识符与中文齿音（`s`、`sh`、`Swift`）令两侧声柱灵动闪烁，搭配非对称起释音平滑（`attack = 35ms`、`release = 140ms`）；
   - **死麦检测（Dead-Mic Guard）**：若连续 `400 ms` 采集到的样本全为数字绝对零值（硬件静音键开启或输入通道被独占劫持），立即输出 `isAudioAlive = false`，灵动岛声波自动压平并转为柔和琥珀色预警，避免用户对着静音麦白说半分钟。

---

## 2. 全局快捷键捕获与会话状态机（`ShortcutSessionController`）

### 2.1 按需最小权限事件拦截（`GlobalEventTapService`）

综合键盘快捷键的三种物理形态，采用**按需分层拦截**：

| 快捷键形态 | 示例 | 底层机制与拦截策略 |
| --- | --- | --- |
| **单修饰键（Modifier-Only）** | `Fn`（地球键）、`Right ⌥`、`Right ⌘`、`Right ⇧` | `.cgSessionEventTap` 监听 `flagsChanged`（通过 `event.keyCode` 精确区分左/右修饰键与 `kVK_Function = 63`），同时监听期间若发生任何其他 `keyDown` 或鼠标点击则标记 `usedInCombination = true` 立即放弃触发，确保按住右 Shift 打大写字母或按 `Fn + 方向键` 绝不误触。 |
| **听写键 / 功能键** | MacBook `F5`（🎤 麦克风键，keyCode `96` 或媒体变体 `176`）、裸 `F1–F12` | `.cghidEventTap` + `.headInsertEventTap` 头部拦截并在匹配裸按（不含 `⌘/⌥/⌃/⇧`）时**返回 `nil` 吞掉事件**，阻止 macOS 系统自带听写弹窗抢先弹出。 |
| **标准修饰组合键** | `⌥ + Space`、`⌃ + ⇧ + D` | 匹配修饰键掩码 + 主键 `keyDown`/`keyUp`，匹配成功时吞掉事件防止目标编辑器输入空格或触发鸣叫音。 |
| **录音态 `Esc` 取消键** | `Esc` (`keyCode = 53`) | **仅在 `listening` 或 `refining` 活跃期间动态激活拦截**；平时 `idle` 态完全放行 `Esc`，零日常键盘干扰。 |

**自产合成事件隔离、冲突优先级与休眠自愈**：
1. **自产事件过滤（防自回环）**：Quill 投递的所有合成 `CGEvent` 统一写入魔数标记 `event.setIntegerValueField(.eventSourceUserData, value: 0x5155494C4C)`；`GlobalEventTapService` 入口首先检查该字段，命中即原样放行，绝不把自身合成事件误判为用户按键或组合键。
2. **前缀解耦与组合键零联网判定窗口（根治先按 `Fn` 已起网再按修饰键升级的请求泄漏）**：
   - **默认无前缀重叠绑定**：默认主听写热键为 `Fn`，默认通用语音指令热键为 **`⌃ + ⌥ + Space`**（两者不共享触发前缀，按下指令键瞬间修饰键已齐备，可直接做前置选区校验）；
   - **单修饰键前缀判定窗口（`HoldPendingChord = 120ms`，仅本地缓冲、零网络建连）**：只要主听写热键设为单修饰键（如 `Fn` 或 `Right ⌥`），尤其是当用户将指令键自定义为共享该修饰键前缀的组合（如 `Fn + ⌃`）时，按下首枚修饰键 `Fn` **仅进入 `HoldPendingChord` 本地内存缓冲态——此窗口内严格禁止发起 RT WebSocket 建连、HTTP 请求或剪贴板读取**！
     - `120ms` 内按齐指令组合键（如 `Fn + ⌃`）：在尚未发起任何网络连接前直接切入 `CommandMode` 预检；若当前为 `.none` 或 `.unsupportedByAX`，**从第一次物理按键起全程 WS 建连数 = `0`、模型调用数 = `0`、剪贴板读取数 = `0`、文档写入数 = `0`**，直接拒止提示；
     - `120ms` 内按下其他非目标按键（如 `Fn + 方向键`）或点击鼠标：走 `.abortAsComboKey` 静默取消，同样**零云端建连浪费**；
     - `120ms` 到期仍仅单按该修饰键：正式转入 `HoldListening`（锁定为普通 `DictationMode`）并启动 RT WebSocket 建连；**规定听写会话一旦开始联网（进入 `HoldListening`），后续再按任何修饰键一律禁止中途升级为 `CommandMode`**。
3. **Tap 降级与超时自愈**：创建主动 Tap 时若 `.cghidEventTap` 返回 `nil`（标准受限账户或特定系统策略），自动回退尝试 `.cgSessionEventTap`，并将真实后端可用态上报给 `PermissionsManager`（绝不只看 `AXIsProcessTrusted()` 假报热键就绪）；收到 `.tapDisabledByTimeout` / `.tapDisabledByUserInput` 或系统睡眠唤醒通知时立即重新 `tapEnable` 并广播 `.backendReset` 清空悬空修饰键计数。

### 2.2 统一会话状态机（支持按住说、双击免提锁定、指令改写与取消）

`ShortcutSessionController` 为纯值输入（注入单调时钟 `now: Duration`）的确定性状态机，无需切换设置即可同时拥有**按住即说**与**双击免提长说**：

```mermaid
stateDiagram-v2
    [*] --> Idle
    Idle --> CommandPrecheck: 按下无前缀重叠指令热键 (如 ⌃+⌥+Space)
    CommandPrecheck --> HoldListening: 已获 verifiedEditable / verifiedReadOnly 选区\n(启动 CommandMode 录音与联网)
    CommandPrecheck --> Idle: 无选区或 unsupportedByAX\n(零 WS 建连 · 零读剪贴板 · 零写文档 · 弹提示)
    Idle --> HoldPendingChord: 按下单修饰主热键 (如 Fn, t0)\n[120ms 仅本地音频缓冲 · 零联网]
    HoldPendingChord --> CommandPrecheck: 120ms 内按齐共享前缀指令组合键 (如 Fn+⌃)
    HoldPendingChord --> Idle: 120ms 内按下其他非目标键/鼠标 (.abortAsComboKey 零联网)
    HoldPendingChord --> HoldListening: 120ms 到期仍单按 (锁定普通听写 · 启动 WS · 禁再升级命令态)
    HoldListening --> Refining: 松开热键 (持键 > 300ms) 立即提交收口
    HoldListening --> AwaitDoubleTap: 松开热键 (持键 <= 300ms) 等待 280ms 双击窗口
    HoldPendingChord --> AwaitDoubleTap: 120ms 内松开单修饰键 等待 280ms 双击窗口
    AwaitDoubleTap --> LatchedListening: 280ms 内再次按下主热键 (锁定普通免提听写)
    AwaitDoubleTap --> CancelShortTap: 280ms 超时且有效语音 < 180ms 静默收起
    AwaitDoubleTap --> Refining: 280ms 超时且已录到有效短词 正常提交
    LatchedListening --> Refining: 再次单击主热键 或 点击灵动岛停止按钮
    HoldPendingChord --> Idle: 按下 Esc
    HoldListening --> Idle: 按下 Esc (abortCapture 丢弃音频 & 取消请求)
    LatchedListening --> Idle: 按下 Esc (abortCapture 丢弃音频 & 取消请求)
    Refining --> Idle: 按下 Esc (中止等待 & 禁止迟到文本上屏)
    Refining --> Idle: 文本注入完成
```

### 2.3 状态转移真值表（L1 单测必测契约）

| 当前状态 | 输入事件 | 条件谓词 | 下一状态 | 触发动作（`ShortcutAction`） |
| --- | --- | --- | --- | --- |
| `Idle` | `commandShortcutDown` | 无前缀重叠指令键且选区为 `.none`/`.unsupportedByAX`/超限 | `Idle` | `.rejectCommandBeforeNetwork`（**0 WS 建连、0 读剪贴板、0 写文档**） |
| `Idle` | `commandShortcutDown` | 无前缀重叠指令键且选区为 `verifiedEditable`/`verifiedReadOnly` | `HoldListening` | `.startNetworkSession(intent: .command)` |
| `Idle` | `modifierPrimaryDown` | 单修饰主热键（如 `Fn`） | `HoldPendingChord` | `.startLocalBufferOnly(window: 120ms)`（**严禁联网**） |
| `Idle` | `nonModifierPrimaryDown` | 非单修饰主热键（如 `F5` / `⌥+Space`） | `HoldListening` | `.startNetworkSession(intent: .dictation)` |
| `HoldPendingChord` | `commandChordCompleted` | `120ms` 内补齐共享前缀指令键（如 `Fn + ⌃`）且无有效 AX 选区 | `Idle` | `.rejectCommandBeforeNetwork`（销毁本地缓冲，**全程 0 WS 建连、0 请求**） |
| `HoldPendingChord` | `commandChordCompleted` | `120ms` 内补齐共享前缀指令键且具可证明 AX 选区 | `HoldListening` | `.startNetworkSession(intent: .command)`（携带已缓冲首字帧建连） |
| `HoldPendingChord` | `otherKeyOrMouse` | `120ms` 内按下其他组合键或点击鼠标 | `Idle` | `.abortAsComboKey`（销毁本地缓冲，**0 WS 建连**） |
| `HoldPendingChord` | `chordGraceTimeout(120ms)` | 未按其他键 | `HoldListening` | `.promoteToLockedDictationAndConnect`（**此后禁升级为 `CommandMode`**） |
| `HoldListening` | `commandChordCompleted` | 会话已进入联网听写态 | `HoldListening` | `.ignoreLateCommandUpgrade`（保持普通听写，禁止事后串入命令态） |
| `HoldListening` | `primaryUp` | `heldDuration > 300ms` 或禁用双击锁定 | `Refining` | `.finishAndTranscribe` |
| `HoldPendingChord` / `HoldListening` | `primaryUp` | `heldDuration <= 300ms` 且开启双击锁定 | `AwaitDoubleTap` | `.armDoubleTapTimer(280ms)` |
| `AwaitDoubleTap` | `primaryDown` | 窗口未超时 | `LatchedListening` | `.latchToHandsFree`（锁定普通听写并确保联网，灵动岛展开停止按钮） |
| `AwaitDoubleTap` | `doubleTapTimeout` | 有效语音 `< 180ms` | `Idle` | `.discardAccidentalTap` |
| `AwaitDoubleTap` | `doubleTapTimeout` | 有效语音 `>= 180ms` | `Refining` | `.finishAndTranscribe` |
| `LatchedListening` | `primaryDown` / `uiStopTap` | 已完成首次抬键布防 | `Refining` | `.finishAndTranscribe` |
| 任意活跃态 | `escapeDown` | 非自动重复按键 | `Idle` | `.cancelImmediately`（`abortCapture` + 递增 `sessionGeneration` 作废回调） |

---

## 3. 前置安全门与跨应用光标安全注入引擎（`CursorTextInjector`）

### 3.1 前置统一安全门与目标身份绑定快照（`TargetIdentitySnapshot`）

在用户**按下快捷键的 `t = 0ms`**，必须**先执行安全门判定，再执行最小化读取**（所有等待结束后、实际写入前必须全量重验）：

1. **第一步 · 统一安全门（`SecurityGate` — 支配一切读取与写入）**：
   - 检查全局 `IsSecureEventInputEnabled()`（反查 `kCGSSecureInputPID` 持有者名称），并在已获 AX 信任时仅读取当前焦点元素的 `kAXRoleAttribute` 与 `kAXSubroleAttribute`；
   - **只要全局 `SecureInput` 为真，或焦点元素 `subrole == "AXSecureTextField"`**：立即标记会话 `securityBlocked = true`——**严禁读取 `AXValue` / `AXSelectedText`、严禁采集窗口上下文发往任何网关、严禁落盘历史记录**；本次会话若继续口述，结束后**绝不执行通道 A 或通道 B 写入**，仅在灵动岛提示安全输入已锁定并提供显式操作供用户自行决定是否复制。
2. **第二步 · 禁止 `nil == nil` 伪证明的目标身份快照（`TargetIdentitySnapshot`）**：
   安全门放行且 `AXIsProcessTrusted()` 为真时，采集不可伪造的目标绑定元组：
   - `capturedGeneration: UInt64`、`capturedPID: pid_t`、`bundleIdentifier`、`appName`；
   - `capturedWindow: AXUIElement` 与 `capturedElement: AXUIElement`（**两者均必须非空**；若焦点窗口或 `kAXFocusedUIElementAttribute` 无法取得非空引用，直接归类为 `.unknownTarget`，**严禁把两个缺失的可选值 `nil == nil` 当作「仍处同一元素/同一范围」的相等证明**）；
   - `axObservation: AXObservationState`（所有跨进程 `CFRange` 在任何求和、切片或写入前**必须先通过共用纯函数 `validateUTF16Range(location: cfRange.location, length: cfRange.length, units: Array(fullValue.utf16), requireNonEmpty: ...)` 校验**：先排除 `kCFNotFound (-1)` 与一切负值，以无溢出减法校验 `0 <= location && location <= count` 且 `0 <= length && length <= count - location`，并校验起止边界绝不劈开 UTF-16 代理对 `0xD800...0xDBFF` / `0xDC00...0xDFFF`）：
     - **`.observedText(fullUnits: [UInt16], checkedRange: Range<Int>, supportsDirectAXWrite: Bool)`**：可读到完整 `AXValue`（存为原始 `UInt16` 数组 `fullUnits`）且 `validateUTF16Range` 返回合法 `checkedRange`（其中 `supportsDirectAXWrite` 要求非 `AXWebArea`、非 `AXSecureTextField` 且 `AXIsAttributeSettable(kAXValueAttribute)` 为真）；
     - **`.observedRangeOnly(checkedLocation: Int, checkedLength: Int)`**：不暴露完整 `AXValue`，但 `CFRange` 满足 `location >= 0 && length >= 0 && location <= Int.max - length`（非 `kCFNotFound`，`supportsDirectAXWrite = false`）；
     - **`.opaqueUnsupported`**：目标控件对 `AXSelectedTextRange` 与 `AXValue` 均明确返回 `attributeUnsupported`（如 Electron/Web 画布、终端视图，`supportsDirectAXWrite = false`）；
     - **`.unreadableOrInconsistent`**：读取报错，或 `CFRange` 为负值、`kCFNotFound`、减法越界、劈开 UTF-16 代理对（一律视为目标不可证明，两个写通道均禁止启动）。

### 3.2 先判「写入授权」再做「能力通道选择」的零误写契约

> [!CAUTION]
> **写入授权先于能力选择铁律**：必须先把 **`cancelled` / `securityBlocked` / `permissionMissing` / `unknownTarget` / `targetFocusChanged` / `targetSnapshotDrifted`** 判定为**绝对不可进入通道 B（`⌘V`）的零写终态**！尤其是当标准原生输入框在识别等待期间被用户移动了光标或另选了一段文字时（同一 PID、同一窗口、同一 `AXUIElement`，但 `AXValue` 或 `selectedUTF16Range` 已变），其性质是 **`targetSnapshotDrifted`（目标快照失配 → 终态零写入）**，**绝不能误入「不支持 AX 写 → 回退通道 B 粘贴」分支覆盖用户新选区**！

#### 阶段一：写入授权判定表（`authorizeWrite` — 在能力选择前及通道 B `beforePasteKeyDown` 同步执行）

| 检查项（按序短路） | 判定不通过条件 | 授权结论与终态动作（**全部禁止进入通道 A 与通道 B**） |
| --- | --- | --- |
| **1. 会话世代** | `currentGeneration != capturedGeneration`（已按 `Esc` 取消） | `.denied(.cancelled)`：零按键投递、零剪贴板触碰、零写入 |
| **2. 实时安全门** | `IsSecureEventInputEnabled()` 或当前焦点 `subrole == "AXSecureTextField"` | `.denied(.securityBlocked)`：零写入、不落历史，灵动岛提示安全输入已锁定 |
| **3. 注入权限** | `!AXIsProcessTrusted()` 或（需走通道 B 时 `!CGPreflightPostEventAccess()`） | `.denied(.permissionMissing)`：不投递按键，按需提示权限 |
| **4. 身份完整性** | 捕获态或当前态缺失非空 `window` / `element`，或 `axObservation == .unreadableOrInconsistent` | `.denied(.unknownTarget)`：拒绝 `nil == nil` 盲贴，结果留存历史/剪贴板备查 |
| **5. 焦点一致性** | `livePID != capturedPID` 或 `!CFEqual(liveWindow, capturedWindow)` 或 `!CFEqual(liveElement, capturedElement)` | `.denied(.targetFocusChanged)`：切应用/切窗/同窗换输入框，**零写入、不抢焦点**，提示按 `⌥⌘V` 粘贴 |
| **6. 可观测快照一致性** | • 捕获为 `.observedText(units0, range0, _)`，当前无法经 `validateUTF16Range` 读到相同 `(units0, range0)`；<br>• 捕获为 `.observedRangeOnly(loc0, len0)`，当前无法读到相同 `(loc0, len0)`；<br>• 捕获为 `.opaqueUnsupported`，当前却出现了可观测文本/选区 | `.denied(.targetSnapshotDrifted)`：**同控件内选区移动或正文已变 → 终态零写入**（绝不落入通道 B！） |
| **7. M4 命令态附加证明** | `mode == .command` 时，不满足 `.observedText(units0, range0, supportsDirectAXWrite: true)` 或 `range0.isEmpty` 或原始 `UInt16` 切片 `Array(units0[range0]) != Array(expectedSelectedText.utf16)` | `.denied(.commandReplacementUnprovable)`：**命令态严禁回退全局 `⌘V`**，保持原文档零改动，译文/结果写入剪贴板并弹灵动岛预览 |

仅当上述 7 项全部通过时，`authorizeWrite` 才放行进入阶段二能力选择：
- **`mode == .command`（M4 原地指令替换）** → 唯一授权动作 **`.authorizedCommandAXOnly`**（**仅允许执行通道 A**）；
- **`mode == .dictation` 且 `supportsDirectAXWrite == true`** → **`.authorizedDictationAXPreferred`**（优先通道 A；仅在通道 A 明确未写入且二次核验 `(units0, range0)` 原始 `UInt16` 切片与范围仍丝毫未变时才可转通道 B）；
- **`mode == .dictation` 且 `supportsDirectAXWrite == false`**（已确认同一非空 `element` 且快照观测态未漂移的 Electron/Web/终端控件） → **`.authorizedDictationPasteChannelB`**（进入通道 B）。

```mermaid
flowchart TD
    Start["待上屏净稿 finalText"] --> Auth{"阶段一: authorizeWrite\n(世代 / 安全门 / 权限 / 非空 CFEqual 元素 / 快照未漂移)"}
    Auth -->|".denied (cancelled / securityBlocked)"| ZeroSec["终态零写入 · 禁入通道 A/B"]
    Auth -->|".denied (unknown / focusChanged / snapshotDrifted)"| ZeroDrift["终态零写入 · 禁入通道 A/B · 不抢焦点\n暂存历史或剪贴板 · 提示按 ⌥⌘V 粘贴"]
    Auth -->|".denied (commandReplacementUnprovable)"| CmdPreview["命令态零文档写入 · 禁退回 ⌘V\n结果写入剪贴板 + 灵动岛预览提示"]

    Auth -->|".authorizedCommandAXOnly (M4)"| CmdAX["通道 A (命令态唯一写入路径):\nAX 原地替换 verifiedRange + UTF-16 回读校验"]
    CmdAX -->|".inserted"| DoneAX["光标置于替换末尾 · 完成"]
    CmdAX -->|".notInserted 或 .unverified"| CmdPreview

    Auth -->|".authorizedDictationAXPreferred"| DictAX["通道 A (原生控件零剪贴板直写):\nAX 写入 + UTF-16 回读校验"]
    DictAX -->|".inserted"| DoneAX
    DictAX -->|".unverified"| UnverifiedHold["暂存剪贴板备查 · 禁发 ⌘V 防双贴"]
    DictAX -->|".notInserted (且回读 units0/range0 确认未变)"| ChannelB

    Auth -->|".authorizedDictationPasteChannelB\n(同目标无 AX 直写能力控件)"| ChannelB["通道 B: 400ms 修饰键净空 -> 剪贴板当前所有权交接\n-> 25ms 静置 -> beforePasteKeyDown 全量复核 -> 4步 HID ⌘V"]
```

#### 阶段二 · 通道 A：原生控件零剪贴板 AX 直写 + 原始 `UInt16` 回读校验
- 仅对阶段一已授权且具备 `.observedText(units0, range0, supportsDirectAXWrite: true)` 的同一焦点元素执行；
- 回读 `Array(observedValue.utf16) == expectedUnits` 判 `.inserted`；回读确认 `Array(observedValue.utf16) == units0` 且范围仍为 `range0` 丝毫未改、同时 API 返回失败判 `.notInserted`（**仅普通听写态**可继续走通道 B，**M4 命令态**直接转剪贴板/预览零文档写入）；回读模糊判 `.unverified` 则**严禁补发 `⌘V`**。

#### 阶段二 · 通道 B：当前所有权校验剪贴板事务（`PasteboardTransactionCoordinator`）+ `beforePasteKeyDown` 终检 + 4 步自标 HID `⌘V`
> 注：`@MainActor` 仅能串行化 Quill 进程自身，无法阻止用户在其他应用中随时按下 `⌘C` 改写 `NSPasteboard.general`，因此必须在**接管前、投递粘贴前、500ms 恢复前**三个边界全部校验 `(changeCount, sessionUUID)` 实时所有权。

1. **严格物理修饰键净空守卫（上限 `400ms`，超时即中止合成）**：
   轮询物理修饰键状态；若 `400ms` 到期用户仍按着物理 `⌘`/`⌥`/`⌃`/`⇧`，立即放弃投递合成按键（0 按键发出），避免残余修饰键串成 `⌥⌘V` / `⇧⌘V`。
2. **剪贴板当前所有权交接与大剪贴板保护**：
   - **接管前所有权校验（根治 500ms 内覆盖用户新复制内容 `B`）**：若存在上一笔尚未到 `500ms` 恢复时刻的 Quill 事务 `S1`，**仅当 `S1` 此刻仍真实拥有系统剪贴板（`pasteboard.changeCount == S1.expectedChangeCount && pasteboard.string(forType: quillSessionType) == S1.uuid`）时**，新事务 `S2` 才继承 `S1.originalUserSnapshot`；若其间用户或外部应用已复制了新内容 `B`（`changeCount` 已变或 `sessionUUID` 不匹配），立即退役 `S1`（不再恢复过期的 `A`），并以当前剪贴板 `B` 作为 `S2` 的新原始快照！
   - **`16 MB` 内存红线与不毁数据原则**：若当前用户剪贴板总字节 `> 16 MB`，既不克隆大快照（守住 `< 45 MB` 内存峰值红线），也**绝不覆写用户的大剪贴板**——直接跳过通道 B 粘贴，将本次识别文本存入 Quill 历史/菜单并在灵动岛提示手动复制。
   - **写入临时事务载荷**：写入 `finalText` 并附带 `org.nspasteboard.TransientType`、`org.nspasteboard.AutoGeneratedType` 与 `com.nocoo.quill.session = S.uuid`，记录 `S.expectedChangeCount`，静置等待 `25ms`。
3. **`beforePasteKeyDown` 投递前同步全量门控（所有等待结束后、发出 `Command keyDown` 前最后一刻）**：
   在 `@MainActor` 上同步执行（与下方 `CGEvent.post` 之间**零 `await` 挂起点**）：
   - **重跑完整 `authorizeWrite`**（重查 `sessionGeneration` 未被 `Esc` 取消、实时 `SecurityGate` 未锁定、同一 PID、非空 `CFEqual` 同一窗口与同一焦点元素，以及所有可观测 `AXValue` / `selectedUTF16Range` 未变——精准拦截 `400ms + 25ms` 等待窗口内的同窗口切输入框、同框换选区、切入密码框或按 `Esc`）；
   - **重查本事务仍拥有剪贴板**：核对 `pasteboard.changeCount == S.expectedChangeCount && pasteboard.string(forType: quillSessionType) == S.uuid`——若这 `25ms` 内用户刚复制了 `B`，**立即中止（不发 `V`，避免把 `B` 误贴进文档），并退役本事务跳过恢复（避免事后把 `B` 回滚抹掉）**！
4. **成对释放保证的 4 步私有源 HID `⌘V` 与系统边界诚实声明**：
   - 预构建 4 个 `CGEvent`（私有源 `.privateState` + `eventSourceUserData = 0x5155494C4C` + `maskCommand | 0x0000_0008` `NX_DEVICELCMDKEYMASK`）；
   - 一旦发出了第 1 步 `Command keyDown`，不可取消收尾块保证最终必发配对的 `flags = []` `Command keyUp`（若在测试注入钩子或中断点发现 `Command keyDown` 后会话被取消，则跳过 `V keyDown/keyUp`，仅发 `Command keyUp` 干净释放修饰键）；
   - **跨进程边界声明**：macOS 全局 HID 事件投递与目标进程事件消费之间无操作系统级跨进程事务锁；Quill 通过 `beforePasteKeyDown` 同步全量复核关闭所有主动等待窗口内的确定性竞态，不以单次 PID 查询谎称跨进程内核原子性。
5. **500ms 双重守卫恢复**：计时器到期时再次核对 `pasteboard.changeCount == S.expectedChangeCount && pasteboard.string(forType: quillSessionType) == S.uuid`（且未被合法继承接管），满足才恢复 `S.originalUserSnapshot`。

---

## 4. 系统权限精细化建模与对账（M1：`PermissionsManager`）

不能把 `AXIsProcessTrusted()` 单一布尔值等同于全局热键与事件投递全部可用。`PermissionsManager` 将五项运行时能力独立建模并如实展示：

| 能力维度 | 预检与验证机制 | 降级与引导策略 |
| --- | --- | --- |
| **1. 麦克风采集** | `AVCaptureDevice.authorizationStatus(for: .audio)`（依赖主包 `Info.plist` 非空 `NSMicrophoneUsageDescription`） | 用户点击引导按钮触发授权；被拒时一键跳转隐私设置，仍允许运行纯 UI 演示自检。 |
| **2. AX 焦点与文本读写** | `AXIsProcessTrusted()` | 用户主动点击按钮才调用带 `kAXTrustedCheckOptionPrompt` 的系统引导，**启动零盲弹**。 |
| **3. 合成按键投递权** | `CGPreflightPostEventAccess()` | 若未获投递权，自动退化为仅写入剪贴板并明确提示。 |
| **4. 全局热键后端就绪态** | **以 `CGEvent.tapCreate` 实际返回非空 `CFMachPort` 且成功挂载 RunLoop 为唯一就绪标准** | 若 `.cghidEventTap`（F5 拦截）在当前账户不可用，自动回退 `.cgSessionEventTap` 或菜单栏手动触发，并在设置页如实显示当前生效级别，不额外强制索取 Input Monitoring 代替 Accessibility。 |
| **5. CLI vs GUI 归属隔离** | `quill doctor` 显式输出 `"tccSubject": "host-terminal"` | 明确告知开发者终端 CLI 的权限结果属于宿主终端（如 Zed/Terminal），不能代替签名后 `Quill.app` 的独立 TCC 状态。 |

---

## 5. 启动瞬间跨应用选中文字可证明提取（M4：`SelectedTextExtractor`）

> [!WARNING]
> **为什么严禁无条件自动发送合成 `⌘C` 猜测选区**：
> 1. 在 VS Code、Cursor、JetBrains 等主流代码编辑器中，**当光标处没有任何选中文字时按下 `⌘C`，默认行为是「复制当前整行」** 并递增 `pasteboard.changeCount`——盲发 `⌘C` 会把整行代码误判为用户选区，甚至引发误删整行；
> 2. 编辑器响应 `⌘C` 写入剪贴板时不带 `TransientType`（必污染剪贴板历史管理器），且若编辑器卡顿 `60ms` 晚于探测超时才写剪贴板，会直接覆写用户真实剪贴板。

因此，Quill 采用**零猜测的四态可证明选区模型（`SelectionSnapshot`）**：

```swift
public enum SelectionSnapshot: Sendable, Equatable {
    case none                                                                         // 明确无选区 (合法 checkedRange.isEmpty 或安全门阻断)
    case verifiedEditable(fullUnits: [UInt16], text: String, checkedRange: Range<Int>)// 已四重证明可写选区 (checkedRange 防溢出/防劈代理对 + 原始 UInt16 切片精确相等)
    case verifiedReadOnly(text: String)                                               // 已证明存在只读选区 (如 Safari 网页正文)，允许翻译但结果只进剪贴板/预览
    case unsupportedByAX                                                              // 目标应用不暴露合法可验证 AX 选区，严禁盲发 ⌘C 或隐式读系统剪贴板
}
```

### 5.1 共用 `validateUTF16Range` 四重选区证明与零隐式剪贴板读取契约

1. **前置安全门与共用 `validateUTF16Range` 零副作用提取（`< 2 ms`，唯一自动提取路径）**：
   - `SecurityGate` 锁定时直接返回 `.none`；若焦点 `AXUIElement` 缺失（`nil`）则返回 `.unsupportedByAX`；
   - **共用安全范围校验器 `validateUTF16Range`（在任何加法、数组下标切片或 AX 写入前强制调用）**：
     - 输入跨进程有符号 `cfLocation: Int`、`cfLength: Int` 与 `fullUnits = Array(fullValue.utf16)`（长度 `count = fullUnits.count`）；
     - 第一步：排除缺失哨兵（`cfLocation == kCFNotFound` 或 `cfLength == kCFNotFound`），校验 **`0 <= cfLocation && cfLocation <= count`** 且 **`0 <= cfLength && cfLength <= count - cfLocation`**（用减法替代 `location + length`，根除有符号负起点与大整数加法溢出 Trap）；替换场景额外要求 `cfLength > 0`；
     - 第二步（代理对完整性）：令 `end = cfLocation + cfLength`，若 `(cfLocation < count && UTF16.isTrailSurrogate(fullUnits[cfLocation]))` 或 `(end > 0 && end < count && UTF16.isTrailSurrogate(fullUnits[end]))`，立即判为非法拆分代理对并拒绝；
     - 返回安全下标区间 `checkedRange = cfLocation ..< end`。
   - **`.verifiedEditable` 的四重充分必要条件**：
     ① 焦点 `AXUIElement` 非空且非 `AXWebArea` / `AXSecureTextField`；
     ② `AXUIElementIsAttributeSettable(element, kAXValueAttribute) == true`；
     ③ `validateUTF16Range(..., requireNonEmpty: true)` 返回非空合法 `checkedRange`；
     ④ **原始 UTF-16 代码单元无损精确相等**：直接比较原始 `UInt16` 切片 **`Array(fullUnits[checkedRange]) == Array(selectedText.utf16)`**（**严禁使用 `String(decoding: ..., as: UTF16.self)`，因为有损解码会把孤立代理单元静默修补为 `U+FFFD` 掩盖失配**）。
     四条全部满足才返回 **`.verifiedEditable(fullUnits, selectedText, checkedRange)`**；
   - 若 `cfRange` 非负且 `cfLength == 0`（且若有 `fullValue` 时 `validateUTF16Range(..., requireNonEmpty: false)` 合法）→ 返回 **`.none`**；
   - 若 `cfRange` 含负值/哨兵/越界/拆分代理对，或 `Array(fullUnits[checkedRange]) != Array(selectedText.utf16)` → **严禁进入任一写通道**（可写控件范围自相矛盾直接返回 `.unsupportedByAX`；只读控件如 Safari 网页正文不暴露可写 `AXValue` 但暴露一致只读 `selectedText` 时返回 `.verifiedReadOnly(selectedText)`）。
2. **`.unsupportedByAX` 下的零隐式剪贴板泄露与零联网前置拒止铁律**：
   - **普通主听写快捷键**：视为无选区，走普通 Dictation Mode，**零剪贴板读取**；
   - **通用语音指令快捷键（默认 `⌃ + ⌥ + Space`；或经 `HoldPendingChord` 零联网窗口判定的共享前缀组合键）**：在 `.unsupportedByAX`（或 `.none`）下**从第一次按键起即前置拒止——WS 建连数 = `0`、模型请求数 = `0`、剪贴板读取数 = `0`、文档写入数 = `0`，且绝不降级成覆盖式听写**；灵动岛直接提示「当前应用不支持读取选区 · 请从菜单启用显式剪贴板指令」；
   - **语义独立的显式「对当前剪贴板执行语音指令」操作**：仅当用户从菜单栏显式点击「对当前剪贴板执行语音指令…」（或在本地输入面板手动粘贴后确认）时，先经 `SecurityGate`、8,000 字上限与远端目的端授权检查，在界面展示当前剪贴板摘要及**确切发送目的端（`<llmOrigin> · <model>`）**；用户明确确认后才将该时刻绑定的快照发往该指定目的端，完成后仅在预览卡片展示并按需写入剪贴板，**绝不向任何文档自动写入**。
3. **超长选区拒止与取消不变性**：
   - 任何路径下 `text` 超过 `8,000` Unicode 标量 / `16,000` UTF-16 单元 / `32 KB` UTF-8 字节时，在请求 LLM 前直接拒止并提示分段选择（零模型调用、零写入）；
   - 途中按 `Esc`、ASR 产出 `.partial` 不完整指令或任何模型失败，原选区保持 100% 未修改状态。
