# Quill Agent Instructions

Repository-level rules for `/Users/nocoo/workspace/personal/quill`. Global rules live in user config.

## Project Facts

- Pure SwiftPM (`swift-tools-version: 6.0`, macOS 14.0+), zero third-party dependencies, zero Xcode (`.xcodeproj`, `project.yml`, `xcodebuild` forbidden).
- Targets: `ObjCAudioExceptionBridge`, `QuillCore`, `QuillPlatform`, `QuillApp` (GUI executable), `QuillCLI` (`quill` executable), `QuillCoreTests`, `QuillIntegrationTests`.
- Current phase: **Milestone 1 (M1)** — zero real cloud/LLM calls (`DemoMockEngine`), real mic envelope + Dynamic Island 120Hz UI + 5-dimension permission model + safe cursor insertion + `quill` CLI (`--version`, `--skill`, `demo`, `config`, `doctor`).
- Docs live under `docs/` (`01`..`06` + `README.md`), written in Chinese by user request.

## Local Gates & Commands

- Install hooks once: `bash scripts/setup-hooks.sh`
- `S1`: `swift build --build-tests -Xswiftc -warnings-as-errors`
- `S2`: `swiftlint lint --strict`
- `S3`: `actionlint -shellcheck= -pyflakes= .github/workflows/*.yml`
- `G1`: `gitleaks protect --staged --no-banner --redact`
- `L1`: `QUILL_TEST_MODE=1 swift test --enable-code-coverage --filter QuillCoreTests && bash scripts/check-coverage.sh 90 90 85`
- `B1`: `swift build -c release -Xswiftc -Osize -Xlinker -dead_strip && strip -x ...` (`QuillApp < 2,500,000 B`)
- `L3`: `QUILL_TEST_MODE=1 swift test --filter QuillIntegrationTests`
- `L4`: `QUILL_TEST_MODE=1 bash scripts/test-e2e.sh <path-to-b1-quill>` (zero rebuild)
- `P1`: `bash scripts/build.sh --prebuilt-dir <dir> --no-sign` (`Quill.app < 4,000,000 B`, non-empty `NSMicrophoneUsageDescription`)

## Coverage Denominator & Test Isolation

- `ObjCAudioExceptionBridge`, `QuillCore`, and `QuillPlatform` stay in the `L1` denominator.
- Exclusions are locked to: `Sources/QuillApp/**`, `Sources/QuillCLI/main.swift`, `Sources/QuillCore/CLI/EmbeddedSkillManual.swift`, `Tests/**`, `.build/**`.
- Always pass `QUILL_TEST_MODE=1` in tests; never touch user Keychain, `~/.config/larky/keys/quill.env`, or external networks in tests.

## APFS & Signing Notes

- Main GUI binary is `QuillApp`, CLI binary is `quill` to avoid case-insensitive APFS collisions.
- `build.sh` supports `--no-sign` (CI `P1`) and `--sign "<identity>"` (local Profile A / release Profile C). Never silently fall back to ad-hoc `-` when signing is requested.
