# 07 · Multi-Provider Speech Architecture (MAI + Google) & Observability

> Status: `v0.4-approved` (2026-12-29 · Approved by HC independent architectural review after 4 rounds; P0=0, P1=0)

## 1. Goals, Confirmed Decisions & Measurable Constraints

1. **Dual speech provider switching with MAI default**: Support **MAI** (`MAI-Transcribe-2-RT` + `MAI-Transcribe-2.5` via Larky) and **Google Gemini** (`gemini-transcribe-live-1` + `gemini-transcribe-1` direct `v1beta`), defaulting to `mai`.
2. **Compile-time decoupled, extensible provider architecture**:
   - `QuillCore` owns provider-agnostic contracts, open string-backed `SpeechProviderID`, `SpeechEngineRegistry`, immutable turn snapshots, lease-based warm pooling, typed failures, closed-schema diagnostics, and user-facing error presentation.
   - `QuillSpeechMAI` and `QuillSpeechGoogle` are independent SwiftPM library targets depending **only** on `QuillCore`, paired with standalone SwiftPM test targets (`QuillSpeechMAITests` and `QuillSpeechGoogleTests`) enforcing zero cross-provider dependency at compile time.
   - Adding a third provider requires creating `QuillSpeech<New>` + `QuillSpeech<New>Tests` and registering it in the composition roots (`QuillApp`, `QuillCLI`) with **zero edits to `QuillCore`, `QuillPlatform`, or existing providers**.
3. **Confirmed product decisions**:
   - **Quota / 429 switching**: Manual one-click switch + actionable UI guidance only; never perform silent cross-provider retries or audio replay.
   - **Google ASR API key**: Read-only `~/.config/magpie/providers.json` (`id`/`preset == "google"`) → `GEMINI_API_KEY` env → `.unset`. Never read `GOOGLE_DECISION_API_KEY` for ASR, and pin production Google ASR strictly to the approved origin `https://generativelanguage.googleapis.com/v1beta`.
   - **Google Hybrid parity**: Isomorphic to MAI — `rtOnly` (`gemini-transcribe-live-1`), `batchOnly` (`gemini-transcribe-1`), `hybrid` (`gemini-transcribe-live-1` live preview + `gemini-transcribe-1` batch refinement).
4. **Performance & size budgets (measured, not assumed)**:
   - Audio capture hot path adds **zero new locks, zero disk I/O, zero per-chunk diagnostics, and zero full-buffer PCM copies** (preserves `PCMBufferAccumulator`'s in-place 44-byte RIFF header).
   - Batch base64/JSON serialization executes off `@MainActor` with pre-sized buffers avoiding redundant intermediate copies.
   - Measure and record before/after: stripped `QuillApp` (`< 20,000,000` bytes), stripped `quill`, packaged `Quill.app` (`< 20,000,000` bytes, both executables `arm64`), 5-minute recording & Batch peak memory, cold/warm TTFT, and finish latency.
5. **Privacy-safe observability & jargon-free UX**:
   - Closed-enum diagnostic events shared identically across `os.Logger`, bounded `0600` JSONL under `QuillPaths`, and in-memory ring/CLI output. Raw HTTP bodies, raw WS close reasons, API keys, audio bytes, transcripts, hotwords, and selected text are structurally excluded.
   - Actionable Chinese UI guidance without raw technical error codes or internal terms on the Dynamic Island.
6. **No legacy shims**: Remove MAI-specific types leaked into `QuillCore`/`QuillPlatform` directly (keep only standard `Codable` `decodeIfPresent` defaults so existing `config.json` and `history.json` decode cleanly with `mai`).

---

## 2. Target & Module Dependency Graph

```text
                    ┌──────────────────────────┐
                    │ ObjCAudioExceptionBridge │
                    └────────────▲─────────────┘
                                 │
                    ┌────────────┴─────────────┐
                    │        QuillCore         │
                    │  • Speech Contracts      │
                    │  • SpeechEngineRegistry  │
                    │  • SpeechSessionSnapshot │
                    │  • SpeechWarmPool (Lease)│
                    │  • SpeechFailure/Alerts  │
                    │  • Closed Diagnostics    │
                    │  • EndpointSafetyValidator│
                    │  • Session / Audio / CLI │
                    └─▲──────────▲───────────▲─┘
                      │          │           │
       ┌──────────────┘          │           └──────────────┐
       │                         │                          │
┌──────┴─────────┐    ┌──────────┴──────────┐    ┌──────────┴──────────┐
│ QuillSpeechMAI │    │  QuillSpeechGoogle  │    │    QuillPlatform    │
│ • MAI RT/Batch │    │  • Gemini Live 1    │    │ • EphemeralNetwork  │
│ • CommitLedger │    │  • Transcribe 1     │    │ • CredentialSources │
│ • Larky URLs   │    │  • Google URLs      │    │ • DiagnosticLogger  │
│ • MAI Creds    │    │  • Google Creds     │    │ • FileLock/Paths    │
│ • Error Mapper │    │  • Error Mapper     │    │                     │
└──────▲─────────┘    └──────────▲──────────┘    └──────────▲──────────┘
       │                         │                          │
       └─────────────────────────┼──────────────────────────┘
                                 │
        ┌────────────────────────┴────────────────────────┐
        │ Composition Roots                               │
        │ • QuillApp (+ ObjCAudioExceptionBridge)         │
        │ • QuillCLI                                      │
        └─────────────────────────────────────────────────┘
```

### Compile-Time Target Matrix (`Package.swift`)

| Target | Kind | Direct Dependencies | Boundary Guarantee |
| --- | --- | --- | --- |
| `ObjCAudioExceptionBridge` | Library | None | C/ObjC audio exception bridge + C11 atomics |
| `QuillCore` | Library | `ObjCAudioExceptionBridge` | Zero MAI/Google speech endpoints, wire schemas, or credentials |
| `QuillSpeechMAI` | Library | `QuillCore` | Zero dependency on `QuillSpeechGoogle` or `QuillPlatform` |
| `QuillSpeechGoogle` | Library | `QuillCore` | Zero dependency on `QuillSpeechMAI` or `QuillPlatform` |
| `QuillPlatform` | Library | `QuillCore` | OS I/O primitives only; zero provider-specific speech routing |
| `QuillApp` | Executable | `QuillCore`, `QuillPlatform`, `QuillSpeechMAI`, `QuillSpeechGoogle`, `ObjCAudioExceptionBridge` | Composition root + SwiftUI/AppKit adapters |
| `QuillCLI` | Executable | `QuillCore`, `QuillPlatform`, `QuillSpeechMAI`, `QuillSpeechGoogle` | Composition root + CLI entrypoint |
| `QuillCoreTests` | Test | `QuillCore`, `QuillPlatform`, `ObjCAudioExceptionBridge` | Proves Core & Platform compile and pass tests without any provider |
| `QuillSpeechMAITests` | Test | `QuillCore`, `QuillSpeechMAI` | Standalone MAI test target (zero Google / Platform dependency) |
| `QuillSpeechGoogleTests` | Test | `QuillCore`, `QuillSpeechGoogle` | Standalone Google test target (zero MAI / Platform dependency) |
| `QuillIntegrationTests` | Test | `QuillCore`, `QuillPlatform`, `QuillSpeechMAI`, `QuillSpeechGoogle` | Real loopback WS + HTTP & storage/log integration tests |

---

## 3. Provider-Agnostic Contracts (`Sources/QuillCore/Speech/`)

All public cross-module structs declare explicit `public init(...)` initializers (never relying on Swift's `internal` synthesized memberwise initializers). Zero force unwraps (`!`) appear anywhere in production or test code (per `.swiftlint.yml` `force_unwrapping`).

### 3.1 Open `SpeechProviderID`, `SpeechProviderDescriptor` & Registry

```swift
public struct SpeechProviderID: RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible {
    public static let mai = SpeechProviderID(staticValidated: "mai")
    public static let defaultID = SpeechProviderID.mai

    public let rawValue: String
    public var description: String { rawValue }

    public init?(rawValue: String) {
        let normalized = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard Self.isValid(normalized) else { return nil }
        self.rawValue = normalized
    }

    public init(staticValidated literal: StaticString) {
        let raw = "\(literal)".trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        precondition(Self.isValid(raw), "Invalid static SpeechProviderID literal")
        self.rawValue = raw
    }
    // Pattern: ^[a-z0-9][a-z0-9_-]{0,31}$
}
```

- `QuillSpeechMAI` declares `public static let providerID = SpeechProviderID.mai`.
- `QuillSpeechGoogle` declares `public static let providerID = SpeechProviderID(staticValidated: "google")`.
- `SpeechProviderDescriptor` declares explicit `public init(...)` with `id`, `displayName`, `shortName`, `realtimeModelName`, `batchModelName`, `supportsRealtimeVocabulary`, `maxVocabularyTerms`, `supportsCustomBaseURL`, `supportsInlineKeyManagement`, and `credentialSourceHint`.
- **`SpeechEngineRegistry`** (`Sendable`):
  - Initialized with `[any SpeechProviderEngine]`; rejects duplicate `id`s via explicit `precondition` / throwing initializer.
  - Preserves registration order (`allDescriptors`, `registeredIDs`).
  - **Unknown persisted provider policy (unambiguous)**:
    - Legacy `config.json` **missing** the `speechProvider` key decodes as `SpeechProviderID.mai`.
    - An explicit **unknown/unregistered** `speechProvider` value in `config.json` **blocks all outbound speech network requests** (zero silent fallback to MAI or another provider), emits `.unknownProvider` failure, and prompts the user to select an available provider in Settings or CLI.
    - `QuillConfig.apply(key: "speechProvider", value: ...)` validates against `registry.registeredIDs` (or syntactic `SpeechProviderID` when validated standalone) and rejects unknown IDs with `ConfigError.invalidValue`.

### 3.2 Credential Source Access & Optional Provider-Owned Editing

```swift
public protocol SpeechCredentialSourceAccess: Sendable {
    var isTestMode: Bool { get }
    func environmentValue(forKey key: String) -> String?
    func readPrivateFileUTF8(at relativeConfigPath: String) -> String?
    func readPrivateFileData(at relativeConfigPath: String) -> Data?
    func writePrivateFileAtomically(_ data: Data, at relativeConfigPath: String) throws
    func removePrivateFileIfPresent(at relativeConfigPath: String) throws
}

public protocol SpeechCredentialEditableEngine: SpeechProviderEngine {
    func saveAPIKey(_ apiKey: String, config: QuillConfig, using sources: any SpeechCredentialSourceAccess) throws
    func deleteAPIKey(config: QuillConfig, using sources: any SpeechCredentialSourceAccess) throws
}
```

- Under `isTestMode == true`, the composition root injects an isolated `SpeechCredentialSourceAccess` backed by an empty environment dictionary (never captures `ProcessInfo.processInfo.environment`) and refusing all real filesystem reads/writes (`CredentialStoreError.testModeBlocksCredentialWrite`).
- **MAI policy (`MAISpeechEngine: SpeechCredentialEditableEngine`)**:
  - Reads `larky/keys/quill.env` (`LARKY_API_KEY`, `LARKY_MAI_BASE_URL` / `LARKY_BASE_URL`) → env `LARKY_API_KEY` (origin-matched against `config.larkyBaseURL`).
  - Implements `saveAPIKey` / `deleteAPIKey` writing `0600` `larky/keys/quill.env`.
- **Google ASR policy (`GoogleSpeechEngine: SpeechProviderEngine`, read-only)**:
  - Strict order: `magpie/providers.json` (`id == "google"` or `preset == "google"` → `key` field ONLY) → env `GEMINI_API_KEY` → `.unset`.
  - **NEVER** reads `GOOGLE_DECISION_API_KEY`; **NEVER** reads `decide` URL for ASR.
  - Production origin is **pinned** to `https://generativelanguage.googleapis.com/v1beta`. No `googleBaseURL` config key exists in `QuillConfig`. Loopback test URLs are injected strictly via `GoogleSpeechEngine(baseURLOverride:)` validating `EndpointSafetyValidator.isLoopbackHost`.
- **Google Decision 2 policy (`QuillCore/PostProcessing` + `QuillPlatform`)**: Remains independent, sharing only `MagpieProvidersParser.findGoogleProvider(in:)` with separate ASR vs Decision extractors.

### 3.3 Immutable Per-Turn Session Snapshot (`SpeechSessionSnapshot`)

Captured **once** when a dictation or command turn begins (`startLocalBufferOnly` or `beginConfiguredSession`):

```swift
public struct SpeechSessionSnapshot: Sendable {
    public let providerID: SpeechProviderID
    public let descriptor: SpeechProviderDescriptor
    public let engineMode: EngineMode
    public let hybridMergeStrategy: HybridMergeStrategy
    public let credentials: ResolvedSpeechCredentials
    public let effectiveVocabulary: [String]
    public let vocabularyMappings: [VocabularyMapping]
    public let config: QuillConfig
    // Explicit public init(...)
}
```

- RT start, Batch upload at stop, Hybrid merge, Command mode, Skip-wait (`PendingSkipWaitCommit`), History (`realtimeProvider` / `batchProvider`), and Diagnostics all consume this **single frozen snapshot**.
- Switching providers in the Menu Bar or Settings immediately persists to `config.json`, invalidates the idle warm pool, and takes effect on the **next** turn — never splitting one audio recording across two providers.

### 3.4 Shared Vocabulary Normalization, Endpoint Safety & Cross-Scheme Origin Matching

- **`SpeechVocabularyNormalizer`** (`QuillCore`): Trims, drops empty strings, deduplicates case-insensitively preserving first-seen casing, and caps to `min(appCap, providerLimit)` (500-term app cap with trigger words prioritized; MAI protocol cap 10,000, Google protocol cap 1,000). Prewarm, RT, and Batch derive from the same normalized list, and `SpeechWarmSessionKey.vocabularyFingerprint` hashes the exact post-normalization, post-truncation array sent on the wire.
- **`EndpointSafetyValidator`** (`QuillCore`):
  - Enforces HTTPS or loopback HTTP (`127.0.0.1`, `localhost`, `::1`), rejects embedded credentials, query/fragment, and SSRF hosts (`0.0.0.0`, `169.254.0.0/16`, `fe80::/10`, `::ffff:169.254.0.0/112`, `metadata.google.internal`, `fd00:ec2::254`).
  - **`normalizedTransportOrigin(_ url: URL)`**: Maps `wss → https` and `ws → http`, lowercases host, resolves effective port (`https`/`wss` default `443`, `http`/`ws` default `80`), and compares `(normalizedScheme, normalizedHost, effectivePort)` so cross-scheme WS ↔ HTTP same-origin verification works cleanly (`wss://host:443` == `https://host`) while blocking any cross-host or cross-port mismatch.
- **`ErrorSanitizer`** (`QuillCore`): Adds `lky_[A-Za-z0-9_-]{8,}` and `AQ\.[A-Za-z0-9_-]{16,}` alongside `AIza...`, `sk-...`, and `Bearer ...`.

### 3.5 Transport Contract, Backpressure & Unified Handshake Error Capture

- `TransportError` (`QuillCore`): `.testModeBlocksExternalHost(String)`, `.redirectBlocked(statusCode: Int)`, `.invalidResponse`, `.connectionClosed(code: Int?, reason: String?)`, `.handshakeTimeout`, `.handshakeRejected(statusCode: Int, errorCode: String?, message: String?)`, `.missingAPIKey`, `.networkTimeout`, `.networkUnreachable`.
- `EphemeralNetworkAdapter` (`QuillPlatform`): Requires explicit `init(isTestMode: Bool)`. `URLSessionWebSocketWrapper` inspects `task.closeCode` (`!= .invalid`) and UTF-8 `task.closeReason` on both `sendText` and `receiveText` failures.
- **Same-origin HTTP upgrade diagnostics**: Failures during `connect()`, initial setup `sendText()`, or initial `receiveText()` prior to handshake completion all pass through the provider's handshake-failure handler. When no decisive WS close code (e.g. `1007`) was received, the provider verifies `EndpointSafetyValidator.normalizedTransportOrigin(wsURL) == EndpointSafetyValidator.normalizedTransportOrigin(diagURL)` and runs one bounded `diagnoseHTTP` probe, recording `diagnosticProbeStatus` on `SpeechFailure` without overwriting the primary stage.
- **End-to-end bounded backpressure**:
  - Coordinator outbound queue replaces unbounded `AsyncStream` with a bounded byte-budgeted queue (`maxQueuedBytes = 640_000` ≈ 20s PCM16); overflow signals `client.noteUpstreamBufferOverflow()` (never silently drops frames while claiming `.complete`).
  - Provider client actors enforce the same `640_000`-byte cap across BOTH `connecting` prebuffer AND `streaming` outbound network backlog. Any overflow sets `didOverflowBuffer = true`, emits `streamBufferOverflow`, prohibits `.complete` (at most `.partial` or `.failed(.connectionInterrupted)` so Hybrid Batch rescues), and closes the socket after the turn.

### 3.6 Race-Free Lease-Based `SpeechWarmConnectionPool`

Backed by injectable monotonic clock `SpeechMonotonicClock` (default `ContinuousClock`):

- **`WarmSessionPolicy`**:
  - `idleTTLSeconds`: `90s` (both MAI & Google — safely below Google's `120s` server inactivity close).
  - `maxSessionAgeSeconds`: `600s` (MAI & Google).
  - `minRemainingLifetimeForBorrowSeconds`: `340s` for Google (`300s` max recording + `10s` drain + `30s` margin → max borrow age `260s`); `120s` for MAI.
  - `maxTurnsPerSocket`: `12`.
- **`SpeechWarmSessionKey`**: `(provider, normalizedOrigin, routeKey, apiKeyFingerprint, language, vocabularyFingerprint)` using SHA-256 hex digests. **Plaintext `apiKey` is never stored on `ReusableRealtimeSession` or the key.**
- **Exclusive single-consumption lease ownership (`activeLeases: [UUID: ActiveLeaseRecord]`)**:
  - Lease identity: `WarmSessionLease(sessionID: UUID, key: SpeechWarmSessionKey, generation: UInt64, turnID: UInt64)`.
  - `ActiveLeaseRecord` stores `(session: ReusableRealtimeSession, lease: WarmSessionLease, invalidatedForParking: Bool)`. Using a dictionary keyed by `sessionID` (rather than a single optional) preserves deterministic cleanup ownership when an old turn overlaps briefly with a newly switched provider.
  - **Ownership validation vs. parking eligibility are strictly separated**:
    - `returnSession(lease:reusable:)` and `releaseAbortedSession(lease:)` first look up `activeLeases[lease.sessionID]` and verify exact ownership (`record.lease.turnID == lease.turnID && record.lease.key == lease.key && record.lease.generation == lease.generation`), atomically removing the entry (single consumption).
    - **Exact match + parking eligible** (`reusable && !record.invalidatedForParking && lease.generation == slotGeneration && lease.key == activePoolKey && readySession == nil && inFlightTask == nil && session.canReuse(at: now)`): park into ready slot.
    - **Exact match + NOT parking eligible** (e.g., `slotGeneration` changed due to provider switch or macOS wake, or `reusable == false`): **explicitly `await record.session.close(normal: reusable)`** so the socket and its reader task are deterministically released with zero leak.
    - **No matching active entry** (duplicate return, stale `turnID`, already consumed, or connection owned by a newer lease): **strict no-op** — never touches a socket owned by another lease.
  - **On `invalidate()` (provider switch or `NSWorkspace.didWakeNotification`)**: increment `slotGeneration`, close parked session, cancel in-flight connect task and resume waiters with `nil`, and mark all entries in `activeLeases` with `invalidatedForParking = true` (leaving old leases responsible for closing their own connections while immediately allowing the new provider to prewarm or open an independent cold connection).
  - **Post-await revalidation**: Re-checks `slotGeneration`, `key`, and clock deadlines after every cross-actor `await`.
  - **Exclusive attach**: `ReusableRealtimeSession.attachTurn()` returns `nil` if `activeTurnID != nil`.
  - **Single-flight creation & exclusive handoff**: `prewarm` and `acquireOrConnect` coalesce onto one in-flight creation task per key; on completion, the exclusive lease is handed to **at most ONE non-cancelled waiter** (remaining waiters receive `nil` and open independent cold connections). Waiters are keyed by `UUID` and wrapped in `withTaskCancellationHandler`, guaranteed to resume at most once.
  - **Proactive parked eviction**: `ReusableRealtimeSession`'s reader notifies the pool on socket close, error, `goAway`, or unexpected parked `serverContent` frame — immediately closing and evicting **only when `sessionID` matches the parked slot** (never evicting a newer slot!) and flipping status `.ready → .cold`.
  - **Server activity timestamp**: `lastServerActivityAt` updates **only** on real wire sends/receives (never on local `attachTurn`).
  - **Deterministic concurrency acceptance test matrix (`QuillCoreTests`)**:
    1. Duplicate `returnSession` with same lease (second call is no-op).
    2. Turn A delayed `releaseAbortedSession` after Turn B has borrowed the same session (no-op; Turn B unaffected).
    3. Provider switch while Turn A holds an active lease (Turn A finishes cleanly, old socket deterministically closed on return, new provider concurrently connects without clobbering Turn A's cleanup).
    4. System sleep/wake `invalidate()` while Turn A holds an active lease (parked slot closed immediately, Turn A's socket closed on return).
    5. Waiter cancellation racing with single-flight handshake completion (cancelled waiter gets `nil` once; session handed to next active waiter or parked).
    6. Stale socket close/eviction notification arriving after a newer socket is parked (old `sessionID` ignored; newer parked socket stays `.ready`).

### 3.7 `SpeechProviderEngine` Protocol

```swift
public protocol SpeechProviderEngine: Sendable {
    var id: SpeechProviderID { get }
    var descriptor: SpeechProviderDescriptor { get }

    func validateBaseURL(_ rawBaseURL: String) throws -> String
    func resolveCredentials(
        from sources: any SpeechCredentialSourceAccess,
        config: QuillConfig
    ) -> ResolvedSpeechCredentials

    func warmSessionPolicy() -> WarmSessionPolicy
    func warmSessionKey(for request: SpeechRealtimeRequest) -> SpeechWarmSessionKey
    func openWarmSession(
        request: SpeechRealtimeRequest,
        transport: any RealtimeWebSocketTransport,
        clock: any SpeechMonotonicClock,
        diagnostics: (any SpeechDiagnosticsSink)?
    ) async throws -> ReusableRealtimeSession

    func makeRealtimeClient(context: SpeechRealtimeClientContext) -> any RealtimeDictationClient
    func makeBatchClient(
        request: SpeechBatchRequest,
        transport: any BatchHTTPTransport,
        diagnostics: (any SpeechDiagnosticsSink)?,
        sessionToken: UInt64?
    ) -> any BatchTranscriptionClient

    func probeRealtime(
        credentials: ResolvedSpeechCredentials,
        transport: any RealtimeWebSocketTransport,
        diagnostics: (any SpeechDiagnosticsSink)?,
        timeoutSeconds: TimeInterval
    ) async -> SpeechProbeReport
}
```

---

## 4. Provider Modules & Protocol State Machines

### 4.1 `QuillSpeechMAI` (Default Provider — Migration Regression Checklist)

Extracted verbatim into `Sources/QuillSpeechMAI/` and tested independently in `QuillSpeechMAITests`:
- Double `/mai/mai` WS path, custom route prefixes, port preservation, `api-key` header, `User-Agent: Quill/<ver> (macOS)`, no redirects.
- RT `session.update` omits `transcription.prompt`, sets `turn_detection: null` & `noise_reduction: null`, pads 360 ms trailing silence (`11_520` bytes) before final commit.
- `MAIRealtimeCommitLedger` preserves duplicate commit ACK idempotency, failed ticket tracking, out-of-order completion, `completedEmpty` vs `completedText`, and deadline partial salvage.
- Batch `MAI-Transcribe-2.5` multipart sets `enhancedMode.enabled = true`, normalized `phraseList.phrases` (`<= 10,000`), omits `locales` and `diarization`, enforces `<= 25 MiB` audio cap.
- `MAIFailureClassifier`: `403` + `ip_not_allowed` → `.accessDeniedIP`; `401` / `invalid_api_key` → `.invalidCredentials`; `429` / `rate_limit_exceeded` / `insufficient_quota` / `quota_exceeded` → `.quotaOrRateLimited`; `5xx` → `.upstreamServerError`; timeouts → `.handshakeTimeout` / `.requestTimeout`.

### 4.2 `QuillSpeechGoogle` (Google Gemini Provider)

#### Endpoints (`GoogleEndpointResolver`)
- Approved production origin: `https://generativelanguage.googleapis.com` with `/v1beta`.
- Loopback test override allowed **only** when explicitly injected via `GoogleSpeechEngine(baseURLOverride:)` passing `EndpointSafetyValidator.isLoopbackHost`.
- Derived URLs (same normalized origin strictly enforced):
  - Realtime WS: `<wsScheme>://<host><port>/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent`
  - Batch HTTP: `<origin>/v1beta/interactions`
  - Diagnostic HTTP: `<origin>/v1beta/models/gemini-transcribe-live-1`
- Auth header: `x-goog-api-key: <key>` (never in URL query).

#### Live Realtime State Machine (`GoogleRealtimeStreamClient`)
- **Setup JSON (pinned fixture)**:
  ```json
  {
    "setup": {
      "model": "models/gemini-transcribe-live-1",
      "generationConfig": { "responseModalities": ["TEXT"] },
      "realtimeInputConfig": {
        "automaticActivityDetection": { "disabled": true }
      },
      "inputAudioTranscription": {
        "mode": "VERBATIM",
        "customVocabulary": ["Quill", "Kubernetes"]
      }
    }
  }
  ```
  *(Omits `customVocabulary` when empty; sets `languageCodes` only when explicitly specified. Audio chunk frame: `{"realtimeInput":{"audio":{"data":"<base64>","mimeType":"audio/pcm;rate=16000"}}}`.)*
- **Explicit states & sole legal transitions**:
  ```text
  connecting ──(setupComplete)──► ready
  ready      ──(first non-empty PCM)──► starting ──(activityStart sent)──► streaming
  ready      ──(finish with 0 audio)──► settled ──(park if reusable)──► parked
  ready      ──(goAway / error)──► closed (immediate eviction)
  streaming  ──(finish)──► draining ──(evaluateSettlement() == done)──► settled ──► parked | closed
  draining   ──(drainMaxMs / grace timeout / transport drop)──► settled ──► closed
  any        ──(abort)──► closed
  ```
- **Strict outbound serialization & preview contract**:
  - Actor-owned outbound command queue strictly serializes `activityStart` (sent lazily right before the first non-empty PCM frame) → `audio` chunks (`audio/pcm;rate=16000`) → `activityEnd`, even under concurrent `appendPCM`, `finish()`, and `abort()`.
  - `serverContent.interimInputTranscription.text` updates `RealtimeTranscriptPreview.hypothesis` (while preserving `confirmed`); `serverContent.inputTranscription.text` appends to `confirmed` and clears `hypothesis`.
  - `finish()` with 0 audio bytes sent (`hasSentActivityStart == false`) skips `activityStart`/`activityEnd` completely, returns `.empty` in 0 ms, and leaves the socket cleanly parkable (supports zero-audio probe and cancelled taps).
  - `commitSegment()` is a deliberate no-op (single Manual VAD activity supports up to 10 min > Quill's 5 min cap; immediate back-to-back `activityEnd`/`activityStart` interrupts the prior turn).
- **Unified `evaluateSettlement()` truth table** (re-evaluated on every `ACTIVITY_END`, `inputTranscription`, `generationComplete`, `goAway`, grace timer, `drainMaxMs` timer, and transport close while in `draining`):
  - **Result completeness precondition** (strictly separated from parking eligibility so overflow or ambiguity NEVER produces `.complete` and NEVER truncates Hybrid Batch waiting):
    ```swift
    let canReturnComplete = !didOverflowBuffer && !sendFailed && !timedOut && !protocolAmbiguous
    let canPark = canReturnComplete && !receivedGoAway
    ```
    When finalized text is non-empty, settlement always returns `.usable(finalized, canReturnComplete ? .complete : .partial)` (never `.complete` when `didOverflowBuffer`, `sendFailed`, `timedOut`, or `protocolAmbiguous` is true).

| `receivedActivityEnd` | `receivedInterim` | `receivedFinal` | `receivedGenComplete` | Action in `evaluateSettlement()` |
| --- | --- | --- | --- | --- |
| `false` | any | any | any | Keep waiting until `ACTIVITY_END` or `drainMaxMs` (`3,500 ms`) |
| `true` | any | `true` | `true` | **Settle immediately**: `.usable(finalized, canReturnComplete ? .complete : .partial)`; park iff `canPark` |
| `true` | any | `true` | `false` | Arm/keep `250 ms` post-`ACTIVITY_END` grace (within `drainMaxMs`). If `generationComplete` arrives → re-evaluate row above. If grace expires → set `protocolAmbiguous = true`, settle `.usable(finalized, .partial)`, and **close** (`canPark == false`) |
| `true` | `true` | `false` | any | Arm/keep `250 ms` post-`ACTIVITY_END` grace (within `drainMaxMs`). If `inputTranscription` arrives → re-evaluate above. If grace expires → settle `.failed(.requestTimeout)` and **close** |
| `true` | `false` | `false` | `false` | Arm/keep `150 ms` post-`ACTIVITY_END` silence confirm window (within `drainMaxMs`). If late `inputTranscription` arrives → re-evaluate above. If window expires with still zero transcript events → settle `.empty` and **close** (conservative cross-turn isolation: since Google Live lacks a turn correlation ID and no `generationComplete` arrived, a silence turn that sent `activityStart` is never parked so a late final cannot contaminate Turn B!) |
| `true` | `false` | `false` | `true` | Settle immediately `.empty`; park iff `canPark` |

- **`goAway` unified policy**:
  - In `parked` or `ready` (idle): **evict & close immediately**.
  - In `starting` / `streaming` / `draining`: emit `goAwayReceived`, set `receivedGoAway = true` (prohibits parking), continue draining active turn within remaining server window; if socket drops before settlement, salvage only finalized `inputTranscription` as `.partial` (or `.failed(.connectionInterrupted)` so same-provider Hybrid Batch rescues).
- **Cross-turn late-event isolation**:
  - Any unexpected `serverContent` frame arriving while parked in `ReusableRealtimeSession` immediately invalidates & closes the parked socket.
  - All `drainMaxMs` timeouts salvage only finalized `inputTranscription` as `.partial` (never promoting unconfirmed interim to `.complete`) and always close the socket.
  - Zero-audio probe / cancelled turns (`hasSentActivityStart == false`) and normal turns receiving `inputTranscription` + `generationComplete` + `ACTIVITY_END` remain cleanly parkable when `canPark == true`.

#### Batch Client (`GoogleBatchTranscribeClient`)
- **Complete request JSON fixture (`POST <origin>/v1beta/interactions`)**:
  - Headers: `Content-Type: application/json`, `x-goog-api-key: <key>`, `Api-Revision: 2026-05-20`.
  - Body:
    ```json
    {
      "model": "gemini-transcribe-1",
      "store": false,
      "input": [
        {
          "type": "audio",
          "mime_type": "audio/wav",
          "data": "<base64 WAV <= 25 MiB>"
        }
      ],
      "generation_config": {
        "transcription_config": {
          "mode": { "type": "verbatim" },
          "custom_vocabulary": ["Quill", "Kubernetes"]
        }
      }
    }
    ```
    *(Omits `custom_vocabulary` when empty; `"store": false` opts out of Interactions storage per Gemini API contract. Encoded off `@MainActor`.)*
- **Verified live silence response fixture** (captured 2026-12-29 against `generativelanguage.googleapis.com/v1beta/interactions` with 1s 16 kHz silence WAV):
  ```json
  {
    "status": "completed",
    "object": "interaction",
    "model": "gemini-transcribe-1",
    "usage": {
      "total_tokens": 26,
      "total_input_tokens": 26,
      "input_tokens_by_modality": [
        { "modality": "text", "tokens": 1 },
        { "modality": "audio", "tokens": 25 }
      ],
      "total_output_tokens": 0
    }
  }
  ```
- **Strict ordered response validation (prevents silent audio loss)**:
  1. Require HTTP `statusCode == 200`, valid JSON dictionary, `"error" == nil`.
  2. Require `"object" == "interaction"` and `"status" == "completed"` (`"failed"` / `"cancelled"` → `.upstreamServerError`; missing / `"in_progress"` / `"queued"` / other → `.invalidResponse`, reason `.nonTerminalState`).
  3. Require `"usage"` dictionary containing integer `"total_output_tokens"` and `"total_input_tokens"` (missing or non-integer → `.invalidResponse`).
  4. Validate `"steps"` strictly:
     - If `"steps"` key is **absent** OR is an empty array `[]` → return `.empty` **ONLY iff** `total_output_tokens == 0 && total_input_tokens > 0` (exact match to verified live silence fixture). If `"steps"` is `null` (`NSNull`) or non-array → `.invalidResponse`.
     - If `"steps"` is a non-empty array → every element must be a dictionary with a string `"type"`. Extract text strictly from `"model_output"` steps whose `"content"` is an array of dictionaries containing `"type" == "text"` and string `"text"`. Malformed step/content types → `.invalidResponse`.
     - Join extracted text blocks with `" "` and normalize with `TextNormalizer.cleanRealtimeOutput`:
       - Non-empty → `.usable(text, .complete)`.
       - Empty + `total_output_tokens == 0` + all steps were valid empty `model_output` → `.empty`.
       - Empty + (`total_output_tokens > 0` OR unknown non-`model_output` step types) → `.failed(.invalidResponse)`.
- **`GoogleFailureClassifier`** (structured codes only; zero loose prose substring matching):
  - WS close `1007` (key invalid) / HTTP `401` / HTTP `400` + `API_KEY_INVALID` / HTTP `403` + `PERMISSION_DENIED` → `.invalidCredentials`
  - HTTP `429` / gRPC `RESOURCE_EXHAUSTED` → `.quotaOrRateLimited`
  - WS close `1008` → `.connectionInterrupted`
  - HTTP `5xx` / `INTERNAL` / `UNAVAILABLE` → `.upstreamServerError`
  - `URLError.timedOut` / handshake or drain deadline → `.requestTimeout` / `.handshakeTimeout`
  - Connectivity / TLS / DNS errors → `.networkUnavailable`.

---

## 5. Typed Failures, Complete Hybrid Arbitration & Closed-Schema Observability

### 5.1 Typed Failure Flow & All-Path Non-Blocking Warning Arbitration

- `RealtimeTranscriptResult.failed(SpeechFailure)` replaces `.failed(String)` everywhere.
- `SpeechFailure` carries strictly closed/numeric fields: `(provider, stage, kind, reason, httpStatus, wsCloseCode, diagnosticProbeStatus)` with explicit `public init(...)`.
- **Coordinator-level failure collector (`sessionFailuresByToken: [UInt64: [SpeechFailure]]`)**:
  - Captures typed failures from **every** execution path for a turn:
    1. `launchRealtimeClient` start/handshake failure (including when Hybrid silently falls back to Batch!),
    2. `finishRealtimeOnlySession` stream/drain failures,
    3. `finishHybridSession` RT and Batch leg failures (distinguishing explicit task cancellation `.cancelled` from real `.quotaOrRateLimited` / upstream failures before cancelling the slow Batch leg!),
    4. `finishCommandSession` RT and Batch failures,
    5. `Skip-wait` preview commit when background RT/Batch had recorded a quota/auth warning.
  - One unified `arbitrateSessionWarning(forToken:)` picks the highest-priority non-blocking warning (`.quotaOrRateLimited` > `.accessDeniedIP` > `.invalidCredentials` > others; ignores `.cancelled`), deduplicated via `emittedWarningTokens` to at most one alert per turn.
  - Successful transcription text is still inserted normally; the non-blocking alert surfaces clearly without breaking same-provider Hybrid rescue or violating manual switching.

### 5.2 Closed-Schema Diagnostics & Bounded Cross-Process Logging

```swift
public struct SpeechDiagnosticEvent: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let timestamp: Date
    public let sessionToken: UInt64?
    public let provider: SpeechProviderID
    public let stage: SpeechStage
    public let severity: DiagnosticSeverity
    public let kind: SpeechDiagnosticEventKind      // Closed enum
    public let reason: SpeechDiagnosticReason       // Closed enum
    public let latencyMs: Int?
    public let httpStatus: Int?
    public let wsCloseCode: Int?
    public let failureKind: SpeechFailureKind?
}
```

- **Zero freeform strings**: Structurally excludes API keys, audio bytes, transcripts, hotwords, selected text, and raw HTTP/WS bodies across `os.Logger`, JSONL, clipboard export, and `quill logs`. Verified by leak-canary tests across all 3 sinks.
- **Storage (`QuillPaths` + `SpeechDiagnosticLogger`)**:
  - Defined in `QuillPaths`: `<configDirectory>/logs/speech.jsonl`, archive `speech.1.jsonl`, lock `speech.log.lock` (honors `--config-dir` and `QUILL_CONFIG_DIR`).
  - Directory `0700`; files created atomically with `O_CREAT` `0600`.
  - Cross-process `flock` protects append + rotation; checks `currentSize + encodedBytes > 512_000` **before** writing so total disk footprint remains strictly `<= 1 MiB` (2 files).
  - **Memory ring & write queue overflow policy**:
    - In-memory ring capacity: `100` events (FIFO eviction).
    - Background disk write queue capacity: `256` pending events. When saturated, drop the oldest queued non-error event; if all `256` queued events are `.error`, drop the oldest queued `.error` and increment an atomic `droppedWriteCount` counter surfaced in `quill logs --json` metadata and diagnostic summary.
  - `quill logs [--tail N] [--json]` reads across `speech.1.jsonl` + `speech.jsonl`, skipping any truncated trailing line, rejecting invalid `--tail` (`exit 1`), and returning empty `events: []` in `QUILL_TEST_MODE=1`.
  - **Test isolation**: When `isTestMode == true`, `SpeechDiagnosticLogger` initializes **in-memory ring buffer only** (zero `os.Logger`, zero disk writes). Rotation/flock tests use explicit temp directories.

### 5.3 Complete Jargon-Free User Guidance Matrix (`SpeechErrorPresenter`)

Inputs: `(failure: SpeechFailure, providerName: String, alternateProviderName: String?, alternateConfigured: Bool)`.

| `SpeechFailureKind` | Dynamic Island Toast (Zero Technical Jargon) | Settings / Probe Actionable Guidance |
| --- | --- | --- |
| `missingCredentials` (MAI) | 尚未配置 MAI 密钥，请在云端设置中填写 | 请在「云端与模型」填写密钥，或切换至已就绪的其他语音服务。 |
| `missingCredentials` (Google) | 未找到 Google 密钥，请在 Magpie 添加 | 请在 Magpie 中配置 Google 服务商，或切回 MAI 语音。 |
| `invalidCredentials` | `<Provider>` 密钥无效，请更新后再试 | 服务拒绝了当前密钥。MAI 请在设置重新保存；Google 请在 Magpie 更新密钥。 |
| `accessDeniedIP` | 当前网络未获授权，请在设置查看解决方法 | 当前网络的 IPv4 或 IPv6 前缀不在网关白名单中，请更新白名单或改用其他服务。 |
| `quotaOrRateLimited` (alt ready) | `<Provider>` 额度受限，可在菜单栏切至 `<Alt>` | `<Provider>` 达到速率或额度上限。点击菜单栏或设置中的「`<Alt>`」可一键切换继续使用。 |
| `quotaOrRateLimited` (alt unset) | `<Provider>` 额度受限，请稍后重试 | `<Provider>` 达到速率或额度上限。请稍后重试，或配置另一家语音服务后切换。 |
| `invalidEndpoint` | 语音服务地址无效，请在设置中检查 | 当前网关地址格式或安全校验未通过，请恢复默认地址或重新核对。 |
| `handshakeTimeout` / `requestTimeout` | 连接 `<Provider>` 超时，请检查网络 | 未在规定时间内收到服务响应，请检查网络或代理后重试。 |
| `networkUnavailable` | 无法连接 `<Provider>`，请检查网络 | 当前网络无法访问语音服务，请检查网络连接后重试。 |
| `upstreamServerError` | `<Provider>` 服务暂时异常，请稍后重试 | 语音服务暂时不可用，请稍后重试或切换其他语音服务。 |
| `connectionInterrupted` | 实时连接中断，请重试本次听写 | 实时语音连接中途断开，可重新听写或切换批量模式。 |
| `invalidAudio` | 录音内容异常，请重试本次听写 | 本次录音为空或超出长度限制，请缩短单次录音后重试。 |
| `invalidResponse` | 语音服务返回异常，请重试 | 收到无法识别的服务响应，请重试；若反复出现请查看诊断日志。 |
| `unknownProvider` | 所选语音服务不可用，请重新选择 | 当前配置的语音服务商未注册，请在「云端与模型」重新选择 MAI 或 Google。 |
| `cancelled` | *(Silent — no error toast)* | 用户已取消本次听写。 |
| `unknown` | 语音识别失败，请重试或查看诊断日志 | 发生未预期错误，请重试并在「云端与模型」复制诊断日志排查。 |

*(Only `quotaOrRateLimited` surfaces a one-click switch action, and only when `alternateConfigured == true`.)*

---

## 6. History, UI, CLI, and SwiftLint File-Splitting Plan

1. **Per-leg History Provenance**: `DictationHistoryEntry` stores `realtimeProvider: SpeechProviderID?` and `batchProvider: SpeechProviderID?` (legacy `nil` decodes as `.mai`). History retranscribe updates only `batchProvider`, displays the active provider name in the tooltip/button, and `PendingSkipWaitCommit` captures `providerID` before teardown.
2. **UI updates**:
   - `SettingsCloudPage`: Top **语音识别服务商** switcher (`MAI（默认）` | `Google Gemini`), provider-driven credentials card (Larky URL + Key editor via `SpeechCredentialEditableEngine` for MAI; read-only Magpie/env status + refresh for Google), actionable probe summary, and collapsible **最近诊断日志** viewer with one-click copy.
   - `MenuBarPopoverView`: Compact one-click **语音服务商** row (`MAI` ⇄ `Gemini`) and dynamic connection status label.
   - `OverviewServices`, `SetupGuideCard`, `LatencyTrends`, `HistoryEntryCard`, `SettingsAboutPage` read dynamically from `SpeechProviderDescriptor`; `MagpieCleanupClient+PostEdit.swift` uses provider-neutral `Streaming ASR` / `Batch ASR` labels.
3. **Probe & CLI (`CLIRunner`, `QuillCLI`, `scripts/test-e2e.sh`)**:
   - `SpeechProbeReport` carries `provider`, `gatewayOrigin`, `keySource`, `maskedKey`, `realtime`, `batch` (`.skipped` unless explicitly executed), `fastLlm` (`.skipped`), `failureKind`, `userGuidance`, `exitCodeValue`.
   - `quill logs [--tail N] [--json]` added alongside `quill probe` and `quill config set speechProvider <id>`.
   - `EmbeddedSkillManual.swift` and `scripts/test-e2e.sh` updated to verify: default `mai`, switching `speechProvider` + persistence, invalid provider ID (`exit 1`), missing credentials for both `mai` and `google` (`exit 2` with `provider` + `userGuidance` + `batch.status == "skipped"`), `logs --json` empty in test mode + invalid `--tail` (`exit 1`), `--skill`, and all existing corrupt/lock/doctor/VERSION checks against B1 `quill`.
4. **Pre-planned SwiftLint strict splits** (`file_length < 500`, `type_body_length < 320`, `function_body_length < 50`, `cyclomatic_complexity < 10`, `line_length <= 120`):
   - `DictationSessionCoordinator` → add `+Snapshot.swift` & `+Alerts.swift`
   - `AppDelegate` → add `+SpeechWiring.swift`
   - `DualEnginePostProcessor` → add `+Retranscribe.swift`
   - `SettingsCloudPage` → extract `ProviderCredentialsCard.swift` & `DiagnosticLogSection.swift`.

---

## 7. Phased Compilable Commit & Per-Commit CI Gate Matrix

Every commit independently passes `pre-commit` (`G1`, `S2 swiftlint --strict`, `S1 swift build --build-tests -Xswiftc -warnings-as-errors`, `L1` unit tests + `90/90/85` coverage):

| Commit | Scope | L1 Unit Test Filter (`QUILL_TEST_MODE=1`) | Required Coverage Denominators (`check-coverage.sh`) | Synchronized Callers / Gates |
| --- | --- | --- | --- | --- |
| **Commit 1** | Core speech contracts, registry, snapshot, vocabulary normalizer, `EndpointSafetyValidator`, `SpeechFailure`, `SpeechErrorPresenter`, closed diagnostics, lease `SpeechWarmConnectionPool`, `SpeechCredentialSourceAccess`, `SpeechDiagnosticLogger`, WS close metadata | `QuillCoreTests` | 3 existing (`ObjCAudioExceptionBridge`, `QuillCore`, `QuillPlatform`) | All existing callers of `TransportError` & `EphemeralNetworkAdapter(isTestMode:)` updated cleanly |
| **Commit 2** | Extract `QuillSpeechMAI` + `QuillSpeechMAITests`, migrate all production & test callers off legacy MAI/Larky types to provider-agnostic contracts & `SpeechProbeReport` | `^(QuillCoreTests\|QuillSpeechMAITests)\.` | 4 targets (+ `QuillSpeechMAI`) | `DictationSessionCoordinator`, `SettingsViewModel`, `AppDelegate`, `SettingsCloudPage`, `OverviewServices`, `HistoryAudioPlayer`, `CLIRunner`, `QuillCLI`, `QuillIntegrationTests`, `scripts/test-e2e.sh`, `scripts/pre-commit.sh`, `scripts/check-coverage.sh`, `.github/workflows/quality-slots.yml` |
| **Commit 3** | Add `QuillSpeechGoogle` + `QuillSpeechGoogleTests`, Google loopback tests in `QuillIntegrationTests`, register `GoogleSpeechEngine`, add UI provider switcher / diagnostic log viewer / per-leg history / `quill logs`, update `AGENTS.md` & `docs/README.md` | `^(QuillCoreTests\|QuillSpeechMAITests\|QuillSpeechGoogleTests)\.` | 5 targets (+ `QuillSpeechGoogle`) | Full L4 E2E (`mai` + `google` + `logs`), `scripts/pre-commit.sh`, `scripts/check-coverage.sh`, `.github/workflows/quality-slots.yml` |

### Final Verification Gate (Before Asking User to Restart App)
- `swiftlint lint --strict` (0 warnings) & `actionlint` on `.github/workflows/*.yml`
- `swift build --build-tests -Xswiftc -warnings-as-errors`
- Standalone discovery & pass under `QUILL_TEST_MODE=1`: `--filter QuillCoreTests`, `--filter QuillSpeechMAITests`, `--filter QuillSpeechGoogleTests` (asserting discovered tests `> 0` each)
- `QUILL_TEST_MODE=1 swift test --enable-code-coverage --filter '^(QuillCoreTests|QuillSpeechMAITests|QuillSpeechGoogleTests)\.'` + `bash scripts/check-coverage.sh 90 90 85` (verifying all 5 production targets present)
- `QUILL_TEST_MODE=1 swift test --filter QuillIntegrationTests`
- B1 release build + stripped `QuillApp` & `quill` byte measurement (`< 20,000,000`)
- L4 black-box E2E (`QUILL_TEST_MODE=1 bash scripts/test-e2e.sh <b1-quill>`)
- P1 `Quill.app` package check (`< 20,000,000`, `arm64` both binaries, plist lint)
- Live redacted `quill probe` smoke test against both `mai` and `google`
- **Pause and ask user before quitting/restarting any running Quill app instance.**
