# Quill

Pure SwiftPM macOS 14.0+ cloud dictation app with Dynamic Island UI, zero third-party deps, and zero Xcode (`.xcodeproj`, `project.yml`, `xcodebuild` forbidden). M1–M3, selection commands, dictation history, and Xiaomi Remote 2 Pro support shipped.

Docs: [docs/README.md](docs/README.md) · [README.md](README.md) · [CHANGELOG.md](CHANGELOG.md) · [Retrospective](Retrospective.md)

## Commands & Pitfalls

- Hooks: `bash scripts/setup-hooks.sh` enables `.githooks/*`.
- Bump version: `bash scripts/bump-version.sh [patch|minor|major|X.Y.Z] [--dry-run]`.
- Tests: pass `QUILL_TEST_MODE=1`; `L4` (`scripts/test-e2e.sh <b1-quill>`) reuses the `B1` binary without rebuilding.
- Package: `scripts/build.sh --prebuilt-dir <dir> --no-sign` (CI) or `scripts/package-release.sh --sign "<id>"` (release); never fall back to ad-hoc `-`.
- Post-release local install: after publishing a new release, install the signed app globally (`scripts/install.sh --sign "<id>" --no-launch`), symlink the bundled CLI (`ln -sfn /Applications/Quill.app/Contents/MacOS/quill ~/.local/bin/quill`), verify `quill --version`, then ask the user whether to quit the local DEV instance and launch `/Applications/Quill.app`.
- Size caps: stripped `QuillApp < 20 MB` (`B1`); `Quill.app < 20 MB` + non-empty `NSMicrophoneUsageDescription` (`P1`).
- Coverage: `bash scripts/check-coverage.sh 90 90 85` after `QUILL_TEST_MODE=1 swift test --enable-code-coverage --filter '^(QuillCoreTests|QuillSpeechMAITests|QuillSpeechGoogleTests)\.'`.

## Invariants

- APFS casing: keep GUI executable `QuillApp` and CLI executable `quill`.
- Version source: root `VERSION` (`X.Y.Z`) drives `QuillVersion.swift`, `Info.plist`, tests, and `L4`.
- Isolation: under `QUILL_TEST_MODE=1`, never touch `~/.config/larky/keys/quill.env`, `~/.config/magpie/providers.json`, host env, or external networks (loopback mock servers allowed).
- Secrets: `LARKY_API_KEY` lives only in `0600` `~/.config/larky/keys/quill.env` (or env var); Google ASR (`google`) reads read-only `~/.config/magpie/providers.json` (`google.key`) → `GEMINI_API_KEY` (pinned to `generativelanguage.googleapis.com/v1beta`, never `GOOGLE_DECISION_API_KEY`); Google Decision reuses `~/.config/magpie/providers.json` (no Keychain); never print plaintext.
- Speech providers: decoupled SwiftPM modules (`QuillSpeechMAI` default + `QuillSpeechGoogle`) depend only on `QuillCore`; switch manually via Menu Bar, Settings, or `quill config set speechProvider <mai|google>`; inspect redacted logs via `quill logs [--tail N] [--json]`.
- Magpie: `llmEnabled` defaults `true` (`127.0.0.1:3425/v1`, `group/fast` + `gemini-decision-2`); `vocabulary.json` (`0600`) caps 500.
- Skip-wait: committing during `.refining` inserts RT preview; detached shadow `group/fast` + Decision extracts hotwords.
- Upstream: omit `locales`/`diarization` on `MAI-2.5` batch; keep `User-Agent: Quill/<ver> (macOS)` (WAF 1010).
- Release: Apple Silicon `arm64` only (`x86_64`/universal forbidden); GitHub Release notes must include copy-pasteable `xattr -dr com.apple.quarantine /Applications/Quill.app && open /Applications/Quill.app` until notarized.

## Quality Exceptions

- Truth: `.github/workflows/quality-slots.yml` and `.githooks/*` (per `system1-quality`).
- `G2`/`L2` skipped (`ENABLE_G2`/`ENABLE_L2`): zero deps and no Worker runtime.
- `L1` denominator: `ObjCAudioExceptionBridge`, `QuillCore`, `QuillSpeechMAI`, `QuillSpeechGoogle`, `QuillPlatform`.
- `L1` excludes `Sources/QuillApp/**`, `Sources/QuillCLI/main.swift`, `Sources/QuillCore/CLI/EmbeddedSkillManual.swift`, `Tests/**`, `.build/**`.
