# Changelog

All notable changes to Quill are documented in this file.
Versioning follows `X.Y.Z` with root `VERSION` as the single source of truth.

## [0.6.3] - 2026-12-31

Patch release introducing unified Glacier Ivory segmented waveforms across the Dynamic Island and Menu Bar panel, direct microphone switching in the Menu Bar popover, complete single-line rendering for the `复制 ⌘C` failure-dialog button, and a static Menu Bar status icon with zero WindowServer fence overhead.

### Added

- **Menu Bar Direct Microphone Switcher**: Replaced the `实时 / 批量 / 双引擎` engine selector in `MenuBarPopoverView` with a compact microphone picker (`自动优先内建`, `跟随系统默认`, and detected input devices including built-in, default, wired, and Xiaomi Remote BLE microphones via `MicrophoneQuickMenuBuilder` and `SettingsViewModel.selectMicrophoneOption(_:)`) and moved the engine mode readout to the bottom details section. Guarded `MenuBarPanelController` local mouse dismissal so clicking items inside an open `NSMenu` popup no longer dismisses the popover prematurely.

### Changed

- **Unified Glacier Ivory Segmented Waveforms**: Introduced `GlacierWaveformEngine` (`GlacierWaveformMotion` + `GlacierWaveformCanvas`) shared by `VoiceField` (19×8 segments) and `IslandSpectrum` (9×5 segments), replacing continuous curves with high-contrast, volume-responsive, center-axis symmetrical micro-ticks featuring a 5-stop Glacier Ivory luminance gradient (`#2658E8` → `#389DFF` → `#7CE2FF` → `#DBF7FF` → `#FFFFFF`), noise-floor gating, and soft frost-white peak-hold caps.
- **Static Menu Bar Status Icon**: Restored the original static 5-spindle template icon in `MenuBarPanelController` and removed the recording timer redraw loop to eliminate macOS `NSSceneStatusItem` WindowServer fence contention during dictation.

### Fixed

- **Yellow Warning Dialog `复制 ⌘C` Button Clipping**: Added single-line non-wrapping layout constraints to `IslandCopyButton` and widened the `.copy` Dynamic Island header in `NotchIslandView` so the `复制 ⌘C` label and shortcut badge render cleanly without truncation or wrapping.

## [0.6.2] - 2026-12-30

Patch release introducing a decoupled multi-provider speech architecture with Google Gemini (`gemini-transcribe-live-1` + `gemini-transcribe-1`) alongside default Microsoft MAI, structured speech diagnostics (`quill logs`), Google Live streaming optimizations, Return-to-commit skip-wait, and `⌘C` quick-copy on insertion-failure alerts.

### Added

- **Decoupled Multi-Provider Speech Architecture & Google Gemini Provider**: Extracted provider-agnostic speech contracts, unified warm connection pool (`SpeechWarmConnectionPool`), outbound PCM pump, and user-facing error presentation into `QuillCore`, isolating `QuillSpeechMAI` (default) and `QuillSpeechGoogle` (`gemini-transcribe-live-1` realtime + `gemini-transcribe-1` batch) as independent SwiftPM modules with zero cross-provider dependencies. Added manual provider switching in Menu Bar, Settings, and CLI (`quill config set speechProvider <mai|google>`), read-only Google key reuse from `~/.config/magpie/providers.json` (`google.key` → `GEMINI_API_KEY`), and redacted diagnostics (`quill logs [--tail N] [--json]`).
- **Return Skip-Wait During Refinement**: Enabled main Return and Keypad Enter during `.refining` whenever a committable realtime preview is visible (for all users, not only connected remotes), swallowing paired key-down/key-up events to insert live text immediately without leaking stray newlines.
- **`⌘C` Quick-Copy on Insertion-Failure Alerts**: Added global `⌘C` interception while persistent failure alerts (such as the yellow focus-lost warning dialog) are displayed, triggering clipboard copy, a spring morph animation to「已复制」, a confirmation sound cue (`cue-copy.wav`), and automatic dismissal.

### Fixed

- **Google Gemini Live Streaming & Warm Pool**: Coalesced outbound PCM to 100 ms frames (3,200 bytes) inside `GoogleRealtimeStreamClient`, passed bilingual BCP-47 `languageCodes` hints (`["cmn-Hans-CN", "en-US"]` for auto/Chinese, `["en-US"]` for English) to both Live and Batch requests, normalized CJK interim spacing and deduplicated identical preview frames, extended post-`ACTIVITY_END` finalization grace with partial interim salvage, and prevented mid-recording warm pool invalidation and duplicate `warmPoolPrewarmed` logs.
- **Spoken Language Directive False Triggers**: Restricted `MagpieCleanupClient` spoken language directives to standalone leading/trailing clauses so mid-sentence Chinese references (such as mentioning English formatting) no longer trigger unintended translation.
- **CLI Diagnostic Log Flushing**: Flushed asynchronous `SpeechDiagnosticLogger` writes before short-lived `quill` CLI commands exit.

### Chore

- **CI**: Switched macOS quality jobs to `mini-m4` self-hosted runners.

## [0.6.1] - 2026-12-24

Patch release isolating `CGEventTap` on a dedicated high-priority RunLoop thread and eliminating silent mid-dictation cancellation under heavy macOS WindowServer contention.

### Fixed

- **Dedicated Event Tap Thread & Timeout Recovery**: Moved `CGEventTapAdapter` off `CFRunLoopGetMain()` onto a dedicated `.userInteractive` `EventTapRunner` thread (`ai.hexly.quill.eventtap`) with lock-protected state and FIFO `DispatchQueue.main.async` hotkey delivery, preventing main-thread UI/WindowServer stalls from triggering `tapDisabledByTimeout` and leaking held remote keys. Added `EventTapTimeoutRecovery` to reconcile tracked keys against live `CGEventSource` hardware state on tap re-enable—never synthesizing `Escape` to silently discard active dictation in `toggle` or `hold` mode.
- **Menu Bar Status Item Fence Contention**: Throttled `MenuBarPanelController` active wave icon updates from `65ms` to `160ms` (matching the 6 Hz wave cadence) to reduce synchronous `NSSceneStatusItem` WindowServer fence stalls during recording.

### Chore

- **CI**: Updated `base-ci` reusable workflow reference to `v2026.29`.

## [0.6.0] - 2026-12-23

Minor feature release adding lossless ALAC local audio recording cache synchronized with dictation history (playback and one-click MAI-2.5 Batch + LLM retranscription), delayed post-edit multimodal Decision learning, unified `-16 dBFS` front-end loudness normalization, hotword vocabulary heatmaps/locks/retirement with automatic Decision 2 audits, file-only credential storage, and comprehensive runtime resource compression.

### Added

- **Lossless History Audio Cache, Playback & Batch Retry**: Persists original 16 kHz mono 16-bit PCM recordings as bit-exact Apple Lossless ALAC `.m4a` (`0600`, ~50% smaller than raw WAV, with full `.wav` read compatibility and fallback) in `~/Documents/Quill/Recordings/` (or `<configDir>/recordings/` under `QUILL_TEST_MODE=1` / custom `--config-dir`) synchronized with `historyLimit` — including failed cloud ASR sessions so speech is never lost. Added `HistoryAudioPlayer`, a Finder folder button (`打开录音目录`), in-card play/stop controls with duration, and bounded off-MainActor one-click「重跑」to re-run `MAI-Transcribe-2.5` batch transcription + Magpie LLM cleanup + Decision hotwords in place.
- **Delayed Post-Edit Decision & Multimodal Audio Learning**: Defers `gemini-decision-2` evaluation across a lightweight post-insertion AX observation window (up to 10s; settles early on submit/clear, focus change, next dictation, or 2s idle after edits; skips silently when AX is unreadable). When the user edits inserted text, runs an async `group/fast` proposal pass to extract complete Chinese/English candidate terms and `wrong → right` mappings, then evaluates the full 4-stage trace (`RT / Batch / LLM / User Final`) in a single Layout C 3-way Decision request. Defaults to Google's native `/v1beta/decisions` endpoint with inline 16 kHz WAV audio (`decisionRoute: .googleNative`) reusing Magpie's Google provider key from `~/.config/magpie/providers.json` (zero extra Keychain prompts) with automatic fallback to local Magpie `/v1/decisions` text mode (`decisionRoute: .magpieProxy`).
- **Hotword Heatmaps, Locks, Reversible Retirement & Decision 2 Audit**: Expanded `HotwordVocabulary` with unified 500-term active lifecycle (`Active`, `Locked` with manual additions default-locked, and a reversible 200-term `Retired` holding/blocklist pool), longest-match non-overlapping hit tracking with one-time history backfill, GitHub 5-level green Heatmap tiles + sort controls + collapsible bottom「淘汰词」panel, incremental Decision overlap retirement, and silent full-dictionary Decision 2 audits every 20 auto-learned terms (with manual「整理词典」trigger).
- **Menu Bar Vocabulary Shortcut**: Added a quick-access「热词词典」toolbar button directly left of「历史记录」in `MenuBarPopoverView`.

### Changed

- **Runtime Resource Compression (BLE, Storage, Audio & UI)**:
  - Bounded absent-device Xiaomi Remote BLE discovery to zero active scans when the BLE mic is unselected and at most 2 × 10s windows (4s apart) before `.standby` when selected or manually reconnected, while protecting in-flight handshakes (`reconnectIfNeeded`).
  - Moved ALAC encoding off MainActor and outside `flock` onto a serial `historyIOQueue` (with `clearEpoch` cancellation and graceful drain on quit), skipped no-op vocabulary writes, seeded `"观察编辑中…"` directly in initial history, combined Decision vocabulary mutations into a single atomic transaction, switched `history.json`/`vocabulary.json` to compact JSON, replaced directory-wide sweeps with O(1) eviction diffs (preserving unindexed recordings across corrupt-index recovery), and added seqlock `stat()` fingerprinting in `ConfigDirectoryWatcher`.
  - Cleared stranded WAV buffers via `defer` on cancelled/failed turns, disabled discarded RT packetization in `batchOnly` mode while pinning a single `activeTurnConfig` per turn, capped Decision-only WAV recording at 4 MiB, performed loudness soft-limiting in place, fused BLE ADPCM smoothing without intermediate buffers, and backed off failed auto-audits (`5m → 15m → 30m`) and background permission polling (`30s`).
  - Deferred Menu Bar history decoding until the History tab opens, capped concurrent retranscriptions at 2, cached Magpie reachability for 15s (bypassed on manual recheck), reduced `VoiceField` rendering to 30 Hz × 11 strands, disabled `alwaysActive` on Settings materials, and lazily initialized CLI networking.

### Fixed

- **LLM Fallback Diagnostics**: Populated explicit `failureReason` classifications in `MagpieCleanupClient` (`HTTP <status>`, `超时 <ms>ms`, `连接失败`, `响应解析失败`, `安全护栏拦截`, `分块超时`) and persisted/displayed `HistoryLLMTrace.failureReason` in `HistoryEntryCard` summaries and details.
- **CoreAudio Deprecated API Cleanup**: Replaced deprecated `kAudioHardwarePropertyDeviceForUID` in `AudioMuteAdapter` with `kAudioHardwarePropertyTranslateUIDToDevice`.
- **Start Cue Readiness Timing**: Deferred the start audio cue (and post-cue background mute) until both microphone capture and speech service readiness (`session.updated` for realtime/hybrid, fallback activation, or batch readiness) complete, preventing premature start tones during connection setup or chord grace windows.
- **File-Only Credential Storage (No Keychain)**: Removed macOS Keychain (`SecItem*`) reads and writes from `LarkyCredentialStore` so unsigned/development builds no longer hit Keychain ACL prompts; Settings now atomically reads, saves, and clears `LARKY_API_KEY` directly in `0600` `~/.config/larky/keys/quill.env` (with `LARKY_API_KEY` env fallback).
- **Unified Front-End Loudness Normalization (`-16 dBFS`) & Auto-Stop Fix**: Added a device-agnostic `AudioLoudnessNormalizer` (90 Hz high-pass filter, speech-gated slow AGC targeting `-16 dBFS` across `-14 dB` to `+33 dB` with per-device remembered gain, gentle pause noise attenuation, and `tanh` soft limiter) ahead of resampling, spectrum analysis, ASR, and WAV recording so quiet Bluetooth mics (including Xiaomi Remote 2 Pro) and hot close-range USB mics both deliver consistent `-16 dBFS` speech with zero clipping or noise pumping. Extended `SpeechSpectrumAnalyzer` floor to `-58 dBFS` and updated `SpeechEndpointDetector` to weight mid-voice peaks without penalizing male fundamental pitch (80–220 Hz), eliminating mid-sentence silence auto-stop false triggers while preserving fan-noise rejection.
- **Dynamic Island Transcript Wrap Stability & Logger Subsystem**: Replaced the conflicting `ScrollView` / `defaultScrollAnchor` / `proxy.scrollTo` layout in `IslandTranscript` with a synchronous `TranscriptViewportLayout` and unified `.medium` weight across confirmed and hypothesis text, eliminating vertical jump/jitter on line wrap while scrolling smoothly upward; updated the remaining `NotchIslandController` logger subsystem to `ai.hexly.quill`.

## [0.5.3] - 2026-12-23

Patch release fixing post-grant Accessibility text insertion and adding proactive restart guidance when macOS WindowServer caches a stale PostEvent denial.

### Fixed

- **Post-Grant Accessibility Insertion & Restart Prompt**: Aligned `AXPasteboardAdapter` post-event checks with `PermissionsAdapter` (`CGPreflightPostEventAccess() || (trusted && eventTapActive)`) so Quill no longer self-blocks `Cmd+V` insertion on a stale WindowServer cache; added `PermissionsSnapshot.needsRestartForInsertion` to surface honest restart-needed status in Menu Bar, Sidebar, and「系统与权限」with a one-click「立即重启」action and automatic one-time restart prompt upon granting Accessibility.

## [0.5.2] - 2026-12-23

Patch release migrating the macOS bundle identifier, Keychain service, and internal identifiers to `ai.hexly.quill`, alongside island panel stability, Menu Bar history shortcut, UI truncation fixes, and refreshed bilingual READMEs.

### Changed

- **Bundle & Service Identifier Migration (`ai.hexly.quill`)**: Migrated `CFBundleIdentifier` (`Info.plist`), `QuillVersion.bundleIdentifier` / `cliBundleIdentifier`, `codesign` identifiers (`scripts/build.sh`), Keychain service (`LarkyCredentialStore`), Xiaomi Remote BLE microphone UID (`ai.hexly.quill.remote.ble.xiaomi`), pasteboard session type, `NSError` domain, `DispatchQueue` labels, CI/pre-push assertions, tests, and documentation from `com.nocoo.quill` to `ai.hexly.quill`.
- **Menu Bar & Documentation**: Replaced the Menu Bar copy button with direct History access (`SettingsTab.history`) and rewrote bilingual `README.md` / `docs/README.en.md` with updated screenshots.

### Fixed

- **Warm Island Panel & UI Truncation**: Hardened warm `NotchIslandPanel` lifecycle guards and anomaly logging; prevented metric and picker label truncation in `LatencyTrends` and `SettingsDevicesPage`.

## [0.5.0] - 2026-12-21

Minor feature release adding native Xiaomi Bluetooth Remote 2 Pro integration (shortcut mapping, 13-key capture, direct BLE 16kHz voice mic, confirm-key stop, and 60s countdown guard), full local dictation history with speech/LLM/Decision traces, insertion-failure recovery alerts, unified pulsing Dynamic Island border cues, and a grouped Settings sidebar separating local hardware from cloud/model configuration.

### Added

- **Xiaomi Bluetooth Remote 2 Pro Native Support**: Added `RemoteKeyMappingAdapter`, `RemoteHIDCaptureAdapter`, `RemoteControlManager`, `RemoteATVVProtocol`, and `RemoteBLEAudioAdapter` to remap the top-right voice button directly to Quill (or Fn/F19) without affecting the Mac keyboard, stop active dictation with the center confirm button, capture all 13 remote keys for future bindings, stream 16kHz BLE ADPCM voice audio natively without third-party virtual soundcards, and display a ~60s countdown guard (yellow border warning during the final 10s).
- **Dictation History & Traces**: Added `DictationHistoryModels`, atomic `0600` `history.json` persistence (default 100 entries, configurable `0` for incognito), `SettingsHistoryPage`, and `HistoryEntryCard` displaying raw speech transcripts, LLM cleanup output, Decision hotword traces, and one-click copy, plus unified centered `QuillEmptyState` views across empty pages.
- **Insertion-Failure Recovery Alert**: Added a prominent amber floating copy alert when cursor insertion fails due to focus loss (`Esc` dismiss, 10s auto-dismiss, one-click copy button, and dedicated warning cue `cue-warning.wav`).
- **Grouped Settings Sidebar & Devices Page**: Refactored `SettingsTab` with `SettingsSection` (`工作台` / `本机与硬件` / `远程与智能`, `⌘1`–`⌘8`, bottom utility links for permissions and About), extracted `SettingsDevicesPage` (`音频与外设`), `SettingsControlsPage` (`操控与灵动岛`), `SettingsSystemPage` (`系统与权限`), and `SettingsCloudPage` (`云端与模型`).
- **Local Dev Badge**: Added `QuillVersionBadge` showing a neutral `DEV` pill when launched from local build paths outside `/Applications` while displaying `vX.Y.Z` for installed releases.

### Changed

- **Unified Pulsing Border Cues, Audio-Reactive Voice Waves & Select Controls**: Replaced height-expanding island notice banners with pulsing yellow/red border alerts; upgraded `VoiceField` in Menu Bar and Settings Overview to 60Hz multi-band audio-reactive traveling silk waves with asymmetric attack/release smoothing and idle pause; unified custom `QuillSelectMenu` styling (34pt dropdown rows, shortened Xiaomi Remote mic label), accent blue consistency across Menu Bar and Settings, and centered red stop button icons across Island and Menu Bar.
- **Documentation Refresh**: Refreshed `README.md`, `docs/README.en.md`, and architecture docs to reflect current features and tab names cleanly.

### Fixed

- **Silent Quick-Tap Abort**: Aborted empty/silent double-taps immediately without invoking ASR or LLM recognition.
- **Non-Notch Island Stop Hit Area**: Kept Dynamic Island panel hit bounds synchronized so the stop button remains reliably clickable in floating (non-notch) mode.

## [0.4.3] - 2026-12-20

Patch release hardening CoreAudio/Bluetooth microphone lifecycle, candidate fallback ordering, and teardown safety without changing architecture or adding dependencies.

### Fixed

- **Deadlock-Free Teardown & Sleep Handling**: Sealed ring buffer epochs immediately in `AVAudioCaptureAdapter.finish(includeWAV:)` and moved HAL `AudioUnit` disposal onto `controlQueue.async` so concurrent Bluetooth disconnects cannot AB-BA deadlock UI teardown; synchronized `deinit` via `DispatchSpecificKey`; added `NSWorkspace.willSleepNotification` cancellation so active dictation releases audio hardware cleanly before sleep.
- **CoreAudio Device Lifecycle & Interrupt Recovery**: Switched `AudioInputDeviceManager.deviceID(forUID:)` from deprecated `kAudioHardwarePropertyDeviceForUID` to `kAudioHardwarePropertyTranslateUIDToDevice`; filtered offline (`kAudioDevicePropertyDeviceIsAlive`) and hidden (`kAudioDevicePropertyIsHidden`) devices; detected exclusive hog mode (`kAudioDevicePropertyHogMode`) and Bluetooth LE transport; debounced `InputDeviceWatcher` refreshes by `100ms`.
- **Smart Candidate Fallback & Live Monitoring**: Added `AudioDeviceTransportKind` and `MicrophoneSelectionResolver.orderedCandidates` ranking `builtIn > wired > other > bluetooth > virtual` (penalizing hogged devices and skipping offline ones); added multi-candidate fallback in `HALInputSession`, removed `kAudioDevicePropertyDeviceIsAlive` / `kAudioDevicePropertyNominalSampleRate` listeners before `AudioOutputUnitStop`/`Uninitialize`/`Dispose`, guarded listener callbacks with a locked epoch token, and surfaced consecutive `AudioUnitRender` failures (`10` frames) plus post-start offline checks as transient notices.

### Changed

- **Quality Gates & Docs**: Tightened `pre-commit.sh` docs-only fast path, deduplicated `pre-push.sh` ref checks cleanly on Bash 3.2, added `arm64`-only `lipo` assertions in `P1`, and synced `AGENTS.md` / README notes.

## [0.4.2] - 2026-12-20

Patch release adding an opt-in Launch at Login toggle, instant Accessibility permission re-checking without restart, and a branded Larky/Magpie setup guide with live Magpie reachability checks.

### Added

- **Launch at Login (Default Off)**: Added `LaunchAtLoginAdapter` (`SMAppService.mainApp`, disabled in `QUILL_TEST_MODE=1`) and `SettingsViewModel+System`, surfaced as「启动 → 开机自动启动」in `SettingsShortcutsPage` with a direct「打开登录项设置」shortcut when macOS requires approval.
- **Branded Larky / Magpie Setup Guide**: Added `SetupGuideCard` (Quill logo, 3-tier Larky key resolution order, live Magpie status, copyable template command with no secrets, and `github.com/nocoo/quill#使用` link), shown in `SettingsOverviewPage` and `SettingsEnginePage` whenever Larky API Key is unset or Magpie is unreachable.
- **Live Magpie Reachability Check**: Added `GET <llmBaseURL>/models` (`1.5s` timeout, skipped in `QUILL_TEST_MODE=1`), feeding honest `Magpie`/`Decision` indicators in `OverviewServices` and「Magpie 未连接」in `MenuBarPopoverView`.

### Fixed

- **Accessibility Permission Recheck Without Restart**: Switched `PermissionsAdapter` to `AXIsProcessTrustedWithOptions([promptKey: false])` and treated a live `.defaultTap` as proof of `postEventAccess` when WindowServer caches a stale negative `CGPreflightPostEventAccess()`; wired `permissionsRefresher` to `refreshPermissionsAndReattach()` and triggered rechecks on `SettingsWindowController.windowDidBecomeKey` and `applicationDidBecomeActive`.
- Updated the `SettingsEnginePage` credential tooltip to document all three sources (Keychain `com.nocoo.quill` → `LARKY_API_KEY` env → `0600` `~/.config/larky/keys/quill.env`).

## [0.4.1] - 2026-12-20

Patch release optimizing `arm64` bundle size without changing runtime behavior or architecture (zero new dependencies).

### Changed

- **Smaller `AppIcon.icns` (`773 KB` → `283 KB`)**: Updated `scripts/make-icon.swift` to write deduplicated `icns` slots directly (JPEG 2000 for `128–1024 px` Retina/high-DPI slots with alpha preserved, PNG for `16–64 px`), removing duplicate `ic09`/`ic14` and `ic08`/`ic13` payloads and dropping the intermediate `iconutil` round-trip in `scripts/build.sh`.
- **Full Executable `strip` (`strip -x` → `strip`)**: Updated `scripts/build.sh`, `scripts/package-release.sh`, `scripts/install.sh`, `scripts/pre-push.sh`, and `quality-slots.yml` (`B1`) to remove non-essential global symbol table entries from `QuillApp` (`2.24 MB` → `2.04 MB`) and `quill` (`1.13 MB` → `0.93 MB`). Overall `Quill.app` drops from `4.22 MB` to `3.35 MB` (`-20.7%`); DMG `2.4 MB` → `1.9 MB`, zip `2.1 MB` → `1.6 MB`.

## [0.4.0] - 2026-12-20

Minor feature release adding microphone selection, trigger words with safe direct CLI execution, restrained audio cues, automatic selection-aware voice commands across native/Electron/Chromium/Gecko apps, spectral + streaming endpoint auto-stop, and Settings/Menu Bar UI polish.

### Added

- **Microphone Selection (`autoBuiltIn` / `systemDefault` / `specific`)**: Added `AudioInputDeviceManager` and `HALInputSession` to inspect CoreAudio input devices, pin by UID with automatic fallback, prevent Bluetooth SCO/HFP quality drops, and expose device strategy controls in Settings.
- **Trigger Words & Safe CLI Runner**: Added `TriggerWordRule` (up to 32 rules), `TriggerCommandRunner` (direct `Process` execution without shell, `{text}` placeholder or `stdin`, API-key scrubbing, timeouts), automatic hotword injection for enabled trigger phrases, and the `触发词` Settings management page.
- **Selection-Aware Voice Commands**: Added automatic selection detection on the primary hotkey (plus explicit command shortcut), `AXManualAccessibility` / `AXEnhancedUserInterface` opt-in for Electron/Chromium/Gecko apps with `AXTextMarkerRange` fallback and `0.5s` messaging timeouts, `autoSelection` skip-wait protection during `.refining`, and verified paste replacement (`commandVerifiedSelectionPaste`).
- **Spectral + Streaming Endpoint Auto-Stop**: Added `SpeechEndpointDetector` with online voice-template spectral calibration tied to streaming ASR updates and configurable `autoStopSilenceSeconds` (`关闭 / 1.5s / 2s / 3s / 5s`, default `3s`).
- **Dictation Audio Cues**: Added restrained synthesized start/stop cues (`cue-start.wav`, `cue-stop.wav`), `AudioCueAdapter`, `scripts/generate-cues.py`, and Settings toggle + preview button.
- **Release Packaging**: Added `scripts/package-release.sh` producing an Apple Silicon (`arm64`-only) drag-and-drop macOS `.dmg` (with `/Applications` symlink and install instructions), metadata-preserving `.zip` (`ditto`), and `SHA256SUMS.txt`.

### Changed

- **Settings Window & Menu Bar Consistency**: Switched Settings to a unified macOS toolbar (`toolbarStyle = .unified`, `titlebarSeparatorStyle = .none`) aligned with the sidebar logo/grid, aligned `PageHeader` below the `52 pt` toolbar so top-right buttons receive full hit area, added tactile visual feedback on `ToolbarAction` buttons (permission refresh spin/tint, honest prewarm state icons, copy checkmark), and aligned Menu Bar popover frosted glass (`.underWindowBackground` + `QuillTheme.canvas.opacity(0.46)`) and `.tint(QuillTheme.action)` with the main window.
- **Island Selection Prompt & Stability**: Moved selection count badge below the hardware notch for clear readability on MacBook Pro displays, stopped fixed-height jitter across Settings pages (`触发词`, `热词词典`, `双擎与纠错`, `关于`, `ProbeButton`), and skipped empty-audio LLM cleanup passes.

### Fixed

- Fixed realtime tail truncation by padding trailing silence before final commit.
- Smoothed Dynamic Island opening animation and corner reveal, warmed the panel proactively, and rebuilt the warm `NSPanel` on display/wake/session-activate notifications when idle.
- Fixed editable selection replacement falling back to unprovable direct AX writes by routing through verified paste and surfacing `failureReason` diagnostics.
- Fixed `SettingsRootView` unified toolbar overlap blocking clicks on the top-right `概览` buttons and fixed `ToolbarAction` missing feedback when state was already ready/warm.
- Fixed delayed VS Code / Cursor accessibility tree opt-in and `.apiDisabled` / `AXSecureTextField` short-circuits.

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
