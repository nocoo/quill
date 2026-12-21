<p align="center"><img src="../assets/brand/readme-logo.png" width="128" alt="Quill logo" /></p>
<h1 align="center">Quill</h1>
<p align="center">Ultra-lightweight macOS native cloud dictation app with Dynamic Island integration.</p>
<p align="center"><a href="../README.md">简体中文</a></p>

## What it does

Quill is a native macOS 14.0+ menu bar voice dictation app and diagnostic CLI (`quill`). Press a global shortcut to wake a 120Hz Dynamic Island waveform anchored to the physical notch, transcribe speech in the cloud, and insert polished text safely at the active cursor.

The repository uses pure SwiftPM with zero third-party dependencies and zero Xcode project files (Swift 6 Strict Concurrency). It integrates `MAI-Transcribe-2-RT` streaming, `MAI-Transcribe-2.5` batch and dual-engine hybrid mode, permanent local Magpie cleanup with auto hotword extraction, unified output language control (`auto` / `english` / `chinese`), automatic speaker mute during dictation, and chunked long-form refinement.

## Features

- **Dynamic Island & native feel**: Axially symmetric spindle waveform, frosted-glass UI with custom controls, quantized cached menu bar animation, multiline transcript layout, unified amber/red pulsing border cues, prominent amber insertion-failure alert (`Esc` dismiss, 10s auto-dismiss, one-click copy, dedicated warning cue), instant silent exit on empty quick taps, and calm dismissal with zero flicker.
- **Multiple engine modes**: `rtOnly` (`MAI-Transcribe-2-RT` streaming with warm WebSocket reuse), `batchOnly` (`MAI-Transcribe-2.5` batch only), and `hybrid` (default dual-engine RT + Batch).
- **Hybrid merge, output language & skip-wait commit**: Supports `llmMerge`, `decisionSelect` (`gemini-decision-2` sentence selection), and `preferBatch`, plus `auto` / `english` / `chinese` output language and spoken language directives handled directly by the LLM. Pressing the shortcut or clicking the island during `.refining` commits the streaming preview immediately without translating while background hotword extraction finishes silently.
- **Permanent local Magpie, auto hotwords & history**: Bound to `http://127.0.0.1:3425/v1` by default (`group/fast` with reasoning disabled for cleanup/merge and bilingual term extraction; `gemini-decision-2` filters entries into `0600` `vocabulary.json`, capped at 500 terms) with explicit `wrong -> right` correction mappings; local dictation history (default 100 entries, set `0` for incognito) retains speech, LLM cleanup, and Decision traces with one-click copy.
- **Shortcuts, hardware & anti-interference**: Custom single-modifier or chord recording (default `Fn`, `toggle` or `hold`), spectral + streaming silence auto-stop, selection-aware voice commands, prefix trigger words for direct CLI execution, microphone pinning plus native Xiaomi Bluetooth Remote 2 Pro support (voice-key mapping, confirm-key stop, direct BLE 16kHz mic, and ~60s countdown guard), automatic speaker mute and restore, 5-dimension permission model, and verified `Cmd+V` cursor insertion.
- **Diagnostic CLI**: `quill --version`, `--skill`, `config show|set`, `doctor [--strict]`, and `probe` (supporting `--json` and `--config-dir`).

**Prerequisites**: macOS 14.0+; a single Larky Gateway API key (`lky_...`) for cloud speech recognition; local Magpie gateway (`http://127.0.0.1:3425/v1`) for `batchOnly` / `hybrid` refinement and hotword extraction.

## Usage

### Credentials

Quill reads Larky credentials from macOS Keychain (`com.nocoo.quill`) or the `0600` file `~/.config/larky/keys/quill.env`:

```sh
mkdir -p ~/.config/larky/keys
cat > ~/.config/larky/keys/quill.env <<'EOF'
LARKY_BASE_URL=https://larky.hexly.ai/mai
LARKY_API_KEY=lky_your_key_here
EOF
chmod 600 ~/.config/larky/keys/quill.env
```

You can also save the key directly to Keychain from the Settings Cloud & Models tab.

### Launch & CLI examples

Fresh installs default to `engineMode: "hybrid"` (ready once a Larky API key is configured):

```sh
# Build and launch locally (use --sign "<identity>" for persistent TCC permissions)
bash scripts/build.sh --no-sign
open build/release/Quill.app

# Inspect status, switch to hybrid mode, or probe the gateway
build/release/Quill.app/Contents/MacOS/quill --version
build/release/Quill.app/Contents/MacOS/quill config show --json
build/release/Quill.app/Contents/MacOS/quill config set engineMode hybrid
build/release/Quill.app/Contents/MacOS/quill config set hybridMergeStrategy llmMerge
build/release/Quill.app/Contents/MacOS/quill doctor --strict --json
build/release/Quill.app/Contents/MacOS/quill probe --json
```

When opening an unsigned or downloaded `Quill.app`, clear quarantine first if needed: `xattr -dr com.apple.quarantine /path/to/Quill.app`.

## Development

### Requirements

- macOS 14.0+ and Swift 6.0+ toolchain (no Xcode GUI or `.xcodeproj`)
- `swiftlint`, `gitleaks`, `actionlint`, and `jq` for local hooks and CI gates

### Setup & build

```sh
# Install Git hooks (pre-commit and pre-push)
bash scripts/setup-hooks.sh

# Debug build with warnings as errors
swift build --build-tests -Xswiftc -warnings-as-errors

# Release build and package (GUI is QuillApp, CLI is quill to avoid APFS collisions)
swift build -c release -Xswiftc -Osize -Xlinker -dead_strip
bash scripts/build.sh --sign "<codesigning-identity>"
```

### Versioning

Root [VERSION](../VERSION) is the single authoritative version (`v0.5.0`), synced across `QuillVersion.swift`, `Info.plist`, CLI `--version`, the Settings footer, and E2E checks:

```sh
# Preview the next version without modifying files
bash scripts/bump-version.sh --dry-run
bash scripts/bump-version.sh minor --dry-run

# Update VERSION, QuillVersion.swift, and Info.plist together
bash scripts/bump-version.sh patch
bash scripts/bump-version.sh minor
bash scripts/bump-version.sh major
bash scripts/bump-version.sh 0.3.1
```

Release history is maintained in [CHANGELOG.md](../CHANGELOG.md).

## Tests

Always pass `QUILL_TEST_MODE=1` so tests never touch user Keychain, `~/.config/larky/keys/quill.env`, or external networks:

```sh
# Static checks and secret scan
swiftlint lint --strict
actionlint -shellcheck= -pyflakes= .github/workflows/*.yml
gitleaks protect --staged --no-banner --redact

# Unit tests and coverage floor check
QUILL_TEST_MODE=1 swift test --enable-code-coverage --filter QuillCoreTests
bash scripts/check-coverage.sh 90 90 85

# Integration tests and black-box E2E (L4 reuses the prebuilt B1 quill binary)
QUILL_TEST_MODE=1 swift test --filter QuillIntegrationTests
QUILL_TEST_MODE=1 bash scripts/test-e2e.sh <path-to-b1-quill>
```

Coverage denominator rules, locked exclusions, and CI gate exceptions live in [AGENTS.md](../AGENTS.md).

## Stack

| Component | Responsibility |
| --- | --- |
| Swift 6.0 / SwiftPM | Zero-dependency build, strict concurrency, modular targets |
| AppKit / SwiftUI | 120Hz notch Dynamic Island, template menu bar icon, MVVM Settings UI |
| ObjC/C Bridge (`ObjCAudioExceptionBridge`) | Audio exception guard and lock-free SPSC atomic ring |
| AVFoundation / CoreGraphics / AX | Mic capture, global shortcut tap, clipboard ownership & cursor insertion |
| Larky Gateway | `MAI-Transcribe-2-RT` streaming WebSocket & `MAI-Transcribe-2.5` batch |
| Local Magpie Gateway | `group/fast` cleanup/merge/terms & `gemini-decision-2` selection/hotwords |

## Documentation

- [docs/README.md](./README.md) — Architecture & TDD specification index (`01`–`06`, Chinese)
- [README.md](../README.md) — Chinese README
- [AGENTS.md](../AGENTS.md) — Repository rules, command traps, and quality exceptions
- [CHANGELOG.md](../CHANGELOG.md) — Version history
- [Retrospective.md](../Retrospective.md) — Incident log and lessons learned

## License

Released under the [MIT License](../LICENSE).
