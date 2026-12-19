# Changelog

All notable changes to Quill are documented in this file.
Versioning follows `X.Y.Z` with root `VERSION` as the single source of truth.

## [0.1.0] - 2026-12-19

Initial public baseline covering Milestones M1–M3 (M4 selected-text voice commands and history ring buffer UI remain planned).

### Added

- **Dynamic Island & Native UX (M1)**: Zero-dependency SwiftPM macOS 14.0+ menu bar app (`QuillApp`) with 120Hz notch-integrated Dynamic Island, 5-dimension permission model, custom shortcut recorder (`toggle` / `hold`), safe AX/Cmd+V cursor insertion, multiline transcript layout, and failure copy button.
- **Waveform & Status Polish**: Axially symmetric Quill spindle waveform, always-template 20 fps animated menu bar waveform icon, listening ready/connection prompt (`正在建立连接…` / `已连接 · 请开始说话`), calm retract close without fleeting checkmark, and steady `.refining` state with shimmer bar.
- **Realtime Cloud Dictation (M2)**: Single-key Larky Gateway integration (`MAI-Transcribe-2-RT`), four-state commit ledger, single-flight warm WebSocket pool with multi-turn reuse, 20ms audio framing, and latency telemetry.
- **Batch 2.5, Hybrid Mode & Local Magpie (M3)**: `MAI-Transcribe-2.5` batch transcription (`batchOnly`), dual-engine `hybrid` mode (`llmMerge`, `decisionSelect`, `preferBatch`), permanent local Magpie dependency (`group/fast` with `reasoning_effort: "none"` and `gemini-decision-2` via `/v1/decisions`), skip-wait instant streaming commit, and shadow `group/fast` + Decision hotword extraction into `0600` `vocabulary.json` (max 500 terms) with Settings management UI.
- **CLI & Quality Infrastructure**: `quill` CLI (`--version`, `--skill`, `demo`, `config show|set`, `doctor [--strict]`, `probe`), `0600` atomic store with `quill.lock`, `QUILL_TEST_MODE=1` test isolation, `S1`–`Z1` CI quality slots, and pre-commit / pre-push hooks.
- **Versioning Automation**: Root `VERSION` (`0.1.0`), `scripts/bump-version.sh` (`patch|minor|major|X.Y.Z|--dry-run`) syncing `QuillVersion.swift` and `Info.plist`, dynamic `VERSION` checks in `QuillModelsTests` and `scripts/test-e2e.sh`, and Settings footer version display.

### Fixed

- Preserved dark-mode menu bar icon visibility with native template rendering.
- Fixed late preview events reopening `.listeningExpanded` during `.refining` and removed dismissal flicker.
- Set explicit `User-Agent: Quill/<version> (macOS)` on batch requests to avoid Cloudflare WAF `1010` rejections.
- Routed dictation paste through `Cmd+V` for Electron apps with pre-paste target verification and clipboard diagnostics.
- Stopped low local RMS checks from aborting active live speech sessions.
