import Foundation
import QuillCore

public actor GoogleRealtimeStreamClient: RealtimeDictationClient {
    public static let maxOutboundBytes = 640_000

    enum OutboundCommand {
        case append(Data)
        case finish
    }

    enum GraceTimerKind: Equatable {
        case postActivityEnd
        case interimFinalization
        case silenceConfirm
    }

    enum SettlementTrigger {
        case immediate
        case frameReceived
        case postActivityEndGraceExpired
        case interimFinalizationGraceExpired
        case silenceConfirmExpired
        case drainDeadline
        case transportFailed
    }

    struct SettlementDecision {
        let result: RealtimeTranscriptResult
        let canPark: Bool
    }

    let engine: GoogleSpeechEngine
    let request: SpeechRealtimeRequest
    let transport: any RealtimeWebSocketTransport
    let warmPool: SpeechWarmConnectionPool?
    let diagnostics: (any SpeechDiagnosticsSink)?
    let sessionToken: UInt64?
    let timing: GoogleRealtimeTiming
    let onPreview: @Sendable (RealtimeTranscriptPreview) -> Void
    let onMetrics: (@Sendable (RealtimeLatencyMetrics) -> Void)?

    public internal(set) var phase: GoogleLivePhase = .connecting
    var warmLease: WarmSessionLease?
    var reusableSession: SpeechReusableSession?
    var directSession: (any RealtimeWebSocketSession)?
    var resolvedEndpoints: GoogleResolvedEndpoints?
    var receiveTask: Task<Void, Never>?

    var outboundQueue: [OutboundCommand] = []
    var outboundQueuedBytes = 0
    var pcmCoalesceBuffer = Data()
    var isDrainingOutbound = false
    var outboundIdleWaiters: [CheckedContinuation<Void, Never>] = []
    var readyWaiters: [CheckedContinuation<Void, Error>] = []

    var hasSentActivityStart = false
    var hasSentActivityEnd = false
    var receivedActivityEnd = false
    var receivedInterim = false
    var receivedFinal = false
    var receivedGenComplete = false
    var receivedGoAway = false
    var didOverflowBuffer = false
    var sendFailed = false
    var timedOut = false
    var protocolAmbiguous = false

    var confirmedBuffer = ""
    var currentInterim = ""
    var settlementContinuation: CheckedContinuation<SettlementDecision, Never>?
    var drainDeadlineTask: Task<Void, Never>?
    var graceTask: Task<Void, Never>?
    var armedGraceKind: GraceTimerKind?

    var reusedConnection = false
    var startRequestedAt = Date()
    var connectMs = 0
    var firstTextMs: Int?
    var lastFailure: SpeechFailure?
    var handshakeFailure: SpeechFailure?

    public init(
        engine: GoogleSpeechEngine = GoogleSpeechEngine(),
        context: SpeechRealtimeClientContext,
        timing: GoogleRealtimeTiming = .default
    ) {
        self.engine = engine
        self.request = context.request
        self.transport = context.transport
        self.warmPool = context.warmPool
        self.diagnostics = context.diagnostics
        self.sessionToken = context.sessionToken
        self.timing = timing
        self.onPreview = context.onPreview
        self.onMetrics = context.onMetrics
    }

    public func start() async throws {
        startRequestedAt = Date()
        diagnostics?.record(SpeechDiagnosticEvent(
            sessionToken: sessionToken,
            provider: GoogleSpeechEngine.providerID,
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
        guard !data.isEmpty else { return }
        guard phase == .connecting || phase == .ready || phase == .starting || phase == .streaming else {
            return
        }
        if outboundQueuedBytes + pcmCoalesceBuffer.count + data.count > Self.maxOutboundBytes {
            markBufferOverflow()
            return
        }
        enqueueCoalescedPCM(data)
        if !outboundQueue.isEmpty, phase == .ready || phase == .starting || phase == .streaming {
            await drainOutboundQueue()
        }
    }

    public func commitSegment() async {
        // Deliberate no-op: Google Live Manual VAD supports up to 10 min in one activity,
        // and back-to-back activityEnd/activityStart interrupts the prior turn.
    }

    public func noteUpstreamBufferOverflow() async {
        markBufferOverflow()
    }

    public func finish() async -> RealtimeTranscriptResult {
        let finishStart = Date()
        if let early = await prepareForFinish() {
            return early
        }
        flushCoalescedPCM()
        await drainOutboundQueue()
        await waitUntilOutboundIdle()

        guard phase != .closed && !sendFailed else {
            let decision = resolveClosedDuringFinish()
            await finalizeFinish(decision: decision, finishStart: finishStart)
            return decision.result
        }

        if !hasSentActivityStart {
            let canPark = !didOverflowBuffer && !sendFailed && !receivedGoAway
            let decision = SettlementDecision(result: .empty, canPark: canPark)
            await finalizeFinish(decision: decision, finishStart: finishStart)
            return decision.result
        }

        phase = .draining
        outboundQueue.append(.finish)
        await drainOutboundQueue()
        await waitUntilOutboundIdle()
        let decision = await awaitDrainingSettlement()
        await finalizeFinish(decision: decision, finishStart: finishStart)
        return decision.result
    }

    public func abort() async {
        phase = .closed
        clearOutboundQueue()
        cancelSettlementTimers()
        let cancelFailure = SpeechFailure(
            provider: GoogleSpeechEngine.providerID,
            stage: .stream,
            kind: .cancelled,
            reason: .cancelled
        )
        handshakeFailure = handshakeFailure ?? cancelFailure
        resumeReadyWaiters(error: cancelFailure)
        resumeOutboundIdleWaiters()
        completeSettlement(SettlementDecision(result: .failed(cancelFailure), canPark: false))
        diagnostics?.record(SpeechDiagnosticEvent(
            sessionToken: sessionToken,
            provider: GoogleSpeechEngine.providerID,
            stage: .stream,
            severity: .info,
            kind: .turnCancelled,
            reason: .cancelled
        ))
        await cleanup(normal: false, canPark: false)
    }
}

extension GoogleRealtimeStreamClient {
    func startColdSession() async throws {
        let endpoints = try resolveColdEndpoints()
        resolvedEndpoints = endpoints
        let headers = ["x-goog-api-key": request.apiKey]
        let ws: any RealtimeWebSocketSession
        do {
            ws = try await transport.connect(
                url: endpoints.realtimeWebSocketURL,
                headers: headers,
                timeoutSeconds: request.handshakeTimeoutSeconds
            )
        } catch {
            let failure = await classifyHandshakeFailure(error, endpoints: endpoints, headers: headers)
            failHandshakeAndClose(failure)
            throw failure
        }
        guard phase != .closed else {
            ws.close(normal: false)
            return
        }
        directSession = ws
        do {
            let setup = GoogleRealtimeProtocol.setupJSON(
                vocabulary: request.vocabulary,
                language: request.language,
                languageHints: request.languageHints
            )
            try await ws.sendText(setup)
        } catch {
            ws.close(normal: false)
            directSession = nil
            let failure = await classifyHandshakeFailure(error, endpoints: endpoints, headers: headers)
            failHandshakeAndClose(failure)
            throw failure
        }
        receiveTask = Task { await self.receiveLoop(session: ws) }
    }

    private func resolveColdEndpoints() throws -> GoogleResolvedEndpoints {
        guard !request.apiKey.isEmpty else {
            let failure = SpeechFailure(
                provider: GoogleSpeechEngine.providerID,
                stage: .credentials,
                kind: .missingCredentials,
                reason: .missingKey
            )
            failHandshakeAndClose(failure)
            throw failure
        }
        do {
            return try GoogleEndpointResolver.resolve(
                request.baseURL,
                allowLoopbackOverride: engine.allowsLoopbackOverride
            )
        } catch {
            let failure = GoogleFailureClassifier.classifyError(error, stage: .connect)
            failHandshakeAndClose(failure)
            throw failure
        }
    }

    private func prepareForFinish() async -> RealtimeTranscriptResult? {
        if phase == .connecting {
            do {
                try await waitForSessionReady()
            } catch {
                let classified = GoogleFailureClassifier.classifyError(error, stage: .handshake)
                let failure = handshakeFailure ?? lastFailure ?? classified
                await cleanup(normal: false, canPark: false)
                return .failed(failure)
            }
        }
        guard phase != .closed else {
            let failure = handshakeFailure ?? lastFailure ?? SpeechFailure(
                provider: GoogleSpeechEngine.providerID,
                stage: .finish,
                kind: .cancelled,
                reason: .cancelled
            )
            await cleanup(normal: false, canPark: false)
            return .failed(failure)
        }
        return nil
    }

    private func resolveClosedDuringFinish() -> SettlementDecision {
        let trimmed = confirmedBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return SettlementDecision(result: .usable(text: trimmed, completeness: .partial), canPark: false)
        }
        let failure = lastFailure ?? handshakeFailure ?? SpeechFailure(
            provider: GoogleSpeechEngine.providerID,
            stage: .stream,
            kind: .connectionInterrupted,
            reason: .socketClosed
        )
        return SettlementDecision(result: .failed(failure), canPark: false)
    }

    private func finalizeFinish(decision: SettlementDecision, finishStart: Date) async {
        phase = .settled
        let finishMs = max(0, Int(Date().timeIntervalSince(finishStart) * 1_000.0))
        onMetrics?(RealtimeLatencyMetrics(
            connectMs: connectMs,
            firstTextMs: firstTextMs,
            finishMs: finishMs,
            reusedConnection: reusedConnection
        ))
        recordFinishDiagnostic(decision.result, latencyMs: finishMs)
        await cleanup(normal: true, canPark: decision.canPark)
    }

    func enqueueCoalescedPCM(_ data: Data) {
        let target = timing.coalesceChunkBytes
        if pcmCoalesceBuffer.isEmpty && data.count == target {
            outboundQueuedBytes += data.count
            outboundQueue.append(.append(data))
            return
        }
        pcmCoalesceBuffer.append(data)
        while pcmCoalesceBuffer.count >= target {
            let chunk = Data(pcmCoalesceBuffer.prefix(target))
            pcmCoalesceBuffer.removeFirst(target)
            outboundQueuedBytes += chunk.count
            outboundQueue.append(.append(chunk))
        }
    }

    func flushCoalescedPCM() {
        guard !pcmCoalesceBuffer.isEmpty else { return }
        let tail = pcmCoalesceBuffer
        pcmCoalesceBuffer.removeAll(keepingCapacity: false)
        outboundQueuedBytes += tail.count
        outboundQueue.append(.append(tail))
    }

    func markSessionReady() async {
        guard phase == .connecting else { return }
        connectMs = max(0, Int(Date().timeIntervalSince(startRequestedAt) * 1_000.0))
        phase = .ready
        diagnostics?.record(SpeechDiagnosticEvent(
            sessionToken: sessionToken,
            provider: GoogleSpeechEngine.providerID,
            stage: .handshake,
            severity: .info,
            kind: .handshakeSucceeded,
            latencyMs: connectMs
        ))
        resumeReadyWaiters(error: nil)
        await drainOutboundQueue()
    }

    func drainOutboundQueue() async {
        guard !isDrainingOutbound else { return }
        isDrainingOutbound = true
        defer {
            isDrainingOutbound = false
            resumeOutboundIdleWaiters()
        }
        while !outboundQueue.isEmpty {
            if phase == .closed {
                clearOutboundQueue()
                return
            }
            let cmd = outboundQueue.removeFirst()
            switch cmd {
            case .append(let pcm):
                outboundQueuedBytes = max(0, outboundQueuedBytes - pcm.count)
                await sendAudioCommand(pcm)
            case .finish:
                await sendFinishCommand()
            }
        }
    }

    private func sendAudioCommand(_ pcm: Data) async {
        if !hasSentActivityStart {
            phase = .starting
            do {
                try await sendWireText(GoogleRealtimeProtocol.activityStartJSON())
                hasSentActivityStart = true
                if phase == .starting { phase = .streaming }
            } catch {
                await handleSendError(error)
                return
            }
        }
        do {
            try await sendWireText(GoogleRealtimeProtocol.audioChunkJSON(pcmData: pcm))
        } catch {
            await handleSendError(error)
        }
    }

    private func sendFinishCommand() async {
        guard hasSentActivityStart, !hasSentActivityEnd else { return }
        do {
            try await sendWireText(GoogleRealtimeProtocol.activityEndJSON())
            hasSentActivityEnd = true
        } catch {
            await handleSendError(error)
        }
    }

    private func sendWireText(_ text: String) async throws {
        if let reusableSession {
            try await reusableSession.sendText(text)
        } else if let directSession {
            try await directSession.sendText(text)
        } else {
            throw TransportError.connectionClosed(code: nil, reason: "missing_session")
        }
    }

    private func handleSendError(_ error: Error) async {
        sendFailed = true
        lastFailure = lastFailure ?? GoogleFailureClassifier.classifyError(error, stage: .stream)
        clearOutboundQueue()
        if phase == .draining {
            recheckSettlement(trigger: .transportFailed)
        }
    }

    func markBufferOverflow() {
        guard !didOverflowBuffer else { return }
        didOverflowBuffer = true
        diagnostics?.record(SpeechDiagnosticEvent(
            sessionToken: sessionToken,
            provider: GoogleSpeechEngine.providerID,
            stage: .stream,
            severity: .warning,
            kind: .streamBufferOverflow,
            reason: .bufferOverflow
        ))
    }

    func cleanup(normal: Bool, canPark: Bool) async {
        cancelSettlementTimers()
        receiveTask?.cancel()
        receiveTask = nil
        if let lease = warmLease {
            warmLease = nil
            reusableSession = nil
            if let warmPool {
                if normal {
                    await warmPool.returnLease(lease, reusable: canPark)
                } else {
                    await warmPool.releaseAbortedLease(lease)
                }
            }
            phase = (normal && canPark) ? .parked : .closed
        } else if let ws = directSession {
            directSession = nil
            ws.close(normal: normal)
            phase = .closed
        } else {
            phase = .closed
        }
    }
}
