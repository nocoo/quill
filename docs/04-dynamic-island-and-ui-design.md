# 04 · 灵动岛动效架构、视觉质感与原生界面设计（MVVM）

> 状态：`v0.1-draft`（2026-12-19，定义硬件级灵动岛几何、120Hz 物理弹簧编排与严格 MVVM 界面架构）

---

## 1. 视觉与交互设计哲学

Quill 的界面设计遵循三条最高准则：

1. **硬件生长感（Hardware-Melted Craft）**：在带刘海的 MacBook Pro / Air 上，灵动岛不是「贴在屏幕顶部的悬浮黑块」，而是物理摄像头黑色遮罩向左右与下方自然延展出的有机流体——色值严格锁定纯黑 `#000000`，顶部贴边采用**外翻凹圆弧耳（Concave Top Shoulder Ears）**实现连续曲率咬合。
2. **零打扰与零抢焦（Zero Focus Stealing）**：全程作为 `.nonactivatingPanel` 运行，用户在 IDE、终端或聊天框中说话时，当前窗口标题栏绝不变灰、输入法候选框与光标闪烁绝不中断。
3. **静止即彻底消亡（Zero Idle Footprint）**：不说话时灵动岛窗口与 SwiftUI 视图树在内存中**完全不存在**（`0` 个挂载 `CALayer`，`0.0%` GPU/CPU 消耗）。

---

## 2. 物理刘海几何解析与多屏自适应（`NotchGeometryResolver`）

### 2.1 目标屏幕选择策略

默认采用 **「跟随当前输入焦点屏幕（Active Focus Screen）」**（可在设置中切换为「固定主屏幕」或指定显示器 `CGDirectDisplayID`）：
1. 优先取 `t = 0ms` 锁定的目标焦点窗口所在 `NSScreen`；
2. 无法解析焦点窗口时取当前鼠标指针所在 `NSScreen`；
3. 兜底取 `NSScreen.main ?? NSScreen.screens.first`。

### 2.2 像素级刘海与无刘海双态几何

通过 `NSScreen` 原生属性（抽象为 `ScreenGeometryDescriptor` 值类型供 `QuillCore` 纯逻辑单测）精确区分两种物理形态：

- **形态 A · 刘海屏（Notched Display：`safeAreaInsets.top > 0`）**：
  - `notchLeftX = screen.auxiliaryTopLeftArea?.maxX`
  - `notchRightX = screen.auxiliaryTopRightArea?.minX`
  - `physicalNotchWidth = notchRightX - notchLeftX`（典型值约 `180–210 pt`）
  - `physicalNotchHeight = screen.safeAreaInsets.top`（或 `screen.frame.maxY - screen.visibleFrame.maxY`，典型值 `32–38 pt`）
  - 面板顶边严格贴齐 `screen.frame.maxY`，中央 `[notchLeftX, notchRightX]` 区间保持纯黑空槽避让物理摄像头。
- **形态 B · 无刘海外接屏（Non-Notch Display：`safeAreaInsets.top == 0`）**：
  - 自动切换为**贴顶悬浮灵动胶囊（Floating Top Capsule）**：水平居中于 `screen.frame.midX`，顶边位于菜单栏下方 `6 pt`（`screen.visibleFrame.maxY - 6`），采用四向连续超椭圆（Continuous Squircle, `cornerRadius = 18 pt`），带 `0.5 pt` 顶部镜面内高光描边（`white @ 14%`）与双层柔和环境阴影。

### 2.3 连续曲率凹耳造型（`NotchIslandShape`）

在刘海屏形态下，使用自定义 `Shape` 绘制一体式矢量轮廓（`topShoulderRadius = 10 pt`，`bottomCornerRadius = 16 pt`）：

```text
屏幕顶边 y = maxY
───────────────────┐                                     ┌───────────────────
                    \  ← 外翻凹圆弧 (r = 10pt)           /
                     │   [左翼: 声波]   [物理刘海遮罩]  [右翼: 计时/状态] │
                     │                                                 │
                     ╰─────────────── 实时流式草稿托盘 ────────────────╯
                                     ↑ 底部连续曲率圆角 (r = 16pt)
```

- 面板 `NSPanel` 宽度包含左右两侧 `topShoulderRadius` 翼展余量，使得灵动岛展开/收缩时顶部边缘像液滴附着在屏幕顶框一样平滑拉伸，彻底消除生硬的直角切口。
- 底部及左右侧边叠加 `0.5 pt` 线性渐变微光内描边（顶部透明度 `0%` → 底部弧底 `white @ 11%`），在深色壁纸与代码编辑器背景下依然保持清晰精致的物理边界感。

---

## 3. 五态 120Hz 物理弹簧编排与微交互

### 3.1 窗口宿主规范（`NotchIslandPanel`）

- 继承 `NSPanel`，`styleMask = [.borderless, .nonactivatingPanel]`，`canBecomeKey = false`，`canBecomeMain = false`；
- `level = .statusBar + 1`（高于菜单栏与普通悬浮窗，低于系统锁屏）；
- `collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]`（在全屏应用 Space 中同样原位浮现，且不出现在 Mission Control 缩略图中）；
- **穿透点击按需开关**：在 `Hold` 按住说话态下 `ignoresMouseEvents = true`（鼠标划过顶部菜单栏绝不误挡点击）；仅当双击进入 `Latched` 免提锁定态（需点击灵动岛右侧「完成/停止」按钮）或带操作按钮的错误提示态时动态切换 `ignoresMouseEvents = false`。

### 3.2 五态形变与动效参数矩阵

所有尺寸与状态过渡统一采用**临界阻尼偏快物理弹簧**（ProMotion 120Hz 原生插值），当系统开启 `accessibilityDisplayShouldReduceMotion` 时自动降级为 `120ms` 线性透明度过渡：

| 阶段状态 | 几何尺寸（刘海屏示例） | 视觉构成与动效细节 | 弹簧参数 |
| --- | --- | --- | --- |
| **0. `hidden`（静默态）** | 无窗口（`nil`） | 无任何视图与图层驻留。 | — |
| **1. `listeningCompact`（聆听双翼态）** | 宽 `notchW + 2 × 56pt`<br>高 `notchH`（与菜单栏齐平，零下探遮挡） | • **左翼**：5–7 柱 GPU `Canvas` 声学流体波形（纯白至淡香槟银渐变，静止呼吸脉动 + 真实麦克风语音包络实时驱动；若在 M4 捕获到选中文本上下文，左置微亮星芒徽标 `✦`）。<br>• **右翼**：等宽数字计时器（`0:04`，`.monospacedDigit()`）；若双击进入免提锁定态，平滑滑入珊瑚红微圆停止键。 | `response: 0.24`<br>`dampingFraction: 0.84` |
| **2. `listeningExpanded`（流式草稿 / 选区上下文托盘态）** | 宽动态扩展至 `min(460pt, max(320pt, notchW + 180pt))`<br>高 `notchH + 36pt`（含选区徽标时 `+ 52pt`） | • **M4 选区上下文胶囊**：当 `t = 0ms` 捕获到用户选中文字时，托盘顶行即时浮现淡香槟金胶囊 `✦ 已选 42 字 · 语音指令/翻译`，让用户开口前即获知上下文已锁定；<br>• **流式跳字行**：当 `DemoMockEngine`（M1）或 `MAI-Transcribe-2-RT`（M2+）吐出流式文字时，已确认 `deltas` 呈亮白（`white @ 92%`），尾部滚动假设 `intermediate` 呈半透明（`white @ 52%`），单行锚定最新字尾并带左侧 `24pt` 渐隐遮罩。 | `response: 0.28`<br>`dampingFraction: 0.88` |
| **3. `refining`（2.5 校准 / LLM 润色态）** | 宽收敛回 `notchW + 2 × 42pt`<br>高收拢至 `notchH + 4pt` | 松键瞬间双翼向内紧致聚拢，底部弧线掠过一道克制的**单色银白极光流光（Aurora Rim Shimmer）**，直观传达「云端定稿润色中」而无焦虑转圈菊花。 | `response: 0.22`<br>`dampingFraction: 0.92` |
| **4. `committed`（上屏微确认态）** | 宽 `notchW`（完全缩入物理刘海）<br>高 `notchH` → 销毁 | 文本成功注入光标瞬间，灵动岛以干脆的弹性向内吸入物理刘海黑区消失（耗时 `130ms`），可选伴随极轻的触控板微触觉反馈或空灵水滴微音（默认静音，可在设置开启）。 | `response: 0.16`<br>`dampingFraction: 0.96` |
| **5. `feedback`（异常/安全锁定提示态）** | 宽自适应 `220–400pt`<br>高 `notchH + 32pt` | 琥珀色/珊瑚红语义图标 + 单行精炼中文提示（如 `安全输入由 1Password 锁定 · 已复制`、`Larky 鉴权失败 (401)`），带 `toastGeneration` 防覆盖计时 `2.6s` 后自动吸入刘海销毁。 | `response: 0.26`<br>`dampingFraction: 0.86` |

### 3.3 零空转销毁铁律（防止 Core Animation 后台刷帧）

> [!CAUTION]
> 在 AppKit 中仅对承载 `NSHostingView` 的 `NSPanel` 调用 `orderOut(nil)` **不会卸载 SwiftUI 视图树**——视图内的 `TimelineView` 或 `.repeatForever` 流光动画仍会在后台以 60/120fps 持续提交 Core Animation 事务，导致空闲 CPU 长期维持在 `2%–5%`。

Quill 在每次回缩动画完成的 `completionHandler`（且核对当前阶段确已回到 `.idle`）中强制执行三步彻底销毁：
```swift
panel.orderOut(nil)
panel.contentView = nil
panel.close()
self.islandPanel = nil
```

### 3.4 M1 纯本地演示流驱动（`DemoMockEngine`）

为在 Milestone 1 彻底剥离云端网络不确定性、率先把灵动岛动效质感、权限链路、体积与空闲功耗打磨到极致，`QuillCore` 内置零网络开销的 `DemoMockEngine`（后续在设置页亦可作为「离线动效与注入自检」随时触发）：
- 说话期间仍然采集**真实麦克风音量包络**驱动 120Hz 流体声波（验证真实音频硬件即用即毁与蓝牙 A2DP 保护）；
- 按 `120ms` 节拍模拟流式吐出 `delta` / `intermediate` 演示字幕驱动托盘平滑展开；
- 松开快捷键后历经 `180ms` 极光收敛态（`refining`），将固定演示短语插入当前应用光标位置并完成回缩销毁。

---

## 4. 严格 MVVM 架构、菜单栏与按需设置窗口

### 4.1 MVVM 职责边界

- **Model & Service（`QuillCore`）**：纯 `Sendable` 数据模型、网络/音频/注入协议与核心协调器，**零 `import AppKit` / `import SwiftUI`**，全部纳入 `L1` `>= 90%` 单测覆盖。
- **ViewModel（`QuillCore` 中的 `@Observable @MainActor` 状态层）**：
  - `IslandViewModel`：暴露灵动岛当前阶段、声学多柱包络数组、流式草稿头尾拆分文本、计时器秒数与错误横幅；
  - `SettingsViewModel`：管理快捷键录制绑定、Larky 连通性测速状态（`idle / probing / ok(ms) / failed(msg)`）、识别模式切换、热词与替换词典增删改、最近历史记录操作。
- **View & Window Host（`QuillApp` 薄壳）**：
  - `AppDelegate`：管理 `NSStatusItem`、`NotchIslandController` 与**懒加载按需销毁的 `SettingsWindowController`**；
  - SwiftUI Views 仅做纯声明式数据绑定与事件转发，严禁在 View 内直接发起网络请求、读写 Keychain 或操作 `AVAudioEngine`。

### 4.2 菜单栏入口（`NSStatusItem`）

采用极简矢量羽毛笔声波单色模板图标（`isTemplate = true`，自动适配 macOS 浅色/深色菜单栏），点击弹出原生轻量 `NSMenu`（零常驻 Popover 内存开销）：

```text
┌──────────────────────────────────────────┐
│ ● Quill 就绪                   Fn 按住说 │
│ ──────────────────────────────────────── │
│ ✓ 快速 LLM 智能纠错            ⌘⇧L 切换 │
│   识别引擎：双擎协同 (RT + 2.5)        ▸ │
│ ──────────────────────────────────────── │
│   粘贴上一次识别结果                ⌥⌘V │
│   最近记录 (最近 5 条快捷复制)         ▸ │
│ ──────────────────────────────────────── │
│   偏好设置与热词词典…                ⌘, │
│   权限与网关自检…                        │
│ ──────────────────────────────────────── │
│   退出 Quill                         ⌘Q │
└──────────────────────────────────────────┘
```

### 4.3 按需创建、关闭即毁的设置窗口（`SettingsWindowController`）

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
│  │ 划选文本指令改写键         [         Fn + ⌃            ] [录制]│  │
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
  - **Larky 网关配置**：`Larky Base URL` 输入框 + `Larky API Key` 掩码输入框（显示生效来源徽标：`Keychain` / `环境变量` / `~/.config/larky/keys/quill.env`，明文永不回显）+ **「测试连接」按钮**（一键实测 RT WebSocket 握手延迟、`2.5` 路由可达性与 LLM 路由权限，直接展示如 `✓ MAI 双擎就绪 (42 ms)`）；
  - **双擎策略选择**：`双擎协同 RT + 2.5（推荐）` / `极速流式 RT` / `纯 2.5 高精`；
  - **快速 LLM 智能纠错**：总开关 + OpenAI 兼容网关地址（默认本机 Magpie `http://127.0.0.1:3425/v1`，免 Key）+ 模型名称（默认 `group/coding`）+ 超时上限滑块（默认 `5.0s`）。
- **「热词与词典」页签**：
  - **专有热词表（直通 `MAI-Transcribe-2.5` `phraseList` 与 LLM `<vocabulary>`）**：支持按行/标签批量粘贴技术词汇、产品名、同事姓名（上限 `10,000` 词）；
  - **确定性替换规则（L0 词典）**：`误识词 -> 目标词` 键值对表格。
- **「历史」页签**：
  - 仅展示最近 `50` 条本地环形文字记录（含时间、耗时、识别源徽标 `MAI-2.5` / `RT`、是否经 LLM 润色、一键复制按钮與一键清空）；支持设置「完全不记录历史（无痕内存模式）」。
