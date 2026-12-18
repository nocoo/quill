# 05 · 本地存储、密钥安全与 `quill` 诊断 CLI 协议

> 状态：`v0.2-reviewed`（2026-12-19，定义零依赖本地持久化、隐私红线与伴生 CLI 规范）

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

**跨进程锁与损坏自愈契约**：
- 所有对 `config.json`、`vocabulary.json`、`history.json` 的修改均通过 `quill.lock` `flock(LOCK_EX)` 包裹完整的 **Read–Modify–Write 临界区**（而非仅靠无锁 `rename` 覆盖，防止 CLI 与录音中的 App 并发修改互相冲掉新条目）；
- 每个文件顶层携带 `schemaVersion: Int`；遇到损坏 JSON 时自动重命名备份为 `<name>.corrupt-<timestamp>.json` 并回退内存安全默认值；遇到高于当前程序版本的 `schemaVersion` 拒绝盲目覆盖写盘。

---

## 2. 密钥管理与隐私安全不变量

### 2.1 密钥存储与读取边界

1. **生产态密钥按 `gatewayOrigin` 绑定落库**：用户在 GUI 设置页或 `quill config set-key --stdin` 输入的密钥，存入 macOS 系统钥匙串（`kSecClassGenericPassword`，严格限定 `kSecAttrService = "com.nocoo.quill"`，`kSecAttrAccount = "larky::\(gatewayOrigin)"` 或 `"llm::\(llmOrigin)"`；严禁通过命令行明文参数传密钥以免泄露至进程表 `ps`，**绝不访问任务范围外的任何其他系统证书或 Keychain 条目**）。
2. **全链路测试隔离模式（`QUILL_TEST_MODE=1`）**：
   - 生产态支持环境变量（`LARKY_API_KEY`）与 `~/.config/larky/keys/quill.env` 回退；
   - 当 `QUILL_TEST_MODE=1`（所有 `L1` / `L3` / `L4` 自动化测试强制开启，且子进程仅传入净化后的环境变量白名单与独占临时 `--config-dir`）时：**硬性禁止访问真实 macOS Keychain、禁止读取宿主机 `~/.config/larky/keys/quill.env`、禁止向非回环地址（非 `127.0.0.1`/`localhost`/`[::1]`）发起真实外网连接**，缺测试桩配置立即失败。
3. **掩码展示（`maskLarkyApiKey`）**：
   任何 UI 状态、CLI 输出与诊断报告仅输出掩码前缀（如 `lky_a8F2x9****` + 来源 `keychain | env | file | unset`），明文密钥仅在组装出站 HTTP/WebSocket 请求头瞬间驻留局部变量。

### 2.2 隐私与音频零落盘红线

- **应用层音频与网络零主动落盘**：麦克风 `16kHz / Mono / Int16LE` 帧仅驻留进程内存 `PCMBufferAccumulator`，所有云端与本机网关请求强制使用 `URLSessionConfiguration.ephemeral`（禁用 `URLCache` / Cookie / 凭据磁盘库，错误与重试路径绝不序列化请求体），应用自身不在磁盘写入任何录音或网络缓存文件（注：操作系统的虚拟内存交换区 OS Swap 与上游网关自身审计策略不在客户端进程承诺范围内）。
- **系统剪贴板零隐式读取红线**：普通听写快捷键与通用语音指令快捷键在任何应用（包括不暴露 AX 选区的 `.unsupportedByAX` 编辑器）下，**严禁读取 `NSPasteboard.general` 内容作为模型上下文或自动上传**；仅当用户主动触发语义独立的菜单操作「对当前剪贴板执行语音指令…」并在本地确认框核准「当前剪贴板快照 + 确切发送目的端 `<llmOrigin>`」后，才读取该绑定快照（同时受 `SecurityGate`、8,000 字上限与远端目的端授权门控约束，且输出绝不自动写回后台文档）。
- **日志严格脱敏（`OSLog`）**：生产日志仅记录会话阶段耗时、HTTP 状态码、WebSocket 关闭码、音频帧时长与错误枚举；**严禁向日志打印 API Key、音频 Base64 载荷、光标上下文原文及用户口述文本**。
- **无痕历史选项与并发一致性**：用户将 `historyLimit` 设为 `0`（无痕模式）时，在 `quill.lock` 排他锁内同步清理 `history.json` **以及该目录下所有 `history.corrupt-*.json` / 临时文件**（注：文件系统 `unlink` 非磁盘扇区或 Time Machine 取证级擦除）；进行中的会话在落盘历史前必须在锁内重新核验最新 `historyLimit > 0`，杜绝用旧内存配置把已切无痕的历史文件重新写回。

---

## 3. `quill` 伴生 CLI 协议规范

`Quill.app/Contents/MacOS/quill` 为零依赖原生命令行工具（用户可按需软链至 `/usr/local/bin/quill` 或 `~/.local/bin/quill`），承担三大职责：
1. **开发者与 Agent 快速自检排障**（权限、麦克风设备、Larky 双擎与 LLM 往返延迟）；
2. **离线 WAV / 文本管道基准验证**（无需人工对着麦克风说话即可重放测试音频验收双擎与纠错效果）；
3. **支撑 CI `L4: E2E` 槽位**在无头 macOS Runner 上对 `B1` 编译出的真实 Release 二进制执行黑盒端到端验证。

### 3.1 命令矩阵

| 命令 | 交付里程碑 | 用途与行为 |
| --- | --- | --- |
| `quill --version` | M1 | 输出版本号（单一事实源同步自 `QuillVersion.current`）。 |
| `quill --skill` | M1 | 输出与同一命令规格表自动对齐的编译期内置手册与 JSON Schema（0 I/O，`< 20ms`）。 |
| `quill demo [--json]` | M1 | 无头运行一次纯本地 `DemoMockEngine` 流式节拍自检并输出演示帧与耗时（零外网/零凭证依赖）。 |
| `quill doctor [--strict] [--json]` | M1 | 只读检查环境：配置目录锁与健康度、音频输入设备、当前进程可见的麦克风/AX/EventAccess 状态（显式标注 `attribution: "cli-host-terminal"` 以区分 `Quill.app` GUI 独立 TCC 授权）；传入 `--strict` 且缺少必需权限时返回退出码 `5`。 |
| `quill config show \| set <key> <val> \| set-key --stdin [--target larky\|llm] [--json]` | M1 | 查看（密钥脱敏）、原子更新 `config.json`，或从无回显终端/`stdin` 安全写入按 `origin` 绑定的密钥。 |
| `quill probe [--include-batch] [--json]` | M2 (WS) / M3 (Batch+LLM) | 诚实分项探测：① 测 `MAI-2-RT` WebSocket `session.updated` 握手延迟；② 传 `--include-batch`（M3+）时额外发 0.2s 合成静音 WAV 实测 `MAI-2.5` 路由；③ M3+ 启用快速 LLM 时探活本机 Magpie `group/coding`。未测项显式标 `"status": "skipped"`。 |
| `quill transcribe <wav-path> [--mode hybrid\|rt\|batch] [--polish\|--no-polish] [--json]` | M3 | 读取本地 WAV 文件走完 `DualEngineCoordinator` + `TranscriptPostProcessor` 全链路并输出文本与分段耗时（不触发光标注入）。 |
| `quill polish <text> [--selected-text <sel>] [--app <name>] [--window <title>] [--json]` | M3 / M4 | 测试 L0 + L1 本机 Magpie 纠错、防指令执行护栏，或传 `--selected-text`（M4）测试选区翻译/改写。 |
| `quill vocab list \| add-hotword <term> \| add-rule <from> <to> \| rm <term> [--json]` | M3 | 在 `quill.lock` 保护下管理 `vocabulary.json` 热词与 L0 替换规则。 |
| `quill history list [--limit N] \| clear [--json]` | M3 | 查看或加锁彻底清空本地识别历史（含异常备份文件）。 |

### 3.2 统一 `--json` 输出信封与标准退出码

所有命令传入 `--json` 时严格输出 JSON 信封至 `stdout`（`ok: false` 时包含结构化 `error: { code, message }`），诊断警告输出至 `stderr`：

```json
{
  "ok": true,
  "command": "probe",
  "data": {
    "gatewayOrigin": "https://larky.hexly.ai",
    "keySource": "file",
    "maskedKey": "lky_NSGi****",
    "maiRealtime": { "status": "ok", "latencyMs": 1032 },
    "maiBatch25": { "status": "skipped" },
    "fastLlm": { "enabled": true, "status": "ok", "latencyMs": 2139, "endpoint": "http://127.0.0.1:3425/v1", "model": "group/coding" }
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
