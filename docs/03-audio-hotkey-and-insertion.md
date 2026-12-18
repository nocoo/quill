# 03 · 音频采集、全局快捷键状态机与无感光标注入

> 状态：`v0.1-draft`（2026-12-19，覆盖本地硬件交互与跨应用文本注入契约）

---

## 1. 零驻留音频采集与蓝牙音质保护（`AudioCaptureEngine`）

### 1.1 「即用即毁」生命周期（根治 AirPods HFP 音质劣化与橙点常亮）

macOS 上只要进程保留已访问过 `inputNode` 的 `AVAudioEngine` 实例（即使已调用 `engine.stop()`），底层 CoreAudio HAL 输入单元仍处于实例化打开态，足以导致：
1. 蓝牙耳机（AirPods / Sony / Bose）被系统强制锁定在双向通话协议（HFP/SCO 16kHz 单声道低码率），导致 Spotify / Apple Music 系统音质严重劣化；
2. macOS 菜单栏右上角麦克风隐私橙点持续亮起或闪烁。

**Quill 硬性不变量**：
- **空闲态零实例**：`private var engine: AVAudioEngine? = nil`；仅在快捷键按下进入 `listening` 瞬间创建 `AVAudioEngine()`，在松键进入 `refining` 瞬间**立即执行 `removeTap(onBus: 0)` → `engine.stop()` → `engine = nil`**，不等云端识别或 LLM 返回即刻归还音频硬件。
- **录音期间可选外放静音/压低（`SystemPlaybackDucker`）**：
  可选开启「录音时自动静音系统外放」（防止扬声器音乐串入麦克风干扰识别）。按下热键时通过 `CoreAudio`（`kAudioHardwarePropertyDefaultOutputDevice` + `kAudioDevicePropertyMute`）记录原静音态并静音，松键瞬间恢复；同时注册进程信号/退出兜底（`SIGTERM`/`SIGINT`/`applicationWillTerminate`），确保即使异常退出也绝不把用户电脑留在静音态。

### 1.2 Obj-C 异常防护桥接与热插拔无缝重建

当用户在录音途中摘戴 AirPods 或拔插外接 USB 声卡时，CoreAudio 输入采样率可能从 `48,000 Hz` 突变为 `16,000 Hz`（或短暂报告 `0 Hz / 0 ch`）。此时调用 `AVAudioEngine.inputNode.installTap`、`prepare()` 或 `start()` 会抛出 **Objective-C `NSException`**（Swift `do/catch` 无法捕获，直接导致整个 App 崩溃）。

为此在 `Package.swift` 中单独设立 20 行 C/Obj-C 桥接 Target **`ObjCAudioExceptionBridge`**：

```objc
// Sources/ObjCAudioExceptionBridge/include/ObjCAudioExceptionBridge.h
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
NSError * _Nullable QuillCatchObjCException(NS_NOESCAPE void (^block)(void));
NS_ASSUME_NONNULL_END
```

**采集与热切换规范**：
1. 安装 Tap 前先检查 `let format = input.outputFormat(forBus: 0)`，若 `format.sampleRate <= 0 || format.channelCount == 0` 则跳过本次挂载，等待下一次 `AVAudioEngineConfigurationChange` 通知。
2. **`installTap(onBus: 0, bufferSize: 1024, format: nil)`**：`format` 必须传 **`nil`** 以直接采纳硬件当前原生格式，绝不向 `installTap` 硬传固定格式引发格式不匹配异常。
3. 监听 `.AVAudioEngineConfigurationChange`（带 `isRebuilding` 重入互斥锁）：一旦录音途中默认输入设备切换，在 `QuillCatchObjCException` 保护下销毁旧 `AVAudioEngine` 并新建实例续接录音，**不中断上游 Larky WebSocket 会话与已累积的 PCM16 内存缓冲**。

### 1.3 下混、重采样、预缓冲与 120Hz 声学包络（`AudioPipelineProcessor`）

所有 DSP 计算沉淀在纯 Swift 的 `QuillCore` 中，便于注入合成正弦波/静音帧进行 100% 确定性单元测试：

1. **多声道安全下混（`AudioDownmixer`）**：部分会议软件开启系统回声消除后会把共享麦克风切为无标准声道布局的多声道 `Float32` 缓冲；统一按声道均值折叠为单声道 `Float32` 帧。
2. **高质量 `16kHz / Int16LE` 重采样（`LinearPCMResampler`）**：将任意硬件输入采样率（`44.1kHz` / `48kHz` / `96kHz` / `16kHz`）带跨帧相位连续性重采样为 `16,000 Hz` 单声道 `Int16` 小端字节流，并按 `40ms`（`640` 采样点 = `1,280 B`）切片同时推入：
   - 内存累积器 `PCMBufferAccumulator`（上限 `5 分钟 = 9.6 MB`，超限自动触发安全分段收口）；
   - 流式发送通道 `MAI-Transcribe-2-RT`。
3. **首字防吞与声学包络提取（`AcousticEnvelopeMeter`）**：
   - 计算每帧 RMS 分贝并映射至 `[0.0, 1.0]` 感知响度曲线（噪声门限 `-52 dBFS`，峰值压缩 `-12 dBFS`）；
   - 采用**非对称指数平滑**（快速起音 `attack = 35ms` 捕捉爆破音辅音，柔和释音 `release = 140ms` 消除视觉闪烁），并输出低/中/高三频段伪包络权重驱动灵动岛多柱流体声波。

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

**系统超时休眠自愈**：
当系统因高负载或睡眠唤醒向回调下发 `.tapDisabledByTimeout` 或 `.tapDisabledByUserInput` 时，回调立即执行 `CGEvent.tapEnable(tap: tap, enable: true)` 并向状态机广播 `.backendReset`（安全收口或重置悬空按键状态），根治运行数小时后热键静默失效的通病。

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
| `HoldListening` | `otherKeyOrMouse` | 单修饰键触发且持键 `< 220ms` 内按了其他键 | `Idle` | `.abortAsComboKey`（静默取消，不弹错误） |
| `HoldListening` | `primaryUp` | `heldDuration > 300ms` 或禁用双击锁定 | `Refining` | `.finishAndTranscribe` |
| `HoldListening` | `primaryUp` | `heldDuration <= 300ms` 且开启双击锁定 | `AwaitDoubleTap` | `.armDoubleTapTimer(280ms)` |
| `AwaitDoubleTap` | `primaryDown` | 窗口未超时 | `LatchedListening` | `.latchToHandsFree`（灵动岛展开停止按钮） |
| `AwaitDoubleTap` | `doubleTapTimeout` | 有效语音 `< 180ms` | `Idle` | `.discardAccidentalTap` |
| `AwaitDoubleTap` | `doubleTapTimeout` | 有效语音 `>= 180ms` | `Refining` | `.finishAndTranscribe` |
| `LatchedListening` | `primaryDown` / `uiStopTap` | 已完成首次抬键布防 | `Refining` | `.finishAndTranscribe` |
| 任意活跃态 | `escapeDown` | 非自动重复按键 | `Idle` | `.cancelImmediately`（递增 `sessionGeneration` 作废在途网络回调） |

---

## 3. 跨应用光标无感注入引擎（`CursorTextInjector`）

### 3.1 按键瞬间的目标焦点快照（`TargetContextSnapshot`）

在用户**按下快捷键的 `t = 0ms`**（任何 UI 更新之前），立即在主线程采集：
1. `frontmostApp = NSWorkspace.shared.frontmostApplication`（`processIdentifier`、`bundleIdentifier`、`localizedName`）；
2. 通过 `AXUIElementCreateApplication(pid)` 查询 `kAXFocusedWindowAttribute`（窗口标题）与 `kAXFocusedUIElementAttribute`（焦点控件 `role`、`subrole`、`AXSelectedText`、`AXSelectedTextRange`、`AXValue`）；
3. `SecureInputDetector.currentState()`（通过 Carbon `IsSecureEventInputEnabled()` 检测当前是否有终端/1Password/系统密码框开启了安全输入锁定，并从 `IORegistry` `kCGSSecureInputPID` 反查持有者应用名）。

> [!NOTE]
> Electron / Chromium 应用（VS Code、Cursor、Slack、Discord、Chrome）在未开启无障碍树时常不暴露细粒度子控件 `AXSelectedTextRange`；采集不到 `AXUIElement` **绝不能作为拒绝粘贴的条件**，仅将原生 AX 直写标记为 `.unavailable` 并自动走通道 B 瞬态剪贴板注入。

### 3.2 三级无损注入决策链

拿到最终待上屏文本 `finalText`（且校验 `sessionGeneration` 仍为当前最新会话、未被 `Esc` 取消）后，按以下顺序执行：

```mermaid
flowchart TD
    Start["待上屏净稿 finalText"] --> CheckAXPerm{"AXIsProcessTrusted()?"}
    CheckAXPerm -->|"未授权辅助功能"| ClipOnly["写入剪贴板 + 灵动岛提示授权辅助功能"]
    CheckAXPerm -->|"已授权"| CheckTarget{"目标焦点仍在原控件\n且非 AXWebArea / 非 AXSecureTextField\n且快照 UTF-16 未变动?"}

    CheckTarget -->|"是 (原生 Cocoa 标准控件)"| TryAX["通道 A: AX 原地替换选中范围\n+ UTF-16 回读精确校验"]
    TryAX -->|"classifyWrite == .inserted"| DoneAX["光标移至插入末尾 · 完成 (零剪贴板触碰)"]
    TryAX -->|"classifyWrite == .unverified"| HoldClip["写入剪贴板防丢 · 不发 ⌘V 防双贴"]
    TryAX -->|"classifyWrite == .notInserted / .unavailable"| CheckSecure

    CheckTarget -->|"否 (Electron/Web/终端/焦点变化)"| CheckSecure{"IsSecureEventInputEnabled()?"}
    CheckSecure -->|"已锁定 (密码框/安全终端)"| SecureFallback["通道 C: 写入剪贴板\n灵动岛提示: 安全输入由 <App> 锁定，已复制"]
    CheckSecure -->|"未锁定"| ChannelB["通道 B: 瞬态剪贴板 + 4 步私有源 HID ⌘V\n+ 500ms 守卫恢复原剪贴板"]
```

#### 通道 A：原生控件零剪贴板 AX 直写 + UTF-16 回读校验
- 仅对 `AXTextField`、`AXTextArea`、`AXComboBox`（排除 `AXSecureTextField` 及祖先含 `AXWebArea` / `AXDOMClassList` 的网页富文本控件）启用；
- 校验当前实时读取的 `AXValue` 与录音开始或注入前瞬间的 UTF-16 代码单元完全一致，计算预期结果 `expectedValue`；
- 写入后立即回读 `observedValue`：
  - `observedValue.utf16 == expectedValue.utf16` → 确认 `.inserted`，更新光标位置至插入文本末尾，**全程不碰 `NSPasteboard`**；
  - 写入报错且 `observedValue.utf16 == originalValue.utf16` → 确认 `.notInserted`（控件只读或拒绝 AX 写），安全转入通道 B；
  - 回读值既不等于预期值也不等于原值 → 标记 `.unverified`，**禁止再发 `⌘V`**（防止二次重复粘贴）。

#### 通道 B：全兼容瞬态剪贴板 + 4 步私有源 HID `⌘V`
1. **目标进程重激活**：若录音期间用户未主动切走窗口但焦点被意外剥离，先调用 `targetApp.activate()` 并等待最多 `80ms`。
2. **等待物理修饰键清空**：轮询 `NSEvent.modifierFlags`（上限 `400ms`），确保用户刚松开的 `⌥`/`⌃`/`⇧`/`Fn` 修饰位已彻底归零，防止残余 `⌥` 与合成 `⌘V` 叠加变成 `⌥⌘V`。
3. **全类型剪贴板快照与防历史污染写入**：
   - 完整备份 `NSPasteboard.general.pasteboardItems` 的所有 UTI `Data`（含图片、富文本、文件引用，绝不只备份纯文本）；
   - 写入 `finalText`（`.string`），同时附加标准瞬态标记 **`org.nspasteboard.TransientType`**、**`org.nspasteboard.AutoGeneratedType`** 及会话唯一标识 **`com.nocoo.quill.session = <UUID>`**，使 Raycast、Paste、Maccy、Alfred 等剪贴板管理器自动忽略本次临时中转，记录 `expectedChangeCount = pasteboard.changeCount`；
   - 等待 `25ms` 确保 `pboard` 守护进程同步完成。
4. **4 步私有源 HID `⌘V` 注入（无需 AppleScript `System Events` 权限）**：
   - 创建隔离的 `CGEventSource(stateID: .privateState)`（阻断宿主机环境残余修饰键串扰）；
   - 组合修饰位 `CGEventFlags.maskCommand.rawValue | 0x0000_0008`（显式附带 `NX_DEVICELCMDKEYMASK` 物理左 Command 位，兼容自己从底层事件流重建修饰状态的 Chromium/Electron、Qt 与 Java Swing 应用）；
   - 向 `.cghidEventTap` 依次投递 **4 个完整硬件级事件**（每步间隔 `8ms`）：`Command keyDown` → `V keyDown` → `V keyUp` → `Command keyUp`。
5. **异步读取友好的安全剪贴板恢复**：
   - 延迟 **`500ms`**（满足 VS Code / Slack / Electron 终端的异步渲染进程剪贴板读取窗口）；
   - 恢复前严格双重核对 **`pasteboard.changeCount == expectedChangeCount && pasteboard.string(forType: sessionType) == sessionID`**：若这 `500ms` 内用户自己按了 `⌘C` 复制了新内容，立即放弃恢复，绝不覆盖用户的新剪贴板。
