# Quill · 设计与架构文档索引

> 遵循编号文档规范：`NN-title.md` 严格递增排序；本文件为 Quill 所有顶层架构、协议与 TDD 开发指导文档的唯一入口。

**Quill** 是一款面向 macOS（14.0+）的**极轻量、灵动岛原生集成的云端语音输入法**。按下全局快捷键即可唤醒与 MacBook 物理刘海无缝融合的 120Hz 灵动岛声波界面，通过单个 **Larky Gateway API Key（`lky_...`）** 协同驱动 **`MAI-Transcribe-2-RT`（毫秒级流式预览）+ `MAI-Transcribe-2.5`（10,000 热词与 65 语种中英混说高精定稿）**，串联**本机 Magpie 快速 LLM（默认 `group/fast`）**消除口糊、同音错字与口头自我纠错，并在启动瞬间自动捕获当前**选中文字作为上下文**以支持「帮我翻译这段话」等原地指令改写。

工程上坚持**零第三方 SwiftPM 依赖、零 Xcode 工程依赖（纯 `Package.swift` + Swift 6 Strict Concurrency）**，单架构 Release 主程序体积 **`< 20 MB`**、后台常驻物理内存 **`phys_footprint < 25 MB`**、空闲 CPU **`0.0%`**，全面接入 `nocoo/base-ci`（`v2026.27`）12 质量槽位（`S1`–`Z1`）并以严格 **TDD（测试驱动开发）** 推进落地。

---

## 顶层文档

| 编号 | 主题 | 状态 | 核心内容摘要 |
| --- | --- | --- | --- |
| [01](./01-overview-and-architecture.md) | 项目概述与总体架构 | `v0.3-reviewed` | 核心痛点、5 条不可违背的设计原则与非目标、7 维核心架构取舍、五 Target 解耦架构、Swift 6 零依赖 ADR 与体积/内存/延迟量化预算 |
| [02](./02-cloud-asr-and-llm-pipeline.md) | Larky 云端双擎识别与快速 LLM 纠错协议 | `v0.2-reviewed` | Larky 单 Key 鉴权与路由解析、`MAI-Transcribe-2-RT` 四态提交账本（区分 `completedEmpty` 与 `partial`）、`MAI-Transcribe-2.5` 内存 WAV 与双擎仲裁、本机 Magpie 去口糊及 M4 零隐式剪贴板读取契约 |
| [03](./03-audio-hotkey-and-insertion.md) | 音频采集、全局快捷键与安全光标注入 | `v0.2-reviewed` | 无锁 SPSC 环（`finish` 封口排空 vs `abort` 即刻作废、满环丢新帧）、前置写入授权与能力选择分离、`beforePasteKeyDown` 全量复核、剪贴板当前所有权交接校验与四态可证明选区提取（M4） |
| [04](./04-dynamic-island-and-ui-design.md) | 灵动岛动效架构、视觉质感与原生界面设计 | `v0.3-reviewed` | 无 Xcode 零依赖渲染决议、固定画布零 `setFrame` 抖动宿主、自相交钳位凹耳与渐显接触阴影、非对称开合动力学、纯 SwiftUI 极光与边框警示、以及 `mountGeneration` 零空转销毁 |
| [05](./05-storage-security-and-cli.md) | 本地存储、密钥安全与 `quill` 诊断 CLI 协议 | `v0.2-reviewed` | `QUILL_TEST_MODE=1` 全链路硬隔离、`quill.lock` 完整 RMW 锁与无痕备份清理、`Ephemeral` 网络零缓存落盘、按 `origin` 绑定密钥及 `quill` CLI 完整命令与退出码 `0–5` |
| [06](./06-quality-gates-and-tdd-roadmap.md) | 无 Xcode 工程结构、`base-ci` 质量槽位与 TDD 路线图 | `v0.2-reviewed` | 五生产 Target（含共享 `QuillPlatform`）、Protocol DI 边界、`base-ci v2026.26`（9 required + 2 skipped + Z1、独立黑盒 `L4` 零重编、`P1` `Info.plist` 强校验）及 **M1–M4 产品里程碑 TDD 计划** |
| [07](./07-multi-provider-speech-architecture.md) | 多语音后端抽象架构（MAI + Google）与可观测性 | `v0.4-approved` | 独立 `QuillSpeechMAI`/`QuillSpeechGoogle` SwiftPM 目标、`SpeechProviderEngine` 与开放 `SpeechProviderID`、不可变会话快照、租约热池、Google Live Manual VAD 状态机与 Batch 严校验、闭合可观测性及人话报错引导 |

---

## 推荐阅读与开发路线

1. **对齐全局边界与架构取舍**：先读 [01-overview-and-architecture.md](./01-overview-and-architecture.md)，明确性能红线、非目标与七大核心模块的设计边界。
2. **掌握核心云端协议与本地系统链路**：精读 [02-cloud-asr-and-llm-pipeline.md](./02-cloud-asr-and-llm-pipeline.md) 与 [03-audio-hotkey-and-insertion.md](./03-audio-hotkey-and-insertion.md)，覆盖从按下快捷键、采集 PCM16、Larky 双擎交互、LLM 纠错到光标上屏的完整闭环。
3. **打磨灵动岛交互与诊断底座**：阅读 [04-dynamic-island-and-ui-design.md](./04-dynamic-island-and-ui-design.md) 与 [05-storage-security-and-cli.md](./05-storage-security-and-cli.md)。
4. **按四大产品里程碑启动 TDD 编码**：严格遵循 [06-quality-gates-and-tdd-roadmap.md](./06-quality-gates-and-tdd-roadmap.md) 的 **M1（零云端满血灵动岛 + 权限与固定语句注入 + 性能体积达标）→ M2（Larky MAI-2-RT 实时流式上屏）→ M3（MAI-2.5 双擎协同 + 本机 Magpie 快速 LLM 纠错）→ M4（跨应用选中文字上下文捕获与语音翻译/改写）** 顺序，以「红 → 绿 → 重构」逐里程碑交付可用产品。

---

## 目录约定

| 目录 | 用途 |
| --- | --- |
| `docs/*.md` | 顶层编号架构与 TDD 开发指导文档 |
| `docs/archive/` | 后续演进中被取代或废弃的历史设计稿（保留原编号归档，不重排现役编号） |
