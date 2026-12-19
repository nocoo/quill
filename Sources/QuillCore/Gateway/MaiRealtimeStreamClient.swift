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
        drainMaxMs: Int = 2_000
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
    public static let maxPrebufferFrames = 256

    private let transport: any RealtimeWebSocketTransport
    private let config: MaiRealtimeConfig
    private let onPreview: @Sendable (RealtimeTranscriptPreview) -> Void

    private var session: (any RealtimeWebSocketSession)?
    private var prewarmedSession: (any RealtimeWebSocketSession)?
    private let warmPool: LarkyWarmConnectionPool?
    private var receiveTask: Task<Void, Never>?
    private var ledger = RealtimeCommitLedger()
    private var prebuffer: [Data] = []
    private var sessionReady = false
    private var aborted = false
    private var lastError: String?
    private var readyWaiters: [CheckedContinuation<Void, Error>] = []
    private var drainWaiters: [CheckedContinuation<Void, Never>] = []

    public init(
        config: MaiRealtimeConfig,
        transport: any RealtimeWebSocketTransport,
        prewarmedSession: (any RealtimeWebSocketSession)? = nil,
        warmPool: LarkyWarmConnectionPool? = nil,
        onPreview: @escaping @Sendable (RealtimeTranscriptPreview) -> Void = { _ in }
    ) {
        self.config = config
        self.transport = transport
        self.prewarmedSession = prewarmedSession
        self.warmPool = warmPool
        self.onPreview = onPreview
    }

    public func start() async throws {
        var readyWarm = prewarmedSession
        prewarmedSession = nil
        if readyWarm == nil, let warmPool {
            readyWarm = await warmPool.takeReadySession(for: config)
        }
        if let warm = readyWarm {
            if aborted {
                warm.close(normal: false)
                return
            }
            session = warm
            sessionReady = true
            await flushPrebuffer()
            receiveTask = Task { await self.receiveLoop(session: warm) }
            return
        }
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
        session = wsSession
        try await wsSession.sendText(MaiRealtimeProtocol.sessionUpdateJSON(language: config.language))
        receiveTask = Task { await self.receiveLoop(session: wsSession) }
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
        try? await session?.sendText(MaiRealtimeProtocol.commitJSON(eventID: ticket.clientEventID))
    }

    public func finish() async -> RealtimeTranscriptResult {
        guard !aborted else { return .failed("cancelled") }
        if !sessionReady {
            do {
                try await waitForSessionReady()
            } catch {
                await cleanup(normal: false)
                return .failed(lastError ?? "\(error)")
            }
        }
        await flushPrebuffer()
        if ledger.hasUncommittedAudio {
            let ticket = ledger.registerCommit()
            try? await session?.sendText(MaiRealtimeProtocol.commitJSON(eventID: ticket.clientEventID))
        }
        if let immediate = ledger.settleIfReady() {
            await cleanup(normal: true)
            return immediate
        }
        await waitForDrainOrDeadline()
        let result = ledger.settleAtDeadline(reason: lastError ?? "drainTimeout")
        await cleanup(normal: true)
        return result
    }

    public func abort() async {
        aborted = true
        prebuffer.removeAll()
        resumeReadyWaiters(error: TransportError.connectionClosed("cancelled"))
        resumeDrainWaiters()
        await cleanup(normal: false)
    }

    private func sendAppend(_ data: Data) async {
        guard let session else { return }
        ledger.recordAppended(byteCount: data.count)
        try? await session.sendText(MaiRealtimeProtocol.appendAudioJSON(pcmData: data))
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
                if !aborted {
                    lastError = "\(error)"
                }
                resumeReadyWaiters(error: error)
                resumeDrainWaiters()
                return
            }
        }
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

    private func handleServerError(json: [String: Any], serverEventID: String?) {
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

    private func handleTranscriptionEvent(type: String, json: [String: Any]) {
        guard let itemID = json["item_id"] as? String else { return }
        if type.hasSuffix(".input_audio_transcription.delta") {
            let delta = (json["delta"] as? String) ?? (json["transcript"] as? String) ?? ""
            ledger.recordDelta(itemID: itemID, text: delta)
            onPreview(ledger.livePreview())
        } else if type.hasSuffix(".input_audio_transcription.intermediate") {
            let text = (json["intermediate"] as? String)
                ?? (json["delta"] as? String)
                ?? (json["transcript"] as? String)
                ?? ""
            ledger.recordIntermediate(itemID: itemID, text: text)
            onPreview(ledger.livePreview())
        } else if type.hasSuffix(".input_audio_transcription.completed") {
            let transcript = (json["transcript"] as? String) ?? ""
            ledger.recordCompleted(itemID: itemID, transcript: transcript)
            onPreview(ledger.livePreview())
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
            if let error {
                waiter.resume(throwing: error)
            } else {
                waiter.resume()
            }
        }
    }

    private func resumeDrainWaiters() {
        let waiters = drainWaiters
        drainWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    private func cleanup(normal: Bool) async {
        receiveTask?.cancel()
        receiveTask = nil
        session?.close(normal: normal)
        session = nil
    }
}
