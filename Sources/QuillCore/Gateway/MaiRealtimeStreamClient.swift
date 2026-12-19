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
        drainMaxMs: Int = 2_500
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
        serializeJSON([
            "type": "input_audio_buffer.append",
            "audio": pcmData.base64EncodedString()
        ])
    }

    public static func commitJSON(eventID: String) -> String {
        serializeJSON([
            "type": "input_audio_buffer.commit",
            "event_id": eventID
        ])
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

    private let transport: any RealtimeWebSocketTransport
    private let config: MaiRealtimeConfig
    private let warmPool: LarkyWarmConnectionPool?
    private let onPreview: @Sendable (RealtimeTranscriptPreview) -> Void
    private let onMetrics: (@Sendable (RealtimeLatencyMetrics) -> Void)?

    private var reusableSession: ReusableRealtimeSession?
    private var activeTurnID: UInt64?
    private var directSession: (any RealtimeWebSocketSession)?
    private var prewarmedSession: (any RealtimeWebSocketSession)?
    private var receiveTask: Task<Void, Never>?
    private var ledger = RealtimeCommitLedger()
    private var prebuffer: [Data] = []
    private var sessionReady = false
    private var aborted = false
    private var reusedConnection = false
    private var startRequestedAt = Date()
    private var connectMs = 0
    private var firstTextMs: Int?
    private var lastError: String?
    private var readyWaiters: [CheckedContinuation<Void, Error>] = []
    private var drainWaiters: [CheckedContinuation<Void, Never>] = []

    public init(
        config: MaiRealtimeConfig,
        transport: any RealtimeWebSocketTransport,
        prewarmedSession: (any RealtimeWebSocketSession)? = nil,
        warmPool: LarkyWarmConnectionPool? = nil,
        onPreview: @escaping @Sendable (RealtimeTranscriptPreview) -> Void = { _ in },
        onMetrics: (@Sendable (RealtimeLatencyMetrics) -> Void)? = nil
    ) {
        self.config = config
        self.transport = transport
        self.prewarmedSession = prewarmedSession
        self.warmPool = warmPool
        self.onMetrics = onMetrics
        self.onPreview = onPreview
    }

    public func start() async throws {
        startRequestedAt = Date()
        if let warmPool, let pooled = await warmPool.acquireSession(for: config) {
            reusedConnection = true
            try await bindReusableSession(pooled)
            return
        }
        if let warm = prewarmedSession {
            prewarmedSession = nil
            reusedConnection = true
            let wrapped = ReusableRealtimeSession(
                baseURL: config.baseURL,
                apiKey: config.apiKey,
                language: config.language,
                session: warm,
                alreadyReady: true
            )
            try await bindReusableSession(wrapped)
            return
        }
        try await startColdSession()
    }

    public func appendPCM(_ data: Data) async {
        guard !aborted, !data.isEmpty else { return }
        if !sessionReady {
            if prebuffer.count < Self.maxPrebufferFrames {
                prebuffer.append(data)
            }
            return
        }
        await sendAppend(data)
    }

    public func commitSegment() async {
        guard !aborted, sessionReady, ledger.hasUncommittedAudio else { return }
        let ticket = ledger.registerCommit()
        await sendRaw(MaiRealtimeProtocol.commitJSON(eventID: ticket.clientEventID))
    }

    public func finish() async -> RealtimeTranscriptResult {
        let finishStart = Date()
        guard !aborted else { return .failed("cancelled") }
        if !sessionReady {
            do {
                try await waitForSessionReady()
            } catch {
                await cleanup(normal: false, reusable: false)
                return .failed(lastError ?? "\(error)")
            }
        }
        await flushPrebuffer()
        if ledger.hasUncommittedAudio {
            let ticket = ledger.registerCommit()
            await sendRaw(MaiRealtimeProtocol.commitJSON(eventID: ticket.clientEventID))
        }
        let result: RealtimeTranscriptResult
        if let immediate = ledger.settleIfReady() {
            result = immediate
        } else {
            await waitForDrainOrDeadline()
            result = ledger.settleAtDeadline(reason: lastError ?? "drainTimeout")
        }
        let finishMs = max(0, Int(Date().timeIntervalSince(finishStart) * 1_000.0))
        onMetrics?(RealtimeLatencyMetrics(
            connectMs: connectMs,
            firstTextMs: firstTextMs,
            finishMs: finishMs,
            reusedConnection: reusedConnection
        ))
        let canReturn = ledger.isCompleteSuccess && lastError == nil && !aborted
        await cleanup(normal: true, reusable: canReturn)
        return result
    }

    public func abort() async {
        aborted = true
        prebuffer.removeAll()
        resumeReadyWaiters(error: TransportError.connectionClosed("cancelled"))
        resumeDrainWaiters()
        await cleanup(normal: false, reusable: false)
    }

    private func bindReusableSession(_ pooled: ReusableRealtimeSession) async throws {
        if aborted {
            await pooled.close(normal: false)
            return
        }
        guard let turnID = await pooled.attachTurn(
            onText: { [weak self] text in
                Task { await self?.handleServerEvent(text) }
            },
            onFailure: { [weak self] error in
                Task { await self?.handleTransportFailure(error) }
            }
        ) else {
            await pooled.close(normal: true)
            try await startColdSession()
            return
        }
        reusableSession = pooled
        activeTurnID = turnID
        sessionReady = true
        connectMs = max(0, Int(Date().timeIntervalSince(startRequestedAt) * 1_000.0))
        await flushPrebuffer()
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
        if aborted {
            wsSession.close(normal: false)
            return
        }
        directSession = wsSession
        try await wsSession.sendText(MaiRealtimeProtocol.sessionUpdateJSON(language: config.language))
        receiveTask = Task { await self.receiveLoop(session: wsSession) }
    }

    private func sendAppend(_ data: Data) async {
        ledger.recordAppended(byteCount: data.count)
        await sendRaw(MaiRealtimeProtocol.appendAudioJSON(pcmData: data))
    }

    private func sendRaw(_ text: String) async {
        if let reusableSession {
            try? await reusableSession.sendText(text)
        } else if let directSession {
            try? await directSession.sendText(text)
        }
    }

    private func flushPrebuffer() async {
        let queued = prebuffer
        prebuffer.removeAll()
        for chunk in queued {
            await sendAppend(chunk)
        }
    }

    private func receiveLoop(session: any RealtimeWebSocketSession) async {
        while !Task.isCancelled && !aborted {
            do {
                let text = try await session.receiveText()
                await handleServerEvent(text)
            } catch {
                handleTransportFailure(error)
                return
            }
        }
    }

    private func handleTransportFailure(_ error: Error) {
        if !aborted {
            lastError = "\(error)"
        }
        resumeReadyWaiters(error: error)
        resumeDrainWaiters()
    }

    private func handleServerEvent(_ raw: String) async {
        guard let data = raw.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else {
            return
        }
        let serverEventID = json["event_id"] as? String
        if type == "session.updated" {
            sessionReady = true
            connectMs = max(0, Int(Date().timeIntervalSince(startRequestedAt) * 1_000.0))
            await flushPrebuffer()
            resumeReadyWaiters(error: nil)
            return
        }
        if type == "input_audio_buffer.committed" {
            if let itemID = json["item_id"] as? String {
                ledger.recordCommitted(serverEventID: serverEventID, itemID: itemID)
            }
            return
        }
        if type == "error" {
            handleServerError(json: json, serverEventID: serverEventID)
            return
        }
        handleTranscriptionEvent(type: type, json: json)
        if ledger.isDrainSettled {
            resumeDrainWaiters()
        }
    }

    private func waitForSessionReady() async throws {
        if sessionReady { return }
        let timeoutNs = UInt64(max(0.1, config.handshakeTimeoutSeconds) * 1_000_000_000)
        try await withCheckedThrowingContinuation { cont in
            readyWaiters.append(cont)
            Task {
                try? await Task.sleep(nanoseconds: timeoutNs)
                self.resumeReadyWaiters(error: TransportError.handshakeTimeout)
            }
        }
    }

    private func waitForDrainOrDeadline() async {
        if ledger.isDrainSettled { return }
        let timeoutNs = UInt64(max(10, config.drainMaxMs)) * 1_000_000
        await withCheckedContinuation { cont in
            drainWaiters.append(cont)
            Task {
                try? await Task.sleep(nanoseconds: timeoutNs)
                self.resumeDrainWaiters()
            }
        }
    }

    private func resumeReadyWaiters(error: Error?) {
        let waiters = readyWaiters
        readyWaiters.removeAll()
        for waiter in waiters {
            if let error { waiter.resume(throwing: error) } else { waiter.resume() }
        }
    }

    private func resumeDrainWaiters() {
        let waiters = drainWaiters
        drainWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    private func cleanup(normal: Bool, reusable: Bool) async {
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

private extension MaiRealtimeStreamClient {
    func handleServerError(json: [String: Any], serverEventID: String?) {
        let errObj = (json["error"] as? [String: Any]) ?? [:]
        let code = (errObj["code"] as? String) ?? "unknown_error"
        let clientEventID = (errObj["event_id"] as? String) ?? (json["client_event_id"] as? String)
        let message = (errObj["message"] as? String) ?? code
        lastError = "\(code): \(message)"
        if let itemID = json["item_id"] as? String {
            ledger.recordItemFailed(itemID: itemID, code: code)
        } else if !sessionReady {
            resumeReadyWaiters(error: TransportError.connectionClosed(lastError ?? code))
        } else {
            ledger.recordError(serverEventID: serverEventID, clientEventID: clientEventID, code: code)
        }
        if ledger.isDrainSettled {
            resumeDrainWaiters()
        }
    }

    func handleTranscriptionEvent(type: String, json: [String: Any]) {
        guard let itemID = json["item_id"] as? String else { return }
        if type.hasSuffix(".input_audio_transcription.delta") {
            let delta = (json["delta"] as? String) ?? (json["transcript"] as? String) ?? ""
            ledger.recordDelta(itemID: itemID, text: delta)
            emitPreview()
        } else if type.hasSuffix(".input_audio_transcription.intermediate") {
            let text = (json["intermediate"] as? String)
                ?? (json["delta"] as? String)
                ?? (json["transcript"] as? String)
                ?? ""
            ledger.recordIntermediate(itemID: itemID, text: text)
            emitPreview()
        } else if type.hasSuffix(".input_audio_transcription.completed") {
            let transcript = (json["transcript"] as? String) ?? ""
            ledger.recordCompleted(itemID: itemID, transcript: transcript)
            emitPreview()
        }
    }

    func emitPreview() {
        let preview = ledger.livePreview()
        if firstTextMs == nil && !preview.combined.isEmpty {
            firstTextMs = max(0, Int(Date().timeIntervalSince(startRequestedAt) * 1_000.0))
        }
        onPreview(preview)
    }
}
