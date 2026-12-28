import Foundation

public struct MaiRealtimeConfig: Sendable, Equatable {
    public let baseURL: String
    public let apiKey: String
    public let language: String?
    public let handshakeTimeoutSeconds: TimeInterval
    public let drainMaxMs: Int

    public init(
        baseURL: String,
        apiKey: String,
        language: String? = nil,
        handshakeTimeoutSeconds: TimeInterval = 6.0,
        drainMaxMs: Int = 3_500
    ) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.language = language
        self.handshakeTimeoutSeconds = handshakeTimeoutSeconds
        self.drainMaxMs = drainMaxMs
    }
}

public enum MaiRealtimeProtocol {
    public static func sessionUpdateJSON(language: String? = nil) -> String {
        // Never pass transcription.prompt; mai-transcribe-2-streaming rejects it with invalid_value.
        var transcription: [String: Any] = ["model": "mai-transcribe-2-streaming"]
        if let language, !language.isEmpty {
            transcription["language"] = language
        }
        let payload: [String: Any] = [
            "type": "session.update",
            "event_id": "quill-cfg-1",
            "session": [
                "type": "transcription",
                "audio": [
                    "input": [
                        "format": ["type": "audio/pcm", "rate": 16_000],
                        "transcription": transcription,
                        "turn_detection": NSNull(),
                        "noise_reduction": NSNull()
                    ]
                ]
            ]
        ]
        return serializeJSON(payload)
    }

    public static func appendAudioJSON(pcmData: Data) -> String {
        "{\"audio\":\"\(pcmData.base64EncodedString())\",\"type\":\"input_audio_buffer.append\"}"
    }

    public static func commitJSON(eventID: String) -> String {
        "{\"event_id\":\"\(eventID)\",\"type\":\"input_audio_buffer.commit\"}"
    }

    public static func extractGatewayError(from data: Data) -> (code: String?, message: String?) {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (nil, nil)
        }
        let err = (obj["error"] as? [String: Any]) ?? obj
        return (err["code"] as? String, err["message"] as? String)
    }

    private static func serializeJSON(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let text = String(bytes: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }
}

public actor MaiRealtimeStreamClient {
    public static let maxPrebufferFrames = 512
    // Pad 360 ms of trailing silence before final commit so the streaming decoder flushes its lookahead tail.
    public static let finishTrailingSilenceBytes = 11_520

    enum StreamPhase {
        case connecting
        case flushing
        case streaming
        case finishing
        case closed
    }

    enum OutboundCommand {
        case append(Data)
        case commitSegment
        case finish
    }

    let transport: any RealtimeWebSocketTransport
    let config: MaiRealtimeConfig
    let warmPool: LarkyWarmConnectionPool?
    let onPreview: @Sendable (RealtimeTranscriptPreview) -> Void
    let onMetrics: (@Sendable (RealtimeLatencyMetrics) -> Void)?

    var phase: StreamPhase = .connecting
    var reusableSession: ReusableRealtimeSession?
    var activeTurnID: UInt64?
    var directSession: (any RealtimeWebSocketSession)?
    var receiveTask: Task<Void, Never>?
    var ledger = RealtimeCommitLedger()
    var outboundQueue: [OutboundCommand] = []
    var isDrainingOutbound = false
    var outboundIdleWaiters: [CheckedContinuation<Void, Never>] = []
    var readyWaiters: [CheckedContinuation<Void, Error>] = []
    var drainWaiters: [CheckedContinuation<Void, Never>] = []
    var sendFailed = false
    var reusedConnection = false
    var startRequestedAt = Date()
    var connectMs = 0
    var firstTextMs: Int?
    var lastError: String?
    var handshakeFailedError: Error?

    public init(
        config: MaiRealtimeConfig,
        transport: any RealtimeWebSocketTransport,
        warmPool: LarkyWarmConnectionPool? = nil,
        onPreview: @escaping @Sendable (RealtimeTranscriptPreview) -> Void = { _ in },
        onMetrics: (@Sendable (RealtimeLatencyMetrics) -> Void)? = nil
    ) {
        self.config = config
        self.transport = transport
        self.warmPool = warmPool
        self.onMetrics = onMetrics
        self.onPreview = onPreview
    }

    public func start() async throws {
        startRequestedAt = Date()
        if let warmPool, let pooled = await warmPool.acquireSession(for: config) {
            guard phase != .closed else {
                await pooled.close(normal: false)
                return
            }
            reusedConnection = true
            try await bindReusableSession(pooled)
            return
        }
        guard phase != .closed else { return }
        try await startColdSession()
    }

    public func waitUntilReady() async throws {
        try await waitForSessionReady()
    }

    public func appendPCM(_ data: Data) async {
        guard phase != .closed, phase != .finishing, !data.isEmpty else { return }
        if phase == .connecting && outboundQueue.count >= Self.maxPrebufferFrames {
            return
        }
        outboundQueue.append(.append(data))
        if phase == .streaming {
            await drainOutboundQueue()
        }
    }

    public func commitSegment() async {
        guard phase == .streaming || phase == .flushing else { return }
        outboundQueue.append(.commitSegment)
        if phase == .streaming {
            await drainOutboundQueue()
        }
    }

    public func finish() async -> RealtimeTranscriptResult {
        let finishStart = Date()
        guard phase != .closed else {
            let err = handshakeFailedError
            await cleanup(normal: false, reusable: false)
            if let err {
                return .failed(lastError ?? "\(err)")
            }
            return .failed(lastError ?? "cancelled")
        }
        if phase == .connecting {
            do {
                try await waitForSessionReady()
            } catch {
                await cleanup(normal: false, reusable: false)
                return .failed(lastError ?? "\(error)")
            }
        }
        guard phase != .closed else {
            await cleanup(normal: false, reusable: false)
            return .failed(lastError ?? handshakeFailedError.map { "\($0)" } ?? "cancelled")
        }
        phase = .finishing
        outboundQueue.append(.finish)
        await drainOutboundQueue()
        await waitUntilOutboundIdle()
        let result = await settleAfterOutboundDrain()
        let finishMs = max(0, Int(Date().timeIntervalSince(finishStart) * 1_000.0))
        onMetrics?(RealtimeLatencyMetrics(
            connectMs: connectMs,
            firstTextMs: firstTextMs,
            finishMs: finishMs,
            reusedConnection: reusedConnection
        ))
        let canReturn = ledger.isCompleteSuccess && lastError == nil && !sendFailed && phase != .closed
        await cleanup(normal: true, reusable: canReturn)
        return result
    }

    public func abort() async {
        phase = .closed
        outboundQueue.removeAll()
        let err = TransportError.connectionClosed(code: nil, reason: "cancelled")
        handshakeFailedError = handshakeFailedError ?? err
        resumeReadyWaiters(error: err)
        resumeDrainWaiters()
        resumeOutboundIdleWaiters()
        await cleanup(normal: false, reusable: false)
    }

    private func settleAfterOutboundDrain() async -> RealtimeTranscriptResult {
        if sendFailed {
            let reason = lastError ?? "sendFailed"
            let salvaged = ledger.settleAtDeadline(reason: reason)
            if case .usable(let text, _) = salvaged {
                return .usable(text: text, completeness: .partial)
            }
            return .failed(reason)
        }
        if let immediate = ledger.settleIfReady() {
            return immediate
        }
        await waitForDrainOrDeadline()
        return ledger.settleAtDeadline(reason: lastError ?? "drainTimeout")
    }

    private func bindReusableSession(_ pooled: ReusableRealtimeSession) async throws {
        guard phase != .closed else {
            await pooled.close(normal: false)
            return
        }
        guard let attached = await pooled.attachTurn() else {
            await pooled.close(normal: true)
            guard phase != .closed else { return }
            reusedConnection = false
            try await startColdSession()
            return
        }
        guard phase != .closed else {
            _ = await pooled.detachTurn(turnID: attached.turnID, reusable: false)
            await pooled.close(normal: false)
            return
        }
        reusableSession = pooled
        activeTurnID = attached.turnID
        receiveTask = Task { await self.consumeReusableEvents(attached.events) }
        await markSessionReady()
    }

    private func startColdSession() async throws {
        guard !config.apiKey.isEmpty else {
            throw TransportError.missingAPIKey
        }
        let endpoints = try LarkyEndpointResolver.resolve(config.baseURL)
        let headers = ["api-key": config.apiKey]
        let wsSession: any RealtimeWebSocketSession
        do {
            wsSession = try await transport.connect(
                url: endpoints.realtimeWebSocketURL,
                headers: headers,
                timeoutSeconds: config.handshakeTimeoutSeconds
            )
        } catch {
            if let diag = await transport.diagnoseHTTP(
                url: endpoints.diagnosticHTTPURL,
                headers: headers,
                timeoutSeconds: 3.0
            ) {
                let parsed = MaiRealtimeProtocol.extractGatewayError(from: diag.body)
                throw TransportError.handshakeRejected(
                    statusCode: diag.statusCode,
                    errorCode: parsed.code,
                    message: parsed.message
                )
            }
            throw error
        }
        guard phase != .closed else {
            wsSession.close(normal: false)
            return
        }
        directSession = wsSession
        do {
            try await wsSession.sendText(MaiRealtimeProtocol.sessionUpdateJSON(language: config.language))
        } catch {
            wsSession.close(normal: false)
            directSession = nil
            throw error
        }
        guard phase != .closed else {
            wsSession.close(normal: false)
            directSession = nil
            return
        }
        receiveTask = Task { await self.receiveLoop(session: wsSession) }
    }

    func markSessionReady() async {
        guard phase == .connecting else { return }
        phase = .flushing
        connectMs = max(0, Int(Date().timeIntervalSince(startRequestedAt) * 1_000.0))
        await drainOutboundQueue()
        if phase == .flushing {
            phase = .streaming
        }
        resumeReadyWaiters(error: nil)
    }

    private func drainOutboundQueue() async {
        guard !isDrainingOutbound else { return }
        isDrainingOutbound = true
        defer {
            isDrainingOutbound = false
            resumeOutboundIdleWaiters()
        }
        while !outboundQueue.isEmpty, phase != .closed {
            let command = outboundQueue.removeFirst()
            switch command {
            case .append(let data):
                let ok = await sendRaw(MaiRealtimeProtocol.appendAudioJSON(pcmData: data))
                if ok {
                    ledger.recordAppended(byteCount: data.count)
                }
            case .commitSegment:
                await sendCommitIfNeeded()
            case .finish:
                if ledger.hasUncommittedAudio {
                    let silence = Data(count: Self.finishTrailingSilenceBytes)
                    let ok = await sendRaw(MaiRealtimeProtocol.appendAudioJSON(pcmData: silence))
                    if ok {
                        ledger.recordAppended(byteCount: silence.count)
                    }
                }
                await sendCommitIfNeeded()
            }
        }
    }

    private func sendCommitIfNeeded() async {
        guard ledger.hasUncommittedAudio else { return }
        let ticket = ledger.registerCommit()
        let ok = await sendRaw(MaiRealtimeProtocol.commitJSON(eventID: ticket.clientEventID))
        if !ok {
            ledger.markCommitSendFailed(ticketID: ticket.id, code: lastError ?? "sendFailed")
            resumeDrainWaiters()
        }
    }

    private func sendRaw(_ text: String) async -> Bool {
        do {
            if let reusableSession {
                try await reusableSession.sendText(text)
                return true
            }
            if let directSession {
                try await directSession.sendText(text)
                return true
            }
            return false
        } catch {
            sendFailed = true
            handleTransportFailure(error)
            return false
        }
    }

    func resumeReadyWaiters(error: Error?) {
        let waiters = readyWaiters
        readyWaiters.removeAll()
        for waiter in waiters {
            if let error { waiter.resume(throwing: error) } else { waiter.resume() }
        }
    }

    func resumeDrainWaiters() {
        let waiters = drainWaiters
        drainWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    func resumeOutboundIdleWaiters() {
        let waiters = outboundIdleWaiters
        outboundIdleWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    private func cleanup(normal: Bool, reusable: Bool) async {
        phase = .closed
        receiveTask?.cancel()
        receiveTask = nil
        if let directSession {
            directSession.close(normal: normal)
            self.directSession = nil
        }
        if let pooled = reusableSession, let turnID = activeTurnID {
            reusableSession = nil
            activeTurnID = nil
            let keep = await pooled.detachTurn(turnID: turnID, reusable: reusable)
            if keep, let warmPool {
                await warmPool.returnReusableSession(pooled, for: config)
            } else {
                await pooled.close(normal: normal)
            }
        }
    }
}
