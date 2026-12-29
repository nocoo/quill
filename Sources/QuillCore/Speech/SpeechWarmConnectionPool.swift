import Foundation

public struct AcquiredWarmTurn: Sendable {
    public let lease: WarmSessionLease
    public let session: SpeechReusableSession
    public let events: AsyncStream<ReusableSessionEvent>

    public init(
        lease: WarmSessionLease,
        session: SpeechReusableSession,
        events: AsyncStream<ReusableSessionEvent>
    ) {
        self.lease = lease
        self.session = session
        self.events = events
    }
}

public actor SpeechWarmConnectionPool {
    private struct ActiveLeaseRecord {
        let session: SpeechReusableSession
        let lease: WarmSessionLease
        var invalidatedForParking: Bool
    }

    private struct WaiterEntry {
        let id: UUID
        let continuation: CheckedContinuation<SpeechReusableSession?, Never>
    }

    private let transport: any RealtimeWebSocketTransport
    private let clock: any SpeechMonotonicClock
    private let diagnostics: (any SpeechDiagnosticsSink)?
    private let isTestMode: Bool
    private var statusObserver: (@Sendable (WarmConnectionStatus) -> Void)?

    private var readySession: SpeechReusableSession?
    private var activePoolKey: SpeechWarmSessionKey?
    private var activeLeases: [UUID: ActiveLeaseRecord] = [:]
    private var inFlightKey: SpeechWarmSessionKey?
    private var inFlightTask: Task<Void, Never>?
    private var inFlightWaiters: [WaiterEntry] = []
    private var expiryTask: Task<Void, Never>?
    private var slotGeneration: UInt64 = 0

    public init(
        transport: any RealtimeWebSocketTransport,
        isTestMode: Bool,
        clock: any SpeechMonotonicClock = SystemMonotonicClock(),
        diagnostics: (any SpeechDiagnosticsSink)? = nil,
        statusObserver: (@Sendable (WarmConnectionStatus) -> Void)? = nil
    ) {
        self.transport = transport
        self.isTestMode = isTestMode
        self.clock = clock
        self.diagnostics = diagnostics
        self.statusObserver = statusObserver
    }

    public func setStatusObserver(_ observer: (@Sendable (WarmConnectionStatus) -> Void)?) {
        statusObserver = observer
    }

    public var hasReadySlot: Bool {
        readySession != nil
    }

    public var activeLeaseCount: Int {
        activeLeases.count
    }

    public var currentStatus: WarmConnectionStatus {
        if readySession != nil { return .ready }
        if inFlightTask != nil { return .connecting }
        return .cold
    }

    public func prewarm(
        engine: any SpeechProviderEngine,
        request: SpeechRealtimeRequest
    ) {
        guard !isTestMode, !request.apiKey.isEmpty else { return }
        let key = engine.warmSessionKey(for: request)
        if let existing = readySession, existing.key == key {
            return
        }
        if inFlightKey == key, inFlightTask != nil {
            return
        }
        if activePoolKey == key,
           activeLeases.values.contains(where: { $0.lease.key == key && !$0.invalidatedForParking }) {
            return
        }
        invalidate()
        startSingleFlight(engine: engine, request: request, key: key)
    }

    public func acquireTurn(
        engine: any SpeechProviderEngine,
        request: SpeechRealtimeRequest,
        sessionToken: UInt64? = nil
    ) async -> AcquiredWarmTurn? {
        guard !isTestMode, !request.apiKey.isEmpty else { return nil }
        let key = engine.warmSessionKey(for: request)
        if let candidate = await takeReadyCandidate(for: key) {
            if let acquired = await checkoutSession(candidate, expectedKey: key, sessionToken: sessionToken) {
                return acquired
            }
        }
        if inFlightKey == key, inFlightTask != nil {
            guard let handed = await waitForInFlight(expectedKey: key) else { return nil }
            return await checkoutSession(handed, expectedKey: key, sessionToken: sessionToken)
        }
        diagnostics?.record(SpeechDiagnosticEvent(
            sessionToken: sessionToken,
            provider: key.provider,
            stage: .connect,
            severity: .info,
            kind: .warmPoolMiss
        ))
        return nil
    }

    public func returnLease(_ lease: WarmSessionLease, reusable: Bool) async {
        guard let record = consumeOwnedLease(lease) else { return }
        let session = record.session
        let canDetachCleanly = await session.detachTurn(turnID: lease.turnID, reusable: reusable)
        let canParkNow = (reusable && canDetachCleanly) ? await session.canPark(at: clock.nowSeconds()) : false
        let eligibleForParking = reusable
            && canDetachCleanly
            && canParkNow
            && !record.invalidatedForParking
            && lease.generation == slotGeneration
            && activePoolKey == lease.key
            && readySession == nil
            && inFlightTask == nil
        guard eligibleForParking else {
            await session.close(normal: reusable)
            return
        }
        await parkSession(session, generation: slotGeneration)
    }

    public func releaseAbortedLease(_ lease: WarmSessionLease) async {
        guard let record = consumeOwnedLease(lease) else { return }
        _ = await record.session.detachTurn(turnID: lease.turnID, reusable: false)
        await record.session.close(normal: false, reason: .cancelled)
    }

    public func invalidate() {
        slotGeneration &+= 1
        activePoolKey = nil
        inFlightTask?.cancel()
        inFlightTask = nil
        inFlightKey = nil
        let waiters = inFlightWaiters
        inFlightWaiters.removeAll()
        for entry in waiters {
            entry.continuation.resume(returning: nil)
        }
        cancelExpiry()
        for sessionID in Array(activeLeases.keys) {
            activeLeases[sessionID]?.invalidatedForParking = true
        }
        if let existing = readySession {
            readySession = nil
            Task { await existing.close(normal: true) }
        }
        emitStatus(.cold)
    }

    private func startSingleFlight(
        engine: any SpeechProviderEngine,
        request: SpeechRealtimeRequest,
        key: SpeechWarmSessionKey
    ) {
        slotGeneration &+= 1
        let gen = slotGeneration
        activePoolKey = key
        inFlightKey = key
        emitStatus(.connecting)
        let capturedTransport = transport
        let capturedClock = clock
        let capturedDiagnostics = diagnostics
        inFlightTask = Task {
            let created = try? await engine.openWarmSession(
                request: request,
                transport: capturedTransport,
                clock: capturedClock,
                diagnostics: capturedDiagnostics
            )
            await self.finishInFlight(created, key: key, generation: gen)
        }
    }

    private func finishInFlight(
        _ session: SpeechReusableSession?,
        key: SpeechWarmSessionKey,
        generation: UInt64
    ) async {
        guard generation == slotGeneration, inFlightKey == key else {
            if let session { await session.close(normal: true) }
            return
        }
        inFlightTask = nil
        inFlightKey = nil
        let waiters = inFlightWaiters
        inFlightWaiters.removeAll()
        guard let session else {
            for waiter in waiters {
                waiter.continuation.resume(returning: nil)
            }
            emitStatus(.cold)
            return
        }
        diagnostics?.record(SpeechDiagnosticEvent(
            provider: key.provider,
            stage: .handshake,
            severity: .info,
            kind: .warmPoolPrewarmed
        ))
        if let first = waiters.first {
            first.continuation.resume(returning: session)
            for extra in waiters.dropFirst() {
                extra.continuation.resume(returning: nil)
            }
            return
        }
        guard await session.canPark(at: clock.nowSeconds()), generation == slotGeneration else {
            await session.close(normal: true)
            emitStatus(.cold)
            return
        }
        await parkSession(session, generation: generation)
    }

    private func takeReadyCandidate(for key: SpeechWarmSessionKey) async -> SpeechReusableSession? {
        guard let existing = readySession else { return nil }
        readySession = nil
        cancelExpiry()
        guard existing.key == key, await existing.canBorrow(at: clock.nowSeconds()) else {
            await existing.close(normal: true)
            emitStatus(.cold)
            return nil
        }
        return existing
    }

    private func checkoutSession(
        _ session: SpeechReusableSession,
        expectedKey: SpeechWarmSessionKey,
        sessionToken: UInt64?
    ) async -> AcquiredWarmTurn? {
        let borrowGen = slotGeneration
        guard session.key == expectedKey,
              activePoolKey == expectedKey,
              await session.canBorrow(at: clock.nowSeconds()),
              let attached = await session.attachTurn() else {
            await session.close(normal: true)
            emitStatus(readySession == nil && inFlightTask == nil ? .cold : currentStatus)
            return nil
        }
        let invalidatedDuringAwait = borrowGen != slotGeneration || activePoolKey != expectedKey
        let lease = WarmSessionLease(
            sessionID: session.sessionID,
            key: expectedKey,
            generation: borrowGen,
            turnID: attached.turnID
        )
        activeLeases[session.sessionID] = ActiveLeaseRecord(
            session: session,
            lease: lease,
            invalidatedForParking: invalidatedDuringAwait
        )
        emitStatus(.reused)
        diagnostics?.record(SpeechDiagnosticEvent(
            sessionToken: sessionToken,
            provider: expectedKey.provider,
            stage: .connect,
            severity: .info,
            kind: .warmPoolHit
        ))
        return AcquiredWarmTurn(lease: lease, session: session, events: attached.events)
    }

    private func waitForInFlight(expectedKey: SpeechWarmSessionKey) async -> SpeechReusableSession? {
        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                if Task.isCancelled || inFlightKey != expectedKey || inFlightTask == nil {
                    cont.resume(returning: nil)
                    return
                }
                inFlightWaiters.append(WaiterEntry(id: waiterID, continuation: cont))
            }
        } onCancel: {
            Task { await self.cancelWaiter(id: waiterID) }
        }
    }

    private func cancelWaiter(id: UUID) {
        guard let idx = inFlightWaiters.firstIndex(where: { $0.id == id }) else { return }
        let removed = inFlightWaiters.remove(at: idx)
        removed.continuation.resume(returning: nil)
    }

    private func consumeOwnedLease(_ lease: WarmSessionLease) -> ActiveLeaseRecord? {
        guard let record = activeLeases[lease.sessionID],
              record.lease == lease else {
            return nil
        }
        activeLeases.removeValue(forKey: lease.sessionID)
        return record
    }
}

private extension SpeechWarmConnectionPool {
    func parkSession(_ session: SpeechReusableSession, generation: UInt64) async {
        guard generation == slotGeneration, activePoolKey == session.key else {
            await session.close(normal: true)
            return
        }
        let parkedID = session.sessionID
        await session.setInvalidationObserver { [weak self] sessionID, reason in
            Task { await self?.evictParkedIfMatches(sessionID: sessionID, reason: reason) }
        }
        guard generation == slotGeneration, readySession == nil, inFlightTask == nil else {
            await session.close(normal: true)
            return
        }
        readySession = session
        scheduleExpiry(for: session, generation: generation, sessionID: parkedID)
        emitStatus(.ready)
    }

    func evictParkedIfMatches(sessionID: UUID, reason: SpeechDiagnosticReason) {
        guard let existing = readySession, existing.sessionID == sessionID else { return }
        readySession = nil
        cancelExpiry()
        emitStatus(.cold)
        diagnostics?.record(SpeechDiagnosticEvent(
            provider: existing.key.provider,
            stage: .stream,
            severity: .info,
            kind: .warmPoolEvicted,
            reason: reason
        ))
    }

    func scheduleExpiry(
        for session: SpeechReusableSession,
        generation: UInt64,
        sessionID: UUID
    ) {
        cancelExpiry()
        let sleepSeconds = max(0.05, min(session.policy.idleTTLSeconds, session.policy.maxBorrowAgeSeconds))
        let ttlNs = UInt64(sleepSeconds * 1_000_000_000)
        expiryTask = Task {
            try? await Task.sleep(nanoseconds: ttlNs)
            guard !Task.isCancelled else { return }
            self.expireParkedIfCurrent(generation: generation, sessionID: sessionID)
        }
    }

    func expireParkedIfCurrent(generation: UInt64, sessionID: UUID) {
        guard generation == slotGeneration,
              let existing = readySession,
              existing.sessionID == sessionID else {
            return
        }
        readySession = nil
        cancelExpiry()
        emitStatus(.cold)
        Task { await existing.close(normal: true, reason: .socketClosed) }
    }

    func cancelExpiry() {
        expiryTask?.cancel()
        expiryTask = nil
    }

    func emitStatus(_ status: WarmConnectionStatus) {
        statusObserver?(status)
    }
}
