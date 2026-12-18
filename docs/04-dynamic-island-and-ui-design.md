# 04 · 灵动岛动效架构、视觉质感与原生界面设计（MVVM）

> 状态：`v0.2-reviewed`（2026-12-19，定义硬件级灵动岛几何、120Hz 物理弹簧编排与严格 MVVM 界面架构）

---

## 1. 视觉与交互设计哲学

Quill 的界面设计遵循三条最高准则：

1. **硬件生长感（Hardware-Melted Craft）**：在带刘海的 MacBook Pro / Air 上，灵动岛不是「贴在屏幕顶部的悬浮黑块」，而是物理摄像头黑色遮罩向左右与下方自然延展出的有机流体——色值严格锁定纯黑 `#000000`，顶部贴边采用**外翻凹圆弧耳（Concave Top Shoulder Ears）**实现连续曲率咬合。
2. **零打扰与零抢焦（Zero Focus Stealing）**：全程作为 `.nonactivatingPanel` 运行，用户在 IDE、终端或聊天框中说话时，当前窗口标题栏绝不变灰、输入法候选框与光标闪烁绝不中断。
3. **静止即彻底消亡（Zero Idle Footprint）**：不说话时灵动岛窗口与 SwiftUI 视图树在内存中**完全不存在**（`0` 个挂载 `CALayer`，`0.0%` GPU/CPU 消耗）。

---

## 2. GitHub 顶级动效与灵动岛开源库调研及零依赖选型决议

对 GitHub 上 18 个主流 macOS 灵动岛、弹簧物理、声波与着色器仓库进行了源码级审计与本机 CLI 工具链（`Apple Swift 6.4.4` 纯 `swift build`）实测，揭示了两条无 Xcode 构建红线：
1. **CLI `swift build` 无法编译 `.metal` 资源**：依赖 `resources: [.process("Shaders")]` 的着色器库（`twostraws/Inferno`、`ShaderKit`、`border-beam-ios`）在无 `xcodebuild` 时不会生成 `default.metallib`（本机 CLI `xcrun --find metallib` 亦不可用），运行时加载必崩；
2. **`Bundle.module` 与 `.xcassets`/`.xcstrings` 打包陷阱**：带资源包的第三方库（`EmergeTools/Pow`、`sindresorhus/KeyboardShortcuts`、`sindresorhus/Settings`）在手动签名组装 `.app` 时极易触发 `Bundle.module` `fatalError`；且 `KeyboardShortcuts` 源码显式剥离 `.function`（`Fn`）并拒绝单修饰键触发，与核心按住说交互冲突；`jtrivedi/Wave` 与 `b3ll/Motion` 仍在 macOS 使用废弃 `CVDisplayLink` 跨后台线程裸改字典引发 Swift 6 数据竞争。

| 评估库 | GitHub 定位 | 决议 | 核心依据与吸收精华 |
| --- | --- | --- | --- |
| `duongductrong/NotchKit` (MIT) & `MrKai77/DynamicNotchKit` (MIT) | 原生刘海组件库 | **不引入包依赖 · 吸收核心架构** | `DynamicNotchKit` 切换尺寸会先隐藏再重开且空闲保留监听任务；吸收 `NotchKit` 的**固定最大画布 `NSPanel` 零 `setFrame` 抖动架构**、自相交钳位 `NotchShape`、非对称开合动力学与 `mountGeneration` 世代销毁保护。 |
| `Louis-CFM/coucou` (MIT) & `tornikegomareli/Talkify` (MIT) | 语音听写 HUD | **吸收核心算法** | 吸收 `coucou` 78 行 `Accelerate` `vDSP.FFT` 7 频段 `+2.2 dB/band` 齿音增强频谱、以及 `Talkify` 的 `constrainFrameRect` 防菜单栏下推覆写、`.mainMenu + 3` 窗口层级与 `400ms` 死麦琥珀色预警。 |
| `ismnoiet/border-beam-ios` (MIT) | 边缘极光流光 | **吸收相位时钟** | 摒弃 `.metal` 文件依赖，吸收 `BeamClock` 增量时间相位累加器驱动纯 SwiftUI `AngularGradient` 描边，30 行代码实现零 `.metallib` 120Hz 极光边缘。 |
| `Pow` / `Wave` / `Motion` / `Inferno` / `boring.notch` (GPL) / `KeyboardShortcuts` / `Settings` | 动效与设置组件 | **明确拒绝** | 规避 GPL 传染、私有 `SkyLight` 空间泄漏、`CVDisplayLink` 线程竞争、`Bundle.module` 崩溃及数百 KB 依赖膨胀，保持 `dependencies: []`（主程序体积可控在 `~1 MB`）。 |

---

## 3. 物理刘海几何解析、多屏坐标转换与自适应（`NotchGeometryResolver`）

### 3.1 目标屏幕选择、坐标翻转与会话中重定位

1. **目标屏幕解析顺序**（默认跟随输入焦点屏幕，可配固定主屏或指定 `CGDirectDisplayID`）：
   - 优先将 `t = 0ms` 焦点窗口的 AX/Quartz 全局 Bounds（注意：**Quartz/CGEvent 全局坐标原点 `(0, 0)` 永远锚定在 `NSScreen.screens.first` 主屏左上角**，而非 `NSScreen.main`！必须以 `screens[0].frame.height` 做 Y 轴翻转换算至 AppKit 左下角坐标系）与 `NSScreen.screens` 求最大交集屏幕；
   - 回退取 `NSEvent.mouseLocation` 所在 `NSScreen`，最终兜底 `NSScreen.main ?? NSScreen.screens.first`。
2. **会话中热插拔与 Space 切换重定位**：
   - 仅在灵动岛可见期间监听 `NSApplication.didChangeScreenParametersNotification` 与 `NSWorkspace.shared.notificationCenter` 的 `activeSpaceDidChangeNotification`（收起销毁后立即注销观察者，保持空闲零监听）；
   - 若录音途中外接显示器拔出或分辨率/缩放比（Backing Scale Factor）改变，立即在主线程按新目标屏重算固定宿主画布原点，防止岛体悬空漂移或裁切。

### 3.2 像素级刘海与无刘海双态统一几何

通过 `ScreenGeometryDescriptor` 纯值结构驱动**同一个可动画轮廓 `NotchIslandShape`**（无需在两种屏幕间切换不同视图树）：

- **形态 A · 刘海屏（Notched Display：`safeAreaInsets.top > 0`）**：
  - `notchLeftX = screen.auxiliaryTopLeftArea?.maxX`，`notchRightX = screen.auxiliaryTopRightArea?.minX`；
  - `physicalNotchWidth = notchRightX - notchLeftX`（约 `180–210 pt`），`physicalNotchHeight = screen.safeAreaInsets.top`（约 `32–38 pt`）；
  - `topShoulderRadius = 10 pt`，顶边严格贴齐 `screen.frame.maxY`，中央 `[notchLeftX, notchRightX]` 保持纯黑空槽避让摄像头。
- **形态 B · 无刘海外接屏（Non-Notch Display：`safeAreaInsets.top == 0`）**：
  - 同一 `NotchIslandShape` 将 `topShoulderRadius` 置为 `0`（或顶边圆角胶囊），水平居中于 `screen.frame.midX`，顶边位于 `screen.visibleFrame.maxY - 6 pt`。

### 3.3 防自相交钳位凹耳造型（`NotchIslandShape`）与硬件融合光学细节

```text
屏幕顶边 y = screen.frame.maxY
───────────────────┐                                     ┌───────────────────
                    \  ← addQuadCurve 外翻凹圆弧 (r≤10pt) /
                     │   [左翼:7柱频谱] [物理刘海遮罩] [右翼:计时/停止] │
                     ╰─────────────── 实时流式草稿托盘 ────────────────╯
                                     ↑ 底部连续圆角 + 渐显接触阴影
```

1. **防蝴蝶结闪烁半径钳位**：`AnimatablePair<CGFloat, CGFloat>(topRadius, bottomRadius)` 在每一帧插值绘制 4 段 `addQuadCurve` 时，强制执行 `clampedTop = max(0, min(topRadius, rect.width / 4, rect.height / 4))`，彻底消除弹簧过冲或极窄收缩帧路径自相交闪烁。
2. **真·硬件融黑边缘光学（Flush Zero-Rim & Progressive Dual Shadow）**：
   - 当处于 `listeningCompact`（`surfaceHeight == notchH`，与菜单栏齐平）时：**边框描边透明度与阴影半径严格插值为 `0`**——避免半像素描边或阴影晕出 `#000000` 边界反而把物理刘海勾勒出灰框；
   - 仅当托盘向下垂落（`descent = max(0, surfaceHeight - notchH) > 0`）进入 `listeningExpanded` / `feedback` 时，按 `min(1, descent / 16)` 线性渐显底部 `0.5 pt` 镜面微光内描边（顶部 `0%` → 弧底 `white @ 11%`）与双层链式阴影（紧贴接触阴影 `radius: 4, y: 2` + 柔和环境阴影 `radius: 16, y: 8`）。

---

## 4. 零抖动静态宿主、非对称动力学与微交互

### 4.1 静态最大画布宿主规范（`NotchIslandPanel` + `PassThroughHostingView`）

- **根治 `NSPanel.setFrame` 双动画器撕裂抖动**：会话激活时一次性按最大展开边界加阴影余量（`520 × 168 pt`，含左右 `24 pt` 与底部 `28 pt` 阴影安全区）创建透明 `NSPanel`（`hasShadow = false`，阴影完全由内部 SwiftUI `NotchIslandShape` 绘制），**整个会话期间 `NSPanel` 窗口 Frame 保持绝对静止，绝不逐帧调用 `setFrame`**！所有形变仅在内部 SwiftUI 合成层以宿主机屏幕原生刷新率（ProMotion `120 Hz` / 外接普通屏 `60 Hz`）裁剪动画，内部文本容器锁定固定宽度避免逐帧重排抖动。
- **突破菜单栏自动下推限制**：必须覆写 `override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }`，否则 AppKit 默认会将无边框窗口强行推至 `visibleFrame.maxY`（菜单栏下方）导致与物理刘海脱节。
- **公共 API 窗口层级与全屏穿透**：`styleMask = [.borderless, .nonactivatingPanel]`，`canBecomeKey = false`，`canBecomeMain = false`；`level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)`（层级 `27`，高于菜单栏 `24` 与状态栏 `25`，且不滥用私有 `SkyLight` API、不遮挡系统级紧急弹窗）；`collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]`（`.stationary` 确保触发「点击壁纸显示桌面」手势时灵动岛稳固停留在顶边不滑出屏幕）。
- **首帧防闪预热与免焦点首次点击响应**：
  - 首次显示前先挂载初始闭合态并调用 `layoutSubtreeIfNeeded()`，随后 `orderFrontRegardless()` 并在下一主线程 Tick 触发弹簧展开，杜绝首帧尺寸跳变；
  - `Hold`、`refining`、`committed` 态保持 `ignoresMouseEvents = true`（100% 鼠标穿透）；仅在 `Latched` 免提锁定态或带操作按钮的提示态置 `ignoresMouseEvents = false`，由自定义 `PassThroughHostingView` 覆写 `hitTest`（可见黑色岛体 `CGRect` 之外一律返回 `nil` 放行菜单栏点击）与 `acceptsFirstMouse -> true`，并在非激活态直接响应停止按钮单击（无需双击抢 Key 焦点）。

### 4.2 非对称五态动力学编排矩阵（展开灵动有弹性 · 收起单调零回弹）

若展开与收起共用同一欠阻尼弹簧，收起回缩入刘海时会向下「回弹吐出黑边」造成闪烁伪影。因此严格采用**非对称物理曲线 + 内容错峰显隐（Lead/Lag Choreography）**（开启 `accessibilityDisplayShouldReduceMotion` 时统一降级为 `120ms` 透明度渐变并暂停流光）：

| 阶段状态 | 内部裁剪尺寸（刘海屏示例） | 视觉构成与错峰微交互细节 | 动力学曲线 |
| --- | --- | --- | --- |
| **0. `hidden`（静默态）** | 无窗口（`nil`） | 0 窗口、0 图层、0 监听观察者。 | — |
| **1. `listeningCompact`（聆听双翼态）** | 宽 `notchW + 2 × 56pt`<br>高 `notchH`（零描边、零阴影） | • **左翼**：7 柱 `vDSP` 真实语音频谱（银白香槟渐变；若连续 `400ms` 死麦零信号自动压平转为柔和琥珀色预警；M4 捕获选区时左置微星芒 `✦`）。<br>• **右翼**：等宽计时器（`0:04`）；双击免提锁定时滑入珊瑚红单点停止键。 | 展开弹簧：<br>`response: 0.24`<br>`dampingFraction: 0.84` |
| **2. `listeningExpanded`（流式草稿 / 选区托盘态）** | 宽 `min(460pt, max(320pt, notchW + 180pt))`<br>高 `notchH + 36pt`（含选区胶囊 `+ 52pt`） | • **55ms 内容错峰显露**：黑色托盘先向下撑开空间，`55ms` 后文字柔和淡入，避免开合瞬间文字被挤压成细条；<br>• **M4 选区胶囊**：顶行呈现 `✦ 已选 42 字 · 语音指令`（只读网页选区标 `✦ 已选 42 字 · 译后复制`）；<br>• **流式字幕行**：已确认 `deltas` 亮白（`92%`）+ 滚动假设 `intermediate` 半透明（`52%`），单行锚定字尾 + 左侧 `24pt` 渐隐遮罩。 | 扩展弹簧：<br>`response: 0.28`<br>`dampingFraction: 0.86` |
| **3. `refining`（2.5 校准 / Magpie 润色态）** | 宽收敛至 `notchW + 2 × 42pt`<br>高收拢至 `notchH + 4pt` | 内容先以 `80ms` 快速淡出，随后双翼紧致聚拢；由 `BeamClock` 增量时间相位驱动纯 SwiftUI `AngularGradient` 银白香槟光束沿底部弧线平滑流转（零 `.metallib` 依赖）。 | 收拢平滑弹簧：<br>`response: 0.22`<br>`dampingFraction: 0.94` |
| **4. `committed`（单调吸入微确认态）** | 宽 `notchW` · 高 `notchH` → 销毁 | 注入完成瞬间采用**单调无过冲曲线**干脆吸入物理刘海黑区（绝不向下回弹），耗时 `140ms`。 | **单调无回弹**：<br>`.smooth(duration: 0.14)` |
| **5. `feedback`（异常 / 焦点切换 / 只读译文态）** | 宽自适应 `220–420pt`<br>高 `notchH + 34pt` | 语义色彩图标 + 单行精炼中文提示（如 `焦点已切换 · 按 ⌥⌘V 粘贴`、`译文已复制到剪贴板`、`Larky IP 未放行 (403)`），带 `toastGeneration` 防覆盖计时 `2.6s` 后单调吸入销毁。 | 展开 `0.26 / 0.86`<br>收起 `.smooth(0.14)` |

### 4.3 世代保护零空转销毁铁律（`mountGeneration` Guard）

> [!CAUTION]
> 仅对承载 `NSHostingView` 的 `NSPanel` 调用 `orderOut(nil)` 不会卸载 SwiftUI 视图树，内部动画仍会持续刷 Core Animation；反之若不加世代令牌，用户快速「松键收起 → 100ms 内再次按键开启新会话」时，旧收起动画的延迟回调会误把刚启动的新会话面板销毁！

每次 `show()` 递增 `mountGeneration: UInt64`；收起 `.smooth(duration: 0.14)` 结束后仅当 **`capturedGeneration == self.mountGeneration && phase == .hidden`** 时执行彻底卸载：
```swift
panel.orderOut(nil)
panel.contentView = nil
panel.close()
self.islandPanel = nil
```

### 4.4 M1 纯本地演示流驱动（`DemoMockEngine`）

为在 Milestone 1 彻底剥离云端网络不确定性、率先把灵动岛动效质感、权限链路、体积与空闲功耗打磨到极致，`QuillCore` 内置零网络开销的 `DemoMockEngine`（后续在设置页亦可作为「离线动效与注入自检」随时触发）：
- 说话期间仍然采集**真实麦克风音量包络**驱动 120Hz 流体声波（验证真实音频硬件即用即毁与蓝牙 A2DP 保护）；
- 按 `120ms` 节拍模拟流式吐出 `delta` / `intermediate` 演示字幕驱动托盘平滑展开；
- 松开快捷键后历经 `180ms` 极光收敛态（`refining`），将固定演示短语插入当前应用光标位置并完成回缩销毁。

---

## 5. 严格 MVVM 架构、菜单栏与按需设置窗口

### 5.1 MVVM 职责边界

- **Model & Pure Logic（`QuillCore`）**：纯 `Sendable` 数据模型、协议定义与状态机协调器（仅依赖 `Foundation`、`Observation`、`Accelerate` 与基础几何值类型，**零 `import AppKit` / `import SwiftUI`**），100% 纳入 `L1` 覆盖率分母。
- **ViewModel（`QuillCore` 中的 `@Observable @MainActor` 状态层）**：
  - `IslandViewModel`：暴露灵动岛阶段、7 频段 `vDSP` 包络与 `isAudioAlive` 状态、流式草稿头尾拆分文本、选区上下文徽标、计时器与错误横幅；
  - `SettingsViewModel`：管理快捷键录制绑定、分项诚实连通性测速状态（RT WS / Batch 2.5 / Magpie LLM）、识别模式切换、远端上下文授权开关、热词词典与历史记录操作。
- **View & Window Host（`QuillApp` 薄壳）**：
  - `AppDelegate`：管理 `NSStatusItem`、`NotchIslandController` 与**懒加载按需销毁的 `SettingsWindowController`**；
  - SwiftUI Views 仅做纯声明式数据绑定与事件转发，严禁在 View 内直接发起网络请求、读写 Keychain 或操作 `AVAudioEngine`。

### 5.2 菜单栏入口（`NSStatusItem`）

采用极简矢量羽毛笔声波单色模板图标（`isTemplate = true`，自动适配 macOS 浅色/深色菜单栏），点击弹出原生轻量 `NSMenu`（零常驻 Popover 内存开销，且在无热键权限时可从菜单手动触发演示/听写）：

```text
┌──────────────────────────────────────────────┐
│ ● Quill 就绪                       Fn 按住说 │
│   手动开始一次听写 / 演示自检                │
│   对当前剪贴板执行语音指令（需确认内容）…    │
│ ──────────────────────────────────────────── │
│ ✓ 快速 LLM 智能纠错 (Magpie)       ⌘⇧L 切换 │
│   识别引擎：双擎协同 (RT + 2.5)            ▸ │
│ ──────────────────────────────────────────── │
│   粘贴上一次最终结果                    ⌥⌘V │
│   复制上一次 ASR 原始识别稿                  │
│   最近记录 (最近 5 条快捷复制)             ▸ │
│ ──────────────────────────────────────────── │
│   偏好设置与热词词典…                    ⌘, │
│   权限与网关自检…                            │
│ ──────────────────────────────────────────── │
│   退出 Quill                             ⌘Q │
└──────────────────────────────────────────────┘
```

### 5.3 按需创建、关闭即毁的设置窗口（`SettingsWindowController`）

- 打开设置时临时调用 `NSApp.setActivationPolicy(.regular)` 并创建 `NSWindow` + `NSHostingController(rootView: SettingsRootView(vm: ...))`；
- 用户关闭设置窗口时，在 `windowWillClose` 中立即置空 `settingsWindowController = nil` 释放全部设置页视图树，并将激活策略切回 `NSApp.setActivationPolicy(.accessory)`（隐藏 Dock 图标），使物理内存瞬间回落至 `< 25 MB`。

#### 四大设置页签布局（遵循克制、高信噪比的 macOS 原生质感）

```text
┌──────────────────────────────────────────────────────────────────────┐
│ ● ● ●    Quill 偏好设置                                              │
│          [ 通用与快捷键 ] [ 云端双擎与纠错 ] [ 热词与词典 ] [ 历史 ] │
├──────────────────────────────────────────────────────────────────────┤
│  权限状态                                                            │
│  ┌────────────────────────────────────────────────────────────────┐  │
│  │ ✓ 麦克风权限        已就绪                                     │  │
│  │ ✓ 辅助功能与快捷键  已就绪（支持全局快捷键与无感光标注入）     │  │
│  └────────────────────────────────────────────────────────────────┘  │
│                                                                      │
│  快捷键与触发交互                                                    │
│  ┌────────────────────────────────────────────────────────────────┐  │
│  │ 按住说话快捷键             [        Fn (地球键)        ] [录制]│  │
│  │ 短按双击锁定免提           [✓] 开启（双击后无需一直按住）      │  │
│  │ 划选文本指令改写键         [       ⌃ + ⌥ + Space       ] [录制]│  │
│  └────────────────────────────────────────────────────────────────┘  │
│                                                                      │
│  灵动岛与音频行为                                                    │
│  ┌────────────────────────────────────────────────────────────────┐  │
│  │ 显示屏幕                   [ 跟随当前输入焦点屏幕 ▾ ]          │  │
│  │ 说话时展示实时流式草稿     [✓] 开启                            │  │
│  │ 录音时自动静音系统外放     [ ] 关闭                            │  │
│  └────────────────────────────────────────────────────────────────┘  │
└──────────────────────────────────────────────────────────────────────┘
```

- **「云端双擎与纠错」页签**：
  - **Larky 网关配置**：`Larky Base URL` 输入框 + 按 `gatewayOrigin` 绑定的 `Larky API Key` 掩码输入框（显示生效来源徽标：`Keychain` / `环境变量` / `~/.config/larky/keys/quill.env`，明文永不回显）+ **「分项测试连接」按钮**（如实分项展示 `MAI-2-RT WS` 握手状态、`MAI-2.5 Batch` 可选合成静音探测状态与 `Magpie LLM` 状态）；
  - **双擎策略选择**：`双擎协同 RT + 2.5（推荐）` / `仅实时流式 RT（零 Batch 请求）` / `仅批处理 2.5`；
  - **快速 LLM 智能纠错**：总开关 + OpenAI 兼容网关地址（默认本机 Magpie `http://127.0.0.1:3425/v1`，标注网关可能转发上游模型；若改为非回环远端地址，默认关闭并需显式勾选「允许向该远端发送活动窗口与选区上下文」）+ 模型名称（默认 `group/coding`）+ 超时上限滑块（默认 `5.0s`）。
- **「热词与词典」页签**：
  - **专有热词表（直通 `MAI-Transcribe-2.5` `phraseList` 与 LLM `<vocabulary>`）**：支持按行/标签批量粘贴技术词汇、产品名、同事姓名（上限 `10,000` 词）；
  - **确定性替换规则（L0 词典）**：`误识词 -> 目标词` 键值对表格。
- **「历史」页签**：
  - 仅展示最近 `50` 条本地环形文字记录（含时间、耗时、识别源徽标 `MAI-2.5` / `RT`、是否经 LLM 润色、一键复制按钮與一键清空）；支持设置「完全不记录历史（无痕内存模式）」。
