<p align="center"><img src="../assets/brand/readme-logo.png" width="128" alt="Quill logo" /></p>
<h1 align="center">Quill</h1>
<p align="center">Ultra-lightweight native macOS voice dictation app with Dynamic Island integration.</p>
<p align="center">
  <img alt="macOS 14.0+" src="https://img.shields.io/badge/macOS-14.0%2B-111827?style=flat-square&logo=apple&logoColor=white" />
  <img alt="Apple Silicon" src="https://img.shields.io/badge/Apple_Silicon-arm64-2563EB?style=flat-square" />
  <img alt="Swift 6" src="https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square&logo=swift&logoColor=white" />
  <img alt="Zero Dependencies" src="https://img.shields.io/badge/dependencies-zero-059669?style=flat-square" />
  <a href="../LICENSE"><img alt="MIT License" src="https://img.shields.io/badge/license-MIT-4B5563?style=flat-square" /></a>
</p>
<p align="center"><a href="../README.md">简体中文</a></p>

<table>
  <tr>
    <th width="50%">Light Mode</th>
    <th width="50%">Dark Mode</th>
  </tr>
  <tr>
    <td><img src="https://github.com/user-attachments/assets/46c03e28-f3d0-4ac9-a497-630456c0ea0e" alt="Quill Overview in Light Mode" /></td>
    <td><img src="https://github.com/user-attachments/assets/8991fb17-2e8a-4059-bdc5-a89398e4ad79" alt="Quill Overview in Dark Mode" /></td>
  </tr>
</table>

## What it does

Quill is a native macOS 14.0+ (Apple Silicon) menu bar dictation app bundled with the lightweight `quill` CLI. Press a global shortcut to wake a Dynamic Island waveform anchored to the physical notch, transcribe and polish your speech, and insert the result cleanly at the active cursor.

Built with **zero third-party dependencies** and **zero Xcode project files** (pure SwiftPM + Swift 6), Quill keeps its release footprint tiny and memory usage low while delivering crisp frosted-glass UI and fluid motion.

## Features

- **Dynamic Island experience**: Axially symmetric waveform tucked beneath the notch, multiline live preview draft, selection count badge, and prominent amber alerts when insertion needs fallback (`Esc` to dismiss, one-click copy).
- **Menu bar control center**: Animated live-waveform status item with one-click dictation, mode switching, latency sparklines, and quick access to History and Settings.
- **Streaming, batch & hybrid modes**: Choose low-latency streaming preview, reliable batch transcription, or default dual-engine hybrid mode; tap again while finalizing to commit the live draft immediately.
- **AI cleanup, hotwords & language control**: Optional filler-word removal, spelling fixes, and dual-pass merging with auto-learned personal vocabulary and custom mappings; supports auto/English/Chinese output and spoken language directives.
- **Selection commands & voice triggers**: Select text and speak rewrite, translate, or summarize instructions directly in place, or start a phrase with a trigger word to safely run local CLI actions.
- **Anti-interference & hardware support**: Automatically mutes system speakers during capture and restores afterward, with silence auto-stop, microphone priority controls, and native Xiaomi Bluetooth Remote 2 Pro support.
- **Local dictation history**: Keeps every dictation, rewrite, and trigger result locally for search, one-click copy, and processing inspection — or set retention to zero for incognito mode.

<p align="center">
  <img width="92%" src="https://github.com/user-attachments/assets/2f19a2fd-25ff-43d5-a8f4-e5f87ef33ed0" alt="Quill Dynamic Island states: listening, live preview, and insertion alert" />
</p>
<p align="center"><sub>Dynamic Island states: Compact listening · Multiline live preview · Amber fallback alert</sub></p>

<p align="center">
  <img width="92%" src="https://github.com/user-attachments/assets/76ac527c-d66d-4fb6-a3f2-14e32f832ac8" alt="Quill Menu Bar popover in Light and Dark modes" />
</p>
<p align="center"><sub>Menu bar popover (Light / Dark): quick dictation, mode switch, latency curves, and History shortcut</sub></p>

<table>
  <tr>
    <th width="50%">History · Light</th>
    <th width="50%">History · Dark</th>
  </tr>
  <tr>
    <td><img src="https://github.com/user-attachments/assets/4ea09243-dac1-4587-a8c1-8a5f1f678fc9" alt="Quill History view in Light Mode" /></td>
    <td><img src="https://github.com/user-attachments/assets/880ef077-6d03-44ad-8dfd-b2d0dce428c3" alt="Quill History view in Dark Mode" /></td>
  </tr>
</table>

<p align="center">
  <img width="84%" src="https://github.com/user-attachments/assets/e9a0cc16-8a19-4e96-bd47-dc6dd3963adb" alt="Quill Audio and Peripherals settings in Dark Mode" />
</p>
<p align="center"><sub>Audio & peripherals: microphone priority strategy, cues, and native Xiaomi Bluetooth Remote 2 Pro integration</sub></p>

## Usage

### Install

1. Download the latest `arm64` DMG or ZIP from [GitHub Releases](https://github.com/nocoo/quill/releases/latest) and drag `Quill.app` into `/Applications`.
2. Until notarization is enabled, run this once after copying:

```sh
xattr -dr com.apple.quarantine /Applications/Quill.app && open /Applications/Quill.app
```

### First-time setup

- Grant **Microphone** and **Accessibility** permissions under **System & Permissions** (required for global shortcuts and cursor insertion).
- Add your cloud speech gateway credential under **Cloud & Models**; run a local LLM gateway alongside it to enable smart cleanup and automatic hotword learning.
- For Launch at Login, make sure the app runs from `/Applications/Quill.app` and enable the toggle under **System & Permissions**.

## Development

### Requirements

- macOS 14.0+ (Apple Silicon) and Swift 6.0+ toolchain (no Xcode IDE required)
- `swiftlint`, `gitleaks`, `actionlint`, and `jq` for local Git hooks and quality gates

### Common commands

```sh
# Enable Git hooks
bash scripts/setup-hooks.sh

# Debug build (warnings as errors)
swift build --build-tests -Xswiftc -warnings-as-errors

# Local package and signed install
bash scripts/build.sh --no-sign
bash scripts/install.sh --sign "<codesigning-identity>"

# Bump version (root VERSION is the single source of truth)
bash scripts/bump-version.sh patch --dry-run
bash scripts/bump-version.sh patch
```

## Tests

Always pass `QUILL_TEST_MODE=1` when running tests so they never touch your Keychain, config files, or external networks:

```sh
# Static checks
swiftlint lint --strict
actionlint -shellcheck= -pyflakes= .github/workflows/*.yml

# Unit tests and coverage floor
QUILL_TEST_MODE=1 swift test --enable-code-coverage --filter QuillCoreTests
bash scripts/check-coverage.sh 90 90 85

# Integration tests
QUILL_TEST_MODE=1 swift test --filter QuillIntegrationTests
```

## Stack

| Layer | Technology | Responsibility |
| --- | --- | --- |
| Language & build | Swift 6.0 / SwiftPM | Zero-dependency, strict-concurrency modular build |
| UI & motion | AppKit / SwiftUI | Dynamic Island overlay, menu bar popover, Light/Dark settings |
| System integration | CoreAudio / CoreGraphics / Accessibility | Audio capture, global hotkeys, BLE peripherals, text insertion |
| Speech & refinement | Cloud ASR gateway + local LLM gateway | Streaming/batch transcription, cleanup, language control, hotwords |

## Documentation

- [docs/README.md](./README.md) — Detailed architecture, audio, island, and CLI docs (Chinese)
- [README.md](../README.md) — Chinese README
- [AGENTS.md](../AGENTS.md) — Repository rules, command traps, and quality gates
- [CHANGELOG.md](../CHANGELOG.md) — Release history
- [Retrospective.md](../Retrospective.md) — Incident log and lessons learned

## License

Released under the [MIT License](../LICENSE).
