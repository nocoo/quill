public enum EmbeddedSkillManual {
    public static let text = """
    # quill CLI Manual (M1)

    Local diagnostic and demo CLI for Quill (macOS 14.0+, zero external dependencies).

    ## Commands
    - `quill --version` — Print current version.
    - `quill --skill` — Print this manual.
    - `quill demo [--json] [--config-dir <path>]` — Run headless local DemoMockEngine (0 network calls).
    - `quill config show [--json] [--config-dir <path>]` — Display configuration JSON.
    - `quill config set <key> <value> [--json] [--config-dir <path>]` — Atomically update a config key.
    - `quill doctor [--strict] [--json] [--config-dir <path>]` — Report environment and host-terminal TCC status.
    - `quill probe [--json] [--config-dir <path>]` — Probe Larky MAI-Transcribe-2-RT WebSocket handshake.

    ## Exit Codes
    - 0: OK
    - 1: USAGE_ERROR
    - 2: CONFIG_OR_AUTH_ERROR
    - 3: UPSTREAM_OR_NETWORK_ERROR
    - 4: IO_OR_AUDIO_ERROR
    - 5: PERMISSION_MISSING
    """
}
