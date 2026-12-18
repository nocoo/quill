# 01 · 项目概述、竞品调研与总体架构

> 状态：`v0.1-draft`（2026-12-19，第一期架构设计与开发基线）

---

## 1. 背景与核心痛点

以 Typeless、Wispr Flow 为代表的新一代语音输入工具证明了「按住快捷键说话 → AI 去除口糊与自我纠错 → 直接插入当前光标」能够把日常输入效率提升 3–4 倍。但在 macOS 重度开发与中英混说办公场景下，现有商业软件与开源方案普遍存在五大痛点：

1. **资源臃肿与本地模型包袱**：Electron 外壳或捆绑数百 MB 至数 GB 的本地 Whisper / CoreML 权重，导致后台常驻吃掉 `300 MB–1.5 GB` 物理内存，二进制安装包动辄上百 MB。
2. **中英混说（Code-Switching）与专有术语翻车**：日常说出「帮我把 Larky 的 `session.update` 接到 `QuillCore` 里，不对是接到 `DualEngineCoordinator` 里」，通用小模型极易把英文标识符音译成错别字，也无法消除口头自我纠正。
3. **蓝牙耳机音质劫持与麦克风常亮陷阱**：很多开源工具为追求低启动延迟而在后台长期挂起 `AVAudioEngine` 输入流，导致 AirPods 一旦连上 Mac 就被永久锁死在 16kHz 单声道 HFP 通话渣音质，系统音乐播放全面劣化，菜单栏麦克风橙点常亮。
4. **光标注入脆弱与剪贴板污染**：面对 VS Code / Cursor / Slack（Electron/Chromium）、终端、原生 Cocoa 文本框以及密码框（`Secure Event Input`）的复杂组合，单一注入手段要么静默丢字，要么污染 Raycast / Paste / Maccy 剪贴板历史，要么因恢复过早把旧剪贴板内容贴进异步读取的编辑器。
5. **悬浮窗粗糙与空转耗电**：浮窗遮挡焦点、抢夺键盘激活态、与 MacBook 刘海割裂，甚至在隐藏后仍让 SwiftUI 无限动画在后台持续刷满 60/120Hz Core Animation 提交。

---

## 2. 产品定位、核心原则与非目标

### 2.1 产品定位

**Quill** 是一款面向 macOS 14.0+ 的**原生极轻量云端语音输入法**：

- **`Quill.app`**（可执行体 `QuillApp`）：常驻菜单栏与物理刘海灵动岛的原生无沙盒应用，零 Dock 图标干扰。
- **`quill`**（可执行体 `quill`）：随附 `Quill.app/Contents/MacOS/quill` 的零依赖伴生诊断与自动化 CLI，共享同一 `QuillCore` 内核，同时承载 CI `L4: E2E` 无头验收。

### 2.2 核心设计原则（不可违背的边界）

| 原则 | 说明 |
| --- | --- |
| **1. 云端双擎 + 本机网关极简分工** | 不捆绑任何本地 ASR/LLM 模型权重或 Python/C++ sidecar；语音识别仅需一个 **Larky Gateway 地址 + 单个 `lky_...` Key** 即可同时驱动 `MAI-Transcribe-2-RT` 流式预览与 `MAI-Transcribe-2.5` 高精定稿；可选快速 LLM 纠错默认直连**本机 Magpie 网关（`http://127.0.0.1:3425/v1`，默认模型 `group/coding`）**，同时兼容任意自定义 OpenAI 端点。 |
| **2. 极致体积与零驻留开销** | **零第三方 SwiftPM 包依赖**；音频引擎、灵动岛面板、设置窗口全部遵循「按需创建、用完即毁（置 `nil`）」生命周期，后台空闲态 0 定时器、0 渲染层、0 音频句柄。 |
| **3. 硬件级灵动岛动效质感** | 在带刘海 MacBook 上从摄像头物理黑区以连续曲率凹耳自然生长；在外接显示器上退化为贴顶灵动胶囊；全程 `.nonactivatingPanel` 绝不抢夺当前输入焦点，120Hz 物理弹簧过渡，支持无障碍减弱动态效果。 |
| **4. 宁可回退原稿，绝不幻觉丢字** | 双擎识别互为热备（2.5 超时/报错立即回退 RT 已确认文本；RT 断连由本地内存 PCM 缓冲直投 2.5 兜底）；LLM 纠错严守「字面清洗契约」与防指令注入护栏，超时或越界 0ms 回退 ASR 原稿；任何注入失败保底写入系统剪贴板并明确提示。 |
| **5. 无 Xcode 纯代码工程与严格 TDD** | 仓库内不保留 `.xcodeproj`、`project.yml` 或 `xcodebuild` 调用；90%+ 逻辑下沉至纯 `Foundation` 的 `QuillCore`，通过 Protocol DI 实现毫秒级无头单测，完整对齐 `nocoo/base-ci` 12 质量槽位。 |

### 2.3 明确的非目标（Out of Scope）

- **不内置本地离线语音大模型**：不在客户端编译或下载 `whisper.cpp`、`FluidAudio`、`Parakeet` 或 `CoreML` 模型，保持二进制 `< 2.5 MB`。
- **不做多说话人会议纪要工作台**：长时双轨（系统音 + 麦克风）会议录制、说话人分离与纪要编排属于 `roso` 的职责；Quill 专注**单人即时短语音输入与指令改写**（单次典型时长 `1s–90s`，上限 `5 min`）。
- **不做桌面截图多模态上下文推理**：`freeflow` 的后台截屏 + VLM 视觉摘要不仅触发 macOS「屏幕录制」高敏 TCC 授权，还会引入数百毫秒编码与推理延迟；Quill 仅通过轻量 Accessibility API 读取毫秒级文本上下文（当前应用、窗口标题、光标选中文本/邻近文本）。
- **不成为 macOS `InputMethodKit` 系统输入法引擎**：不接管用户日常拼音/英文键盘打字链路，彻底规避 `IMKServer` 卡死全局键盘输入的系统顽疾；完全以全局热键 + 无感光标注入工作。

---

## 3. `typeless` 三大开源参考项目深度调研与取舍

对 `/Users/nocoo/workspace/references/typeless` 下的三个代表性开源项目进行了全量源码拆解，核心技术对比与 Quill 架构取舍如下：

| 技术维度 | `freeflow` (`zachlatta/freeflow`) | `speaky` (`bedriyan/speaky`) | `yap` (`frigade/yap`) | **Quill 吸收精华与改进决策** |
| --- | --- | --- | --- | --- |
| **构建体系与依赖体积** | **优**：零第三方依赖，纯 `Info.plist` + 命令行构建。<br>**劣**：使用 `Makefile` + 裸 `swiftc` 全量拼接编译，用 Ruby 脚本从 `AppState.swift` 抠代码生成测试 Harness，无模块隔离与覆盖率统计。 | **劣**：依赖 `XcodeGen` (`project.yml`) + `xcodebuild`，引入 `SwiftWhisper`、`FluidAudio`、`DynamicNotchKit`、`KeyboardShortcuts`、`Sparkle` 5 个重型依赖，构建慢、体积庞大。 | **劣**：依赖 `XcodeGen` + `xcodebuild`，引入 `KeyboardShortcuts`，锁死 macOS 26 本地 `SpeechAnalyzer`。 | **纯 SwiftPM (`Package.swift`) + Swift 6**：零第三方依赖、零 Xcode、模块化分 Target（`ObjCAudioExceptionBridge` / `QuillCore` / `QuillApp` / `QuillCLI`），原生支持 `swift test --enable-code-coverage`。 |
| **灵动岛 / HUD 交互与空转控制** | **优**：原生 `NSPanel`（`.screenSaver`、`.nonactivatingPanel`），用 `auxiliaryTopLeftArea`/`RightArea` 算出刘海双翼（`WingedRecordingView`）；**关键经验**：收起时执行 `panel.contentView = nil; panel.close()`，彻底阻断隐藏态 SwiftUI 永久动画刷 GPU。<br>**劣**：仅底部单圆角（无顶部贴边凹耳过渡），不支持流式文字自然展开。 | **劣**：依赖第三方 `DynamicNotchKit`，固定尺寸琥珀色条 + 多张大体积 PNG 吉祥物帧动画，缺乏物理形变与实时草稿展示。 | **劣**：底部居中悬浮窗 `HUDPanel`（`visible.minY + 96`），非刘海灵动岛方案；但其切换尺寸前先 `layoutSubtreeIfNeeded()` 再读 `fittingSize` 避免了首帧尺寸跳变。 | **自研零依赖 `NotchIslandController`**：融合 `freeflow` 刘海几何 + `contentView = nil` 零空转销毁 + 自绘**顶部凹耳连续曲率 `NotchIslandShape`** + 120Hz 物理弹簧多态形变（双翼声波态 ↔ 流式草稿展开托盘 ↔ 极光收敛态）。 |
| **全局快捷键与会话状态机** | **优**：`DictationShortcutSessionController` 极其优雅地统一了 **Hold（按住说）**、**Toggle（单击启停）** 与 **Double-Tap Latch（短按 300ms 内双击转免提锁定）**，并处理 `tapDisabledByTimeout` 自愈。<br>**劣**：`.cgSessionEventTap` 全天候拦截所有按键。 | **中**：`KeyboardShortcuts` + `NSEvent` 修饰键监听；无法在系统前吞掉 `F5`/听写麦克风键。 | **优**：按需挂载策略——无特殊键不装 Tap；`FunctionKeyMonitor` 在 `.cghidEventTap` 头部吞掉 `F5`/176 防止弹出系统自带听写；`ModifierHotkeyMonitor` 精确区分左右修饰键与 `fn`，监听期间有其他按键/鼠标点击即判定为组合键不误触；`EscapeMonitor` 仅在录音期间挂载。 | **融合 `freeflow` 会话状态机 + `yap` 按需最小拦截策略**：完整支持单修饰键（`Fn`、右 `⌥`、右 `⌘`）、`F5`/听写键拦截与组合键，统一支持按住说、双击锁定免提、组合键指令模式与录音态按需 `Esc` 取消。 |
| **音频采集与蓝牙保护** | **中**：设计了复杂的 `BluetoothMicWarmup` 后台保活状态机，但开启后台蓝牙输入预热会占用音频输入通道。 | **优**：`AudioControlService` 支持录音期间通过 CoreAudio 自动静音系统外放防串音。<br>**劣**：每次录音写临时 WAV 文件到磁盘。 | **教科书级实现**：① `stop()` 时直接丢弃 `AVAudioEngine` 实例，彻底释放 HAL 输入单元，**根治 AirPods 卡在 HFP 通话渣音质与橙点常亮**；② 20 行 ObjC `ExceptionCatcher` 捕获设备切换瞬间 `installTap`/`start` 抛出的 ObjC `NSException`；③ `installTap(format: nil)` + `AudioDownmix.toMono` 兼容回声消除多声道流。 | **全面采纳 `yap` 即用即毁引擎 + ObjC 异常桥接 + 纯内存 16kHz PCM 缓冲 + 可选 `speaky` 式外放自动静音/压低**（带 `atexit`/信号异常恢复保护，绝不把用户系统永久静音）。 |
| **云端语音识别（ASR）** | **中**：支持 OpenAI Realtime WS（带 `RealtimeFinalizationAwaiter`）或批处理 Whisper 二选一，无双擎协同。 | **劣**：仅单次文件批处理（本地 Whisper 或 Groq），说话过程无任何实时文字反馈。 | **劣**：仅本地 `SpeechAnalyzer`，无云端大模型抗噪与万级热词能力。 | **Larky 单 Key 双擎架构**：`MAI-Transcribe-2-RT` WebSocket 负责说话时毫秒级流式草稿上岛，`MAI-Transcribe-2.5` 内存 WAV 负责松键瞬间 10,000 热词 + 65 语种中英混说高精定稿，互为热备兜底。 |
| **LLM 纠错与防幻觉** | **优**：`PostProcessingService` 提示词工程极强——严令禁止将口述指令当作给 LLM 的指令执行（并做 `suspectedInstructionExecution` 校验）、严格处理多语种自我纠错、保留代码标识符、纯语气词返回 `EMPTY`，失败自动 `rawFallback`。 | **中**：简单文本清理，缺乏防注入护栏与上下文拼写对齐。 | **优**：`FillerRemoval` 本地零成本正则去口癖（不破坏句首大写与 `example.com` 域名点号）+ `DictionaryCorrection` 本地词典替换。 | **L0 本地零延迟清洗（`< 1ms`，吸收 `yap` + `roso` 中英文间距规范） + L1 可选快速 LLM 纠错（吸收 `freeflow` 字面契约与防指令执行护栏）**，针对中文口糊、同音词与中英混说深度定制。 |
| **光标文本注入** | **优**：`AppTextInsertionCore` 对原生 `AXTextField`/`AXTextArea` 先做 UTF-16 `NSRange` 原地写入并**回读精确比对**（零剪贴板触碰），仅在 `.notInserted`/`.unavailable` 时回退粘贴。 | **中**：单一剪贴板 + `CGEvent` 粘贴，恢复时机固定易与 Electron 竞态。 | **优**：`TextInjector` 先查 `SecureInput.isEnabled` 识别锁定方；等待物理修饰键松开；写入 `TransientType` + 会话戳；发 4 步私有源 HID `⌘V`（含 `NX_DEVICELCMDKEYMASK` 兼容 Electron/Qt）；`500ms` 后核对 `changeCount + sessionID` 安全恢复剪贴板。<br>**劣**：优先走 `NSAppleScript` `System Events` 会额外触发 Automation TCC 弹窗。 | **融合 `freeflow` AX 直写回读校验 + `yap` 4 步私有源 HID `⌘V`（剔除 AppleScript 避免多余 TCC 弹窗）+ `TransientType` 防历史污染 + `SecureInput` 探测提示**，实现全平台最稳健的无感注入。 |

---

## 4. 总体分层架构与核心数据流

### 4.1 四层解耦架构

```mermaid
flowchart TB
    subgraph Presentation["表现与入口层 (QuillApp & quill CLI)"]
        Island["NotchIslandController\nNSPanel + 120Hz SwiftUI/Canvas"]
        Menu["MenuBarController\nNSStatusItem + 按需 SettingsWindow"]
        CLI["quill CLI (QuillCLI)\ndoctor / probe / transcribe / polish / config"]
    end

    subgraph Core["核心业务与状态机层 (QuillCore · 纯 Foundation/Darwin · >=90% 单测覆盖)"]
        SessionVM["DictationSessionCoordinator (@Observable)\nidle -> listening -> refining -> injecting -> feedback"]
        ShortcutSM["ShortcutSessionController\nHold / Toggle / Double-Tap Latch / Command / Esc"]
        DualASR["DualEngineCoordinator\nMAI-2-RT 流式 + MAI-2.5 内存 WAV 竞速与互备"]
        Polisher["TranscriptPostProcessor\nL0 确定性清洗 + L1 快速 LLM 纠错 & 防注入护栏"]
        AudioDSP["AudioPipelineProcessor\nMono 下混 + 16kHz Int16 重采样 + RIFF WAV 封装 + 声学包络"]
        InsertCore["TextInsertionEngine\nAX 直写回读状态机 + 瞬态剪贴板恢复决策"]
        Store["Config & Vocabulary & History Store\n原子 JSON + Larky 凭证解析链"]
    end

    subgraph Adapters["系统硬件与网络适配器层 (Protocol DI 边界)"]
        AudioHW["AVAudioCaptureAdapter\n+ ObjCAudioExceptionBridge + 系统外放静音保护"]
        TapHW["CGEventTapAdapter\n按需 HID/Session Tap + 自愈恢复"]
        AXHW["AXPasteboardAdapter\nAXUIElement + NSPasteboard + 4-step HID ⌘V + SecureInput"]
        NetHW["URLSessionNetworkAdapter\nWebSocketTask (RT) + Multipart (2.5) + JSON/SSE (LLM)"]
        KeychainHW["Keychain & EnvFile Adapter\nSecItem + ~/.config/larky/keys/quill.env"]
    end

    Island & Menu --> SessionVM
    CLI --> DualASR & Polisher & Store
    SessionVM --> ShortcutSM & DualASR & Polisher & AudioDSP & InsertCore & Store
    ShortcutSM --> TapHW
    AudioDSP --> AudioHW
    DualASR & Polisher --> NetHW
    InsertCore --> AXHW
    Store --> KeychainHW
```

### 4.2 一次完整语音输入的端到端时序

```mermaid
sequenceDiagram
    participant U as 用户 (快捷键)
    participant S as SessionCoordinator
    participant A as AudioCapture (16kHz)
    participant I as 灵动岛 (NotchIsland)
    participant RT as Larky MAI-2-RT (WS)
    participant B25 as Larky MAI-2.5 (HTTP)
    participant LLM as 快速 LLM (可选)
    participant X as CursorTextInjector

    U->>S: 按下快捷键 (t = 0ms)
    S->>X: 锁定焦点进程、AX 文本快照与 SecureInput 状态 (< 3ms)
    par 并行瞬时启动
        S->>I: 展开灵动岛双翼声波态 (< 16ms)
        S->>A: 新建 AVAudioEngine 采集 -> 16kHz PCM16 内存缓冲
        S->>RT: 建连 wss://.../mai/mai/v1/realtime + session.update
    end

    loop 说话期间 (每 40~100ms)
        A->>S: PCM16 分片 + 平滑声学包络
        S->>I: 120Hz 驱动流体声波振幅
        S->>RT: input_audio_buffer.append (Base64)
        RT-->>S: *.delta / *.intermediate 流式片段
        S->>I: 渐进展开草稿托盘实时跳字
    end

    U->>S: 松开快捷键 (t = release)
    S->>A: 停止并销毁 AVAudioEngine (立即释放蓝牙/麦克风句柄)
    S->>I: 收敛为极光流光态 (refining)
    par 双擎收口与高精校准
        S->>RT: input_audio_buffer.commit + EOS Drain (备选兜底稿)
        S->>B25: 内存封装 44B WAV Header -> POST /mai/speechtotext/... (携热词 phraseList)
    end
    B25-->>S: 返回 MAI-2.5 高精定稿 (失败/超时则瞬切 RT 定稿)

    S->>S: L0 本地清洗 (中英间距规范 + 静音幻觉过滤 + 词典替换, < 1ms)
    opt 已启用快速 LLM 纠错
        S->>LLM: 静态前缀 System Prompt + 轻量窗口上下文 + 热词 + 初稿
        LLM-->>S: 去口糊/自我纠错后净稿 (防指令执行校验通过；否则 0ms 回退初稿)
    end

    S->>X: 注入目标光标 (原生 AX 直写回读校验 -> 失败回退 4 步瞬态 HID ⌘V)
    X-->>S: 注入结果 (inserted / pasted / blockedBySecureInput)
    S->>I: 120ms 微确认回缩入刘海 -> 卸载视图树 (contentView = nil)
```

---

## 5. 技术栈决策（ADR）与量化性能预算

### 5.1 核心技术决策表

| 维度 | 决策 | 决策依据 |
| --- | --- | --- |
| **语言与并发** | **Swift 6.0+**（Strict Concurrency，`swift-tools-version: 6.0`） | 编译期根除音频线程、WebSocket 回调与主线程 UI 之间的数据竞争；跨隔离域传输全部采用 `Sendable` 不可变值类型。 |
| **最低系统版本** | **macOS 14.0+（Sonoma 及以上）** | 原生支持 `@Observable` 细粒度视图刷新、`UnevenRoundedRectangle` / 高性能 SwiftUI `Canvas`，以及 `NSScreen.auxiliaryTopLeftArea` 刘海几何 API。 |
| **构建工具与依赖** | **纯 Swift Package Manager（`Package.swift`），零第三方包依赖，零 Xcode** | 彻底脱离 `.xcodeproj` / `xcodebuild`；零供应链漏洞面（`G2: Dependencies = N/A`），极速增量编译，二进制体积可控在 `< 2.5 MB`。 |
| **UI 技术栈** | **AppKit 生命周期与窗口宿主（`NSApplication`、`NSStatusItem`、`NSPanel`） + SwiftUI / CoreAnimation 声明式渲染（严格 MVVM）** | 手写 15 行 AppKit `@main` 规避 SwiftUI `MenuBarExtra` 焦点/快捷键顽疾；`NSPanel` 精准控制 `.nonactivatingPanel` 与全屏空间穿透；视图销毁时可确定性回收内存。 |
| **APFS 产物命名** | 外层应用包 `Quill.app`，主程序二进制 **`QuillApp`**，伴生 CLI 二进制 **`quill`** | macOS 默认大小写不敏感 APFS 下，`.build/release/` 与 `Contents/MacOS/` 中 `Quill` 与 `quill` 会互相覆盖；遵循 `loft` 已验证的 `<Name>App` + `<name>` 分离规范。 |
| **沙盒与运行时** | **禁用 App Sandbox + 启用 Hardened Runtime** | `CGEventTap` 全局快捷键拦截、跨进程 `AXUIElement` 光标读写与合成 `⌘V` 均被 App Sandbox 禁止；采用开发者签名 + Hardened Runtime 直发。 |

### 5.2 资源占用、二进制体积与延迟硬预算

以下指标作为开发与 `P1` / 本机验收的硬性工程红线：

| 类别 | 指标项 | 硬性预算目标 | 架构保障机制 |
| --- | --- | --- | --- |
| **二进制体积** | `QuillApp` 单架构（`arm64`）Release 可执行文件 | **`< 2.5 MB`** | 零第三方依赖、零内嵌音频/PNG 帧序列（全矢量 `Canvas`/SF Symbols + CoreAudio 合成微音效）、`-Osize -Xlinker -dead_strip` + `strip -x`。 |
| **安装包体积** | 完整 `Quill.app`（含 `QuillApp` + `quill` + `.icns`） | **`< 4.0 MB`** | 无冗余 Framework 目录、无本地 ML 权重。 |
| **内存占用** | 后台空闲常驻物理内存（`phys_footprint`） | **`< 25 MB`** | 空闲态 `AVAudioEngine == nil`、`NotchIslandPanel == nil`、`SettingsWindow == nil`；历史记录环形封顶。 |
| **内存占用** | 录音 + 双擎识别活跃峰值 `phys_footprint` | **`< 45 MB`** | 1 分钟 `16kHz/Mono/Int16LE` 原始 PCM 仅占 `1.92 MB`，零磁盘临时文件膨胀。 |
| **CPU / GPU** | 后台空闲态 CPU / GPU 占用率 | **`0.0%`**（采样窗口 `< 0.1%`） | 收起灵动岛立即 `contentView = nil` 卸载动画树；无后台轮询 Timer；纯内核事件驱动 `CGEventTap`。 |
| **交互延迟** | 按下快捷键 → 灵动岛首帧展开 + 音频开始预缓冲 | **`< 16 ms`**（1 帧内） | 面板创建与音频引擎启动异步解耦，前 300ms 预缓冲确保按下即开口绝不吞首字。 |
| **上屏延迟** | 松开快捷键 → 光标完成上屏（仅双擎 ASR，关闭 LLM） | **P50 `< 380 ms`** / P95 `< 850 ms` | RT 流已在说话期间完成前序解码；内存直封 44B WAV 头零落盘并发提交 `MAI-Transcribe-2.5`。 |
| **上屏延迟** | 松开快捷键 → 光标完成上屏（开启快速 LLM 纠错） | **P50 `< 620 ms`** / P95 `< 1,350 ms` | 静态 System Prompt 命中网关 Prefix KV Cache，`reasoning_effort: "low"`，严格超时上限自动回退 ASR 原稿。 |
