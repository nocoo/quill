# Quill · 设计与架构文档索引

> 遵循编号文档规范：`NN-title.md` 严格递增排序；本文件为 Quill 所有顶层架构、协议与 TDD 开发指导文档的唯一入口。

**Quill** 是一款面向 macOS（14.0+）的**极轻量、灵动岛原生集成的云端语音输入法**（Typeless 平替）。按下全局快捷键即可唤醒与 MacBook 物理刘海无缝融合的 120Hz 灵动岛声波界面，通过单个 **Larky Gateway API Key（`lky_...`）** 协同驱动 **`MAI-Transcribe-2-RT`（毫秒级流式预览）+ `MAI-Transcribe-2.5`（10,000 热词与 65 语种中英混说高精定稿）**，可选串联**本机 Magpie 快速 LLM（默认 `group/coding`）**消除口糊、同音错字与口头自我纠错，并在启动瞬间自动捕获当前**选中文字作为上下文**以支持「帮我翻译这段话」等原地指令改写。

工程上坚持**零第三方 SwiftPM 依赖、零 Xcode 工程依赖（纯 `Package.swift` + Swift 6 Strict Concurrency）**，单架构 Release 主程序体积 **`< 2.5 MB`**、后台常驻物理内存 **`phys_footprint < 25 MB`**、空闲 CPU **`0.0%`**，全面接入 `nocoo/base-ci`（`v2026.26`）12 质量槽位（`S1`–`Z1`）并以严格 **TDD（测试驱动开发）** 推进落地。

---

## 顶层文档

| 编号 | 主题 | 状态 | 核心内容摘要 |
| --- | --- | --- | --- |
| [01](./01-overview-and-architecture.md) | 项目概述、竞品调研与总体架构 | `v0.1-draft` | 核心痛点、5 条不可违背的设计原则与非目标、`typeless` 三个开源参考项目（`freeflow`/`speaky`/`yap`）7 维源码级对比、四层解耦架构、Swift 6 零依赖 ADR 与体积/内存/延迟量化预算 |
| [02](./02-cloud-asr-and-llm-pipeline.md) | Larky 云端双擎识别与快速 LLM 纠错协议 | `v0.1-draft` | Larky 单 Key 鉴权与路由解析、`MAI-Transcribe-2-RT` 多 `item_id` 流式状态机、`MAI-Transcribe-2.5` 内存 WAV 批处理与避坑契约、双擎竞速互备编排、本机 Magpie `group/coding` 去口糊与选中文字指令翻译（M4）契约 |
| [03](./03-audio-hotkey-and-insertion.md) | 音频采集、全局快捷键与无感光标注入 | `v0.1-draft` | `AVAudioEngine` 即用即毁防蓝牙 HFP 锁死、16kHz 重采样、按需 `CGEventTap` 会话状态机、AX 直写回读 + 4 步私有源 HID `⌘V` + `SecureInput` 兜底、系统权限引导（M1）与跨应用选中文字双通道提取（M4） |
| [04](./04-dynamic-island-and-ui-design.md) | 灵动岛动效架构、视觉质感与原生界面设计 | `v0.1-draft` | 物理刘海几何对齐与外接屏胶囊自适应、连续曲率凹耳造型（`NotchIslandShape`）、五态 120Hz 弹簧编排、M1 纯本地演示流引擎、M4 选区上下文胶囊徽标、收起态 `contentView = nil` 零空转铁律与 MVVM 设置窗 |
| [05](./05-storage-security-and-cli.md) | 本地存储、密钥安全与 `quill` 诊断 CLI 协议 | `v0.1-draft` | 配置沙箱隔离、音频零落盘隐私红线、Keychain 与 `~/.config/larky/keys/quill.env` 凭证链、原子 JSON 存储（配置/热词词典/环形历史）、`quill` 伴生 CLI 命令矩阵与退出码 `0–5` |
| [06](./06-quality-gates-and-tdd-roadmap.md) | 无 Xcode 工程结构、`base-ci` 质量槽位与 TDD 路线图 | `v0.1-draft` | 纯 SwiftPM 四目标目录树、全量 Protocol DI 测试边界表、`base-ci v2026.26` `S1`–`Z1` 12 槽位与 `90/85` 覆盖率门禁、零 Node `.githooks`、防 TCC 失效签名策略及 **M1–M4 纵向产品里程碑 TDD 开发计划** |

---

## 推荐阅读与开发路线

1. **对齐全局边界与竞品取舍**：先读 [01-overview-and-architecture.md](./01-overview-and-architecture.md)，明确性能红线与对 `freeflow`、`speaky`、`yap` 的扬弃策略。
2. **掌握核心云端协议与本地系统链路**：精读 [02-cloud-asr-and-llm-pipeline.md](./02-cloud-asr-and-llm-pipeline.md) 与 [03-audio-hotkey-and-insertion.md](./03-audio-hotkey-and-insertion.md)，覆盖从按下快捷键、采集 PCM16、Larky 双擎交互、LLM 纠错到光标上屏的完整闭环。
3. **打磨灵动岛交互与诊断底座**：阅读 [04-dynamic-island-and-ui-design.md](./04-dynamic-island-and-ui-design.md) 与 [05-storage-security-and-cli.md](./05-storage-security-and-cli.md)。
4. **按四大产品里程碑启动 TDD 编码**：严格遵循 [06-quality-gates-and-tdd-roadmap.md](./06-quality-gates-and-tdd-roadmap.md) 的 **M1（零云端满血灵动岛 + 权限与固定语句注入 + 性能体积达标）→ M2（Larky MAI-2-RT 实时流式上屏）→ M3（MAI-2.5 双擎协同 + 本机 Magpie 快速 LLM 纠错）→ M4（跨应用选中文字上下文捕获与语音翻译/改写）** 顺序，以「红 → 绿 → 重构」逐里程碑交付可用产品。

---

## 目录约定

| 目录 | 用途 |
| --- | --- |
| `docs/*.md` | 顶层编号架构与 TDD 开发指导文档 |
| `docs/archive/` | 后续演进中被取代或废弃的历史设计稿（保留原编号归档，不重排现役编号） |
