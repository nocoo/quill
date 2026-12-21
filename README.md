<p align="center"><img src="assets/brand/readme-logo.png" width="128" alt="Quill logo" /></p>
<h1 align="center">Quill</h1>
<p align="center">面向 macOS 的极轻量灵动岛原生云端语音输入法。</p>
<p align="center"><a href="docs/README.en.md">English</a></p>

## 这是什么

Quill 是一款面向 macOS 14.0+ 的原生菜单栏语音听写应用与诊断 CLI（`quill`）。按下全局快捷键即可唤醒与物理刘海融合的 120Hz 灵动岛声波界面，将实时或双擎校对后的文字安全插入当前光标位置。

工程上坚持零第三方 SwiftPM 依赖、零 Xcode 工程文件（纯 `Package.swift` + Swift 6 Strict Concurrency）。已集成 `MAI-Transcribe-2-RT` 实时流式、`MAI-Transcribe-2.5` 批处理与双擎混合、常驻本机 Magpie 纠错与自动热词沉淀、统一输出语言控制（自动/英文/中文）、录音自动静音防外放与长稿分段并发处理。

## 功能

- **灵动岛与原生质感**：轴对称纺锤形波形、毛玻璃界面与定制控件、量化缓存菜单栏动画图标、多行长文本排版、统一黄/红边框闪烁警示、上屏失败醒目警告浮窗（支持 `Esc` 关闭、10 秒自动收起、一键复制与独立提示音）、静音快速连按零识别瞬退与无闪烁平滑收起。
- **多种识别模式**：支持 `rtOnly`（`MAI-Transcribe-2-RT` 实时流式 + 热连接复用）、`batchOnly`（`MAI-Transcribe-2.5` 纯批处理）及 `hybrid`（默认双擎协同）。
- **双路融合、输出语言与即刻上屏**：`hybrid` 支持 `llmMerge`、`decisionSelect`（`gemini-decision-2` 逐句优选）与 `preferBatch`；支持 `auto` / `english` / `chinese` 输出语言与口述语言指令（全部交由 LLM 处理）；等待润色时再次按键或点击灵动岛可立即提交流式草稿（不翻译），后台透明完成提词。
- **常驻本机 Magpie、自动热词与历史记录**：默认绑定 `http://127.0.0.1:3425/v1`（`group/fast` 关闭推理去口糊并输出中英候选词，`gemini-decision-2` 判定入库至 `0600` `vocabulary.json`，上限 500 条），支持显式 `错词 -> 正确词` 纠错映射；本地历史记录（默认保留 100 条，支持设为 0 进入无痕模式）完整留存语音原文、LLM 清理与 Decision 结果并支持一键复制。
- **快捷键、外设与防干扰**：支持单修饰键/组合键自定义录入（默认 `Fn`，可选 `toggle` 或 `hold`）、静音自动结束、选中文字自动感知改写、语音前缀触发本地 CLI、麦克风策略与小米蓝牙语音遥控器 2 Pro 原生集成（右上角语音键映射、确认键结束录音、直连 BLE 16kHz 麦克风与约 60 秒倒计时防截断）、录音期间自动静音外放并恢复、5 维权限模型及安全回贴诊断。
- **诊断 CLI**：提供 `quill --version`、`--skill`、`config show|set`、`doctor [--strict]` 与 `probe`（支持 `--json` 与 `--config-dir`）。

**前提条件**：macOS 14.0+；云端识别需自备单个 Larky Gateway API Key（`lky_...`）；`batchOnly` / `hybrid` 精校与热词提取需本机运行 Magpie 网关（`http://127.0.0.1:3425/v1`）。

## 使用

### 凭据配置

Quill 从 macOS 钥匙串（`com.nocoo.quill`）或 `0600` 权限环境文件 `~/.config/larky/keys/quill.env` 读取 Larky 凭据：

```sh
mkdir -p ~/.config/larky/keys
cat > ~/.config/larky/keys/quill.env <<'EOF'
LARKY_BASE_URL=https://larky.hexly.ai/mai
LARKY_API_KEY=lky_your_key_here
EOF
chmod 600 ~/.config/larky/keys/quill.env
```

也可在应用设置页「云端双擎与纠错」中直接将 Key 写入钥匙串。

### 启动与 CLI 示例

首次安装默认 `engineMode` 为 `hybrid`（配置 Larky Key 后即可使用）：

```sh
# 离线打包并启动（本地自签请使用 --sign "<identity>"）
bash scripts/build.sh --no-sign
open build/release/Quill.app

# 使用内置 CLI 查看状态、切换双擎模式或探测网关
build/release/Quill.app/Contents/MacOS/quill --version
build/release/Quill.app/Contents/MacOS/quill config show --json
build/release/Quill.app/Contents/MacOS/quill config set engineMode hybrid
build/release/Quill.app/Contents/MacOS/quill config set hybridMergeStrategy llmMerge
build/release/Quill.app/Contents/MacOS/quill doctor --strict --json
build/release/Quill.app/Contents/MacOS/quill probe --json
```

若使用未签名或跨设备分发的 `Quill.app`，首次运行前按需执行 `xattr -dr com.apple.quarantine /path/to/Quill.app`。

## 开发

### 环境要求

- macOS 14.0+ 与 Swift 6.0+ 工具链（无需 Xcode GUI / `.xcodeproj`）
- `swiftlint`、`gitleaks`、`actionlint`、`jq`（本地 hooks 与 CI 门禁）

### 初始化与构建

```sh
# 安装 Git hooks（pre-commit 与 pre-push）
bash scripts/setup-hooks.sh

# Debug 全量构建（警告视为错误）
swift build --build-tests -Xswiftc -warnings-as-errors

# Release 构建与打包（GUI 为 QuillApp，CLI 为 quill，避免 APFS 大小写冲突）
swift build -c release -Xswiftc -Osize -Xlinker -dead_strip
bash scripts/build.sh --sign "<codesigning-identity>"
```

### 版本号维护

根目录 [VERSION](VERSION) 为唯一版本权威源（当前 `v0.4.3`），同步驱动 `QuillVersion.swift`、`Info.plist`、CLI `--version`、设置页页脚与 E2E 校验：

```sh
# 预览下一个版本（不改文件）
bash scripts/bump-version.sh --dry-run
bash scripts/bump-version.sh minor --dry-run

# 自动更新 VERSION、QuillVersion.swift 与 Info.plist
bash scripts/bump-version.sh patch
bash scripts/bump-version.sh minor
bash scripts/bump-version.sh major
bash scripts/bump-version.sh 0.3.1
```

版本变更记录维护在 [CHANGELOG.md](CHANGELOG.md)。

## 测试

所有测试必须带 `QUILL_TEST_MODE=1`，避免访问真实钥匙串、用户 env 文件或外网：

```sh
# 静态检查与密钥扫描
swiftlint lint --strict
actionlint -shellcheck= -pyflakes= .github/workflows/*.yml
gitleaks protect --staged --no-banner --redact

# 单元测试与覆盖率检查
QUILL_TEST_MODE=1 swift test --enable-code-coverage --filter QuillCoreTests
bash scripts/check-coverage.sh 90 90 85

# 集成测试与黑盒 E2E（L4 需复用 B1 编译的 quill 二进制，零重编）
QUILL_TEST_MODE=1 swift test --filter QuillIntegrationTests
QUILL_TEST_MODE=1 bash scripts/test-e2e.sh <path-to-b1-quill>
```

覆盖率分母、排除项与 CI 槽位差量见 [AGENTS.md](AGENTS.md)。

## 技术栈

| 组件 | 职责 |
| --- | --- |
| Swift 6.0 / SwiftPM | 零第三方依赖工程、严格并发模型与模块化 Target |
| AppKit / SwiftUI | 120Hz 无边框刘海灵动岛、模板化菜单栏动画与 MVVM 设置窗口 |
| ObjC/C Bridge (`ObjCAudioExceptionBridge`) | 音频异常捕获与无锁 SPSC 原子环桥接 |
| AVFoundation / CoreGraphics / AX | 麦克风采集、全局热键拦截、剪贴板所有权校验与光标注入 |
| Larky Gateway | `MAI-Transcribe-2-RT` 流式 WebSocket 与 `MAI-Transcribe-2.5` 批处理 |
| Local Magpie Gateway | `group/fast` 去口糊/融合/提词与 `gemini-decision-2` 优选及热词判定 |

## 文档

- [docs/README.md](docs/README.md) — 架构与 TDD 文档总索引（`01`–`06`）
- [docs/README.en.md](docs/README.en.md) — 英文版 README
- [AGENTS.md](AGENTS.md) — 仓内开发约束、命令陷阱与质量槽位差量
- [CHANGELOG.md](CHANGELOG.md) — 版本变更记录
- [Retrospective.md](Retrospective.md) — 历史故障与踩坑复盘

## 许可证

本项目基于 [MIT License](LICENSE) 开源。
