import Foundation

public protocol SpeechMonotonicClock: Sendable {
    func nowSeconds() -> TimeInterval
}

public struct SystemMonotonicClock: SpeechMonotonicClock, Sendable {
    private let origin: ContinuousClock.Instant

    public init() {
        self.origin = ContinuousClock.now
    }

    public func nowSeconds() -> TimeInterval {
        let duration = origin.duration(to: ContinuousClock.now)
        return Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }
}

public enum WarmHandshakeSignal: Sendable, Equatable {
    case ready
    case failed(SpeechDiagnosticReason)
    case ignore
}

public struct WarmSessionPolicy: Sendable, Equatable {
    public let idleTTLSeconds: TimeInterval
    public let maxSessionAgeSeconds: TimeInterval
    public let minRemainingLifetimeForBorrowSeconds: TimeInterval
    public let maxTurnsPerSocket: Int

    public init(
        idleTTLSeconds: TimeInterval = 90.0,
        maxSessionAgeSeconds: TimeInterval = 600.0,
        minRemainingLifetimeForBorrowSeconds: TimeInterval = 120.0,
        maxTurnsPerSocket: Int = 12
    ) {
        self.idleTTLSeconds = idleTTLSeconds
        self.maxSessionAgeSeconds = maxSessionAgeSeconds
        self.minRemainingLifetimeForBorrowSeconds = minRemainingLifetimeForBorrowSeconds
        self.maxTurnsPerSocket = max(1, maxTurnsPerSocket)
    }

    public var maxBorrowAgeSeconds: TimeInterval {
        max(0, maxSessionAgeSeconds - minRemainingLifetimeForBorrowSeconds)
    }
}

public struct SpeechWarmSessionKey: Sendable, Equatable, Hashable {
    public let provider: SpeechProviderID
    public let normalizedOrigin: String
    public let routeKey: String
    public let apiKeyFingerprint: String
    public let language: String?
    public let vocabularyFingerprint: String

    public init(
        provider: SpeechProviderID,
        normalizedOrigin: String,
        routeKey: String,
        apiKeyFingerprint: String,
        language: String? = nil,
        vocabularyFingerprint: String = ""
    ) {
        self.provider = provider
        self.normalizedOrigin = normalizedOrigin
        self.routeKey = routeKey
        self.apiKeyFingerprint = apiKeyFingerprint
        self.language = language
        self.vocabularyFingerprint = vocabularyFingerprint
    }
}

public struct WarmSessionLease: Sendable, Equatable, Hashable {
    public let sessionID: UUID
    public let key: SpeechWarmSessionKey
    public let generation: UInt64
    public let turnID: UInt64

    public init(
        sessionID: UUID,
        key: SpeechWarmSessionKey,
        generation: UInt64,
        turnID: UInt64
    ) {
        self.sessionID = sessionID
        self.key = key
        self.generation = generation
        self.turnID = turnID
    }
}

public struct SpeechReusableSessionHooks: Sendable {
    public let readyClassifier: @Sendable (String) -> WarmHandshakeSignal
    public let goAwayPredicate: @Sendable (String) -> Bool
    public let unexpectedParkedFramePredicate: @Sendable (String) -> Bool

    public init(
        readyClassifier: @escaping @Sendable (String) -> WarmHandshakeSignal,
        goAwayPredicate: @escaping @Sendable (String) -> Bool = { _ in false },
        unexpectedParkedFramePredicate: @escaping @Sendable (String) -> Bool = { _ in false }
    ) {
        self.readyClassifier = readyClassifier
        self.goAwayPredicate = goAwayPredicate
        self.unexpectedParkedFramePredicate = unexpectedParkedFramePredicate
    }
}

public enum ReusableSessionEvent: Sendable {
    case text(String)
    case failed(Error)
}

public actor SpeechReusableSession {
    nonisolated public let sessionID: UUID
    nonisolated public let key: SpeechWarmSessionKey
    nonisolated public let policy: WarmSessionPolicy

    private let session: any RealtimeWebSocketSession
    private let hooks: SpeechReusableSessionHooks
    private let clock: any SpeechMonotonicClock
    private let createdAt: TimeInterval

    private var readerTask: Task<Void, Never>?
    private var activeContinuation: AsyncStream<ReusableSessionEvent>.Continuation?
    private var activeTurnID: UInt64?
    private var nextTurnID: UInt64 = 0
    private var turnsCompleted = 0
    private var isAlive = true
    private var isReady: Bool
    private var receivedGoAway = false
    private var lastServerActivityAt: TimeInterval
    private var readyWaiters: [CheckedContinuation<WarmHandshakeSignal, Never>] = []
    private var onInvalidated: (@Sendable (UUID, SpeechDiagnosticReason) -> Void)?

    public init(
        sessionID: UUID = UUID(),
        key: SpeechWarmSessionKey,
        policy: WarmSessionPolicy,
        session: any RealtimeWebSocketSession,
        hooks: SpeechReusableSessionHooks,
        clock: any SpeechMonotonicClock = SystemMonotonicClock(),
        alreadyReady: Bool = false
    ) {
        self.sessionID = sessionID
        self.key = key
        self.policy = policy
        self.session = session
        self.hooks = hooks
        self.clock = clock
        let now = clock.nowSeconds()
        self.createdAt = now
        self.lastServerActivityAt = now
        self.isReady = alreadyReady
    }

    public func setInvalidationObserver(_ observer: (@Sendable (UUID, SpeechDiagnosticReason) -> Void)?) {
        onInvalidated = observer
    }

    public func startReaderIfNeeded() {
        guard readerTask == nil, isAlive else { return }
        let ws = session
        readerTask = Task {
            while !Task.isCancelled {
                do {
                    let text = try await ws.receiveText()
                    self.handleIncoming(text)
                } catch {
                    self.handleClosed(error)
                    return
                }
            }
        }
    }

    public func waitUntilReady(timeoutSeconds: TimeInterval = 5.0) async -> WarmHandshakeSignal {
        if isReady { return .ready }
        guard isAlive else { return .failed(.socketClosed) }
        startReaderIfNeeded()
        let timeoutNs = UInt64(max(0.05, timeoutSeconds) * 1_000_000_000)
        return await withCheckedContinuation { cont in
            readyWaiters.append(cont)
            Task {
                try? await Task.sleep(nanoseconds: timeoutNs)
                self.resumeReadyWaiters(.failed(.handshakeTimeout))
            }
        }
    }

    public func attachTurn() -> (turnID: UInt64, events: AsyncStream<ReusableSessionEvent>)? {
        guard isAlive, isReady, !receivedGoAway, activeTurnID == nil else { return nil }
        guard canBorrow(at: clock.nowSeconds()) else { return nil }
        startReaderIfNeeded()
        nextTurnID &+= 1
        let turnID = nextTurnID
        let (stream, continuation) = AsyncStream<ReusableSessionEvent>.makeStream()
        activeTurnID = turnID
        activeContinuation = continuation
        return (turnID, stream)
    }

    public func sendText(_ text: String) async throws {
        guard isAlive else { throw TransportError.connectionClosed(code: nil, reason: "closed") }
        try await session.sendText(text)
        lastServerActivityAt = clock.nowSeconds()
    }

    public func detachTurn(turnID: UInt64, reusable: Bool) -> Bool {
        guard activeTurnID == turnID else { return false }
        activeTurnID = nil
        activeContinuation?.finish()
        activeContinuation = nil
        guard reusable, isAlive, !receivedGoAway else { return false }
        turnsCompleted += 1
        return canPark(at: clock.nowSeconds())
    }

    public func canBorrow(at now: TimeInterval) -> Bool {
        guard isAlive, isReady, !receivedGoAway, activeTurnID == nil,
              turnsCompleted < policy.maxTurnsPerSocket else {
            return false
        }
        let idleAge = now - lastServerActivityAt
        let totalAge = now - createdAt
        return idleAge < policy.idleTTLSeconds && totalAge <= policy.maxBorrowAgeSeconds
    }

    public func canPark(at now: TimeInterval) -> Bool {
        canBorrow(at: now)
    }

    public func close(normal: Bool, reason: SpeechDiagnosticReason = .socketClosed) {
        let wasAlive = isAlive
        isAlive = false
        let cont = activeContinuation
        activeTurnID = nil
        activeContinuation = nil
        readerTask?.cancel()
        readerTask = nil
        resumeReadyWaiters(.failed(reason))
        session.close(normal: normal)
        if let cont {
            cont.yield(.failed(TransportError.connectionClosed(code: nil, reason: "closed")))
            cont.finish()
        }
        if wasAlive {
            onInvalidated?(sessionID, reason)
        }
    }

    private func handleIncoming(_ text: String) {
        lastServerActivityAt = clock.nowSeconds()
        if !isReady {
            switch hooks.readyClassifier(text) {
            case .ready:
                isReady = true
                resumeReadyWaiters(.ready)
                return
            case .failed(let reason):
                close(normal: false, reason: reason)
                return
            case .ignore:
                return
            }
        }
        if hooks.goAwayPredicate(text) {
            receivedGoAway = true
            if let cont = activeContinuation {
                cont.yield(.text(text))
            } else {
                close(normal: true, reason: .goAway)
            }
            return
        }
        if let cont = activeContinuation {
            cont.yield(.text(text))
        } else if hooks.unexpectedParkedFramePredicate(text) {
            close(normal: false, reason: .protocolAmbiguity)
        }
    }

    private func handleClosed(_ error: Error) {
        let wasAlive = isAlive
        isAlive = false
        let cont = activeContinuation
        activeTurnID = nil
        activeContinuation = nil
        readerTask = nil
        resumeReadyWaiters(.failed(.socketClosed))
        if let cont {
            cont.yield(.failed(error))
            cont.finish()
        }
        if wasAlive {
            onInvalidated?(sessionID, .socketClosed)
        }
    }

    private func resumeReadyWaiters(_ signal: WarmHandshakeSignal) {
        let list = readyWaiters
        readyWaiters.removeAll()
        for waiter in list {
            waiter.resume(returning: signal)
        }
    }
}
