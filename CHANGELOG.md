# Changelog

All notable changes to Quill are documented in this file.
Versioning follows `X.Y.Z` with root `VERSION` as the single source of truth.

## [0.3.0] - 2026-12-19

First tagged release covering the full custom UI redesign, Echo safety/language adoption, brand logo integration, demo removal, atomic installer, and 7-round pre-release correctness/concurrency audit (`APPROVE` with zero P0/P1/P2 findings).

### Added

- **Custom UI, Frosted Glass & Brand Identity**: Rebuilt Settings dashboard (`overview`, `engine`, `shortcuts`, `vocabulary`, `history`, `about`), live Menu Bar popover panel, custom `QuillControls` (`34–38 pt` taller inputs, segments, selectors, toggles), stronger `alwaysActive` frosted glass, official Quill Monal logo across README / Menu Bar / Settings / About page, and latency sparkline telemetry.
- **Echo Safety, Chunking & Output Language**: Added `outputLanguage` (`auto`, `english`, `chinese`) with spoken directive override (skipping translation on immediate streaming commit), background audio auto-mute (`AudioMuteAdapter`) with multi-channel UID restoration, long-transcript chunking with sentence alignment, and `scripts/install.sh` atomic app-swap installer.
- **Pre-Release Hardening**: Added `ConfigDirectoryWatcher` (nonisolated background `ioQueue` + `queue` lifecycle serialization), `PendingSkipWaitCommit` synchronous capture, unified audio `OutboxItem` FIFO queue with epoch isolation, structured `PasteboardWriteResult`/`PasteboardRestoreResult` with pre-clear ownership verification and bounded `1+3` restore retry chains, and regression suites (`AuditRegressionsTests`, `RoundThreeRegressionsTests`).

### Changed

- **Removed Demo & Internal Milestone Labels**: Deleted `DemoMockEngine`, `EngineMode.demo`, `quill demo`, and UI `M1–M4` references (legacy `"demo"` config values safely decode to `.hybrid`).
- **Performance & Bundle Hygiene**: Skipped WAV accumulation in `rtOnly`, added `AppSnapshotCache`, cached completed realtime transcript prefixes, quantized Menu Bar waveform rendering, added `.drawingGroup()` on `VoiceField`, relaxed `B1`/`P1` size caps to `20 MB`, and moved `L1` coverage denominator cleanly to `ObjCAudioExceptionBridge`, `QuillCore`, and `QuillPlatform`.

### Fixed

- Fixed Swift 6 `@MainActor` executor isolation in `TextInsertionEngine.insertAsync` and extracted `ConfigDirectoryWatcher` off `@MainActor` (disassembly verified zero `isCurrentExecutor`/`reportUnexpectedExecutor` traps).
- Prevented clipboard data loss or external overwrite during clear+fail, failed restore retry, and terminate (`restoreAllOwned` returns `Bool` with stderr warning).
- Closed double-insertion, late Skip-Wait interference, duplicate Hybrid `Fast` pass, and quit-during-active-insertion races via synchronous pre-claim, bounded token sets, `activeInsertionCount`, and independent `transientNotice`.
- Preserved real handshake errors on `MaiRealtimeStreamClient.finish()`, guarded `LarkyProbeService.sanitizeErrorCode` against exact API keys, re-muted unmuted channels on same-UID retries, and verified `.typeDirectory` before `chmod 0700`.
- Ensured `AVAudioCaptureAdapter` drains frames with the captured session epoch and replays queued `.pcm`/`.commitSegment` events in FIFO order on finish; dismissed the menu bar popover before pasting and kept the latest transcript copyable after toast expiry.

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
