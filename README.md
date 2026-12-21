<p align="center"><img src="assets/brand/readme-logo.png" width="128" alt="Quill logo" /></p>
<h1 align="center">Quill</h1>
<p align="center">面向 macOS 的极轻量灵动岛原生语音输入法。</p>
<p align="center">
  <img alt="macOS 14.0+" src="https://img.shields.io/badge/macOS-14.0%2B-111827?style=flat-square&logo=apple&logoColor=white" />
  <img alt="Apple Silicon" src="https://img.shields.io/badge/Apple_Silicon-arm64-2563EB?style=flat-square" />
  <img alt="Swift 6" src="https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square&logo=swift&logoColor=white" />
  <img alt="Zero Dependencies" src="https://img.shields.io/badge/dependencies-zero-059669?style=flat-square" />
  <a href="LICENSE"><img alt="MIT License" src="https://img.shields.io/badge/license-MIT-4B5563?style=flat-square" /></a>
</p>
<p align="center"><a href="docs/README.en.md">English</a></p>

<table>
  <tr>
    <th width="50%">Light Mode</th>
    <th width="50%">Dark Mode</th>
  </tr>
  <tr>
    <td><img src="https://github.com/user-attachments/assets/46c03e28-f3d0-4ac9-a497-630456c0ea0e" alt="Quill 概览界面（浅色模式）" /></td>
    <td><img src="https://github.com/user-attachments/assets/8991fb17-2e8a-4059-bdc5-a89398e4ad79" alt="Quill 概览界面（深色模式）" /></td>
  </tr>
</table>

## 这是什么

Quill 是一款面向 macOS 14.0+（Apple Silicon）的原生菜单栏语音听写应用，附带轻量命令行工具 `quill`。按下全局快捷键即可在物理刘海下方展开灵动岛波形，将口述内容经云端识别与智能润色后，直接插入当前光标位置。

项目坚持**零第三方依赖**、**零 Xcode 工程文件**（纯 SwiftPM + Swift 6），保持小巧的发布包体积与极低常驻内存占用，兼顾原生毛玻璃质感与流畅动效。

## 功能

- **灵动岛交互**：与刘海自然融合的轴对称声波、多行实时预览草稿、选区字数徽章与醒目的上屏失败警告（支持 `Esc` 关闭与一键复制）。
- **菜单栏快速操控**：实时波形状态图标，点击即可开始/停止听写、切换识别模式、查看延迟趋势，或一键跳往历史记录与偏好设置。
- **实时、批量与双擎模式**：既支持低延迟流式预览，也支持更稳妥的批处理转写，默认双擎协同兼顾速度与准确率；定稿中再次按键即可立即上屏实时草稿。
- **智能精校、热词与语言控制**：可选去口糊、纠错与双路融合，自动沉淀个人热词并支持自定义纠错映射；支持自动/英文/中文输出及口述语言指令。
- **选区改写与语音触发词**：选中文本后直接口述「翻译/改写/总结」指令完成替换；也可通过前缀触发词直接安全调用本地命令行工具。
- **音频防干扰与外设支持**：听写时自动静音系统外放并恢复，支持静音自动结束、麦克风策略选择，以及小米蓝牙语音遥控器 2 Pro 原生适配。
- **本地历史记录**：留存每一次听写、改写与触发结果，支持检索、一键复制、查看处理详情或设为无痕模式。

<p align="center">
  <img width="92%" src="https://github.com/user-attachments/assets/2f19a2fd-25ff-43d5-a8f4-e5f87ef33ed0" alt="Quill 灵动岛三态展示：收音、流式预览、上屏失败警告" />
</p>
<p align="center"><sub>灵动岛三态：紧凑收音 · 多行流式预览 · 上屏失败琥珀警告</sub></p>

<p align="center">
  <img width="92%" src="https://github.com/user-attachments/assets/76ac527c-d66d-4fb6-a3f2-14e32f832ac8" alt="Quill 菜单栏弹窗浅色与深色模式对比" />
</p>
<p align="center"><sub>菜单栏弹窗（浅色 / 深色）：开始听写、模式切换、延迟曲线与历史记录入口</sub></p>

<table>
  <tr>
    <th width="50%">历史记录 · Light</th>
    <th width="50%">历史记录 · Dark</th>
  </tr>
  <tr>
    <td><img src="https://github.com/user-attachments/assets/4ea09243-dac1-4587-a8c1-8a5f1f678fc9" alt="Quill 历史记录界面（浅色模式）" /></td>
    <td><img src="https://github.com/user-attachments/assets/880ef077-6d03-44ad-8dfd-b2d0dce428c3" alt="Quill 历史记录界面（深色模式）" /></td>
  </tr>
</table>

<p align="center">
  <img width="84%" src="https://github.com/user-attachments/assets/e9a0cc16-8a19-4e96-bd47-dc6dd3963adb" alt="Quill 音频与外设设置界面（深色模式）" />
</p>
<p align="center"><sub>音频与外设：麦克风优先级策略、提示音与小米蓝牙语音遥控器 2 Pro 原生支持</sub></p>

## 使用

### 安装

1. 前往 [GitHub Releases](https://github.com/nocoo/quill/releases/latest) 下载最新的 `arm64` DMG 或 ZIP，将 `Quill.app` 拖入 `/Applications`。
2. 当前版本尚未公证，首次打开前在终端执行一次：

```sh
xattr -dr com.apple.quarantine /Applications/Quill.app && open /Applications/Quill.app
```

### 首次配置

- 在设置页 **「系统与权限」** 中授予 **麦克风** 与 **辅助功能** 权限（用于全局快捷键监听与光标插入）。
- 在设置页 **「云端与模型」** 中填入云端语音网关凭据；如需启用本地智能精校与热词提取，同时运行本机 LLM 网关即可。
- 如需开机自动启动，确保应用位于 `/Applications/Quill.app`，在 **「系统与权限」** 中开启开关。

## 开发

### 环境要求

- macOS 14.0+（Apple Silicon）与 Swift 6.0+ 工具链（无需打开 Xcode）
- `swiftlint`、`gitleaks`、`actionlint`、`jq`（本地 Git hooks 与质量检查）

### 常用命令

```sh
# 启用 Git hooks
bash scripts/setup-hooks.sh

# Debug 构建（警告视为错误）
swift build --build-tests -Xswiftc -warnings-as-errors

# 本地打包与签名安装
bash scripts/build.sh --no-sign
bash scripts/install.sh --sign "<codesigning-identity>"

# 递增版本号（VERSION 为唯一权威源）
bash scripts/bump-version.sh patch --dry-run
bash scripts/bump-version.sh patch
```

## 测试

运行测试时请始终加上 `QUILL_TEST_MODE=1`，避免访问本机钥匙串、用户配置或外部网络：

```sh
# 静态检查
swiftlint lint --strict
actionlint -shellcheck= -pyflakes= .github/workflows/*.yml

# 单元测试与覆盖率
QUILL_TEST_MODE=1 swift test --enable-code-coverage --filter QuillCoreTests
bash scripts/check-coverage.sh 90 90 85

# 集成测试
QUILL_TEST_MODE=1 swift test --filter QuillIntegrationTests
```

## 技术栈

| 层级 | 技术 | 职责 |
| --- | --- | --- |
| 语言与构建 | Swift 6.0 / SwiftPM | 零第三方依赖、严格并发与模块化构建 |
| 界面与动效 | AppKit / SwiftUI | 灵动岛悬浮窗、菜单栏弹窗与浅/深色设置窗口 |
| 系统能力 | CoreAudio / CoreGraphics / Accessibility | 音频采集、全局热键监听、蓝牙外设与文本插入 |
| 识别与精校 | 云端语音网关 + 本机 LLM 网关 | 流式/批量转写、语义润色、语言切换与热词沉淀 |

## 文档

- [docs/README.md](docs/README.md) — 架构、音频、灵动岛与 CLI 详细文档索引
- [docs/README.en.md](docs/README.en.md) — English README
- [AGENTS.md](AGENTS.md) — 仓内开发约束、命令陷阱与质量门禁
- [CHANGELOG.md](CHANGELOG.md) — 版本变更记录
- [Retrospective.md](Retrospective.md) — 历史故障与踩坑复盘

## 许可证

本项目基于 [MIT License](LICENSE) 开源。
