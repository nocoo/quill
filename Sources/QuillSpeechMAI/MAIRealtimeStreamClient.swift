import Foundation
import QuillCore

public enum MAIRealtimeProtocol {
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

    public static func classifyHandshakeMessage(_ text: String) -> WarmHandshakeSignal {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else {
            return .ignore
        }
        if type == "session.updated" {
            return .ready
        }
        if type == "error" {
            let errObj = (json["error"] as? [String: Any]) ?? [:]
            let code = errObj["code"] as? String
            let failure = MAIFailureClassifier.classifyServerErrorCode(code, stage: .handshake)
            return .failed(failure.reason)
        }
        return .ignore
    }

    private static func serializeJSON(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let text = String(bytes: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }
}

public actor MAIRealtimeStreamClient: RealtimeDictationClient {
    public static let maxOutboundBytes = 640_000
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

    let engine: MAISpeechEngine
    let request: SpeechRealtimeRequest
    let transport: any RealtimeWebSocketTransport
    let warmPool: SpeechWarmConnectionPool?
    let diagnostics: (any SpeechDiagnosticsSink)?
    let sessionToken: UInt64?
    let onPreview: @Sendable (RealtimeTranscriptPreview) -> Void
    let onMetrics: (@Sendable (RealtimeLatencyMetrics) -> Void)?

    var phase: StreamPhase = .connecting
    var warmLease: WarmSessionLease?
    var reusableSession: SpeechReusableSession?
    var directSession: (any RealtimeWebSocketSession)?
    var resolvedEndpoints: MAIResolvedEndpoints?
    var receiveTask: Task<Void, Never>?
    var ledger = MAIRealtimeCommitLedger()
    var outboundQueue: [OutboundCommand] = []
    var outboundQueuedBytes = 0
    var didOverflowBuffer = false
    var isDrainingOutbound = false
    var outboundIdleWaiters: [CheckedContinuation<Void, Never>] = []
    var readyWaiters: [CheckedContinuation<Void, Error>] = []
    var drainWaiters: [CheckedContinuation<Void, Never>] = []
    var sendFailed = false
    var reusedConnection = false
    var startRequestedAt = Date()
    var connectMs = 0
    var firstTextMs: Int?
    var lastFailure: SpeechFailure?
    var handshakeFailure: SpeechFailure?

    public init(engine: MAISpeechEngine = MAISpeechEngine(), context: SpeechRealtimeClientContext) {
        self.engine = engine
        self.request = context.request
        self.transport = context.transport
        self.warmPool = context.warmPool
        self.diagnostics = context.diagnostics
        self.sessionToken = context.sessionToken
        self.onPreview = context.onPreview
        self.onMetrics = context.onMetrics
    }

    public func start() async throws {
        startRequestedAt = Date()
        diagnostics?.record(SpeechDiagnosticEvent(
            sessionToken: sessionToken,
            provider: MAISpeechEngine.providerID,
            stage: .connect,
            severity: .info,
            kind: .connectStarted
        ))
        if let warmPool,
           let acquired = await warmPool.acquireTurn(
            engine: engine,
            request: request,
            sessionToken: sessionToken
           ) {
            guard phase != .closed else {
                await warmPool.releaseAbortedLease(acquired.lease)
                return
            }
            reusedConnection = true
            warmLease = acquired.lease
            reusableSession = acquired.session
            receiveTask = Task { await self.consumeReusableEvents(acquired.events) }
            await markSessionReady()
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
        if outboundQueuedBytes + data.count > Self.maxOutboundBytes {
            markBufferOverflow()
            return
        }
        outboundQueuedBytes += data.count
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

    public func noteUpstreamBufferOverflow() async {
        markBufferOverflow()
    }

    public func finish() async -> RealtimeTranscriptResult {
        let finishStart = Date()
        if let early = await prepareForFinish() {
            return early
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
        recordFinishDiagnostic(result, latencyMs: finishMs)
        let canReturn = ledger.isCompleteSuccess
            && lastFailure == nil
            && !sendFailed
            && !didOverflowBuffer
            && phase != .closed
        await cleanup(normal: true, reusable: canReturn)
        return result
    }

    public func abort() async {
        phase = .closed
        clearOutboundQueue()
        let cancelFailure = SpeechFailure(
            provider: MAISpeechEngine.providerID,
            stage: .stream,
            kind: .cancelled,
            reason: .cancelled
        )
        handshakeFailure = handshakeFailure ?? cancelFailure
        resumeReadyWaiters(error: cancelFailure)
        resumeDrainWaiters()
        resumeOutboundIdleWaiters()
        diagnostics?.record(SpeechDiagnosticEvent(
            sessionToken: sessionToken,
            provider: MAISpeechEngine.providerID,
            stage: .stream,
            severity: .info,
            kind: .turnCancelled,
            reason: .cancelled
        ))
        await cleanup(normal: false, reusable: false)
    }
}

extension MAIRealtimeStreamClient {
    func prepareForFinish() async -> RealtimeTranscriptResult? {
        guard phase != .closed else {
            let failure = handshakeFailure ?? lastFailure ?? SpeechFailure(
                provider: MAISpeechEngine.providerID,
                stage: .finish,
                kind: .cancelled,
                reason: .cancelled
            )
            await cleanup(normal: false, reusable: false)
            return .failed(failure)
        }
        if phase == .connecting {
            do {
                try await waitForSessionReady()
            } catch {
                let classified = MAIFailureClassifier.classifyError(error, stage: .handshake)
                let failure = handshakeFailure ?? lastFailure ?? classified
                await cleanup(normal: false, reusable: false)
                return .failed(failure)
            }
        }
        guard phase != .closed else {
            let failure = handshakeFailure ?? lastFailure ?? SpeechFailure(
                provider: MAISpeechEngine.providerID,
                stage: .finish,
                kind: .cancelled,
                reason: .cancelled
            )
            await cleanup(normal: false, reusable: false)
            return .failed(failure)
        }
        return nil
    }

    func settleAfterOutboundDrain() async -> RealtimeTranscriptResult {
        let allowComplete = !didOverflowBuffer && !sendFailed
        if sendFailed {
            let failure = lastFailure ?? SpeechFailure(
                provider: MAISpeechEngine.providerID,
                stage: .stream,
                kind: .connectionInterrupted,
                reason: .socketClosed
            )
            let salvaged = ledger.settleAtDeadline(failure: failure, allowComplete: false)
            if case .usable(let text, _) = salvaged {
                return .usable(text: text, completeness: .partial)
            }
            return .failed(failure)
        }
        if let immediate = ledger.settleIfReady(allowComplete: allowComplete) {
            return immediate
        }
        await waitForDrainOrDeadline()
        let fallbackFailure = didOverflowBuffer
            ? SpeechFailure(
                provider: MAISpeechEngine.providerID,
                stage: .stream,
                kind: .connectionInterrupted,
                reason: .bufferOverflow
            )
            : lastFailure
        return ledger.settleAtDeadline(failure: fallbackFailure, allowComplete: allowComplete)
    }

    func startColdSession() async throws {
        let endpoints = try resolveColdEndpoints()
        resolvedEndpoints = endpoints
        let headers = ["api-key": request.apiKey]
        let wsSession = try await connectColdWebSocket(endpoints: endpoints, headers: headers)
        guard phase != .closed else {
            wsSession.close(normal: false)
            return
        }
        directSession = wsSession
        try await sendInitialSessionUpdate(wsSession, endpoints: endpoints, headers: headers)
        guard phase != .closed else {
            wsSession.close(normal: false)
            directSession = nil
            return
        }
        receiveTask = Task { await self.receiveLoop(session: wsSession) }
    }

    private func resolveColdEndpoints() throws -> MAIResolvedEndpoints {
        guard !request.apiKey.isEmpty else {
            let err = MAIFailureClassifier.classifyTransportError(.missingAPIKey, stage: .credentials)
            handshakeFailure = err
            diagnostics?.recordFailure(err, kind: .handshakeFailed, sessionToken: sessionToken)
            throw err
        }
        do {
            return try MAIEndpointResolver.resolve(request.baseURL)
        } catch {
            let err = MAIFailureClassifier.classifyError(error, stage: .connect)
            handshakeFailure = err
            diagnostics?.recordFailure(err, kind: .handshakeFailed, sessionToken: sessionToken)
            throw err
        }
    }

    private func connectColdWebSocket(
        endpoints: MAIResolvedEndpoints,
        headers: [String: String]
    ) async throws -> any RealtimeWebSocketSession {
        do {
            return try await transport.connect(
                url: endpoints.realtimeWebSocketURL,
                headers: headers,
                timeoutSeconds: request.handshakeTimeoutSeconds
            )
        } catch {
            let failure = await classifyHandshakeFailure(error, endpoints: endpoints, headers: headers)
            handshakeFailure = failure
            diagnostics?.recordFailure(failure, kind: .handshakeFailed, sessionToken: sessionToken)
            throw failure
        }
    }

    private func sendInitialSessionUpdate(
        _ wsSession: any RealtimeWebSocketSession,
        endpoints: MAIResolvedEndpoints,
        headers: [String: String]
    ) async throws {
        do {
            try await wsSession.sendText(MAIRealtimeProtocol.sessionUpdateJSON(language: request.language))
        } catch {
            wsSession.close(normal: false)
            directSession = nil
            let failure = await classifyHandshakeFailure(error, endpoints: endpoints, headers: headers)
            handshakeFailure = failure
            diagnostics?.recordFailure(failure, kind: .handshakeFailed, sessionToken: sessionToken)
            throw failure
        }
    }

    func markSessionReady() async {
        guard phase == .connecting else { return }
        phase = .flushing
        connectMs = max(0, Int(Date().timeIntervalSince(startRequestedAt) * 1_000.0))
        diagnostics?.record(SpeechDiagnosticEvent(
            sessionToken: sessionToken,
            provider: MAISpeechEngine.providerID,
            stage: .handshake,
            severity: .info,
            kind: .handshakeSucceeded,
            latencyMs: connectMs
        ))
        await drainOutboundQueue()
        if phase == .flushing {
            phase = .streaming
        }
        resumeReadyWaiters(error: nil)
    }

    func drainOutboundQueue() async {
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
                outboundQueuedBytes = max(0, outboundQueuedBytes - data.count)
                let ok = await sendRaw(MAIRealtimeProtocol.appendAudioJSON(pcmData: data))
                if ok { ledger.recordAppended(byteCount: data.count) }
            case .commitSegment:
                await sendCommitIfNeeded()
            case .finish:
                if ledger.hasUncommittedAudio {
                    let silence = Data(count: Self.finishTrailingSilenceBytes)
                    if await sendRaw(MAIRealtimeProtocol.appendAudioJSON(pcmData: silence)) {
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
        let ok = await sendRaw(MAIRealtimeProtocol.commitJSON(eventID: ticket.clientEventID))
        if !ok {
            ledger.markCommitSendFailed(ticketID: ticket.id, code: "sendFailed")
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
            await handleTransportFailure(error)
            return false
        }
    }

    func markBufferOverflow() {
        guard !didOverflowBuffer else { return }
        didOverflowBuffer = true
        diagnostics?.record(SpeechDiagnosticEvent(
            sessionToken: sessionToken,
            provider: MAISpeechEngine.providerID,
            stage: .stream,
            severity: .warning,
            kind: .streamBufferOverflow,
            reason: .bufferOverflow
        ))
    }

    func clearOutboundQueue() {
        outboundQueue.removeAll()
        outboundQueuedBytes = 0
    }

    func cleanup(normal: Bool, reusable: Bool) async {
        phase = .closed
        receiveTask?.cancel()
        receiveTask = nil
        if let directSession {
            directSession.close(normal: normal)
            self.directSession = nil
        }
        if let lease = warmLease, let warmPool {
            warmLease = nil
            reusableSession = nil
            if normal {
                await warmPool.returnLease(lease, reusable: reusable)
            } else {
                await warmPool.releaseAbortedLease(lease)
            }
        } else if let session = reusableSession {
            reusableSession = nil
            await session.close(normal: normal)
        }
    }
}
