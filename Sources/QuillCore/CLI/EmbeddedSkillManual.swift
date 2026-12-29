public enum EmbeddedSkillManual {
    public static let text = """
    # quill CLI Manual

    Local diagnostic CLI for Quill (macOS 14.0+, zero external dependencies).

    ## Commands
    - `quill --version` — Print current version.
    - `quill --skill` — Print this manual.
    - `quill config show [--json] [--config-dir <path>]` — Display configuration JSON.
    - `quill config set <key> <value> [--json] [--config-dir <path>]` — Set config (`speechProvider`: `mai`|`google`).
    - `quill doctor [--strict] [--json] [--config-dir <path>]` — Report environment and host-terminal TCC status.
    - `quill probe [--json] [--config-dir <path>]` — Probe active speech provider WebSocket (`mai` or `google`).
    - `quill logs [--tail <N>] [--json] [--config-dir <path>]` — Show recent redacted speech logs (`1..500`).

    ## Exit Codes
    - 0: OK
    - 1: USAGE_ERROR
    - 2: CONFIG_OR_AUTH_ERROR
    - 3: UPSTREAM_OR_NETWORK_ERROR
    - 4: IO_OR_AUDIO_ERROR
    - 5: PERMISSION_MISSING
    """
}
