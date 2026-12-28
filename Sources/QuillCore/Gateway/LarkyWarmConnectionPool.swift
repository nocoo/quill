import Foundation

public enum WarmConnectionStatus: String, Sendable, Equatable {
    case cold
    case connecting
    case ready
    case reused
}

public struct RealtimeLatencyMetrics: Sendable, Equatable {
    public let connectMs: Int
    public let firstTextMs: Int?
    public let finishMs: Int
    public let reusedConnection: Bool
    public let batchMs: Int?
    public let llmMs: Int?
    public let strategyLabel: String?

    public init(
        connectMs: Int,
        firstTextMs: Int?,
        finishMs: Int,
        reusedConnection: Bool,
        batchMs: Int? = nil,
        llmMs: Int? = nil,
        strategyLabel: String? = nil
    ) {
        self.connectMs = connectMs
        self.firstTextMs = firstTextMs
        self.finishMs = finishMs
        self.reusedConnection = reusedConnection
        self.batchMs = batchMs
        self.llmMs = llmMs
        self.strategyLabel = strategyLabel
    }

    public var summaryText: String {
        if let strategyLabel {
            var parts = [strategyLabel]
            if let batchMs { parts.append("Batch \(batchMs)ms") }
            if let llmMs { parts.append("整理 \(llmMs)ms") }
            if finishMs > 0 { parts.append("总收尾 \(finishMs)ms") }
            return parts.joined(separator: " · ")
        }
        let mode = reusedConnection ? "复用" : "新建"
        let first = firstTextMs.map { "\($0)ms" } ?? "-"
        return "\(mode) · 建连 \(connectMs)ms · 首字 \(first) · 收尾 \(finishMs)ms"
    }
}

// Single-owner reader loop around a RealtimeWebSocketSession so the underlying socket
// can safely serve multiple sequential dictation turns with zero duplicate receive() races.
public actor ReusableRealtimeSession {
    nonisolated public let baseURL: String
    nonisolated public let apiKey: String
    nonisolated public let language: String?
    public static let maxTurnsPerSocket = 12

    public enum SessionEvent: Sendable {
        case text(String)
        case failed(Error)
    }

    private let session: any RealtimeWebSocketSession
    private var readerTask: Task<Void, Never>?
    private var activeContinuation: AsyncStream<SessionEvent>.Continuation?
    private var activeTurnID: UInt64 = 0
    private var turnsCompleted = 0
    private var isAlive = true
    private var readyWaiters: [CheckedContinuation<Bool, Never>] = []
    private var sessionUpdated = false
    private var lastActivityAt: Date

    public init(
        baseURL: String,
        apiKey: String,
        language: String?,
        session: any RealtimeWebSocketSession,
        alreadyReady: Bool = false,
        now: Date = Date()
    ) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.language = language
        self.session = session
        self.sessionUpdated = alreadyReady
        self.lastActivityAt = now
    }

    public func startReaderIfNeeded() {
        guard readerTask == nil else { return }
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

    public func waitUntilSessionUpdated(timeoutSeconds: TimeInterval = 5.0) async -> Bool {
        if sessionUpdated { return true }
        guard isAlive else { return false }
        startReaderIfNeeded()
        let timeoutNs = UInt64(max(0.05, timeoutSeconds) * 1_000_000_000)
        return await withCheckedContinuation { cont in
            readyWaiters.append(cont)
            Task {
                try? await Task.sleep(nanoseconds: timeoutNs)
                self.resumeReadyWaiters(false)
            }
        }
    }

    public func attachTurn() -> (turnID: UInt64, events: AsyncStream<SessionEvent>)? {
        guard isAlive, sessionUpdated, turnsCompleted < Self.maxTurnsPerSocket else { return nil }
        startReaderIfNeeded()
        activeContinuation?.finish()
        activeTurnID &+= 1
        let (stream, continuation) = AsyncStream<SessionEvent>.makeStream()
        activeContinuation = continuation
        lastActivityAt = Date()
        return (activeTurnID, stream)
    }

    public func sendText(_ text: String) async throws {
        guard isAlive else { throw TransportError.connectionClosed(code: nil, reason: "closed") }
        lastActivityAt = Date()
        try await session.sendText(text)
    }

    public func detachTurn(turnID: UInt64, reusable: Bool, now: Date = Date()) -> Bool {
        guard turnID == activeTurnID else { return false }
        activeContinuation?.finish()
        activeContinuation = nil
        lastActivityAt = now
        if reusable && isAlive {
            turnsCompleted += 1
            return turnsCompleted < Self.maxTurnsPerSocket
        }
        return false
    }

    nonisolated public func matches(config: MaiRealtimeConfig) -> Bool {
        baseURL == config.baseURL && apiKey == config.apiKey && language == config.language
    }

    public func canReuse(idleTTLSeconds: TimeInterval, now: Date) -> Bool {
        isAlive && sessionUpdated && turnsCompleted < Self.maxTurnsPerSocket
            && now.timeIntervalSince(lastActivityAt) < idleTTLSeconds
    }

    public func close(normal: Bool) {
        isAlive = false
        let cont = activeContinuation
        activeContinuation = nil
        readerTask?.cancel()
        readerTask = nil
        resumeReadyWaiters(false)
        session.close(normal: normal)
        if let cont {
            cont.yield(.failed(TransportError.connectionClosed(code: nil, reason: "closed")))
            cont.finish()
        }
    }

    private func handleIncoming(_ text: String) {
        lastActivityAt = Date()
        if !sessionUpdated {
            if text.contains("\"session.updated\"") {
                sessionUpdated = true
                resumeReadyWaiters(true)
                return
            }
            if text.contains("\"type\":\"error\"") || text.contains("\"type\": \"error\"") {
                isAlive = false
                resumeReadyWaiters(false)
                return
            }
        }
        activeContinuation?.yield(.text(text))
    }

    private func handleClosed(_ error: Error) {
        isAlive = false
        let cont = activeContinuation
        activeContinuation = nil
        readerTask = nil
        resumeReadyWaiters(false)
        if let cont {
            cont.yield(.failed(error))
            cont.finish()
        }
    }

    private func resumeReadyWaiters(_ ready: Bool) {
        let list = readyWaiters
        readyWaiters.removeAll()
        for waiter in list {
            waiter.resume(returning: ready)
        }
    }
}

// Single-slot zero-audio warm pool supporting single-flight coalescing and multi-turn WS reuse.
public actor LarkyWarmConnectionPool {
    private let transport: any RealtimeWebSocketTransport
    private let isTestMode: Bool
    private let idleTTLSeconds: TimeInterval
    private let nowProvider: @Sendable () -> Date
    private var statusObserver: (@Sendable (WarmConnectionStatus) -> Void)?

    private var readySession: ReusableRealtimeSession?
    private var inFlightConfig: MaiRealtimeConfig?
    private var inFlightWaiters: [CheckedContinuation<ReusableRealtimeSession?, Never>] = []
    private var inFlightTask: Task<Void, Never>?
    private var expiryTask: Task<Void, Never>?
    private var slotGeneration: UInt64 = 0

    public init(
        transport: any RealtimeWebSocketTransport,
        isTestMode: Bool = false,
        idleTTLSeconds: TimeInterval = 90.0,
        nowProvider: @escaping @Sendable () -> Date = { Date() },
        statusObserver: (@Sendable (WarmConnectionStatus) -> Void)? = nil
    ) {
        self.transport = transport
        self.isTestMode = isTestMode
        self.idleTTLSeconds = idleTTLSeconds
        self.nowProvider = nowProvider
        self.statusObserver = statusObserver
    }

    public func setStatusObserver(_ observer: (@Sendable (WarmConnectionStatus) -> Void)?) {
        statusObserver = observer
    }

    public var hasReadySlot: Bool {
        readySession != nil
    }

    public var currentStatus: WarmConnectionStatus {
        if readySession != nil { return .ready }
        if inFlightTask != nil { return .connecting }
        return .cold
    }

    public func prewarm(config: MaiRealtimeConfig) {
        guard !isTestMode, !config.apiKey.isEmpty else { return }
        if let existing = readySession, existing.matches(config: config) {
            return
        }
        if let current = inFlightConfig, current == config, inFlightTask != nil {
            return
        }
        invalidate()
        slotGeneration &+= 1
        let gen = slotGeneration
        inFlightConfig = config
        emitStatus(.connecting)
        let capturedTransport = transport
        inFlightTask = Task {
            let created = await Self.connectAndInitialize(config: config, transport: capturedTransport)
            self.finishInFlight(created, config: config, generation: gen)
        }
    }

    public func acquireSession(for config: MaiRealtimeConfig) async -> ReusableRealtimeSession? {
        guard !isTestMode else { return nil }
        if let existing = readySession {
            readySession = nil
            cancelExpiry()
            if existing.matches(config: config),
               await existing.canReuse(idleTTLSeconds: idleTTLSeconds, now: nowProvider()) {
                emitStatus(.reused)
                return existing
            }
            await existing.close(normal: true)
            emitStatus(.cold)
        }
        if inFlightConfig == config, inFlightTask != nil {
            return await withCheckedContinuation { cont in
                inFlightWaiters.append(cont)
            }
        }
        return nil
    }

    public func returnReusableSession(_ session: ReusableRealtimeSession, for config: MaiRealtimeConfig) async {
        guard !isTestMode,
              await session.canReuse(idleTTLSeconds: idleTTLSeconds, now: nowProvider()) else {
            await session.close(normal: true)
            prewarm(config: config)
            return
        }
        guard readySession == nil, inFlightTask == nil else {
            await session.close(normal: true)
            return
        }
        readySession = session
        scheduleExpiry(generation: slotGeneration)
        emitStatus(.ready)
    }

    public func invalidate() {
        slotGeneration &+= 1
        inFlightTask?.cancel()
        inFlightTask = nil
        inFlightConfig = nil
        let waiters = inFlightWaiters
        inFlightWaiters.removeAll()
        for waiter in waiters {
            waiter.resume(returning: nil)
        }
        cancelExpiry()
        if let existing = readySession {
            readySession = nil
            Task { await existing.close(normal: true) }
        }
        emitStatus(.cold)
    }

    private func finishInFlight(
        _ session: ReusableRealtimeSession?,
        config: MaiRealtimeConfig,
        generation: UInt64
    ) {
        guard generation == slotGeneration else {
            if let session { Task { await session.close(normal: true) } }
            return
        }
        inFlightTask = nil
        inFlightConfig = nil
        let waiters = inFlightWaiters
        inFlightWaiters.removeAll()
        if let first = waiters.first, let session {
            first.resume(returning: session)
            for extra in waiters.dropFirst() { extra.resume(returning: nil) }
            emitStatus(.reused)
            return
        }
        for waiter in waiters { waiter.resume(returning: nil) }
        guard let session else {
            emitStatus(.cold)
            return
        }
        readySession = session
        scheduleExpiry(generation: generation)
        emitStatus(.ready)
    }

    private func scheduleExpiry(generation: UInt64) {
        cancelExpiry()
        let ttlNs = UInt64(max(0.1, idleTTLSeconds) * 1_000_000_000)
        expiryTask = Task {
            try? await Task.sleep(nanoseconds: ttlNs)
            guard !Task.isCancelled else { return }
            self.expireIfCurrent(generation: generation)
        }
    }

    private func expireIfCurrent(generation: UInt64) {
        guard generation == slotGeneration else { return }
        invalidate()
    }

    private func cancelExpiry() {
        expiryTask?.cancel()
        expiryTask = nil
    }

    private func emitStatus(_ status: WarmConnectionStatus) {
        statusObserver?(status)
    }

    private static func connectAndInitialize(
        config: MaiRealtimeConfig,
        transport: any RealtimeWebSocketTransport
    ) async -> ReusableRealtimeSession? {
        guard let endpoints = try? LarkyEndpointResolver.resolve(config.baseURL) else { return nil }
        guard let ws = try? await transport.connect(
            url: endpoints.realtimeWebSocketURL,
            headers: ["api-key": config.apiKey],
            timeoutSeconds: config.handshakeTimeoutSeconds
        ) else {
            return nil
        }
        if Task.isCancelled {
            ws.close(normal: true)
            return nil
        }
        let reusable = ReusableRealtimeSession(
            baseURL: config.baseURL,
            apiKey: config.apiKey,
            language: config.language,
            session: ws
        )
        do {
            try await reusable.sendText(MaiRealtimeProtocol.sessionUpdateJSON(language: config.language))
            guard await reusable.waitUntilSessionUpdated(timeoutSeconds: 5.0), !Task.isCancelled else {
                await reusable.close(normal: true)
                return nil
            }
            return reusable
        } catch {
            await reusable.close(normal: false)
            return nil
        }
    }
}
