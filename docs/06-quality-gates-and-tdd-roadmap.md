# 06 · 无 Xcode 工程结构、`base-ci` 质量槽位与 TDD 路线图

> 状态：`v0.2-reviewed`（2026-12-19，对齐 `system1-quality` 与 `nocoo/base-ci v2026.26` `@88a1b548af2b2243e4e5a6b0e9f083868a2f746f`）

---

## 1. 无 Xcode 纯 SwiftPM 工程布局（`Package.swift`）

全仓**不创建 `.xcodeproj`、不使用 `XcodeGen` (`project.yml`)、不调用 `xcodebuild`、不引入 `package.json` / Husky**。采用单仓库多 Target 的纯 Swift Package Manager 架构（`swift-tools-version: 6.0`，`platforms: [.macOS(.v14)]`，**零第三方 SwiftPM 依赖**）：

```text
quill/
├── Package.swift                      # 定义 5 个生产 Target (含共享 QuillPlatform) + 2 个 Swift 测试 Target
├── AGENTS.md                          # 仓库级工程约束、质量命令与测试隔离红线
├── Retrospective.md                   # 踩坑与事故复盘台账
├── .swiftlint.yml                     # strict 零警告静态检查规则
├── .gitleaks.toml                     # G1 密钥扫描规则
├── .githooks/
│   ├── pre-commit                     # 转发 scripts/pre-commit.sh
│   └── pre-push                       # 转发 scripts/pre-push.sh
├── .github/workflows/
│   ├── pipeline.yml                   # 唯一工作流入口 (PR 并发自取消 + 调用 quality-slots)
│   └── quality-slots.yml              # S1..Z1 标准 12 槽位编排 (base-ci v2026.26, 全 40 位 SHA)
├── docs/                              # 本系列编号架构与 TDD 指导文档 (01..06 + README.md)
├── Sources/
│   ├── ObjCAudioExceptionBridge/      # C/ObjC 薄桥接：捕获 AVAudioEngine 热切换 NSException (纳入 L1 覆盖率)
│   │   ├── include/ObjCAudioExceptionBridge.h
│   │   └── ObjCAudioExceptionBridge.m
│   ├── QuillCore/                     # 纯逻辑与状态机库 (Foundation/Observation/Accelerate, 零 I/O, >=90% 覆盖率)
│   │   ├── Models/
│   │   │   ├── QuillVersion.swift             # 单一版本号事实源
│   │   │   ├── QuillConfig.swift              # 配置、双擎模式、默认超时常量 (5000ms) 与快捷键模型
│   │   │   ├── TranscriptModels.swift         # 流式 delta/intermediate/final、SelectionSnapshot 与历史模型
│   │   │   └── ScreenGeometryModels.swift     # 刘海与多屏 Quartz/AppKit 纯值几何描述符
│   │   ├── Gateway/
│   │   │   ├── LarkyEndpointResolver.swift    # URL 归一化、双 /mai 路由拼接、反 SSRF 与掩码
│   │   │   ├── MaiRealtimeStreamClient.swift  # MAI-2-RT 四态节点 (含 completedEmpty) + 单次票据账本 + partial 挽救
│   │   │   ├── MaiFastBatchClient.swift       # MAI-2.5 Multipart 请求拼装与避坑参数契约
│   │   │   └── DualEngineCoordinator.swift    # 排空后静音门控 + rtOnly/batchOnly/hybrid (区分 complete/partial) 仲裁
│   │   ├── PostProcessing/
│   │   │   ├── TextNormalizer.swift           # L0 中英间距规范化、RT 外层弯引号剥离、口癖剥离与词典替换
│   │   │   ├── IntentModeResolver.swift       # M4 超限拒止 (8000字) + 无 AX 零剪贴板读取 + 显式剪贴板指令隔离
│   │   │   ├── FastLLMPolisher.swift          # L1 XML 实体转义 + Magpie group/coding 纠错与选区变换
│   │   │   └── OutputSafetyGuard.swift        # 防吞字护栏 + 听写膨胀拦截 vs 命令态失败/partial 零写 (.commandAbortedNoWrite)
│   │   ├── Audio/
│   │   │   ├── AudioRingBuffer.swift          # 预分配无锁 SPSC 环 (满环丢新帧不动未读槽、finish 封口排空 vs abort 作废)
│   │   │   ├── AudioDownmixer.swift           # 多声道安全折叠为单声道 Float32
│   │   │   ├── LinearPCMResampler.swift       # 任意采样率 -> 16kHz Int16LE 连续相位重采样 (按 engineEpoch 边界切率)
│   │   │   ├── PCMBufferAccumulator.swift     # 头部预留 44B 偏移的零拷贝音频缓冲与有效语音门控
│   │   │   ├── WAVEncoder.swift               # 原地回填 44 字节确定性 RIFF/WAVE 头
│   │   │   └── SpeechSpectrumAnalyzer.swift   # 78 行 vDSP.FFT 7 频段 (+2.2dB/band 倾斜) 与 400ms 死麦检测
│   │   ├── Session/
│   │   │   ├── PermissionsStateMachine.swift  # M1 五维权限/能力精细化建模、零盲弹引导与后台对账状态机
│   │   │   ├── DemoMockEngine.swift           # M1 纯本地演示流式字幕节拍器与固定短语输出引擎
│   │   │   ├── ShortcutSessionController.swift# Hold / Toggle / 双击锁定 / 指令组合键升级 / Esc 状态机
│   │   │   ├── SelectedTextExtractor.swift    # M4 四重证明选区模型 (文本与 UTF-16 range 子串对齐 + 零隐式读剪贴板)
│   │   │   ├── TextInsertionEngine.swift      # 写入授权先于通道选择 + beforePasteKeyDown 终检 + 当前所有权剪贴板交接
│   │   │   ├── NotchGeometryResolver.swift    # screens[0] 原点坐标翻转 + 刘海双翼与外接屏胶囊 Frame 解算
│   │   │   └── DictationSessionCoordinator.swift # 按里程碑注入 Composition Root 的主协调器与 ViewModel 状态源
│   │   └── CLI/
│   │       ├── CLICommandSpec.swift           # 单一命令规格源 (驱动 parser、--skill、help 与退出码 0-5)
│   │       ├── CLIRunner.swift                # demo / doctor / config / probe / transcribe / polish 执行器
│   │       └── EmbeddedSkillManual.swift      # quill --skill 编译期文本渲染模板 (薄静态文本例外)
│   ├── QuillPlatform/                 # GUI 与 CLI 共享无头平台适配器库 (无 AppKit, 纳入覆盖率分母!)
│   │   ├── QuillPaths.swift                   # --config-dir / QUILL_CONFIG_DIR 与 QUILL_TEST_MODE 沙箱守卫
│   │   ├── FileLockAndAtomicStore.swift       # quill.lock 排他锁包裹完整 Read-Modify-Write 与无痕备份清理
│   │   ├── EphemeralNetworkAdapter.swift      # URLSessionConfiguration.ephemeral 禁缓存/禁重定向 HTTP + WS
│   │   ├── LarkyCredentialStore.swift         # 按 gatewayOrigin 绑定 Keychain + .env 解析 + 测试态硬隔离
│   │   └── WAVFileReader.swift                # 标准 RIFF chunk 解析器 (兼容 FLLR 填充块的离线 WAV 读取)
│   ├── QuillApp/                      # macOS GUI 薄宿主壳 (executable: QuillApp, 仅链接 AppKit/SwiftUI/硬件)
│   │   ├── QuillAppMain.swift                 # 15 行手写 NSApplication (.accessory) 入口
│   │   ├── AppDelegate.swift                  # 菜单栏 NSStatusItem 与按需窗口生命周期托管
│   │   ├── Adapters/
│   │   │   ├── PermissionsAdapter.swift       # AVCaptureDevice + AXIsProcessTrusted + EventAccess 桥接
│   │   │   ├── AVAudioCaptureAdapter.swift    # 实时 Tap -> 无锁 SPSC 环 + 串行控制面即用即毁引擎
│   │   │   ├── CGEventTapAdapter.swift        # 自产事件魔数过滤 (0x5155494C4C) + HID/Session 降级与自愈
│   │   │   └── AXPasteboardAdapter.swift      # SecurityGate + 焦点重验 + AX 读写 + 成对释放 4 步 HID ⌘V
│   │   ├── Island/
│   │   │   ├── NotchIslandPanel.swift         # 520×168 固定画布 + constrainFrameRect 覆写 + PassThroughHostingView
│   │   │   ├── NotchIslandController.swift    # 屏幕/Space 变更重定位 + 非对称动力学 + mountGeneration 销毁守卫
│   │   │   ├── NotchIslandShape.swift         # 自相交钳位 addQuadCurve 凹耳 + 渐显接触阴影轮廓
│   │   │   └── NotchIslandView.swift          # 7 柱 vDSP 频谱、55ms 错峰草稿托盘与 BeamClock 极光边
│   │   ├── Settings/
│   │   │   ├── SettingsWindowController.swift # 按需创建、关闭即置 nil 释放视图树
│   │   │   └── SettingsRootView.swift         # 四页签偏好设置 SwiftUI 声明式视图
│   │   └── Resources/
│   │       ├── Info.plist                     # 必含非空 NSMicrophoneUsageDescription, CFBundleExecutable=QuillApp
│   │       └── QuillApp.entitlements          # app-sandbox=false, com.apple.security.device.audio-input=true
│   └── QuillCLI/                      # 伴生 CLI 极薄入口 (executable: quill, 依赖 QuillCore + QuillPlatform)
│       └── main.swift                         # 仅调用 CLIRunner 并以 exitCode (0-5) 退出 (零 AppKit 链接)
├── Tests/
│   ├── QuillCoreTests/                # L1 单元测试 (覆盖 QuillCore + QuillPlatform 纯逻辑 + ObjC 异常桥)
│   └── QuillIntegrationTests/         # L3 集成测试 (真实回环 HTTP+WS Mock Larky 桩 + Ephemeral 网络 + flock 并发)
└── scripts/
    ├── setup-hooks.sh                 # 配置 core.hooksPath=.githooks
    ├── pre-commit.sh                  # G1 暂存扫描 + Git index 快照内 S1/S2/S3/L1(90/85)
    ├── pre-push.sh                    # 目标 OID 快照内 G1 + B1 + L3 + L4 + P1
    ├── test-e2e.sh                    # L4 独立黑盒脚本：仅消费 B1 归档解压的 quill 二进制 (零 SwiftPM 重编)
    ├── check-coverage.sh              # 汇总逐文件 covered/count 强校验 lines>=90%, functions>=90%, regions>=85%
    ├── make-icon.swift                # CoreGraphics 纯代码矢量生成 AppIcon.icns 与菜单栏模板图标
    ├── build.sh                       # 组装 Quill.app (--prebuilt-dir 复用 B1, Plist 强校验, 三档签名)
    └── package-dmg.sh                 # 打包发布 DMG 与 SHA256 校验和
```

---

## 2. 全量 Protocol DI 测试边界（支撑 100% 无头确定性单测）

`QuillCore` 严禁直接触碰麦克风硬件、系统全局剪贴板、系统 Keychain、真实外网或 `Thread.sleep`。所有外部边界均通过 `Sendable` 协议注入：

| 协议名称 | 生产适配器归属 | 测试替身（`QuillCoreTests` / `QuillIntegrationTests`） |
| --- | --- | --- |
| `AudioCaptureProviding` | `QuillApp` (`AVAudioCaptureAdapter` + SPSC 环 + `ObjCAudioExceptionBridge`) | `SyntheticAudioFeeder`：支持暂停消费者入队带唯一标记尾帧验证 `finishCapture` 完整排空 vs `abortCapture` 零提交、满环丢新帧零混帧、400ms 死麦及采样率热切换世代边界 |
| `RealtimeWebSocketClient` | `QuillPlatform` (`EphemeralNetworkAdapter`) | `ScriptedRealtimeSocket`（L1 模拟握手前松键、主段+已完成空辅助段 `completedEmpty` 零等待收口、确认 `delta` 缺 `completed` 截止时间挽救 `partial`） / 回环真实 WS Server（L3） |
| `HTTPTransport` | `QuillPlatform` (`EphemeralNetworkAdapter`) | `MockHTTPTransport`（模拟 2.5 JSON、400、403 `ip_not_allowed`、HTTP 200 内嵌 error、302 拒跳） / 回环 HTTP Server（L3） |
| `PermissionsProviding` | `QuillApp` (`PermissionsAdapter`) | `MockPermissionsProvider`：独立模拟麦克风、AX 信任、PostEvent 权限及 HID->Session Tap 降级状态翻转 |
| `TextInsertionBackend` | `QuillApp` (`AXPasteboardAdapter`) | `FakeInsertionBackend`：注入 `beforePasteKeyDown` 钩子模拟投递前同窗切字段/同框移选区/安全态翻转/`Esc`/已发 `Command-down` 配对释放，以及 `A->T1->B->T2` 与 `25ms` 内外部复制 `B` 的剪贴板所有权竞争 |
| `ScreenGeometryProviding` | `QuillApp` (`NSScreenGeometryAdapter`) | 注入主副屏不同缩放比、负坐标副屏（按 `screens[0]` Y 轴翻转）、录音中拔出外接屏 Fixture |
| `SecretStoring` | `QuillPlatform` (`LarkyCredentialStore`, 按 `origin` 绑定) | `InMemorySecretStore`（`QUILL_TEST_MODE=1` 下哨兵验证零真实 Keychain 与零 `quill.env` 访问） |
| `ClockProviding` | `ContinuousClock` | `ManualTestClock`：零等待瞬时推进 `280ms` 双击窗口、`2,000ms` RT 截止时间挽救、`500ms` 剪贴板恢复与生产默认 **`5,000ms`**（`4,999ms`/`5,000ms` 边界）LLM 超时 |

---

## 3. `nocoo/base-ci` 12 质量槽位完整映射规范

严格遵循 `system1-quality` **不跨槽位重复执行**原则与 `nocoo/base-ci` **`v2026.26`**（`@88a1b548af2b2243e4e5a6b0e9f083868a2f746f`）标准：

### 3.1 工作流拓扑（`pipeline.yml` + `quality-slots.yml`）

- **`.github/workflows/pipeline.yml`**：唯一入口（`name: Pipeline`），监听 `push (main)`、`pull_request`、`workflow_dispatch`，配置 PR 并发自取消（`cancel-in-progress: ${{ github.event_name == 'pull_request' }}`），仅包含 `quality` 作业调用 `./.github/workflows/quality-slots.yml`（纯本地 macOS 工具无自动线上 CD 部署）。
- **`.github/workflows/quality-slots.yml`**：按 `S1` → `Z1` 单调递增顺序声明全部 12 个槽位；**所有外部 `uses:`（含 `actions/checkout`、`actions/cache`、`actions/upload-artifact`、`actions/download-artifact` 与 `nocoo/base-ci` 动作）一律钉死 40 位完整 hex commit SHA**（严禁写 `@v6.1.0` 等可变 tag，确保 `S3: Workflow` 严格通过）；所有 `macos-26` 编译作业先执行 Git 提交 `mtime` 还原脚本再恢复 `.build` 缓存。

### 3.2 12 槽位职责、命令与去重边界表

| 槽位 | 作业 ID 与显示名 | Runner | 执行命令与严格约束 | 本地 Hook 阶段 |
| --- | --- | --- | --- | --- |
| **S1** | `s1-typecheck`<br>`S1: Types` | `macos-26` | `swift build --build-tests -Xswiftc -warnings-as-errors`（覆盖全部生产与测试 Target 的 Swift 6 严格并发零警告编译诊断，不产出发布归档） | `pre-commit` |
| **S2** | `s2-lint`<br>`S2: Lint` | `macos-26` | 缓存并 SHA256 校验官方 `SwiftLint 0.65.1`，执行 `swiftlint lint --strict`（0 error、0 warning） | `pre-commit` |
| **S3** | `s3-workflow-lint`<br>`S3: Workflow` | `ubuntu-latest` | `nocoo/base-ci/.github/actions/lint-workflows@88a1b548af2b2243e4e5a6b0e9f083868a2f746f`（`actionlint` + 外部 Action 强制 40 位 SHA 校验） | `pre-commit` |
| **G1** | `g1-secret-scan`<br>`G1: Secrets` | `ubuntu-latest` | `fetch-depth: 1` + `nocoo/base-ci/.github/actions/scan-secrets@88a1b548af2b2243e4e5a6b0e9f083868a2f746f`（`gitleaks --redact`） | `pre-commit` (staged)<br>`pre-push` (tree) |
| **G2** | `g2-dependency-vulnerabilities`<br>`G2: Dependencies` | `ubuntu-latest` | 固定 `if: false`（零第三方依赖无锁文件，显式登记入 Z1 `skipped-jobs`；若未来引入任何锁文件须同步移除跳过并接入 `scan-dependencies`） | `N/A` |
| **B1** | `b1-build`<br>`B1: Build` | `macos-26` | 唯一生产发布构建源：`swift build -c release -Xswiftc -Osize -Xlinker -dead_strip`，`strip` 裁剪 `QuillApp` 与 `quill`，校验 `QuillApp < 20,000,000 B`，**打包为保留 Unix `+x` 权限位的 `b1-release-bins.tar` 与 `SHA256SUMS`** 并上传 `b1-release-bins` Artifact | `pre-push` |
| **L1** | `l1-unit-tests`<br>`L1: Unit` | `macos-26` | `QUILL_TEST_MODE=1 swift test --enable-code-coverage --filter QuillCoreTests` + `bash scripts/check-coverage.sh`（严禁保留任何 hook 自检探针作业） | `pre-commit` |
| **L2** | `l2-runtime`<br>`L2: Runtime` | `ubuntu-latest` | 固定 `if: false` → `skipped`（非 Cloudflare Worker 项目，显式登记入 Z1 `skipped-jobs`） | `N/A` |
| **L3** | `l3-integration`<br>`L3: Integration` | `macos-26` | `QUILL_TEST_MODE=1 swift test --filter QuillIntegrationTests`：测试 `QuillPlatform` 真实 `flock` 并发读写、Ephemeral 无落盘缓存及按里程碑演进的本地 `127.0.0.1` 随机端口 Mock Larky/Magpie 契约 | `pre-push` |
| **L4** | `l4-e2e`<br>`L4: E2E` | `macos-26` | `needs: [b1-build]`，`download-artifact` 解包 `b1-release-bins.tar` 并核验 `SHA256SUMS`，**直接运行独立黑盒脚本 `QUILL_TEST_MODE=1 bash scripts/test-e2e.sh "${PWD}/b1-bins/quill"`（绝不调用 `swift test` 或 `swift build`，确保 100% 零重编且仅消费 B1 真实二进制）**，覆盖当前里程碑已交付 CLI 旅程与退出码 `0–5` | `pre-push` |
| **P1** | `p1-package-check`<br>`P1: Package` | `macos-26` | `needs: [b1-build]`，`download-artifact` 解包并校验同一份 `b1-release-bins.tar`，运行 `bash scripts/build.sh --prebuilt-dir "${PWD}/b1-bins" --no-sign`，对组装后的 `Quill.app/Contents/Info.plist` 执行 `plutil -lint` 与 `PlistBuddy` 强断言（**必含非空 `NSMicrophoneUsageDescription`、`CFBundleIdentifier == com.nocoo.quill`、`CFBundleExecutable == QuillApp`、`LSMinimumSystemVersion == 14.0`**）、校验双二进制 `lipo -archs == arm64`、整包 `< 20,000,000 B` 及 `Quill.app/Contents/MacOS/quill --version` 冒烟 | `pre-push` |
| **Z1** | `z1-gate`<br>`Z1: Gate` | `ubuntu-latest` | `if: always()`，`needs` 上游全部 **11** 个槽位，**零 `actions/checkout`**，调用 `nocoo/base-ci/.github/actions/z1-gate@88a1b548af2b2243e4e5a6b0e9f083868a2f746f` 核验 **9 个必需槽位**（`S1`/`S2`/`S3`/`G1`/`B1`/`L1`/`L3`/`L4`/`P1`）全部 `success` 且 `tested-sha == github.sha`，以及 **2 个跳过槽位**（`G2`/`L2`）预期 `skipped`（`9 + 2 + Z1 = 12` 槽位） | 退出码汇总 |

### 3.3 `L1` 覆盖率分母锁死与反膨胀红线（`scripts/check-coverage.sh`）

针对 Swift `llvm-cov` JSON 报告（`swift test --show-codecov-path`），按逐文件 `covered / count` 求和（绝不取文件百分比算术平均；报告缺失、分母为 0 或测试数为 0 立即失败），强制校验：
- **行覆盖率（`lines`）`>= 90%`**
- **函数覆盖率（`functions`）`>= 90%`**
- **区域覆盖率（`regions`）`>= 85%`**（注：Swift 前端在 LLVM 中不导出 C 风格 `branches` 计数，此处如实将 `llvm-cov` `regions` 作为控制流分支代理指标；同时 **`ObjCAudioExceptionBridge` 纳入覆盖率分母**，通过 `L1` 显式注入抛出 `NSException` 的单测覆盖 `@try/@catch` 双路径！）

**逐文件锁死显式排除清单（禁止整目录藏匿业务逻辑）**：
- `QuillCore` 与 **`QuillPlatform` 全部纳入覆盖率分母**（任何网络重定向判定、凭证隔离、锁内无痕清理都必须在分母内受测，禁止挪入 `QuillApp` 逃避覆盖率）；
- 仅允许排除：`Sources/QuillApp/**`（纯 AppKit/SwiftUI 窗口宿主与硬件薄桥接，且其中的状态决策必须委托给 `QuillCore`）、`Sources/QuillCLI/main.swift`（`<= 15` 行入口，由 `L4` 覆盖）、`Sources/QuillCore/CLI/EmbeddedSkillManual.swift`（纯静态手册文本）、`Tests/**` 与 `.build/**`。

### 3.4 无 Xcode `.app` 组装与三档明确签名 Profile（`scripts/build.sh`）

1. **图标与主包 `Info.plist` 组装**：`swift scripts/make-icon.swift` 直接写出无重复槽位 `AppIcon.icns`（`128–1024 px` JPEG 2000 保留透明通道，`16–64 px` PNG）；将 `Sources/QuillApp/Resources/Info.plist` 拷入 `Quill.app/Contents/Info.plist`（非 SwiftPM 子 `.bundle`），注入 `QuillVersion` 版本号并强制校验非空 `NSMicrophoneUsageDescription`（缺失该键会导致 GUI 首次调用 `requestAccess(for: .audio)` 被 macOS TCC 直接终止进程）。
2. **内外双层有序签名**：先签内层 `Contents/MacOS/quill`（`com.nocoo.quill.cli`），再带 `QuillApp.entitlements` 签外层 `Quill.app`（`com.nocoo.quill`），最后执行 `codesign --verify --deep --strict` 与 `codesign -dv --entitlements -` 核验。
3. **三档严格区分的签名 Profile**：
   - **Profile A · 本机日常开发（保护 TCC 权限稳定）**：显式锁定 Team ID（`93WWLTN9XU`）与 `Apple Development` 身份及固定安装路径（如 `~/Applications/Quill.app`），若匹配到多个歧义身份且未通过 `QUILL_SIGN_IDENTITY` 指定则报错退出（绝不随机取第一个或静默退回 `-` ad-hoc）；
   - **Profile B · CI 门禁构建（`--no-sign`）**：CI `P1` 显式传 `--no-sign`，零私钥/零 Keychain 接触，仅验证包结构、plist 契约、体积与 CLI 二进制冒烟（不将 `--no-sign` 包冒充为 GUI TCC 或公证发行证据）；
   - **Profile C · 对外公开发行（`Developer ID Application` + 公证）**：仅在哥明确授权发版时使用 `Developer ID Application` + `--timestamp` 签名 → 打包 DMG/ZIP → `xcrun notarytool submit --wait` → `xcrun stapler staple` → `spctl --assess --type execute` 验签。

---

## 4. TDD 开发纪律与四大产品关键里程碑（M1 → M4）

区别于传统「先写完所有后端协议最后套 UI」的瀑布拆法，Quill 采用**纵向可交付产品切片（Vertical Product Slices）**：从 **M1** 起每一个里程碑均交付一个可真机启动、体验闭环且通过 `base-ci` `S1`–`Z1` 全量质量门禁的 `Quill.app`。

### 4.1 TDD 红-绿-重构铁律

所有功能模块必须严格按以下微循环推进提交：
1. **Red（先写失败测试）**：在 `Tests/QuillCoreTests`（或 `QuillIntegrationTests`）中先编写协议契约与正常/边界/异常断言；
2. **Green（最小生产实现）**：在 `Sources/QuillCore` 编写刚好令测试全部转绿的精简实现，不做投机性抽象；
3. **Refactor & Gate（重构与门禁原子提交）**：跑通本地 `pre-commit`（`G1 + S1 + S2 + S3 + L1 >= 90/85`），显式 `git add` 具体文件后进行全小写 `<= 50` 字符的 Conventional Commit。

### 4.2 四大产品关键里程碑详解与验收标准

---

#### Milestone 1（M1）：零云端满血灵动岛真机闭环（纯演示引擎 · 权限与光标注入 · 体积/功耗一次达标）

> **产品目标**：不含任何真实 Larky / LLM 网络调用，使用纯本地演示数据，但**完整跑通启动 `Quill.app`、系统权限引导、全局快捷键触发、120Hz 灵动岛顶级动效展示、松键将固定演示话语无感插入当前任意应用光标**的全流程，并在首期一次性卡死资源占用、二进制体积与 `base-ci` 12 槽位门禁。

- **TDD 先行规划测试（Red → Green，开发期逐项实现验收）**：
  1. `ObjCAudioExceptionBridgeTests` & `AudioRingBufferTests`：实测捕获故意抛出的 ObjC `NSException`；**暂停消费者、入队带唯一标记的尾帧、调用 `finishCapture()` 再恢复消费者，断言最终输出包含该尾标记且仅一次；同序列改调 `abortCapture()`（`Esc`）断言零冲刷零提交**；满环压入新帧断言丢新帧计数递增且消费者既有未读槽位零混帧污染；
  2. `QuillPathsTests` & `FileLockAndAtomicStoreTests`：`QUILL_TEST_MODE=1` 沙箱隔离、`quill.lock` 并发写不丢数据、损坏 JSON 自愈；
  3. `PermissionsStateMachineTests` & `ShortcutSessionControllerTests`：五维能力建模（含 HID->Session Tap 降级、拒绝权限仍可菜单手动触发）、Hold/双击免提/`HoldPendingChord(120ms)` 零联网组合键判定窗口/联网听写后禁止中途升级命令态/`Esc` 全真值表；
  4. `NotchGeometryResolverTests` & `SpeechSpectrumAnalyzerTests`：`screens[0]` 原点坐标翻转、7 频段 `vDSP` 频谱倾斜与 `400ms` 死麦零信号检测；
  5. `DemoMockEngineTests` & `TextInsertionEngineTests`：
     - **纯值 `validateUTF16Range` 边界与防崩溃拒绝测试**：覆盖负起点/负长度、`kCFNotFound (-1)`、`Int.max` 加法溢出边界、`location + length > count` 越界、拆分 Emoji UTF-16 代理对以及原始 `[UInt16]` 单元不相等，断言**零崩溃且通道 A 与通道 B 均不启动（零写入）**；
     - **授权先于能力选择反例**：同窗口原生输入框内等待期间换选区/改文本（`targetSnapshotDrifted`）、无非空元素身份（拒绝 `nil == nil`），断言全部阻断在 `.denied` 终态（绝不落入通道 B 发 `V`）；
     - **`beforePasteKeyDown` 最终窗口反例**：以 `FakeInsertionBackend` 在 `beforePasteKeyDown` 前切同窗另一字段、同字段换选区、打开安全输入态及触发 `Esc`，断言不发 `V`、不改任一文档（若钩子置于已投递 `Command-down` 之后取消，断言仅发出配对 `Command-up` 收尾）；
     - **剪贴板实时所有权反例**：验证 `A -> T1 -> 用户复制 B -> 500ms 内 T2` 最终剪贴板严格为 **`B`**；验证 `写入 T1 -> 25ms 内用户复制 B -> 投递点` 断言**零粘贴投递且剪贴板保持 `B`**。
- **里程碑能力隔离与 CI 范围（绝不透支 M2/M3 命令）**：
  - M1 Composition Root **不挂载任何云端网络 Transport**（使用 `RejectingNetworkTransportSpy` 断言 M1 全流程网络请求次数严格为 `0`）；
  - M1 `L3` 验证本地存储锁与无痕清理；M1 `L4`（`scripts/test-e2e.sh`）针对 `B1` `quill` 二进制验证 `--version`、`--skill`、`demo --json`、`config` 与 `doctor --strict`（含退出码 `0`、`1`、`4`、`5`）；
  - M1 真机放行：在已签名的 `Quill.app`（非 CLI 冒烟）上验证首次麦克风（`NSMicrophoneUsageDescription` 生效不崩）与辅助功能授权引导、切焦零误写、520×168 静态画布 120Hz 展开与单调吸入无抖动，实测稳态 `phys_footprint < 25 MB`、60s 空闲 CPU `< 0.1%`、`QuillApp < 20 MB`。

---

#### Milestone 2（M2）：接入 Larky `MAI-Transcribe-2-RT` 实时流式识别上屏

> **产品目标**：以真实云端 **`MAI-Transcribe-2-RT`（`mai-transcribe-2-streaming`）WebSocket 流式引擎**替换 M1 演示源——按住快捷键开口说话时，灵动岛实时跳出正在识别的真实文字；松开快捷键完成排空后立即将识别文本插入当前光标。

- **TDD 先行测试（Red → Green）**：
  1. `LarkyEndpointResolverTests` & `LarkyCredentialChainTests`：双 `/mai/mai/v1/realtime?intent=transcription` 路径归一化、反 SSRF 校验、Keychain → 环境变量 → `~/.config/larky/keys/quill.env` 解析与密钥掩码；
  2. `AudioDownmixerTests` & `LinearPCMResamplerTests`：多声道下混、`48kHz`/`44.1kHz` → `16kHz Int16LE` 跨帧连续相位重采样；
  3. `MaiRealtimeStreamClientTests`：早期未就绪音频帧预缓冲（防吞首字）、四态 `RealtimeItemPhase` 隔离、**按响应身份（`item_id` / `clientEventID`）出队前验重幂等结算（防两张在途票据 `[T1, T2]` 下 `T1` 重复结算事件误弹 `T2`，并对无唯一归属的错误保留未决态不宣告 `.complete`）**、词边界安全 `dedupeHypothesis`、`15s` 连续语音强制分段及 `403 ip_not_allowed` 结构化错误提取；
  4. `TextNormalizerTests`（L0 基础层）：`normalizeCjkSpacing` 中英排版空白规范化与静音判空短路；
  5. `QuillIntegrationTests`（`L3`）：启动本地回环真实 WebSocket Mock Larky 服务器，验证建连、流式分片推送、实时字幕流与异常断连恢复。
- **工程与界面实现**：
  - 实现 `EphemeralNetworkAdapter` WebSocket 通道，接入 `DictationSessionCoordinator` 驱动灵动岛实时草稿托盘（已确认 `deltas` 亮白 + 假设尾部 `intermediate` 半透明）；
  - 设置页上线「Larky 网关配置」与「测试连接」按钮（展示实时握手延迟与双栈 IPv6 白名单诊断提示），同步上线 `quill probe` 与 `quill doctor` CLI。
- **M2 验收标准（Exit Criteria）**：
  1. **严格单通道隔离**：M2 Composition Root 仅启用 `MAI-2-RT` WebSocket（断言 Batch 2.5 与 LLM 调用次数恒为 `0`，断网不暗走 Batch）；
  2. **四态票据账本、重复响应幂等与分段/票据失败完整性闭环**：虚拟时钟验证 ① `< 900ms` 握手前松键与 `finishCapture()` SPSC 尾帧 + `< 40ms` 重采样尾片不丢尾字；② **两张在途票据 `[T1, T2]` 下重复投递同一 `T1` 结算事件，断言 `T2` 仍保持 `pending` 绝不提前 `.complete`，直至收到 `T2` 独立确认及其 `item` 终态后才完整收口**；③ **三组即时排空对照验证：「正常主段 `.completedText` + 已完成空辅助段 `.completedEmpty`（或已关联 `input_audio_buffer_commit_empty`）」即时 `0ms` `.complete`；而「`completedText + failed`（已有 `item` 失败）」以及「`T1 completedText + T2 已关联非空提交错误（无 item_id）`」均在票据结清后不等 deadline 即刻结束排空，但严格降级返回 `.partial`（普通听写提示并保留标明 `partial` 的 `T1`；M4 命令态在无独立完整 `MAI-2.5` 备份时 LLM 改写请求数 = `0`、文档写入数 = `0`）**；④ 到达 `2,000ms` 截止时间时「已确认 `delta` + 未确认 `intermediate` + 缺 `.completed`」按音频顺序仅挽救已完成段与确认 `delta` 并标 `.partial`；热连接松键排空 **P50 `< 500 ms`**；
  3. `L3` 回环 WS 桩与 `L4` `quill probe`（退出码 `0`/`2`/`3`）全绿。

---

#### Milestone 3（M3）：`MAI-Transcribe-2.5` 双擎协同（Streaming + Batch）与快速 LLM 纠错整理

> **产品目标**：支持可选启用 **`MAI-Transcribe-2.5` 批处理快转**（单跑 `2.5` 或 `RT + 2.5` 双擎并发协同，注入万级专有热词），并在识别完成后可选引入**本机 Magpie 快速 LLM（`group/coding`）** 消除口糊、同音错字与口头自我纠正后再插入光标。

- **TDD 先行测试（Red → Green）**：
  1. `PCMBufferAccumulatorTests` & `WAVEncoderTests`：内存零拷贝前置 44 字节确定性 RIFF/WAVE 头字节级校验（拒绝 `0xFFFFFFFF` 流式假头）；
  2. `MaiFastBatchClientTests`：Multipart 组装、省略 `locales` 激活 65 语种中英混说、禁用 `maxSpeakers`、`phraseList.phrases` 万词热词注入与禁 3xx 重定向；
  3. `DualEngineCoordinatorTests`：`rtOnly`、`batchOnly`、`hybrid (Streaming + Batch)` 三种模式编排——验证 `hybrid` 下预算窗口内优先采纳 `2.5` 高精稿、`2.5` 超时/5xx 时 **0ms 无缝回退** RT 完整定稿、RT 仅产出 `.partial` 时不提前截断 `2.5`（放宽至 `10s` 等 `2.5` 完整 WAV 拯救整句，仅双败时听写态诚实保留 `.partial`）、RT 断连时由 `2.5` 内存 WAV 独立兜底；
  4. `FastLLMPolisherTests` & `OutputSafetyGuardTests`：本机 Magpie `http://127.0.0.1:3425/v1`（`group/coding`，`reasoning: {"effort": "low"}`）静态前缀请求组装、口糊与自我纠正清洗、HTTP 200 内嵌 error 检查、**防指令执行字数膨胀/套话拦截**、Magpie 未启动/超时 **0ms 回退 ASR 原稿**；
  5. `QuillE2ETests`（`L4`）：驱动 `B1` 编译出的 `quill` 二进制完成 `transcribe <wav>` 与 `polish <text>` 端到端检验。
- **工程与界面实现**：
  - 设置页与菜单栏上线识别模式切换（`双擎协同 RT + 2.5` / `仅实时 RT` / `仅批处理 2.5`）、快速 LLM 开关/端点配置、「热词与替换词典」页签与环形「历史记录」页签。
- **M3 验收标准（Exit Criteria）**：
  1. 前置静音门控验证静音误触零上传；脚本化双时钟穷举 `hybrid` 两路先后成功/空串/报错/超时排列，证明 `ResultCommitter` **任意时序最多提交一次且不丢可用稿**；5 分钟极限录音峰值 `phys_footprint < 45 MB`；
  2. 验证防吞字护栏（长有效语音遇意外 `EMPTY` 回退原稿）、全长度膨胀拦截、XML 转义与 `L4` `quill transcribe` / `quill polish` 全绿。

---

#### Milestone 4（M4）：选中文字上下文捕获与语音指令改写/翻译（Context Selection & Voice Command）

> **产品目标**：深度接入辅助功能选区提取能力，在**按下快捷键启动语音的瞬间自动获取用户当前选中的文字**并作为 LLM 上下文，实现「划选一段文字 → 按快捷键说『帮我翻译这段话』/『润色语气』/『总结要点』→ 生成结果直接原地替换原选中文字」。

- **TDD 先行测试（Red → Green）**：
  1. `SelectedTextExtractorTests`：
     - 覆盖 `none`（AX 明确零长选区，绝不探测）、共用 `validateUTF16Range` 四重证明 `verifiedEditable`（纯值测试负值、`kCFNotFound`、溢出边界、越界、拆分代理对及原始 `[UInt16]` 不相等时**零崩溃且两个写通道均不启动**）、`verifiedReadOnly`（只读网页选区只译入剪贴板不发 `⌘V`）；
     - **真实按键序列与 `.unsupportedByAX` 全程零请求/零剪贴板读取测试**：在假剪贴板写入合成私密哨兵文本且目标为 `.unsupportedByAX`（或 `.none`）时，喂入真实两步顺序 `flagsChanged`（如先按 `Fn`、让排队的异步 transport 动作运行、再按 `⌃` 完成共享前缀指令键，以及直接触发默认 `⌃ + ⌥ + Space` 指令键），**从第一次物理按键起全程计数断言：WS 建连数 = `0`、模型调用数 = `0`、剪贴板读取数 = `0`、文档写入数 = `0`**（且听写一旦超过 `120ms` 已联网启动，再按 `⌃` 绝不升级为命令态）；仅在显式触发独立菜单「剪贴板语音指令」并确认 `(快照, 目的端)` 后才发送该绑定快照，且结果**零自动写文档**；
     - 安全禁区与超限前置拒止断言：`SecurityGate` 锁定时零读取；`7,999` / `8,000` / `8,001` 字及组合 Emoji 边界测试，断言 `> 8,000` 字（或 `> 16,000` UTF-16 / `> 32 KB`）时**零模型调用、零文档写入**（绝不截断后覆盖原文）；
  2. `IntentModeResolverTests` & `CommandTransformationTests`：
     - 无选区按普通主快捷键说 `"帮我翻译这段话"` 恒输出字面句子（零剪贴板读取）；
     - **命令态失败、截断指令与无 AX 写保证全路径零误写断言**：**ASR 产出 `.partial` 不完整语音指令**、LLM 禁用、远端未授权上下文、200 内嵌 error、网络失败、空输出、超时（`4,999ms`/`5,000ms`）或等待中焦点/选区漂移，100% 归入 `.commandAbortedNoWrite`（零文档写入）；当通道 A AX 原地写入返回 `.notInserted` / `.unverified` 时，**严禁退回全局 `⌘V`**，仅交付剪贴板与预览卡片。
- **工程与界面实现**：
  - 落地 `SelectedTextExtractor` 与写前选区一致性二次重验；灵动岛上线 `✦ 已选 N 字 · 语音指令` / `✦ 已选 N 字 · 译后复制` 上下文胶囊；设置页补充非回环远端 LLM 上下文授权开关与 `package-dmg.sh`。
- **M4 验收标准（Exit Criteria）**：
  1. 可编辑 AX 控件（备忘录/原生编辑器/开启 AX 的输入框）选区原地翻译替换准确，选区漂移或切换窗口收到**零写入**；只读网页（Safari）划选翻译自动进剪贴板不误触页面；无 AX 自绘编辑器零整行误删；
  2. 全仓 `S1`–`Z1`（9 required + 2 skipped + Z1）全部通过，`< 20 MB` 二进制、`< 25 MB` 稳态内存与 `< 0.1%` 空闲 CPU 保持不退化。
