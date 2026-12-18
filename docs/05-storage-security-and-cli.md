# 05 · 本地存储、密钥安全与 `quill` 诊断 CLI 协议

> 状态：`v0.1-draft`（2026-12-19，定义零依赖本地持久化、隐私红线与伴生 CLI 规范）

---

## 1. 配置目录解析与测试沙箱隔离

为确保日常使用数据与自动化测试（`L1` / `L3` / `L4`）100% 物理隔离，所有路径统一经 `QuillPaths` 解析，**严禁在业务代码中硬编码 `UserDefaults.standard` 或用户主目录**：

### 1.1 根目录优先级

1. CLI 显式参数：`--config-dir <path>`
2. 环境变量：`QUILL_CONFIG_DIR`
3. 默认生产路径：`~/Library/Application Support/Quill`

目录创建强制权限 `0700`，内部所有 JSON 文件强制权限 `0600`。

### 1.2 目录文件拓扑（零第三方数据库依赖）

鉴于语音输入法的本地配置、热词表（`<= 10,000` 词）与最近环形历史（默认 `<= 50` 条）总数据量不足 `200 KB`，采用**带 `flock` 文件锁与临时文件原子重命名（Write-Temp-Fsync-Rename）的标准 `Codable` JSON 存储**，无需引入任何 SQLite 封装库：

```text
~/Library/Application Support/Quill/   (0700)
├── config.json                        (0600 · schemaVersion: 1 · 网关URL/快捷键/双擎与LLM开关)
├── vocabulary.json                    (0600 · schemaVersion: 1 · phraseList热词数组 + L0替换词典)
├── history.json                       (0600 · schemaVersion: 1 · 最近 N 条环形文本记录，可关闭)
└── quill.lock                         (0600 · App 与 CLI 并发写配置互斥锁)
```

**损坏自愈与向前兼容**：
- 每个文件顶层携带 `schemaVersion: Int`；
- 若解析遇到损坏 JSON，自动将原文件备份为 `<name>.corrupt-<timestamp>.json` 并回退内存安全默认值，绝不造成启动崩溃；
- 若遇到高于当前程序版本的 `schemaVersion`，拒绝盲目覆盖写盘以保护新版本字段。

---

## 2. 密钥管理与隐私安全不变量

### 2.1 密钥存储与读取边界

1. **生产态密钥落库**：用户在 GUI 设置页或 `quill config set-key` 输入的 Larky API Key（`lky_...`）及可选独立 LLM API Key，仅存入 macOS 系统钥匙串（`Security.framework` `kSecClassGenericPassword`，严格限定 `kSecAttrService = "com.nocoo.quill"`，**绝不访问或探测任务范围外的任何其他系统证书或 Keychain 条目**）。
2. **无头与工作站 `.env` 回退**：
   - 支持读取环境变量 `LARKY_API_KEY`、`QUILL_LLM_API_KEY`；
   - 未设置时只读回退解析 `~/.config/larky/keys/quill.env`（在 `QUILL_TEST_MODE=1` 或显式传 `--no-env-fallback` 时禁用，避免测试误读宿主机真实凭证）；
   - 测试态注入内存 `InMemorySecretStore`，CI 与本地单测**零 Keychain 弹窗、零宿主机副作用**。
3. **掩码展示（`maskLarkyApiKey`）**：
   任何 UI 状态、CLI 输出与诊断报告仅输出掩码前缀（如 `lky_a8F2x9****` + 来源 `keychain | env | file | unset`），明文密钥仅在组装出站 HTTP/WebSocket 请求头瞬间驻留局部变量。

### 2.2 隐私与音频零落盘红线

- **音频默认永不落盘**：麦克风采集的 `16kHz / Mono / Int16LE` 帧全程保存在进程内存 `PCMBufferAccumulator` 中；上屏完成或按下 `Esc` 取消瞬间立即清零释放内存缓冲，不在 `/tmp` 或 `Application Support` 留下任何 `.wav` 录音文件。
- **日志严格脱敏（`OSLog`）**：生产日志仅记录会话阶段耗时、HTTP 状态码、WebSocket 关闭码、音频帧时长与错误枚举；**严禁向日志打印 API Key、音频 Base64 载荷、光标上下文原文及用户口述文本**。
- **无痕历史选项**：用户将 `historyLimit` 设为 `0`（或开启「无痕模式」）时，立即物理删除 `history.json`，仅在进程内存保留最近 1 次结果供「重新粘贴上一次（`⌥⌘V`）」使用，退出即焚。

---

## 3. `quill` 伴生 CLI 协议规范

`Quill.app/Contents/MacOS/quill` 为零依赖原生命令行工具（用户可按需软链至 `/usr/local/bin/quill` 或 `~/.local/bin/quill`），承担三大职责：
1. **开发者与 Agent 快速自检排障**（权限、麦克风设备、Larky 双擎与 LLM 往返延迟）；
2. **离线 WAV / 文本管道基准验证**（无需人工对着麦克风说话即可重放测试音频验收双擎与纠错效果）；
3. **支撑 CI `L4: E2E` 槽位**在无头 macOS Runner 上对 `B1` 编译出的真实 Release 二进制执行黑盒端到端验证。

### 3.1 命令矩阵

| 命令 | 用途与行为 |
| --- | --- |
| `quill --version` | 输出版本号（单一事实源同步自 `QuillVersion.current`）。 |
| `quill --skill` | 输出编译期嵌入的 CLI 使用手册与 JSON Schema（0 I/O，耗时 `< 20ms`）。 |
| `quill doctor [--json]` | 只读检查本机环境：麦克风权限状态、辅助功能 `AXIsProcessTrusted`、`SecureInput` 锁定态、可用音频输入设备、Larky 凭证来源与配置目录健康度。 |
| `quill probe [--json]` | 实测云端与本地网关连通性：① 建立 Larky `MAI-Transcribe-2-RT` WebSocket 验证 `session.updated` 握手延迟（精准识别 `401` 与 `403 ip_not_allowed`）；② 若已启用快速 LLM，探活本机 Magpie `http://127.0.0.1:3425/v1`（`group/coding`）响应延迟。 |
| `quill transcribe <wav-path> [--mode hybrid\|rt\|batch] [--polish\|--no-polish] [--json]` | 读取本地 `16kHz`（或自动重采样任意采样率）WAV 文件，真实走完 `DualEngineCoordinator` + `TranscriptPostProcessor` 全链路并输出最终文本与分段耗时指标（不触发光标注入）。 |
| `quill polish <text> [--app <name>] [--window <title>] [--json]` | 针对给定原始 ASR 文本单独测试 L0 + L1 快速 LLM 纠错与防指令执行护栏行为。 |
| `quill config show \| set <key> <val> [--json]` | 查看（密钥已脱敏）或原子更新 `config.json` 配置项。 |
| `quill vocab list \| add-hotword <term> \| add-rule <from> <to> \| rm <term> [--json]` | 管理 `vocabulary.json` 中的 `MAI-Transcribe-2.5` 热词与 L0 替换规则。 |
| `quill history list [--limit N] \| clear [--json]` | 查看或清空本地识别历史。 |

### 3.2 统一 `--json` 输出信封与标准退出码

所有命令传入 `--json` 时严格输出单行或格式化 JSON 信封至 `stdout`（诊断警告输出至 `stderr`）：

```json
{
  "ok": true,
  "command": "probe",
  "data": {
    "gatewayOrigin": "https://larky.example.com",
    "keySource": "file",
    "maskedKey": "lky_9xK2mP****",
    "maiRealtime": { "ok": true, "latencyMs": 43 },
    "fastLlm": { "enabled": true, "ok": true, "latencyMs": 128, "model": "gpt-4.1-mini" }
  }
}
```

| 退出码 | 语义常量 | 触发条件 |
| --- | --- | --- |
| `0` | `OK` | 命令执行成功。 |
| `1` | `USAGE_ERROR` | 未知子命令、缺失必填参数或非法选项值。 |
| `2` | `CONFIG_OR_AUTH_ERROR` | 未配置 Larky URL / API Key、URL 违反反 SSRF 规则，或网关返回 `401`/`403`。 |
| `3` | `UPSTREAM_OR_NETWORK_ERROR` | Larky / MAI / LLM 连接超时、`5xx` 或 WebSocket 异常断开且无可用回退。 |
| `4` | `IO_OR_AUDIO_ERROR` | 指定 WAV 文件不存在、格式损坏或配置文件锁超时。 |
| `5` | `PERMISSION_MISSING` | `quill doctor --strict` 检测到必需的系统权限未授予。 |
