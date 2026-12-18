# 06 · 无 Xcode 工程结构、`base-ci` 质量槽位与 TDD 路线图

> 状态：`v0.1-draft`（2026-12-19，对齐 `system1-quality` 与 `nocoo/base-ci v2026.26` `@88a1b548af2b2243e4e5a6b0e9f083868a2f746f`）

---

## 1. 无 Xcode 纯 SwiftPM 工程布局（`Package.swift`）

全仓**不创建 `.xcodeproj`、不使用 `XcodeGen` (`project.yml`)、不调用 `xcodebuild`、不引入 `package.json` / Husky**。采用单仓库多 Target 的纯 Swift Package Manager 架构（`swift-tools-version: 6.0`，`platforms: [.macOS(.v14)]`，**零第三方 SwiftPM 依赖**）：

```text
quill/
├── Package.swift                      # 定义 4 个生产 Target + 3 个分层测试 Target
├── AGENTS.md                          # 仓库级工程约束、质量命令与测试隔离红线
├── Retrospective.md                   # 踩坑与事故复盘台账
├── .swiftlint.yml                     # strict 零警告静态检查规则
├── .gitleaks.toml                     # G1 密钥扫描规则
├── .githooks/
│   ├── pre-commit                     # 转发 scripts/pre-commit.sh
│   └── pre-push                       # 转发 scripts/pre-push.sh
├── .github/workflows/
│   ├── pipeline.yml                   # 唯一工作流入口 (PR 并发自取消 + 调用 quality-slots)
│   └── quality-slots.yml              # S1..Z1 标准 12 槽位编排 (base-ci v2026.26)
├── docs/                              # 本系列编号架构与 TDD 指导文档 (01..06 + README.md)
├── Sources/
│   ├── ObjCAudioExceptionBridge/      # C/ObjC 薄桥接：捕获 AVAudioEngine 热切换 NSException
│   │   ├── include/ObjCAudioExceptionBridge.h
│   │   └── ObjCAudioExceptionBridge.m
│   ├── QuillCore/                     # 核心库 (纯 Foundation/Darwin/CoreGraphics, >=90% 覆盖率分母)
│   │   ├── Models/
│   │   │   ├── QuillVersion.swift             # 单一版本号事实源
│   │   │   ├── QuillConfig.swift              # 配置、双擎模式、快捷键模型
│   │   │   ├── TranscriptModels.swift         # 流式 delta/intermediate/final 与历史条目模型
│   │   │   └── ScreenGeometryModels.swift     # 刘海与屏幕纯值几何描述符
│   │   ├── Gateway/
│   │   │   ├── LarkyEndpointResolver.swift    # URL 归一化、双 /mai 路由拼接、反 SSRF 与掩码
│   │   │   ├── LarkyCredentialChain.swift     # Keychain -> Env -> ~/.config/larky/keys/quill.env
│   │   │   ├── MaiRealtimeStreamClient.swift  # MAI-2-RT WS 状态机、多 item_id 隔离与 EOS Drain
│   │   │   ├── MaiFastBatchClient.swift       # MAI-2.5 Multipart WAV 上传与避坑参数契约
│   │   │   └── DualEngineCoordinator.swift    # hybrid / rtOnly / batchOnly 并发竞速与容灾兜底
│   │   ├── PostProcessing/
│   │   │   ├── TextNormalizer.swift           # L0 中英间距规范化、口癖剥离、静音判空与词典替换
│   │   │   ├── IntentModeResolver.swift       # M4 无选区字面听写 vs 有选区语音指令/翻译路由决策
│   │   │   ├── FastLLMPolisher.swift          # L1 本机 Magpie group/coding 纠错与选区指令改写引擎
│   │   │   └── OutputSafetyGuard.swift        # 听写态防指令执行膨胀拦截 vs 指令态套话剥离双模护栏
│   │   ├── Audio/
│   │   │   ├── AudioDownmixer.swift           # 多声道安全折叠为单声道 Float32
│   │   │   ├── LinearPCMResampler.swift       # 任意采样率 -> 16kHz Int16LE 连续相位重采样
│   │   │   ├── PCMBufferAccumulator.swift     # 内存音频缓冲与静音 RMS 分段器
│   │   │   ├── WAVEncoder.swift               # 零拷贝 44 字节确定性 RIFF/WAVE 内存封装
│   │   │   └── AcousticEnvelopeMeter.swift    # 非对称起释音平滑与多柱频段包络计算
│   │   ├── Session/
│   │   │   ├── PermissionsStateMachine.swift  # M1 麦克风与辅助功能权限零盲弹引导与后台对账状态机
│   │   │   ├── DemoMockEngine.swift           # M1 纯本地演示流式字幕节拍器与固定短语输出引擎
│   │   │   ├── ShortcutSessionController.swift# Hold / Toggle / 双击锁定 / Command / Esc 状态机
│   │   │   ├── SelectedTextExtractor.swift    # M4 双通道选区提取决策 (AXSelectedText + 瞬态 ⌘C 回退)
│   │   │   ├── TextInsertionEngine.swift      # AX 直写 UTF-16 回读校验 + 剪贴板回退状态机
│   │   │   ├── NotchGeometryResolver.swift    # 刘海双翼与无刘海胶囊目标 Frame 纯函数解算
│   │   │   └── DictationSessionCoordinator.swift # 串联全生命周期的主协调器与 ViewModel 状态源
│   │   ├── Storage/
│   │   │   ├── QuillPaths.swift               # --config-dir / QUILL_CONFIG_DIR 沙箱路径解析
│   │   │   ├── AtomicJSONStore.swift          # flock + 写临时文件原子重命名 + 损坏自愈备份
│   │   │   └── VocabularyAndHistoryStore.swift# 万词热词表、替换词典与环形历史管理
│   │   └── CLI/
│   │       ├── CLICommandParser.swift         # 命令行参数解析与路由 (纳入 L1 单测)
│   │       ├── CLIRunner.swift                # doctor / probe / transcribe / polish / config 执行器
│   │       └── EmbeddedSkillManual.swift      # quill --skill 静态嵌入文档 (覆盖率显式排除)
│   ├── QuillApp/                      # macOS 原生薄壳 (executable: QuillApp, 覆盖率显式排除)
│   │   ├── QuillAppMain.swift                 # 15 行手写 NSApplication (.accessory) 入口
│   │   ├── AppDelegate.swift                  # 菜单栏 NSStatusItem 与按需窗口生命周期托管
│   │   ├── Adapters/
│   │   │   ├── PermissionsAdapter.swift       # M1 AVCaptureDevice + AXIsProcessTrusted 系统权限桥接
│   │   │   ├── AVAudioCaptureAdapter.swift    # 即用即毁 AVAudioEngine + 系统外放静音保护
│   │   │   ├── CGEventTapAdapter.swift        # 按需 HID/Session EventTap + 超时自愈
│   │   │   ├── AXPasteboardAdapter.swift      # AX 选区读取/直写 + 瞬态 ⌘C/⌘V + SecureInput 探测
│   │   │   ├── URLSessionNetworkAdapter.swift # 禁重定向 HTTP + WebSocketTask 生产实现
│   │   │   └── KeychainSecretStore.swift      # 限定 com.nocoo.quill 的 SecItem 封装
│   │   ├── Island/
│   │   │   ├── NotchIslandPanel.swift         # .nonactivatingPanel 全屏穿透宿主
│   │   │   ├── NotchIslandController.swift    # 五态弹簧驱动与收起 contentView=nil 彻底销毁
│   │   │   ├── NotchIslandShape.swift         # 顶部外翻凹圆弧耳 + 底部连续超椭圆矢量轮廓
│   │   │   └── NotchIslandView.swift          # 120Hz Canvas 流体声波、流式草稿托盘与极光边
│   │   └── Settings/
│   │       ├── SettingsWindowController.swift # 按需创建、关闭即置 nil 释放视图树
│   │       └── SettingsRootView.swift         # 四页签偏好设置 SwiftUI 声明式视图
│   └── QuillCLI/                      # 伴生 CLI 极薄入口 (executable: quill)
│       └── main.swift                         # 仅调用 QuillCore.CLIRunner 并以 exitCode 退出
│   └── QuillApp/Resources/
│       ├── Info.plist                         # CFBundleExecutable=QuillApp, LSUIElement=true
│       └── QuillApp.entitlements              # app-sandbox=false, audio-input=true (Hardened Runtime)
├── Tests/
│   ├── QuillCoreTests/                # L1 单元测试 (全内存 Mock, 零网络/零音频硬件/零 TCC)
│   ├── QuillIntegrationTests/         # L3 集成测试 (真实本地回环 HTTP+WS Mock Larky 桩 + 文件锁)
│   └── QuillE2ETests/                 # L4 端到端测试 (黑盒驱动 B1 编译出的 quill 二进制)
└── scripts/
    ├── setup-hooks.sh                 # 配置 core.hooksPath=.githooks
    ├── pre-commit.sh                  # G1 暂存扫描 + Git index 快照内 S1/S2/S3/L1(90/85)
    ├── pre-push.sh                    # 目标 OID 快照内 G1 + B1 + L3 + L4 + P1
    ├── check-coverage.sh              # 解析 llvm-cov JSON 强校验 lines>=90%, functions>=90%, regions>=85%
    ├── make-icon.swift                # CoreGraphics 纯代码矢量生成 AppIcon.icns 与菜单栏模板图标
    ├── build.sh                       # 组装 Quill.app (--prebuilt-dir 复用 B1, -Osize, 内外双层签名)
    └── package-dmg.sh                 # 打包发布 DMG 与 SHA256 校验和
```

---

## 2. 全量 Protocol DI 测试边界（支撑 100% 无头确定性单测）

`QuillCore` 严禁直接触碰麦克风硬件、系统全局剪贴板、系统 Keychain、真实外网或 `Thread.sleep`。所有外部边界均通过 `Sendable` 协议注入：

| 协议名称 | 生产适配器（`QuillApp` / 系统层） | 测试替身（`QuillCoreTests` / `QuillIntegrationTests`） |
| --- | --- | --- |
| `AudioCaptureProviding` | `AVAudioCaptureAdapter` + `ObjCAudioExceptionBridge` | `SyntheticAudioFeeder`：按帧喂入 48kHz/16kHz 正弦波、静音帧，模拟录音中途设备采样率跳变与启动抛错 |
| `SystemAudioDucking` | `CoreAudioOutputMuter` | `SpyAudioDucker`：断言按下静音、松键/取消/异常全路径 100% 恢复原音量 |
| `RealtimeWebSocketClient` | `URLSessionWebSocketAdapter` | `ScriptedRealtimeSocket`（L1 内存帧序列注入） / 本地回环真实 WS Server（L3） |
| `HTTPTransport` | `NoRedirectURLSessionTransport` | `MockHTTPTransport`（模拟 2.5 JSON、400 参数错误、403 `route_forbidden`、HTTP 200 内嵌 error、302 拒跳与超时） / 本地回环 HTTP Server（L3） |
| `PermissionsProviding` | `PermissionsAdapter` | `MockPermissionsProvider`：模拟未授权 -> 用户点击引导 -> 后台对账自动切换为已授权并挂载热键 |
| `TextInsertionBackend` | `AXPasteboardAdapter` | `FakeInsertionBackend`：模拟原生控件 AX 选区直读/回读直写、Electron 无 AX 选区触发瞬态 `⌘C` 探测并恢复剪贴板、`SecureInput` 密码框拦截及 `500ms` 内用户穿插 `⌘C` |
| `ScreenGeometryProviding` | `NSScreenGeometryAdapter` | 注入 14"/16" 刘海屏（含 `auxiliaryTopLeft/Right`）与 27" 4K 外接无刘海屏双屏切换 Fixture |
| `SecretStoring` | `KeychainSecretStore` (`com.nocoo.quill`) | `InMemorySecretStore`（零 Keychain 弹窗） |
| `ClockProviding` | `ContinuousClock` | `ManualTestClock`：零等待瞬时推进 `280ms` 双击窗口、`350ms` EOS Drain、`500ms` 剪贴板恢复与 `1.5s` LLM 超时 |

---

## 3. `nocoo/base-ci` 12 质量槽位完整映射规范

严格遵循 `system1-quality` **不跨槽位重复执行**原则与 `nocoo/base-ci` **`v2026.26`**（`@88a1b548af2b2243e4e5a6b0e9f083868a2f746f`）标准：

### 3.1 工作流拓扑（`pipeline.yml` + `quality-slots.yml`）

- **`.github/workflows/pipeline.yml`**：唯一入口（`name: Pipeline`），监听 `push (main)`、`pull_request`、`workflow_dispatch`，配置 PR 并发自取消（`cancel-in-progress: ${{ github.event_name == 'pull_request' }}`），仅包含 `quality` 作业调用 `./.github/workflows/quality-slots.yml`（纯本地 macOS 工具无自动线上 CD 部署）。
- **`.github/workflows/quality-slots.yml`**：按 `S1` → `Z1` 单调递增顺序声明全部 12 个槽位；所有 `macos-26` 编译作业先执行 Git 提交 `mtime` 还原脚本再挂载 `actions/cache@v6.1.0` 缓存 `.build`，确保 SwiftPM 增量编译真正命中。

### 3.2 12 槽位职责、命令与去重边界表

| 槽位 | 作业 ID 与显示名 | Runner | 执行命令与严格约束 | 本地 Hook 阶段 |
| --- | --- | --- | --- | --- |
| **S1** | `s1-typecheck`<br>`S1: Types` | `macos-26` | `swift build -Xswiftc -warnings-as-errors`（开启 Swift 6 严格并发零警告类型检查） | `pre-commit` |
| **S2** | `s2-lint`<br>`S2: Lint` | `macos-26` | 缓存并 SHA256 校验官方 `SwiftLint 0.65.1`，执行 `swiftlint lint --strict`（0 error、0 warning） | `pre-commit` |
| **S3** | `s3-workflow-lint`<br>`S3: Workflow` | `ubuntu-latest` | `nocoo/base-ci/.github/actions/lint-workflows@88a1b548af2b2243e4e5a6b0e9f083868a2f746f`（`actionlint` + 外部 Action 强制 40 位 SHA 校验） | `pre-commit` |
| **G1** | `g1-secret-scan`<br>`G1: Secrets` | `ubuntu-latest` | `fetch-depth: 1` + `nocoo/base-ci/.github/actions/scan-secrets@88a1b548af2b2243e4e5a6b0e9f083868a2f746f`（`gitleaks --redact`） | `pre-commit` (staged)<br>`pre-push` (tree) |
| **G2** | `g2-dependency-vulnerabilities`<br>`G2: Dependencies` | `ubuntu-latest` | `if: ${{ vars.ENABLE_G2 == 'true' }}` → `skipped`（零第三方依赖，登记入 Z1 `skipped-jobs`） | `N/A` |
| **B1** | `b1-build`<br>`S1` 后并行<br>`B1: Build` | `macos-26` | `swift build -c release -Xswiftc -Osize -Xlinker -dead_strip`，提取 `QuillApp` 与 `quill` 至 `b1-bins/`，`strip -x` 裁剪符号并校验二进制体积 `< 2.5 MB`，上传 `b1-release-bins` Artifact | `pre-push` |
| **L1** | `l1-unit-tests`<br>`L1: Unit` | `macos-26` | `swift test --enable-code-coverage --filter QuillCoreTests` + `bash scripts/check-coverage.sh`（**严禁保留任何 hook 自检探针作业**） | `pre-commit` |
| **L2** | `l2-runtime`<br>`L2: Runtime` | `ubuntu-latest` | `if: ${{ vars.ENABLE_L2 == 'true' }}` → `skipped`（非 Cloudflare Worker 项目，登记入 Z1 `skipped-jobs`） | `N/A` |
| **L3** | `l3-integration`<br>`L3: Integration` | `macos-26` | `swift test --filter QuillIntegrationTests`：启动真实本地 `127.0.0.1` 随机端口 Mock Larky 服务器（含真实 HTTP Multipart 解析、WebSocket 双向流、302 拦截、`/models` 纠错与临时目录 `flock` 并发读写） | `pre-push` |
| **L4** | `l4-e2e`<br>`L4: E2E` | `macos-26` | `needs: [b1-build]`，`download-artifact` 获取 `b1-bins/quill`（**禁止重编**），运行 `QUILL_BIN="${PWD}/b1-bins/quill" swift test --filter QuillE2ETests`：驱动真实 CLI 二进制跑通 `--skill`、`config`、`vocab`、`probe` 与合成 WAV `transcribe` 完整用户旅程及退出码 `0–4` | `pre-push` |
| **P1** | `p1-package-check`<br>`P1: Package` | `macos-26` | `needs: [b1-build]`，`download-artifact` 获取 `b1-bins`，运行 `bash scripts/build.sh --prebuilt-dir "${PWD}/b1-bins" --no-sign`（**禁止重编**），校验 `Quill.app` 目录结构、`Info.plist` 字段、`.icns` 生成、总包体积 `< 4.0 MB` 及 `Quill.app/Contents/MacOS/quill --version` 启动冒烟 | `pre-push` |
| **Z1** | `z1-gate`<br>`Z1: Gate` | `ubuntu-latest` | `if: always()`，**零 `actions/checkout`**，调用 `nocoo/base-ci/.github/actions/z1-gate@88a1b548af2b2243e4e5a6b0e9f083868a2f746f` 核验全部 10 个必需槽位 `success` + 同一 `tested-sha`，以及 `G2`/`L2` 预期 `skipped` | 退出码汇总 |

### 3.3 `L1` 覆盖率门禁与反膨胀红线（`scripts/check-coverage.sh`）

针对 Swift `llvm-cov` JSON 报告（`swift test --show-codecov-path`），按 `system1-quality` **`90 / 85` 务实门槛**同时强制校验三项指标：
- **行覆盖率（`lines`）`>= 90%`**
- **函数覆盖率（`functions`）`>= 90%`**
- **区域/分支覆盖率（`regions`）`>= 85%`**

**显式排除清单（每项均写入脚本注释与 `AGENTS.md`）**：
1. `/Sources/QuillApp/`：薄 AppKit/SwiftUI 视图宿主与系统硬件胶水（由 `B1`/`P1` 编译打包及本机交互验收覆盖）；
2. `/Sources/QuillCLI/main.swift`：仅数行的进程入口（由 `L4: E2E` 子进程真实调用覆盖）；
3. `/Sources/QuillCore/CLI/EmbeddedSkillManual.swift`：纯静态编译期文档字符串常量；
4. `/Tests/` 与 `/.build/`：测试代码与构建产物。

**反膨胀红线**：严禁排除任何 `QuillCore` 业务文件凑数；严禁编写 `*-branches.swift` / `*CoverageTests.swift` 等无业务语义的刷数补丁测试。

### 3.4 无 Xcode `.app` 组装与三档签名规范（`scripts/build.sh`）

1. **矢量图标自动构建**：`swift scripts/make-icon.swift` 使用 `CoreGraphics` 现场绘制高精度 `AppIcon.iconset` 并由系统 `iconutil -c icns` 生成 `AppIcon.icns`，零外部设计软件或 Xcode Asset Catalog（`actool`）依赖。
2. **内外双层有序签名**：
   - 先单独签内嵌 CLI：`codesign --force --options runtime --identifier "com.nocoo.quill.cli" --sign "$ID" Quill.app/Contents/MacOS/quill`；
   - 再带 Entitlements 签外层应用包：`codesign --force --options runtime --identifier "com.nocoo.quill" --entitlements QuillApp.entitlements --sign "$ID" Quill.app`；
   - 最后执行 `codesign --verify --deep --strict Quill.app`。
3. **保护本地 TCC 权限的开发签名策略**：
   - 本地日常构建自动通过 `security find-identity -v -p codesigning` 按名称匹配本机 `Apple Development` 证书进行稳定签名（严禁硬编码证书 SHA，且在常规本地构建时不静默退回 `-` ad-hoc 签名，避免每次重编后 macOS 判定二进制身份变更而要求重新勾选「辅助功能」与「麦克风」权限）；
   - CI `P1` 显式传入 `--no-sign`，绝不触碰任何证书或 Keychain。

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

- **TDD 先行测试（Red → Green）**：
  1. `QuillPathsTests` & `AtomicJSONStoreTests`：沙箱路径隔离、`flock` 原子写盘与损坏 JSON 自愈；
  2. `PermissionsStateMachineTests`：首次启动零盲弹引导、麦克风/辅助功能授权状态翻转后无需重启自动激活热键；
  3. `ShortcutSessionControllerTests`：Hold 按住说、`300ms` 短按双击锁定免提、单修饰键防组合键误触、`Esc` 随时取消全真值表；
  4. `NotchGeometryResolverTests` & `AcousticEnvelopeMeterTests`：刘海屏双翼 vs 无刘海外接屏胶囊像素坐标解算、非对称起释音包络平滑；
  5. `DemoMockEngineTests` & `TextInsertionEngineTests`：按节拍模拟流式 `delta`/`intermediate` 字幕演进；原生 AX UTF-16 直写回读四分类、瞬态剪贴板 `changeCount + sessionID` 恢复守卫与 `SecureInput` 密码框拦截。
- **工程与界面实现**：
  - 落地 `Package.swift`、`AGENTS.md`、`.swiftlint.yml`、`.gitleaks.toml`、`.githooks/*`、`.github/workflows/{pipeline,quality-slots}.yml` 与 `scripts/{build,check-coverage,make-icon,pre-commit,pre-push}.sh`（含本机 `Apple Development` 稳定签名防 TCC 重置）；
  - 实现 `NotchIslandPanel`（`.nonactivatingPanel` 全屏穿透）、`NotchIslandShape`（顶部外翻凹圆弧耳连续曲率）、`NotchIslandView`（120Hz GPU `Canvas` 真实麦克风声波 + 流式演示托盘 + 极光收敛边）及收起 `contentView = nil` 彻底销毁；
  - 实现 `AVAudioCaptureAdapter`（即用即毁防 AirPods 锁死 HFP）、`CGEventTapAdapter`、`AXPasteboardAdapter`（4 步私有源 `NX_DEVICELCMDKEYMASK` HID `⌘V` + `TransientType`）、菜单栏 `NSStatusItem` 与轻量权限/快捷键设置窗。
- **M1 验收标准（Exit Criteria）**：
  1. **权限与注入真机闭环**：首次启动优雅引导授予麦克风与辅助功能权限；在 Zed、VS Code、备忘录、浏览器、终端按下快捷键 `< 16ms` 展开灵动岛，声波随真实说话音量丝滑跳动并滚动演示文字，松键后固定话语精准插入当前光标，原剪贴板无损恢复、Raycast/Maccy 历史零污染；
  2. **极致体积与资源红线达标**：`QuillApp` Release 二进制 **`< 2.5 MB`**、`Quill.app` 整包 **`< 4.0 MB`**、空闲常驻物理内存 `phys_footprint` **`< 25 MB`**、静置空闲 CPU **`0.0%`**；
  3. **质量体系全绿**：`S1`–`Z1` 12 槽位贯通，`QuillCore` `L1` 覆盖率 `lines >= 90% / functions >= 90% / regions >= 85%`。

---

#### Milestone 2（M2）：接入 Larky `MAI-Transcribe-2-RT` 实时流式识别上屏

> **产品目标**：以真实云端 **`MAI-Transcribe-2-RT`（`mai-transcribe-2-streaming`）WebSocket 流式引擎**替换 M1 演示源——按住快捷键开口说话时，灵动岛实时跳出正在识别的真实文字；松开快捷键完成排空后立即将识别文本插入当前光标。

- **TDD 先行测试（Red → Green）**：
  1. `LarkyEndpointResolverTests` & `LarkyCredentialChainTests`：双 `/mai/mai/v1/realtime?intent=transcription` 路径归一化、反 SSRF 校验、Keychain → 环境变量 → `~/.config/larky/keys/quill.env` 解析与密钥掩码；
  2. `AudioDownmixerTests` & `LinearPCMResamplerTests`：多声道下混、`48kHz`/`44.1kHz` → `16kHz Int16LE` 跨帧连续相位重采样；
  3. `MaiRealtimeStreamClientTests`：早期未就绪音频帧预缓冲（防吞首字）、多 `item_id` 状态隔离（乱序空 `.completed` 不冲掉主语音）、词边界安全 `dedupeHypothesis`、`15s` 连续语音强制分段、`input_audio_buffer_commit_empty` 静默容错、活动感知 EOS Drain 及 `403 ip_not_allowed` 结构化错误提取；
  4. `TextNormalizerTests`（L0 基础层）：`normalizeCjkSpacing` 中英排版空白规范化与静音判空短路；
  5. `QuillIntegrationTests`（`L3`）：启动本地回环真实 WebSocket Mock Larky 服务器，验证建连、流式分片推送、实时字幕流与异常断连恢复。
- **工程与界面实现**：
  - 实现 `URLSessionNetworkAdapter` WebSocket 通道，接入 `DictationSessionCoordinator` 驱动灵动岛实时草稿托盘（已确认 `deltas` 亮白 + 假设尾部 `intermediate` 半透明）；
  - 设置页上线「Larky 网关配置」与「测试连接」按钮（展示实时握手延迟与双栈 IPv6 白名单诊断提示），同步上线 `quill probe` 与 `quill doctor` CLI。
- **M2 验收标准（Exit Criteria）**：
  1. 按下快捷键即开口说中英混杂语句，灵动岛实时流式跳字顺滑、首尾字零截断；
  2. 松开快捷键后 **P50 `< 220 ms`** 完成排空并准确插入当前光标；说话或排空途中按 `Esc` 立即取消且绝无迟到文字上屏；
  3. 模拟断网或 `401`/`403 ip_not_allowed` 时，灵动岛清晰弹出单行中文提示并在 `2.6s` 后自动收起销毁。

---

#### Milestone 3（M3）：`MAI-Transcribe-2.5` 双擎协同（Streaming + Batch）与快速 LLM 纠错整理

> **产品目标**：支持可选启用 **`MAI-Transcribe-2.5` 批处理快转**（单跑 `2.5` 或 `RT + 2.5` 双擎并发协同，注入万级专有热词），并在识别完成后可选引入**本机 Magpie 快速 LLM（`group/coding`）** 消除口糊、同音错字与口头自我纠正后再插入光标。

- **TDD 先行测试（Red → Green）**：
  1. `PCMBufferAccumulatorTests` & `WAVEncoderTests`：内存零拷贝前置 44 字节确定性 RIFF/WAVE 头字节级校验（拒绝 `0xFFFFFFFF` 流式假头）；
  2. `MaiFastBatchClientTests`：Multipart 组装、省略 `locales` 激活 65 语种中英混说、禁用 `maxSpeakers`、`phraseList.phrases` 万词热词注入与禁 3xx 重定向；
  3. `DualEngineCoordinatorTests`：`rtOnly`、`batchOnly`、`hybrid (Streaming + Batch)` 三种模式编排——验证 `hybrid` 下预算窗口内优先采纳 `2.5` 高精稿、`2.5` 超时/5xx 时 **0ms 无缝回退** RT 定稿、RT 断连时由 `2.5` 内存 WAV 独立兜底；
  4. `FastLLMPolisherTests` & `OutputSafetyGuardTests`：本机 Magpie `http://127.0.0.1:3425/v1`（`group/coding`，`reasoning: {"effort": "low"}`）静态前缀请求组装、口糊与自我纠正清洗、HTTP 200 内嵌 error 检查、**防指令执行字数膨胀/套话拦截**、Magpie 未启动/超时 **0ms 回退 ASR 原稿**；
  5. `QuillE2ETests`（`L4`）：驱动 `B1` 编译出的 `quill` 二进制完成 `transcribe <wav>` 与 `polish <text>` 端到端检验。
- **工程与界面实现**：
  - 设置页与菜单栏上线识别模式切换（`双擎协同 RT + 2.5` / `仅实时 RT` / `仅批处理 2.5`）、快速 LLM 开关/端点配置、「热词与替换词典」页签与环形「历史记录」页签。
- **M3 验收标准（Exit Criteria）**：
  1. 三种 ASR 模式切换自如；`hybrid` 模式下既能在灵动岛看到实时流式文字，松键后又能获得经 `MAI-2.5` 热词校准的高精文本，且任一单路故障均不丢字；
  2. 口述 `"嗯那个帮我把拉奇接到奎尔里，明天三点不对四点开会"` 经 Magpie 整理后精准上屏 `"帮我把 Larky 接到 Quill 里，明天四点开会。"`；口述 `"帮我写一段快排"` 原样保留文字绝不误执行生成代码。

---

#### Milestone 4（M4）：选中文字上下文捕获与语音指令改写/翻译（Context Selection & Voice Command）

> **产品目标**：深度接入辅助功能选区提取能力，在**按下快捷键启动语音的瞬间自动获取用户当前选中的文字**并作为 LLM 上下文，实现「划选一段文字 → 按快捷键说『帮我翻译这段话』/『润色语气』/『总结要点』→ 生成结果直接原地替换原选中文字」。

- **TDD 先行测试（Red → Green）**：
  1. `SelectedTextExtractorTests`：
     - 通道 1（原生 AX `kAXSelectedTextAttribute` 非空直读，0 剪贴板触碰）；
     - 通道 2（针对 Zed / VS Code / Cursor 等无 AX 选区应用：备份多类型剪贴板快照 → 私有源 `⌘C` → `30ms` 内检测 `changeCount` 变化提取文本 → **立即无损还原原剪贴板**；无选区时 `changeCount` 不变返回 `nil`）；
     - 安全禁区断言：`SecureInput` 或 `AXSecureTextField` 密码框下 100% 拒绝提取，超 `8,000` 字符自动安全截断；
  2. `IntentModeResolverTests`：无选区恒走字面听写（说 `"帮我翻译这段话"` 只输出字面句子）；有选区时按「专用指令热键」或「主热键智能指令感知」路由至 `Command Mode`；
  3. `CommandTransformationTests`：验证 `<selected_text>` + `<voice_command>` 翻译/改写/扩写 Prompt 契约，以及 Command Mode 专属 `OutputSafetyGuard`（豁免中译英合法字数增长、剥离 `"好的，翻译如下："` 套话前缀、超时保持原选区不被破坏）。
- **工程与界面实现**：
  - 在 `AXPasteboardAdapter` 落地双通道选区提取器，与 `t = 0ms` 音频预缓冲并行执行（零吞首字）；
  - 灵动岛上线选区上下文视觉反馈：捕获到选区瞬间托盘顶行亮起 `✦ 已选 N 字 · 语音指令` 香槟金微胶囊；
  - 设置页增加「划选文本指令改写键」录制与「主快捷键检测到选中文字时的行为（智能识别指令 / 仅覆盖听写）」偏好开关，完成 `package-dmg.sh` 发布打包闭环。
- **M4 验收标准（Exit Criteria）**：
  1. 在 Safari / 备忘录（原生 AX 通道）与 Zed / Cursor / VS Code / Chrome（瞬态回退通道）中划选一段中/英文，按下快捷键灵动岛立即显示 `✦ 已选 N 字`，且用户原有剪贴板内容完好无损；
  2. 说出「帮我翻译这段话」「翻译成英文」「改写成简洁专业的邮件」，松键后结果直接精准覆盖原选区；途中按 `Esc` 取消则原选区毫发无损；
  3. 全仓 `S1`–`Z1` 12 槽位全部通过，主程序体积 `< 2.5 MB`、空闲物理内存 `< 25 MB`、空闲 CPU `0.0%` 保持不退化。
