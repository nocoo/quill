import Foundation
import os
import QuillCore
import Testing

private final class FakeMonotonicClock: SpeechMonotonicClock, Sendable {
    private let current = OSAllocatedUnfairLock(initialState: TimeInterval(0))

    init(start: TimeInterval = 0) {
        current.withLock { $0 = start }
    }

    func nowSeconds() -> TimeInterval {
        current.withLock { $0 }
    }

    func advance(by delta: TimeInterval) {
        current.withLock { $0 += delta }
    }
}

private final class PoolTestEngine: SpeechProviderEngine, @unchecked Sendable {
    let id: SpeechProviderID
    let descriptor: SpeechProviderDescriptor
    let policy: WarmSessionPolicy
    private let lock = NSLock()
    private var openCount = 0

    init(id: SpeechProviderID, policy: WarmSessionPolicy = WarmSessionPolicy()) {
        self.id = id
        self.policy = policy
        self.descriptor = SpeechProviderDescriptor(
            id: id,
            displayName: id.rawValue.uppercased(),
            shortName: id.rawValue.uppercased(),
            realtimeModelName: "rt",
            batchModelName: "batch",
            supportsRealtimeVocabulary: true,
            maxVocabularyTerms: 1_000,
            supportsCustomBaseURL: false,
            supportsInlineKeyManagement: false,
            credentialSourceHint: "test"
        )
    }

    var totalOpens: Int { lock.withLock { openCount } }

    func validateBaseURL(_ rawBaseURL: String) throws -> String { rawBaseURL }

    func resolveCredentials(
        from sources: any SpeechCredentialSourceAccess,
        config: QuillConfig
    ) -> ResolvedSpeechCredentials {
        ResolvedSpeechCredentials(provider: id, baseURL: "https://mock.test", apiKey: "k", source: .injected)
    }

    func warmSessionPolicy() -> WarmSessionPolicy { policy }

    func warmSessionKey(for request: SpeechRealtimeRequest) -> SpeechWarmSessionKey {
        SpeechWarmSessionKey(
            provider: id,
            normalizedOrigin: request.baseURL,
            routeKey: "/rt",
            apiKeyFingerprint: EndpointSafetyValidator.sha256Hex(request.apiKey),
            language: request.language,
            vocabularyFingerprint: SpeechVocabularyNormalizer.fingerprint(of: request.vocabulary)
        )
    }

    func openWarmSession(
        request: SpeechRealtimeRequest,
        transport: any RealtimeWebSocketTransport,
        clock: any SpeechMonotonicClock,
        diagnostics: (any SpeechDiagnosticsSink)?
    ) async throws -> SpeechReusableSession {
        lock.withLock { openCount += 1 }
        let url = URL(string: "wss://mock.test/rt") ?? URL(fileURLWithPath: "/")
        let ws = try await transport.connect(url: url, headers: [:], timeoutSeconds: 2.0)
        let reusable = SpeechReusableSession(
            key: warmSessionKey(for: request),
            policy: policy,
            session: ws,
            hooks: SpeechReusableSessionHooks(
                readyClassifier: { text in
                    if text.contains("ready") { return .ready }
                    if text.contains("fatal") { return .failed(.invalidKey) }
                    return .ignore
                },
                goAwayPredicate: { $0.contains("goAway") },
                unexpectedParkedFramePredicate: { $0.contains("serverContent") }
            ),
            clock: clock
        )
        let signal = await reusable.waitUntilReady(timeoutSeconds: request.handshakeTimeoutSeconds)
        guard signal == .ready else {
            await reusable.close(normal: false)
            throw TransportError.handshakeTimeout
        }
        return reusable
    }

    func makeRealtimeClient(context: SpeechRealtimeClientContext) -> any RealtimeDictationClient {
        CoreStubRealtimeClient()
    }

    func makeBatchClient(
        request: SpeechBatchRequest,
        transport: any BatchHTTPTransport,
        diagnostics: (any SpeechDiagnosticsSink)?,
        sessionToken: UInt64?
    ) -> any BatchTranscriptionClient {
        CoreStubBatchClient(result: .empty)
    }

    func probeRealtime(
        credentials: ResolvedSpeechCredentials,
        transport: any RealtimeWebSocketTransport,
        diagnostics: (any SpeechDiagnosticsSink)?,
        timeoutSeconds: TimeInterval
    ) async -> SpeechProbeReport {
        SpeechProbeReport(
            provider: id,
            gatewayOrigin: credentials.baseURL,
            keySource: credentials.source.rawValue,
            maskedKey: credentials.maskedKey,
            realtime: ProbeCheckResult(status: "ok", latencyMs: 5),
            exitCodeValue: 0
        )
    }
}

private final class QueuedRealtimeTransport: RealtimeWebSocketTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var sessions: [ScriptedRealtimeSession]

    init(_ sessions: [ScriptedRealtimeSession]) {
        self.sessions = sessions
    }

    func connect(
        url: URL,
        headers: [String: String],
        timeoutSeconds: TimeInterval
    ) async throws -> any RealtimeWebSocketSession {
        lock.withLock {
            if !sessions.isEmpty {
                return sessions.removeFirst()
            }
            return ScriptedRealtimeSession()
        }
    }

    func diagnoseHTTP(
        url: URL,
        headers: [String: String],
        timeoutSeconds: TimeInterval
    ) async -> (statusCode: Int, body: Data)? { nil }
}

@Suite("SpeechWarmPoolConcurrency")
struct SpeechWarmPoolConcurrencyTests {
    @Test("duplicate returnLease and delayed Turn A abort after Turn B borrow are strict no-ops")
    func duplicateReturnAndDelayedAbort() async throws {
        let ws = ScriptedRealtimeSession(incoming: ["ready"])
        let transport = QueuedRealtimeTransport([ws])
        let clock = FakeMonotonicClock()
        let engine = PoolTestEngine(id: .mai)
        let req = SpeechRealtimeRequest(baseURL: "https://mock.test", apiKey: "k1")
        let pool = SpeechWarmConnectionPool(transport: transport, isTestMode: false, clock: clock)

        await pool.prewarm(engine: engine, request: req)
        try? await Task.sleep(nanoseconds: 35_000_000)
        #expect(await pool.hasReadySlot)

        let turnA = await pool.acquireTurn(engine: engine, request: req)
        #expect(turnA != nil)
        // Exclusive attach: second attach on same session must fail.
        if let sess = turnA?.session {
            #expect(await sess.attachTurn() == nil)
        }
        if let leaseA = turnA?.lease {
            await pool.returnLease(leaseA, reusable: true)
            #expect(await pool.hasReadySlot)
            // Duplicate return is a strict no-op.
            await pool.returnLease(leaseA, reusable: false)
            #expect(await pool.hasReadySlot)
            #expect(ws.closedNormal == nil)

            // Turn B borrows the parked session.
            let turnB = await pool.acquireTurn(engine: engine, request: req)
            #expect(turnB != nil && turnB?.lease.turnID != leaseA.turnID)

            // Delayed abort from Turn A must NOT touch Turn B's active socket.
            await pool.releaseAbortedLease(leaseA)
            #expect(ws.closedNormal == nil)
            #expect(await pool.activeLeaseCount == 1)

            if let leaseB = turnB?.lease {
                await pool.returnLease(leaseB, reusable: true)
            }
            #expect(await pool.hasReadySlot)
        }
    }

    @Test("provider switch and wake invalidation close old lease deterministically while new provider connects")
    func providerSwitchAndWakeInvalidationDuringActiveLease() async {
        let wsOld = ScriptedRealtimeSession(incoming: ["ready"])
        let wsNew = ScriptedRealtimeSession(incoming: ["ready"])
        let transport = QueuedRealtimeTransport([wsOld, wsNew])
        let clock = FakeMonotonicClock()
        let mai = PoolTestEngine(id: .mai)
        let google = PoolTestEngine(id: SpeechProviderID(staticValidated: "google"))
        let maiReq = SpeechRealtimeRequest(baseURL: "https://mai.test", apiKey: "k-mai")
        let googleReq = SpeechRealtimeRequest(baseURL: "https://google.test", apiKey: "k-google")
        let pool = SpeechWarmConnectionPool(transport: transport, isTestMode: false, clock: clock)

        await pool.prewarm(engine: mai, request: maiReq)
        try? await Task.sleep(nanoseconds: 35_000_000)
        let turnA = await pool.acquireTurn(engine: mai, request: maiReq)
        #expect(turnA != nil)

        // Switch provider while Turn A holds active lease -> prewarms Google concurrently!
        await pool.prewarm(engine: google, request: googleReq)
        try? await Task.sleep(nanoseconds: 35_000_000)
        #expect(await pool.hasReadySlot)

        // When Turn A returns its invalidated lease, old socket is deterministically closed
        // and Google's parked slot remains untouched.
        if let leaseA = turnA?.lease {
            await pool.returnLease(leaseA, reusable: true)
        }
        #expect(wsOld.closedNormal == true)
        #expect(wsNew.closedNormal == nil)
        #expect(await pool.hasReadySlot)

        // Borrow Google, simulate macOS wake invalidate(), verify return closes socket.
        let turnG = await pool.acquireTurn(engine: google, request: googleReq)
        #expect(turnG != nil)
        await pool.invalidate()
        if let leaseG = turnG?.lease {
            await pool.returnLease(leaseG, reusable: true)
        }
        #expect(wsNew.closedNormal == true)
        #expect(!(await pool.hasReadySlot))
    }

    @Test("waiter cancellation racing with single-flight handshake hands lease cleanly to next active waiter")
    func waiterCancellationRaceAndSingleHandoff() async {
        let slowWS = ScriptedRealtimeSession()
        let transport = QueuedRealtimeTransport([slowWS])
        let engine = PoolTestEngine(id: .mai)
        let req = SpeechRealtimeRequest(baseURL: "https://mock.test", apiKey: "k1")
        let pool = SpeechWarmConnectionPool(transport: transport, isTestMode: false)

        await pool.prewarm(engine: engine, request: req)
        let waiter1 = Task { await pool.acquireTurn(engine: engine, request: req) }
        let waiter2 = Task { await pool.acquireTurn(engine: engine, request: req) }
        let waiter3 = Task { await pool.acquireTurn(engine: engine, request: req) }
        try? await Task.sleep(nanoseconds: 25_000_000)

        waiter1.cancel()
        try? await Task.sleep(nanoseconds: 15_000_000)
        slowWS.push("ready")

        let res1 = await waiter1.value
        let res2 = await waiter2.value
        let res3 = await waiter3.value
        #expect(res1 == nil)
        #expect((res2 != nil) != (res3 != nil))
        if let winner = res2 ?? res3 {
            await pool.releaseAbortedLease(winner.lease)
        }
    }

    @Test("stale close eviction ignores old slot, and parked goAway/unexpected frames evict immediately")
    func staleEvictionAndParkedGoAway() async {
        let ws1 = ScriptedRealtimeSession(incoming: ["ready"])
        let ws2 = ScriptedRealtimeSession(incoming: ["ready"])
        let ws3 = ScriptedRealtimeSession(incoming: ["ready"])
        let transport = QueuedRealtimeTransport([ws1, ws2, ws3])
        let sink = InMemorySpeechDiagnosticsSink()
        let engine = PoolTestEngine(id: .mai)
        let req1 = SpeechRealtimeRequest(baseURL: "https://mock.test", apiKey: "k1")
        let req2 = SpeechRealtimeRequest(baseURL: "https://mock.test", apiKey: "k2")
        let pool = SpeechWarmConnectionPool(transport: transport, isTestMode: false, diagnostics: sink)

        await pool.prewarm(engine: engine, request: req1)
        try? await Task.sleep(nanoseconds: 35_000_000)
        await pool.prewarm(engine: engine, request: req2)
        try? await Task.sleep(nanoseconds: 35_000_000)
        // Late close on ws1 must NOT evict ws2.
        ws1.close(normal: true)
        try? await Task.sleep(nanoseconds: 20_000_000)
        #expect(await pool.hasReadySlot)

        // Parked goAway immediately evicts ws2.
        ws2.push("goAway")
        try? await Task.sleep(nanoseconds: 30_000_000)
        #expect(!(await pool.hasReadySlot))
        #expect(await pool.currentStatus == .cold)

        // Unexpected parked serverContent evicts ws3.
        await pool.prewarm(engine: engine, request: req1)
        try? await Task.sleep(nanoseconds: 35_000_000)
        #expect(await pool.hasReadySlot)
        ws3.push("serverContent")
        try? await Task.sleep(nanoseconds: 30_000_000)
        #expect(!(await pool.hasReadySlot))
        #expect(sink.recentEvents(limit: 20).contains { $0.kind == .warmPoolEvicted })
    }

    @Test("Google 340s borrow reservation (260s max age) and 90s idle TTL boundaries hold under FakeMonotonicClock")
    func clockLifetimeAndIdleTTLBoundaries() async throws {
        let googlePolicy = WarmSessionPolicy(
            idleTTLSeconds: 90.0,
            maxSessionAgeSeconds: 600.0,
            minRemainingLifetimeForBorrowSeconds: 340.0,
            maxTurnsPerSocket: 12
        )
        #expect(googlePolicy.maxBorrowAgeSeconds == 260.0)

        let ws1 = ScriptedRealtimeSession(incoming: ["ready"])
        let ws2 = ScriptedRealtimeSession(incoming: ["ready"])
        let transport = QueuedRealtimeTransport([ws1, ws2])
        let clock = FakeMonotonicClock(start: 0)
        let engine = PoolTestEngine(id: SpeechProviderID(staticValidated: "google"), policy: googlePolicy)
        let req = SpeechRealtimeRequest(baseURL: "https://google.test", apiKey: "k")
        let pool = SpeechWarmConnectionPool(transport: transport, isTestMode: false, clock: clock)

        await pool.prewarm(engine: engine, request: req)
        try? await Task.sleep(nanoseconds: 30_000_000)
        // Advance 89s (< 90s idle TTL) -> still borrowable.
        clock.advance(by: 89.0)
        let t1 = await pool.acquireTurn(engine: engine, request: req)
        #expect(t1 != nil)
        // Real wire send refreshes server activity at t=170s.
        clock.advance(by: 81.0)
        try await t1?.session.sendText("ping")
        if let lease1 = t1?.lease {
            await pool.returnLease(lease1, reusable: true)
        }
        // At t=259s (idle=89s < 90s, age=259s <= 260s) -> still borrowable!
        clock.advance(by: 89.0)
        let t2 = await pool.acquireTurn(engine: engine, request: req)
        #expect(t2 != nil)
        // At t=261s (> 260s max borrow age) -> return must close, not park!
        clock.advance(by: 2.0)
        if let lease2 = t2?.lease {
            await pool.returnLease(lease2, reusable: true)
        }
        #expect(!(await pool.hasReadySlot))
        #expect(ws1.closedNormal == true)

        // TestMode disables pool completely.
        let disabled = SpeechWarmConnectionPool(transport: transport, isTestMode: true, clock: clock)
        await disabled.prewarm(engine: engine, request: req)
        #expect(await disabled.acquireTurn(engine: engine, request: req) == nil)
    }

    @Test("same-key prewarm during active lease is a no-op and prewarm logs once")
    func sameKeyPrewarmDuringActiveLeaseDoesNotInvalidate() async {
        let ws1 = ScriptedRealtimeSession(incoming: ["ready"])
        let ws2 = ScriptedRealtimeSession(incoming: ["ready"])
        let transport = QueuedRealtimeTransport([ws1, ws2])
        let sink = InMemorySpeechDiagnosticsSink()
        let engine = PoolTestEngine(id: SpeechProviderID(staticValidated: "google"))
        let req = SpeechRealtimeRequest(baseURL: "https://google.test", apiKey: "k-same")
        let pool = SpeechWarmConnectionPool(transport: transport, isTestMode: false, diagnostics: sink)

        await pool.prewarm(engine: engine, request: req)
        try? await Task.sleep(nanoseconds: 35_000_000)
        #expect(await pool.hasReadySlot)
        #expect(engine.totalOpens == 1)
        #expect(sink.recentEvents(limit: 20).filter { $0.kind == .warmPoolPrewarmed }.count == 1)

        let active = await pool.acquireTurn(engine: engine, request: req)
        #expect(active != nil)
        #expect(!(await pool.hasReadySlot))

        // Calling prewarm with the same key while a turn is active must NOT invalidate or open ws2.
        await pool.prewarm(engine: engine, request: req)
        try? await Task.sleep(nanoseconds: 30_000_000)
        #expect(engine.totalOpens == 1)
        #expect(!(await pool.hasReadySlot))

        if let lease = active?.lease {
            await pool.returnLease(lease, reusable: true)
        }
        #expect(await pool.hasReadySlot)
        #expect(ws1.closedNormal == nil)
    }
}
