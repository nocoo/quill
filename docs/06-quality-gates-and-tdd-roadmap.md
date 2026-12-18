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
│   │   │   ├── FastLLMPolisher.swift          # L1 静态前缀 Prompt 组装、403 优雅降级与超时控制
│   │   │   └── OutputSafetyGuard.swift        # 防指令执行膨胀检测、套话拦截与 EMPTY 口令识别
│   │   ├── Audio/
│   │   │   ├── AudioDownmixer.swift           # 多声道安全折叠为单声道 Float32
│   │   │   ├── LinearPCMResampler.swift       # 任意采样率 -> 16kHz Int16LE 连续相位重采样
│   │   │   ├── PCMBufferAccumulator.swift     # 内存音频缓冲与静音 RMS 分段器
│   │   │   ├── WAVEncoder.swift               # 零拷贝 44 字节确定性 RIFF/WAVE 内存封装
│   │   │   └── AcousticEnvelopeMeter.swift    # 非对称起释音平滑与多柱频段包络计算
│   │   ├── Session/
│   │   │   ├── ShortcutSessionController.swift# Hold / Toggle / 双击锁定 / Command / Esc 状态机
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
│   │   │   ├── AVAudioCaptureAdapter.swift    # 即用即毁 AVAudioEngine + 系统外放静音保护
│   │   │   ├── CGEventTapAdapter.swift        # 按需 HID/Session EventTap + 超时自愈
│   │   │   ├── AXPasteboardAdapter.swift      # AXUIElement 读写 + 4步私有源 HID ⌘V + SecureInput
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
| `TextInsertionBackend` | `AXPasteboardAdapter` | `FakeInsertionBackend`：模拟原生控件回读一致/不一致、Electron 无 AX 焦点、`SecureInput` 锁定及 `500ms` 内用户穿插 `⌘C` |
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

## 4. TDD 开发纪律与五阶段实施路线图

### 4.1 TDD 红-绿-重构铁律

所有功能模块必须严格按以下微循环推进提交：
1. **Red（先写失败测试）**：在 `Tests/QuillCoreTests`（或 `QuillIntegrationTests`）中先定义协议契约与正常/边界/异常断言（例如：先写 `MAI-2-RT` 乱序空 `.completed` 不冲掉主 `item_id` 的失败测试，或先写 `dedupeHypothesis` `"makes" + "sense"` 词边界测试）；
2. **Green（最小生产实现）**：在 `Sources/QuillCore` 编写刚好令测试全部转绿的精简代码，不写投机性抽象；
3. **Refactor & Gate（重构与门禁原子提交）**：过一遍本地 `pre-commit`（`G1 + S1 + S2 + S3 + L1 >= 90/85`），显式 `git add` 具体文件后进行全小写 `<= 50` 字符的 Conventional Commit。

### 4.2 五阶段实施路线图与验收标准（Exit Criteria）

| 阶段 | 核心 TDD 交付范围 | 阶段验收标准（Exit Criteria） |
| --- | --- | --- |
| **Phase 1：工程底座与 `base-ci` 12 槽位贯通** | 1. 建立 `Package.swift`（四生产 Target + 三测试 Target）、`.swiftlint.yml`、`.gitleaks.toml`、`AGENTS.md`；<br>2. 编写 `QuillPaths`、`AtomicJSONStore`、`QuillConfig`、`LarkyEndpointResolver`、`LarkyCredentialChain`（先写 SSRF 拦截、双 `/mai` 拼接、损坏 JSON 自愈单测）；<br>3. 落地 `.githooks/*`、`scripts/{pre-commit,pre-push,check-coverage,build,make-icon}.sh` 及 `.github/workflows/{pipeline,quality-slots}.yml`。 | 1. 本地 `pre-commit`（`< 30s`）与 `pre-push` 全绿通过；<br>2. `check-coverage.sh` 实测 `lines >= 90% / functions >= 90% / regions >= 85%`；<br>3. `scripts/build.sh --no-sign` 成功产出带图标的 `Quill.app` 且 `QuillApp` 二进制 `< 2.5 MB`。 |
| **Phase 2：音频 DSP 与 Larky 双擎识别核心** | 1. TDD 实现 `ObjCAudioExceptionBridge`、`AudioDownmixer`、`LinearPCMResampler`（48k/44.1k -> 16k 相位连续性测试）、`WAVEncoder`（44B 头字节级校验）、`AcousticEnvelopeMeter`；<br>2. TDD 实现 `MaiRealtimeStreamClient`（多 `item_id` 隔离、`dedupeHypothesis`、`15s` 强制分段、活动感知 EOS Drain + `empty_commit` 容错）；<br>3. TDD 实现 `MaiFastBatchClient`（`phraseList` 热词、省略 `locales`、禁重定向）与 `DualEngineCoordinator`（`hybrid` 竞速/超时无缝回退 RT）；<br>4. 在 `QuillIntegrationTests`（`L3`）搭建本地回环 HTTP+WS Mock Larky 服务器联调验证。 | 1. 覆盖本系列文档列出的全部 10 项 MAI 协议边界用例，`L1` + `L3` 全绿；<br>2. 注入合成 WAV 经回环 Mock Larky 完整跑通 `hybrid`、`rtOnly`、`batchOnly` 三种模式及断流互备切换。 |
| **Phase 3：L0/L1 快速 LLM 纠错与 `quill` CLI E2E** | 1. TDD 实现 `TextNormalizer`（`normalizeCjkSpacing`、静音短路、口癖剥离、词典替换）；<br>2. TDD 实现 `FastLLMPolisher` + `OutputSafetyGuard`（本机 Magpie `group/coding` `reasoning: {effort: "low"}` 契约、静态前缀 Prompt、不可达零延迟回退、HTTP 200 内嵌 error、长度膨胀/套话防指令执行拦截、Command 改写模式）；<br>3. 实现 `QuillCLI` 全命令并编写 `QuillE2ETests`（`L4` 驱动 `B1` `quill` 二进制验证）。 | 1. 口述「写一段爬虫」等诱导指令 100% 原样保留不触发执行，自我纠错用例与中英混说用例单测全绿；<br>2. `L4: E2E` 驱动 Release `quill` 二进制验证 `doctor`/`probe`/`transcribe`/`polish` 及退出码 `0–4` 全绿；可在本机配合真实 Larky Key + Magpie 跑通离线 WAV 实测。 |
| **Phase 4：硬件采集、全局热键与无感光标注入** | 1. TDD 实现 `ShortcutSessionController`（按住说 / `280ms` 双击免提锁定 / 组合键防误触 / `Esc` 取消全部状态转移真值表）与 `TextInsertionEngine`（AX UTF-16 回读四分类 + 剪贴板 `changeCount` 守卫决策）；<br>2. 实现 `AVAudioCaptureAdapter`（即用即毁释放蓝牙 HAL + 外放静音恢复）、`CGEventTapAdapter`（含 `F5` 吞事件与超时自愈）及 `AXPasteboardAdapter`（含 `TransientType`、4 步私有源 `NX_DEVICELCMDKEYMASK` HID `⌘V` 与 `SecureInput` 探测）。 | 1. 快捷键与注入状态机 `L1` 单测全覆盖；<br>2. 本机真机实测：连 AirPods 说话松键后音乐 0 劣化恢复 A2DP；原生备忘录（AX 直写）、Cursor/VS Code/Chrome/终端（瞬态 HID `⌘V`）上屏准确率 100%，Raycast/Maccy 剪贴板历史零污染，密码框安全回退提示正常。 |
| **Phase 5：120Hz 灵动岛动效、设置窗口与性能收官** | 1. TDD 实现 `NotchGeometryResolver`（刘海双翼 vs 外接屏悬浮胶囊纯函数坐标解算）与 `IslandViewModel` / `SettingsViewModel`；<br>2. 实现 `NotchIslandShape`（顶部外翻凹圆弧耳 + 连续超椭圆）、`NotchIslandView`（120Hz `Canvas` 流体声波、流式草稿渐隐托盘、极光流光边）与 `NotchIslandController`（收起 `contentView = nil` 彻底销毁）；<br>3. 实现菜单栏 `NSStatusItem` 与按需销毁的四页签 `SettingsWindowController` 及 `package-dmg.sh`。 | 1. 刘海屏与外接显示器双屏切换像素级贴合，120Hz 展开/流式跳字/吸入动画零掉帧且不抢焦点；<br>2. 实测空闲 5 分钟后：`phys_footprint < 25 MB`、空闲 CPU `0.0%`、`QuillApp` Release 二进制 `< 2.5 MB`；<br>3. `S1`–`Z1` 全量质量门禁一次跑通。 |
