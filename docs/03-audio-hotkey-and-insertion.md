# 03 · 音频采集、全局快捷键状态机与无感光标注入

> 状态：`v0.1-draft`（2026-12-19，覆盖本地硬件交互与跨应用文本注入契约）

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

2. **实时回调「五零」铁律与世代隔离无锁 SPSC 环形缓冲（`AudioRingBuffer`）**：
   - `installTap(onBus: 0, bufferSize: 1024, format: nil)` 回调标记为 `nonisolated`，**严禁在回调内加锁、严禁堆内存扩容（`Data.append`）、严禁文件/网络 I/O、严禁 `OSLog`、严禁创建 `Task` 或执行 Swift Actor Hop，且严禁将系统借用的 `AVAudioPCMBuffer` 引用逃逸出回调**；
   - 回调内唯一允许的操作：向会话启动时预分配好的固定容量**单生产者单消费者无锁环形缓冲（SPSC Ring Buffer，基于原子读写游标）**按值拷贝有效 `Float32` 样本，并打上 `(sessionEpoch: UInt64, engineEpoch: UInt64, sampleRate: Double, channelCount: UInt16)` 帧头（环满时原子递增 `droppedFrames` 计数丢弃最旧/溢出帧，绝不阻塞实时线程）；
   - 控制面执行热切换重建或 `stop()` 时，先递增 `engineEpoch` / `sessionEpoch` 并移除 Tap 停机，确认无并发生产者后再回收或复用缓冲，旧世代迟到帧在消费端一律丢弃。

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
2. **单修饰键整个持键期组合冲突消除**：当主热键设为单修饰键（如 `Fn` 或 `Right ⌥`）时，在用户按下该修饰键且**尚未开口产生有效语音帧**期间，一旦按下任何其他非目标按键（如 `Fn + 方向键`、`Right ⌥ + 字母`；若匹配独立配置的指令组合键 `Fn + ⌃` 则原子升级为 `CommandMode`）或点击鼠标，立即走 `.abortAsComboKey` 静默取消录音并放行组合键。
3. **Tap 降级与超时自愈**：创建主动 Tap 时若 `.cghidEventTap` 返回 `nil`（标准受限账户或特定系统策略），自动回退尝试 `.cgSessionEventTap`，并将真实后端可用态上报给 `PermissionsManager`（绝不只看 `AXIsProcessTrusted()` 假报热键就绪）；收到 `.tapDisabledByTimeout` / `.tapDisabledByUserInput` 或系统睡眠唤醒通知时立即重新 `tapEnable` 并广播 `.backendReset` 清空悬空修饰键计数。

### 2.2 统一会话状态机（支持按住说、双击免提锁定、指令改写与取消）

`ShortcutSessionController` 为纯值输入（注入单调时钟 `now: Duration`）的确定性状态机，无需切换设置即可同时拥有**按住即说**与**双击免提长说**：

```mermaid
stateDiagram-v2
    [*] --> Idle
    Idle --> HoldListening: 按下主热键 (t0)\n[若有划选文本+指令修饰键则标记 CommandMode]
    HoldListening --> Refining: 松开主热键 (持键 > 300ms)\n立即提交收口
    HoldListening --> AwaitDoubleTap: 松开主热键 (持键 <= 300ms)\n保持录音等待 280ms 双击窗口
    AwaitDoubleTap --> LatchedListening: 280ms 内再次按下主热键\n切换为免提锁定态 (灵动岛显示停止按钮)
    AwaitDoubleTap --> CancelShortTap: 280ms 超时且有效语音 < 180ms\n判定误触静默收起
    AwaitDoubleTap --> Refining: 280ms 超时且已录到有效短词\n正常提交收口
    LatchedListening --> Refining: 再次单击主热键 或 点击灵动岛停止按钮
    HoldListening --> Idle: 按下 Esc (丢弃音频 & 取消云端请求)
    LatchedListening --> Idle: 按下 Esc (丢弃音频 & 取消云端请求)
    Refining --> Idle: 按下 Esc (中止云端等待 & 禁止迟到文本上屏)
    Refining --> Idle: 文本注入完成
```

### 2.3 状态转移真值表（L1 单测必测契约）

| 当前状态 | 输入事件 | 条件谓词 | 下一状态 | 触发动作（`ShortcutAction`） |
| --- | --- | --- | --- | --- |
| `Idle` | `primaryDown` | 无 | `HoldListening` | `.startSession(mode: .hold)` |
| `Idle` | `toggleShortcutDown` | 配置了独立免提键 | `LatchedListening` | `.startSession(mode: .latched)` |
| `HoldListening` | `commandChordDown` | 匹配独立指令组合键（如持 `Fn` 再按 `⌃`） | `HoldListening` | `.upgradeToCommandMode` |
| `HoldListening` | `otherKeyOrMouse` | 单修饰键触发且尚未锁定有效语音帧时按了其他键 | `Idle` | `.abortAsComboKey`（静默取消，不弹错误） |
| `HoldListening` | `primaryUp` | `heldDuration > 300ms` 或禁用双击锁定 | `Refining` | `.finishAndTranscribe` |
| `HoldListening` | `primaryUp` | `heldDuration <= 300ms` 且开启双击锁定 | `AwaitDoubleTap` | `.armDoubleTapTimer(280ms)` |
| `AwaitDoubleTap` | `primaryDown` | 窗口未超时 | `LatchedListening` | `.latchToHandsFree`（灵动岛展开停止按钮） |
| `AwaitDoubleTap` | `doubleTapTimeout` | 有效语音 `< 180ms` | `Idle` | `.discardAccidentalTap` |
| `AwaitDoubleTap` | `doubleTapTimeout` | 有效语音 `>= 180ms` | `Refining` | `.finishAndTranscribe` |
| `LatchedListening` | `primaryDown` / `uiStopTap` | 已完成首次抬键布防 | `Refining` | `.finishAndTranscribe` |
| 任意活跃态 | `escapeDown` | 非自动重复按键 | `Idle` | `.cancelImmediately`（递增 `sessionGeneration` 作废在途网络回调） |

---

## 3. 前置安全门与跨应用光标安全注入引擎（`CursorTextInjector`）

### 3.1 前置统一安全门与目标身份绑定快照（`TargetIdentitySnapshot`）

在用户**按下快捷键的 `t = 0ms`**，必须**先执行安全门判定，再执行最小化读取**（写前必须二次重验安全门与目标身份）：

1. **第一步 · 统一安全门（`SecurityGate` — 支配一切读取与写入）**：
   - 检查全局 `IsSecureEventInputEnabled()`（反查 `kCGSSecureInputPID` 持有者名称），并在已获 AX 信任时仅读取当前焦点元素的 `kAXRoleAttribute` 与 `kAXSubroleAttribute`；
   - **只要全局 `SecureInput` 为真，或焦点元素 `subrole == "AXSecureTextField"`**：立即标记会话 `securityBlocked = true`——**严禁读取 `AXValue` / `AXSelectedText`、严禁采集窗口上下文发往任何网关、严禁落盘历史记录**；本次会话若继续口述，结束后**绝不执行通道 A 或通道 B 写入**，仅在灵动岛提示安全输入已锁定并提供显式按钮/快捷键供用户主动决定是否复制到剪贴板。
2. **第二步 · 目标身份快照（`TargetIdentitySnapshot`）**：
   安全门放行后，记录不可伪造的写入目标绑定元组：
   - `capturedPID: pid_t`、`bundleIdentifier`、`appName`；
   - `capturedWindowIdentity`（`AXWindow` 引用 + 窗口标题/屏幕 Bounds，无 AX 时取 `CGWindowList` 前景窗口号）；
   - `capturedElementIdentity`（焦点 `AXUIElement` 引用、`role`/`subrole`、可编辑性 `isValueSettable`、选中范围 `capturedUTF16Range: NSRange?` 及区间校验摘要）。

### 3.2 严格区分「同目标无 AX」与「焦点失配」的零误写决策链

> [!CAUTION]
> **零误写最高铁律（防止写坏其他窗口文档）**：全局合成 `⌘V` 永远作用于投递瞬间的系统当前焦点，且不存在跨进程原子 CAS。因此在云端识别或 LLM 翻译等待期间，一旦检测到用户**切换了前台 App、切换了同 App 内的窗口、切换了焦点输入控件，或可观测的原选区/文本范围已发生漂移**，必须判定为 **`targetMismatch`（目标失配）**——**严禁调用 `targetApp.activate()` 强行抢回焦点盲贴，也严禁向新焦点投递 `⌘V`**！必须保证失配目标收到**零写入**。

拿到待上屏文本 `finalText`（核对 `sessionGeneration` 未被 `Esc` 作废，且重查 `SecurityGate` 仍未锁定）后，按以下决策链执行：

```mermaid
flowchart TD
    Start["待上屏净稿 finalText"] --> ReCheckSec{"重查 SecurityGate\n(SecureInput / AXSecureTextField)?"}
    ReCheckSec -->|"已锁定"| SecBlock["零写入 · 不落历史\n灵动岛提示安全输入锁定 (可按 ⌥⌘V 主动复制)"]
    ReCheckSec -->|"安全放行"| CheckPerm{"AXIsProcessTrusted()\n& PostEventAccess?"}
    CheckPerm -->|"未授权"| PermFallback["写入瞬态剪贴板 + 灵动岛提示需辅助功能权限"]

    CheckPerm -->|"已授权"| VerifyFocus{"实时重验目标身份:\n同一 PID + 同一窗口 + 同一焦点元素?"}
    VerifyFocus -->|"否 (等待期间用户已切走焦点)"| DriftSafe["targetMismatch: 零按键投递 · 不抢焦点\n结果暂存历史/剪贴板 · 灵动岛提示: 焦点已切换，按 ⌥⌘V 粘贴"]

    VerifyFocus -->|"是 (仍处原目标)"| CheckMode{"会话意图模式?"}
    CheckMode -->|"M4 Command Mode (替换选区)"| VerifyRange{"原选区仍为 verifiedEditable\n且 UTF-16 Range 与原文完全未变?"}
    VerifyRange -->|"否 (只读或选区已漂移)"| CmdSafe["零按键投递 · 保留原文档不改\n译文/结果写入剪贴板 + 灵动岛提示已复制"]
    VerifyRange -->|"是"| TryAXOrPaste

    CheckMode -->|"Dictation Mode (普通听写)"| TryAXOrPaste{"支持标准 AX 写\n且非 AXWebArea 且快照一致?"}
    TryAXOrPaste -->|"是 (原生标准控件)"| TryAX["通道 A: AX 原地替换范围 + UTF-16 回读校验"]
    TryAX -->|"classifyWrite == .inserted"| DoneAX["光标移至插入末尾 · 完成 (零剪贴板触碰)"]
    TryAX -->|"classifyWrite == .unverified"| UnverifiedHold["写入剪贴板备查 · 禁发 ⌘V 防双贴"]
    TryAX -->|"classifyWrite == .notInserted"| ChannelB

    TryAXOrPaste -->|"否 (同目标 Electron/Web/终端)"| ChannelB["通道 B: 串行剪贴板事务 + 修饰键净空校验\n+ 4 步私有源自标 HID ⌘V + 500ms 守卫恢复"]
```

#### 通道 A：原生控件零剪贴板 AX 直写 + UTF-16 回读校验
- 仅对同一焦点 `AXTextField`、`AXTextArea`、`AXComboBox`（排除 `AXSecureTextField` 与 `AXWebArea`）且当前 `AXValue`、`AXSelectedTextRange` 与快照 UTF-16 完全一致时执行；
- 回读 `observedValue.utf16 == expectedValue.utf16` 判 `.inserted`；未变且写入返回失败判 `.notInserted` 转入通道 B；回读模糊判 `.unverified` 则**严禁补发 `⌘V`**。

#### 通道 B：串行剪贴板事务协调器（`PasteboardTransactionCoordinator`）+ 4 步自标 HID `⌘V`
1. **严格物理修饰键净空守卫（超时即中止合成，绝不串键）**：
   轮询物理修饰键状态（上限 `400ms`）。**若 `400ms` 到期用户仍按着物理 `⌘`/`⌥`/`⌃`/`⇧`，立即放弃投递合成 `⌘V`**（改为留存剪贴板并提示「检测到按键未松开 · 已复制」），杜绝残余修饰键与 `⌘V` 合成为 `⌥⌘V` / `⇧⌘V` 触发目标应用未知快捷键。
2. **串行剪贴板所有权事务与体积上限**：
   - 全局由 `@MainActor PasteboardTransactionCoordinator` 串行管理恢复栈：若用户原有剪贴板总字节 `> 16 MB`（如刚复制了大视频/大图片），为守住 `< 45 MB` 内存峰值红线，不强行克隆大快照，直接提示或等待；若两次听写在 `500ms` 恢复窗口内连续发生，第二次会话继承第一次保存的**真实用户原始快照**（而非把第一次的临时听写词当作原剪贴板恢复）；
   - 写入 `finalText` 并附带 `org.nspasteboard.TransientType`、`org.nspasteboard.AutoGeneratedType` 与 `com.nocoo.quill.session = <sessionUUID>`，记录 `expectedChangeCount`，等待 `25ms` 后**最后一次重验前台 PID 与窗口仍未切换**。
3. **成对释放保证的 4 步私有源 HID `⌘V`**：
   - 预构建全部 4 个 `CGEvent`（私有源 `.privateState` + `eventSourceUserData = 0x5155494C4C` + `maskCommand | 0x0000_0008` `NX_DEVICELCMDKEYMASK`）；
   - 一旦投递了 `Command keyDown`，通过不可取消收尾逻辑保证无论中途发生何种取消，最终必定投递 `flags = []` 的 `Command keyUp`，绝不把系统留在虚拟 Command 卡死态。
4. **500ms 双重守卫恢复**：仅当 `pasteboard.changeCount == expectedChangeCount && sessionUUID 匹配`（且无更新一代 Quill 粘贴事务接管）时恢复用户原始快照。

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
    case none                                                // 明确无选区 (如 AX range.length == 0 或安全门阻断)
    case verifiedEditable(text: String, utf16Range: NSRange) // 已证明在可编辑控件内存在确切选区，允许写前重验后原地替换
    case verifiedReadOnly(text: String)                      // 已证明存在只读选区 (如 Safari 网页正文)，允许翻译但结果只进剪贴板/预览
    case unsupportedByAX                                     // 目标应用不暴露 AX 选区 (如部分自绘编辑器)，禁止盲猜替换
}
```

### 5.1 提取与安全降级规则

1. **前置安全门与零副作用 AX 提取（`< 2 ms`，唯一自动提取路径）**：
   - `SecurityGate` 锁定时直接返回 `.none`；
   - 读取焦点元素 `kAXSelectedTextRangeAttribute` 与 `kAXSelectedTextAttribute`：
     - 若可读到 `range` 且 `range.length == 0` → 确定性返回 **`.none`**；
     - 若读到非空文本且 `range.length > 0`：检查控件可写性（`AXIsAttributeSettable(kAXValueAttribute)` 或可编辑角色），可写则返回 **`.verifiedEditable(text, range)`**，只读（如浏览器阅读文章、PDF 预览）则返回 **`.verifiedReadOnly(text)`**；
     - 若目标应用返回 `kAXErrorAttributeUnsupported` / 无焦点子元素 → 返回 **`.unsupportedByAX`**（**绝不自动合成 `⌘C`**）。
2. **针对 `.unsupportedByAX` 编辑器的显式安全交互（零误删保障）**：
   - 普通主快捷键下视为无自动选区，按正常听写插入光标；
   - 当用户按下**专用指令快捷键（如 `Fn + ⌃`）**且处于 `.unsupportedByAX` 时：不盲发 `⌘C` 也不盲覆盖编辑器，支持用户**先手动 `⌘C` 复制待处理片段再按指令键**（读取当前剪贴板文本作为只读 `<selected_text>` 输入），LLM 翻译/改写完成后将结果**呈现于灵动岛结果卡片并写入剪贴板（提示「已生成 · 按 ⌘V 替换」）**，把最终粘贴确认权 100% 留给用户，彻底杜绝无选区证明下的文档损坏。
3. **超长选区拒止与取消不变性**：
   - 任何路径下 `text` 超过 `8,000` Unicode 标量 / `16,000` UTF-16 单元 / `32 KB` UTF-8 字节时，在请求 LLM 前直接拒止并提示分段选择（零模型调用、零写入）；
   - 途中按 `Esc` 或任何模型失败，原选区保持 100% 未修改状态。
