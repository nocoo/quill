# Retrospective

Incident and pitfall log for Quill.

## 2026-12-19

- **Pre-implementation docs review (5 rounds)**: Tightened target authorization prior to channel selection, checked UTF-16 range validation without signed overflow or lossy decoding, separated `finishCapture` vs `abortCapture` on the SPSC ring buffer, enforced `HoldPendingChord` zero-network window for shared modifier chords, and separated `isDrainSettled` from `isCompleteSuccess` (including itemless commit errors) in the RT ledger.
- **base-ci alignment**: Updated workflows from `v2026.26` to `v2026.27` (`a8a318475855b73cf5bdb642ddacb6d5dad5670c`) matching the current verified pin in sibling repo `loft`.
- **actionlint `if: false`**: `actionlint 1.7.12` flags constant `if: false` as `[if-cond]`; switched `G2` and `L2` to `if: ${{ vars.ENABLE_G2 == 'true' }}` and `if: ${{ vars.ENABLE_L2 == 'true' }}`.
- **ObjC `@catch` llvm-cov counter & umbrella header**: Clang on arm64 reports `lines=53%` inside `@catch` even when `branches=100%` executes; `ObjCAudioExceptionBridge` stays in the L1 denominator alongside Swift modules (overall 95%+). Also added `#import "QuillAudioAtomics.h"` to the umbrella header for SwiftPM explicit modules.
- **TDD catches during M1 implementation**:
  - `QuillConfig.apply` originally mutated `self` before `validate()`, leaking invalid state; changed to copy-validate-commit.
  - `AudioRingBuffer` epoch advancement used an extra non-atomic store after `fetch_add`; switched to a single `memory_order_acq_rel` fetch-add in C11 (`QuillAudioAtomics.c`) for macOS 14+ compatibility.
  - `DictationSessionCoordinator` needed `withGeneration(_:)` when promoting from `holdPendingChord` (gen 0) to an active session (gen 1+) so `TextInsertionEngine` does not misclassify the session as cancelled.
  - `TextInsertionEngine.scheduleRestore` required `@escaping` for `DispatchQueue.main.asyncAfter(deadline: .now() + 0.5)` in `AppDelegate`, with explicit 25ms settle delay.
- **L4 script fixture bug**: After corrupt `config.json` recovery moves the file to `config.corrupt-*.json`, `chmod 444 config.json` failed on the missing file; switched the exit-code-4 IO test to swap `quill.lock` for a directory and restore cleanly.
- **TDD catches during M2 implementation**:
  - `ShortcutSessionController` ignores `.sessionFinished` while in `.holdListening`; missing-API-key failures in `beginRealtimeSession` now call `abortToIdle()` (via `.escapeDown`) so releasing the key never leaves the hotkey state machine stuck or overwrites the error toast.
  - `TransportError.handshakeTimeout.description` formats as `"Timed out waiting for session.updated"`; `DictationSessionCoordinator.formatRealtimeError` now matches `"Timed out"` and `"Missing"` in addition to raw error codes.
  - Returning `tailChunk: Data?` directly from `AVAudioCaptureAdapter.finish()` guarantees the final PCM tail is `await`ed before `MaiRealtimeStreamClient.finish()` sends `input_audio_buffer.commit`, preventing actor-mailbox reordering.
- **Live user validation fixes (M2)**:
  - `mai-transcribe-2-streaming` sends intermediate hypotheses under `json["intermediate"]` (not `delta`/`transcript`); dropping it delayed live text on the island.
  - Cold WebSocket handshake to `larky.hexly.ai` measured `~1,215ms` (`TLS 560ms + WS 101 408ms + session.updated 247ms`), while an idle warm socket completed a commit in `681ms`; added a single-slot zero-audio `LarkyWarmConnectionPool` (disabled in `QUILL_TEST_MODE=1`).
  - Added default `activationMode: .toggle` (tap hotkey once to start, tap again to finish and insert) alongside optional `.hold`.
  - Electron/dialog insertion failures traced to missing `kAXMainWindowAttribute` fallback, strict `.unreadableOrInconsistent` / `.unknownTarget` / `.targetSnapshotDrifted` denials in `dictation` mode, and `0ms` `.privateState` synthetic `Cmd+V`; kept `command` mode strictly byte-verified while falling back to timed `.combinedSessionState` `Cmd+V` for same-app dictation and exposing metadata-only `lastInsertionDiagnostic`.
  - Local `speechRMSFloor = 0.012` aborted quiet real speech on stop with `"未检测到清晰语句"` even after cloud ASR had already streamed live text (`commit → completed` measured `275ms`); lowered floor to `0.003` and blocked local abort whenever cloud preview is non-empty or `pcmByteCount >= 6_400` (`>= 200ms`).
  - Live diagnostic `heldOnClipboardUnverified pid=86877 role=AXTextArea win=y elem=y ax=true post=true` exposed Chromium/Electron `AXTextArea` claiming `kAXValueAttribute` settable while ignoring/diverging on `AXSetValue` readback; routed real macOS dictation through Channel B `Cmd+V` (`supportsDirectAXWrite: false`) and re-checked unchanged `AXSetValue` readback after 15ms.
  - Multi-turn WS reuse benchmark proved Larky `mai-transcribe-2-streaming` keeps sessions alive across idle gaps (`15s+`) with `turn2 commit→done = 466ms` (`0ms` handshake vs `1,236ms` cold); upgraded `LarkyWarmConnectionPool` to single-flight coalescing + single-reader `ReusableRealtimeSession` (`idleTTL = 90s`), cut PCM chunks to `20ms (640B)`, triggered parallel prewarm at `t=0ms`, synced expanded island hit-rects, and added emerald completion pulse.
  - Second-tap dismiss flicker traced to two causes: late `onPreview` fired during `client.finish()` reopened `.listeningExpanded` from `.refining`, and `scheduleCollapse`/`scheduleToastDismiss` called `orderOut` without retracting to `.hidden` first (plus a discrete `bottomRadius` snap and nested `.animation` modifiers); fixed by guarding `onPreview` to listening phases only, retracting smoothly over `0.18s` before teardown, interpolating `bottomRadius`, and unifying horizontal inset (`topShoulder + 14`) with a `20×20` / `6×6` centered stop button and exact `44pt` waveform width.
- **M3 Batch 2.5 & Magpie integration pitfalls**:
  - Cloudflare WAF blocks default `Python-urllib` UA with `HTTP 403 error code: 1010` on `/speechtotext/transcriptions:transcribe`; explicitly set `User-Agent: Quill/0.1.0 (macOS)` in `EphemeralNetworkAdapter.makeRequest`.
  - Magpie `/v1/decisions` (routing `group/gemini-decision` → `gemini-decision-2`, `269–345ms`, `output_tokens: 0`) accepts `questions` as a **list** (1–400) where each choice item uses `choices: [{"value": ..., "description": ...}]` (not OpenAPI's `criteria` dict).
  - Benchmarked 12 Magpie chat models: `group/steering` (`reasoning_effort: "none"`) ran `247–358ms` on short/medium cleanup & dual-transcript merge (vs `group/coding` `1.9–7.5s`); switched `QuillConfig.defaultLLMModel` to `group/steering` while keeping `gemini-decision-2` selectable via `hybridMergeStrategy: .decisionSelect`.
  - Menu bar active icon turned black in Dark Mode because setting `isTemplate = false` (to preserve the red dot) disabled automatic template tinting while bars still painted `NSColor.black`; resolved `effectiveAppearance` and explicitly tinted active bars `.white` / `.black`.
  - Made Magpie a permanent core dependency (`defaultLLMModel = "group/fast"`, `llmEnabled = true`), added background `gemini-decision-2` hotword extraction (`POST /v1/decisions`, `keep`/`drop` >= `0.75`, `12/12` accuracy) persisting to `0600` `vocabulary.json` (`max 500`, uppercase-preserving dedupe) and feeding back into `phraseList` and `<vocabulary>`.

## 2026-12-23

- **Pre-release fetch check**: Always run `git fetch origin` and confirm `HEAD` is fast-forwardable with `origin/main` before tagging and pushing a release; pushing `main` and a new tag together when `origin/main` has advanced pushes the tag while rejecting `main`, forcing a version bump (`v0.5.2`) to avoid moving a published tag.
