# 01 · 项目概述与总体架构

> 状态：`v0.3-reviewed`（2026-12-21，总体架构与工程边界基线）

---

## 1. 背景与核心痛点

新一代 AI 语音输入工作流（「按下快捷键说话 → AI 去除口糊与自我纠错 → 直接插入当前光标」）能够把日常文字输入效率提升 3–4 倍。但在 macOS 重度开发与中英混说办公场景下，传统语音输入方案普遍存在五大痛点：

1. **资源臃肿与本地模型包袱**：Electron 外壳或捆绑数百 MB 至数 GB 的本地离线语音大模型权重，导致后台常驻吃掉 `300 MB–1.5 GB` 物理内存，二进制安装包动辄上百 MB。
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
| **1. 云端双擎 + 本机网关极简分工** | 不捆绑任何本地 ASR/LLM 模型权重或 Python/C++ sidecar；语音识别仅需一个 **Larky Gateway 地址 + 单个 `lky_...` Key** 即可同时驱动 `MAI-Transcribe-2-RT` 流式预览与 `MAI-Transcribe-2.5` 高精定稿；本机快速 LLM 纠错默认直连**本机 Magpie 网关（`http://127.0.0.1:3425/v1`，默认模型 `group/fast`）**，同时兼容任意自定义 OpenAI 端点。 |
| **2. 极致体积与零驻留开销** | **零第三方 SwiftPM 包依赖**；音频引擎、灵动岛面板、设置窗口全部遵循「按需创建、用完即毁（置 `nil`）」生命周期，后台空闲态 0 定时器、0 渲染层、0 音频句柄。 |
| **3. 硬件级灵动岛动效质感** | 在带刘海 MacBook 上从摄像头物理黑区以连续曲率凹耳自然生长；在外接显示器上退化为贴顶灵动胶囊；全程 `.nonactivatingPanel` 绝不抢夺当前输入焦点，120Hz 物理弹簧过渡，支持无障碍减弱动态效果。 |
| **4. 宁可回退原稿，绝不幻觉丢字** | 双擎识别互为热备（2.5 超时/报错立即回退 RT 已确认文本；RT 断连由本地内存 PCM 缓冲直投 2.5 兜底）；LLM 纠错严守「字面清洗契约」与防指令注入护栏，超时或越界 0ms 回退 ASR 原稿；任何注入失败保底写入系统剪贴板并明确提示。 |
| **5. 无 Xcode 纯代码工程与严格 TDD** | 仓库内不保留 `.xcodeproj`、`project.yml` 或 `xcodebuild` 调用；90%+ 逻辑下沉至纯 `Foundation` 的 `QuillCore`，通过 Protocol DI 实现毫秒级无头单测，完整对齐 `nocoo/base-ci` 12 质量槽位。 |

### 2.3 明确的非目标（Out of Scope）

- **不内置本地离线语音大模型**：不在客户端编译或下载离线语音模型权重，保持二进制 `< 20 MB`。
- **不做多说话人会议纪要工作台**：长时双轨（系统音 + 麦克风）会议录制、说话人分离与纪要编排不在本工具职责范围内；Quill 专注**单人即时短语音输入与指令改写**（单次典型时长 `1s–90s`，上限 `5 min`）。
- **不做桌面截图多模态上下文推理**：后台截屏 + VLM 视觉摘要不仅触发 macOS「屏幕录制」高敏 TCC 授权，还会引入数百毫秒编码与推理延迟；Quill 仅通过轻量 Accessibility API 读取毫秒级文本上下文（当前应用、窗口标题、光标选中文本/邻近文本）。
- **不成为 macOS `InputMethodKit` 系统输入法引擎**：不接管用户日常拼音/英文键盘打字链路，彻底规避 `IMKServer` 卡死全局键盘输入的系统顽疾；完全以全局热键 + 无感光标注入工作。

---

## 3. 核心架构决策与工程取舍

围绕「极轻量、零依赖、低延迟、绝不丢字」四个目标，Quill 在七大关键技术维度确立了自洽的工程取舍：

| 技术维度 | 常见做法的痛点 | **Quill 架构决策** |
| --- | --- | --- |
| **构建体系与依赖体积** | 依赖 `XcodeGen` / `xcodebuild` 或重型第三方包会拉高构建时间与二进制体积，且裸脚本拼接编译难以做模块隔离与覆盖率门禁。 | **纯 SwiftPM (`Package.swift`) + Swift 6**：零第三方依赖、零 Xcode、五生产 Target 解耦（`ObjCAudioExceptionBridge` / `QuillCore` / `QuillPlatform` / `QuillApp` / `QuillCLI`），原生支持 `swift test --enable-code-coverage`。 |
| **灵动岛交互与空转控制** | 第三方刘海封装常在尺寸切换时闪烁或后台残留常驻动画，持续占用 GPU。 | **自研零依赖 `NotchIslandController`**：固定画布 `NSPanel`（`.nonactivatingPanel`）+ 顶部凹耳连续曲率 `NotchIslandShape` + 120Hz 物理弹簧多态形变，收起后立即停止活跃动画并归零开销。 |
| **全局快捷键与会话状态机** | 全天候无差别拦截按键风险高，且难以同时兼容 `Fn`、单修饰键、组合键与 `F5` 听写键。 | **按需最小拦截 + 统一会话状态机**：支持单修饰键（`Fn`、右 `⌥`、右 `⌘`）、`F5`/听写键与自定义组合键；统一支持点按切换、按住说话、双击锁定免提、指令模式以及录音/警告态按需 `Esc` 取消。 |
| **音频采集与蓝牙保护** | 后台常驻打开输入流会导致蓝牙耳机被长期锁死在 16kHz HFP 通话低音质，并让系统麦克风指示灯常亮。 | **即用即毁音频单元 + 无锁 SPSC 环形缓冲**：录音结束即刻释放 HAL 输入单元；通过 ObjC 异常桥接兜底热切换异常；预留 44B WAV 头实现零拷贝内存封装；原生支持蓝牙遥控器 BLE 16kHz 直连。 |
| **云端语音识别（ASR）** | 单一实时流缺少万级热词精度，单一批处理则在说话期间缺少即时视觉反馈。 | **Larky 单 Key 双擎架构**：`MAI-Transcribe-2-RT` WebSocket 负责说话时毫秒级流式草稿上岛，`MAI-Transcribe-2.5` 内存 WAV 负责松键后高精定稿，互为热备兜底。 |
| **LLM 纠错与防幻觉** | 裸调大模型清理口语容易误把用户口述内容当成指令执行，或破坏代码标识符与中英混排。 | **L0 本地零延迟清洗（`< 1ms`） + L1 本机 Magpie 快速精校（默认 `group/fast` + `gemini-decision-2`）**：严守字面清洗契约与防指令注入护栏，失败或超时零延迟回退原稿。 |
| **光标文本注入** | 单一粘贴方案易与 Electron 编辑器竞态并污染剪贴板历史，或经由 AppleScript 触发多余授权弹窗。 | **前置写入授权 + AX 直写回读校验 + 4 步私有源 HID `⌘V`**：写入前核验焦点与安全输入状态，`TransientType` 标记防污染历史；注入失败则弹出醒目警告并保留一键复制与本地历史。 |

---

## 4. 总体分层架构与核心数据流

### 4.1 四层解耦与五 Target 共享架构

为确保 `QuillApp` 与伴生 `quill` CLI 都能链接真实生产网络/存储/钥匙串实现，同时保持 `QuillCore` 零系统副作用可单测、且 `quill` CLI 绝不拉入 `AppKit` 窗口依赖，拆分出共享无头平台层 **`QuillPlatform`**：

```mermaid
flowchart TB
    subgraph Presentation["表现与入口层 (2 个独立 Executable Targets)"]
        App["QuillApp (AppKit/SwiftUI GUI)\nNotchIslandController + MenuBar + SettingsWindow"]
        CLI["quill CLI (QuillCLI 无头命令行)\ndemo / doctor / probe / transcribe / polish / config"]
    end

    subgraph Core["纯逻辑与状态机层 (QuillCore · Foundation/Observation · 零 I/O · >=90% 覆盖率)"]
        SessionVM["DictationSessionCoordinator (@Observable)\n会话世代控制 + 单一提交权仲裁"]
        ShortcutSM["ShortcutSessionController\nHold / Toggle / Double-Tap Latch / Command / Esc"]
        DualASR["DualEngineCoordinator\nMAI-2-RT 提交账本 + MAI-2.5 并发状态矩阵"]
        Polisher["TranscriptPostProcessor\nL0 确定性清洗 + L1 Magpie 纠错/选区变换 + 双模护栏"]
        AudioDSP["AudioPipelineProcessor\n无锁 SPSC 消费 + 下混 + 16kHz 重采样 + 44B 原地 WAV + 包络"]
        InsertCore["TextInsertionEngine\n焦点身份核验 + AX 直写回读 + 剪贴板事务协调"]
    end

    subgraph Platform["共享无头适配器层 (QuillPlatform · GUI 与 CLI 共用 · 计入覆盖率分母)"]
        NetHW["EphemeralURLSessionAdapter\n禁缓存/禁重定向 HTTP + WebSocketTask"]
        StoreHW["AtomicJSONStore + FileLock\nconfig / vocabulary / history + 无痕清理"]
        SecretHW["Keychain & EnvFile Store\n按 gatewayOrigin 绑定 · 测试态硬隔离"]
    end

    subgraph GUIAdapters["GUI 专属硬件适配器层 (QuillApp/Adapters + ObjCAudioExceptionBridge)"]
        AudioHW["AVAudioCaptureAdapter\n实时 Tap -> 无锁 SPSC 环 + 即用即毁引擎"]
        TapHW["CGEventTapAdapter\n预检 + 按需 Tap + 自产事件过滤 + 自愈"]
        AXHW["AXPasteboardAdapter\n前置安全门 + 焦点身份重验 + AX/4步 HID ⌘V"]
    end

    App --> SessionVM & Platform & GUIAdapters
    CLI --> DualASR & Polisher & Platform
    SessionVM --> ShortcutSM & DualASR & Polisher & AudioDSP & InsertCore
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

    U->>S: 按下快捷键 (t = 0ms; 单修饰键若存在前缀组合窗口则先本地缓冲 120ms 零联网判别)
    S->>X: 安全门判定 -> 锁定焦点元素与四重校验 AX 快照 (< 3ms)
    par 确认为有效会话后启动 (无选区通用指令键在此前即零联网拒止)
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
    S->>A: finishCapture(): 停 Tap 归还硬件 -> 封口排空 SPSC 环与重采样尾片
    S->>I: 收敛为极光流光态 (refining)
    par 双擎收口与高精校准 (通过前置静音门控后)
        S->>RT: 尾片 append + 单次 commit + 四态账本排空
        S->>B25: 原地回填 44B WAV Header -> POST /mai/speechtotext/... (携热词 phraseList)
    end
    B25-->>S: 返回 MAI-2.5 高精定稿 (失败/超时按双擎矩阵回退 RT 定稿)

    S->>S: L0 本地清洗 (中英间距规范 + 词典替换, < 1ms)
    opt 已启用快速 LLM 纠错
        S->>LLM: 静态前缀 System Prompt + 轻量窗口上下文 + 热词 + 初稿
        LLM-->>S: 去口糊/自我纠错后净稿 (防指令执行校验通过；否则听写态回退初稿 / 命令态零写中止)
    end

    S->>X: 先判写入授权 (世代/安全门/同元素/选区快照未变) -> 再选通道 A (AX 直写回读) 或通道 B (beforePasteKeyDown 全量复核 + HID ⌘V)
    X-->>S: 注入结果 (inserted / pasted / deniedNoWrite)
    S->>I: 120ms 微确认回缩入刘海 -> 卸载视图树 (contentView = nil)
```

---

## 5. 技术栈决策（ADR）与量化性能预算

### 5.1 核心技术决策表

| 维度 | 决策 | 决策依据 |
| --- | --- | --- |
| **语言与并发** | **Swift 6.0+**（Strict Concurrency，`swift-tools-version: 6.0`） | 编译期根除音频线程、WebSocket 回调与主线程 UI 之间的数据竞争；跨隔离域传输全部采用 `Sendable` 不可变值类型。 |
| **最低系统版本** | **macOS 14.0+（Sonoma 及以上）** | 原生支持 `@Observable` 细粒度视图刷新、`UnevenRoundedRectangle` / 高性能 SwiftUI `Canvas`，以及 `NSScreen.auxiliaryTopLeftArea` 刘海几何 API。 |
| **构建工具与依赖** | **纯 Swift Package Manager（`Package.swift`），零第三方包依赖，零 Xcode** | 彻底脱离 `.xcodeproj` / `xcodebuild`；零供应链漏洞面（`G2: Dependencies = N/A`），极速增量编译，二进制体积可控在 `< 20 MB`。 |
| **UI 技术栈** | **AppKit 生命周期与窗口宿主（`NSApplication`、`NSStatusItem`、`NSPanel`） + SwiftUI / CoreAnimation 声明式渲染（严格 MVVM）** | 手写 15 行 AppKit `@main` 规避 SwiftUI `MenuBarExtra` 焦点/快捷键顽疾；`NSPanel` 精准控制 `.nonactivatingPanel` 与全屏空间穿透；视图销毁时可确定性回收内存。 |
| **APFS 产物命名** | 外层应用包 `Quill.app`，主程序二进制 **`QuillApp`**，伴生 CLI 二进制 **`quill`** | macOS 默认大小写不敏感 APFS 下，`.build/release/` 与 `Contents/MacOS/` 中 `Quill` 与 `quill` 会互相覆盖；采用 `<Name>App` + `<name>` 分离命名规避冲突。 |
| **沙盒与运行时** | **禁用 App Sandbox + 启用 Hardened Runtime** | `CGEventTap` 全局快捷键拦截、跨进程 `AXUIElement` 光标读写与合成 `⌘V` 均被 App Sandbox 禁止；采用开发者签名 + Hardened Runtime 直发。 |

### 5.2 资源占用、二进制体积与分模式延迟硬预算

以下指标以 **Apple Silicon（`arm64`）、已签名 `strip` Release 包、十进制字节（`1 MB = 1,000,000 B`）** 为统一测量口径，作为 `P1` 与真机放行的硬红线：

| 类别 | 指标项 | 硬性预算目标 | 测量口径与架构保障机制 |
| --- | --- | --- | --- |
| **二进制体积** | `QuillApp`（`arm64`）Release 可执行文件 | **`< 20 MB`** (`20,000,000 B`) | 零第三方依赖、全矢量绘图/SF Symbols、`-Osize -Xlinker -dead_strip` + `strip`，`B1` 字节级硬校验。 |
| **安装包体积** | 完整 `Quill.app`（含 `QuillApp` + `quill` + `.icns`） | **`< 20 MB`** (`20,000,000 B`) | 无冗余 Framework、无本地 ML 权重。 |
| **空闲内存** | 启动静置及反复开关设置窗/完成 10 次会话后稳态 `phys_footprint` | **`< 25 MB`** | 空闲态 `AVAudioEngine == nil`、`NotchIslandPanel == nil`、`SettingsWindow == nil`；由 `footprint` / `proc_pid_rusage` 实测。 |
| **峰值内存** | 最长 `5 min` 连续录音 + 双擎上传峰值 `phys_footprint` | **`< 45 MB`** | `PCMBufferAccumulator` 预留前导 44B WAV 头实现**原地零拷贝封装**（5 分钟单份 `9.6 MB` 缓冲，杜绝 PCM/WAV/Multipart 三份复制膨胀）；剪贴板快照接管上限 `16 MB`。 |
| **空闲功耗** | 静置 60 秒窗口内进程累计 CPU 时间占比 | **`< 0.1%`**（Activity Monitor 显示 `0.0%`） | 收起灵动岛在当前世代下立即 `contentView = nil; close()` 彻底卸载动画树；空闲态 0 个活跃 `Timer`；帧率自适应宿主机屏幕（ProMotion 屏 `120 Hz` / 外接普通屏 `60 Hz` / Reduce Motion 静态渐变）。 |
| **热键响应** | 已授权态按下快捷键 → 灵动岛首帧上屏 | **`< 16 ms`** | 固定上界透明画布预布局，避免逐帧 `NSPanel.setFrame` 重排阻塞；麦克风首帧有效样本独立计量。 |
| **上屏延迟（M2 `rtOnly`）** | 松开快捷键 → 光标完成上屏（热连接 WebSocket EOS 排空，关闭 LLM） | **P50 `< 500 ms`** / P95 `< 1,100 ms` | 基于 `Central US` 跨洋实测（`469 ms`）；说话期间前序音频已完成流式解码。 |
| **上屏延迟（M3 `hybrid`）** | 松开快捷键 → 光标完成上屏（等待 `MAI-2.5` 万词热词定稿，关闭 LLM） | **P50 `< 1,800 ms`** / P95 `< 3,200 ms` | 基于 `Central US` `4.5s–9.3s` 语音实测（`1,440–2,109 ms`）；用户显式以 ~1.5s 等待换取万词热词与 65 语种校准精度，超预算上限立即回退已就绪的 RT 定稿。 |
| **LLM 整理增量（M3/M4）** | 开启本机 Magpie（默认 `group/fast` 关闭推理）叠加耗时 | **P50 `+300~700 ms`** / 硬超时 `5,000 ms` | 默认使用非推理快速模型组 `group/fast` 压缩首字与尾字延迟，超时 0ms 取消（听写态回退 ASR 稿，命令态零写入保原文）。 |
