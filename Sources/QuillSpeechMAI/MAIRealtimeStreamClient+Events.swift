import Foundation
import QuillCore

extension MAIRealtimeStreamClient {
    func consumeReusableEvents(_ stream: AsyncStream<ReusableSessionEvent>) async {
        for await event in stream {
            if Task.isCancelled || phase == .closed { return }
            switch event {
            case .text(let text):
                await handleServerEvent(text)
            case .failed(let error):
                await handleTransportFailure(error)
                return
            }
        }
    }

    func receiveLoop(session: any RealtimeWebSocketSession) async {
        while !Task.isCancelled && phase != .closed {
            do {
                let text = try await session.receiveText()
                await handleServerEvent(text)
            } catch {
                await handleTransportFailure(error)
                return
            }
        }
    }

    func classifyHandshakeFailure(
        _ error: Error,
        endpoints: MAIResolvedEndpoints,
        headers: [String: String]
    ) async -> SpeechFailure {
        if let existing = error as? SpeechFailure { return existing }
        if case let TransportError.handshakeRejected(status, code, _) = error {
            return MAIFailureClassifier.classifyHTTPStatus(
                status,
                errorCode: code,
                stage: .handshake,
                diagnosticProbeStatus: status
            )
        }
        if EndpointSafetyValidator.isSameTransportOrigin(
            endpoints.realtimeWebSocketURL,
            endpoints.diagnosticHTTPURL
        ), let diag = await transport.diagnoseHTTP(
            url: endpoints.diagnosticHTTPURL,
            headers: headers,
            timeoutSeconds: 3.0
        ) {
            let parsed = MAIRealtimeProtocol.extractGatewayError(from: diag.body)
            return MAIFailureClassifier.classifyHTTPStatus(
                diag.statusCode,
                errorCode: parsed.code,
                stage: .handshake,
                diagnosticProbeStatus: diag.statusCode
            )
        }
        return MAIFailureClassifier.classifyError(error, stage: .handshake)
    }

    func handleTransportFailure(_ error: Error) async {
        let wasConnecting = phase == .connecting
        let failure: SpeechFailure
        if wasConnecting, let endpoints = resolvedEndpoints {
            failure = await classifyHandshakeFailure(
                error,
                endpoints: endpoints,
                headers: ["api-key": request.apiKey]
            )
        } else {
            let stage: SpeechStage = wasConnecting ? .handshake : .stream
            failure = MAIFailureClassifier.classifyError(error, stage: stage)
        }
        if wasConnecting {
            handshakeFailure = handshakeFailure ?? failure
            phase = .closed
            clearOutboundQueue()
            diagnostics?.recordFailure(failure, kind: .handshakeFailed, sessionToken: sessionToken)
        }
        if phase != .closed || lastFailure == nil {
            lastFailure = failure
        }
        sendFailed = true
        resumeReadyWaiters(error: failure)
        resumeDrainWaiters()
    }

    func handleServerEvent(_ raw: String) async {
        guard let data = raw.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else {
            return
        }
        let serverEventID = json["event_id"] as? String
        if type == "session.updated" {
            await markSessionReady()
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

    func handleServerError(json: [String: Any], serverEventID: String?) {
        let errObj = (json["error"] as? [String: Any]) ?? [:]
        let code = (errObj["code"] as? String) ?? "unknown_error"
        let clientEventID = (errObj["event_id"] as? String) ?? (json["client_event_id"] as? String)
        let failure = MAIFailureClassifier.classifyServerErrorCode(
            code,
            stage: phase == .connecting ? .handshake : .stream
        )
        lastFailure = failure
        if let itemID = json["item_id"] as? String {
            ledger.recordItemFailed(itemID: itemID, code: code)
        } else if phase == .connecting {
            handshakeFailure = handshakeFailure ?? failure
            phase = .closed
            clearOutboundQueue()
            receiveTask?.cancel()
            receiveTask = nil
            directSession?.close(normal: false)
            directSession = nil
            diagnostics?.recordFailure(failure, kind: .handshakeFailed, sessionToken: sessionToken)
            resumeReadyWaiters(error: failure)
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

    func recordFinishDiagnostic(_ result: RealtimeTranscriptResult, latencyMs: Int) {
        switch result {
        case .usable(_, .complete):
            diagnostics?.record(SpeechDiagnosticEvent(
                sessionToken: sessionToken,
                provider: MAISpeechEngine.providerID,
                stage: .finish,
                severity: .info,
                kind: .finishSucceeded,
                latencyMs: latencyMs
            ))
        case .usable(_, .partial):
            diagnostics?.record(SpeechDiagnosticEvent(
                sessionToken: sessionToken,
                provider: MAISpeechEngine.providerID,
                stage: .finish,
                severity: .warning,
                kind: .finishPartial,
                reason: didOverflowBuffer ? .bufferOverflow : .drainTimeout,
                latencyMs: latencyMs
            ))
        case .empty:
            diagnostics?.record(SpeechDiagnosticEvent(
                sessionToken: sessionToken,
                provider: MAISpeechEngine.providerID,
                stage: .finish,
                severity: .info,
                kind: .finishEmpty,
                latencyMs: latencyMs
            ))
        case .failed(let failure):
            diagnostics?.recordFailure(
                failure,
                kind: .finishFailed,
                sessionToken: sessionToken,
                latencyMs: latencyMs
            )
        }
    }

    func waitForSessionReady() async throws {
        if let err = handshakeFailure { throw err }
        if phase != .connecting {
            if phase == .closed {
                throw lastFailure ?? SpeechFailure(
                    provider: MAISpeechEngine.providerID,
                    stage: .handshake,
                    kind: .cancelled,
                    reason: .cancelled
                )
            }
            return
        }
        let timeoutNs = UInt64(max(0.1, request.handshakeTimeoutSeconds) * 1_000_000_000)
        let timeoutFailure = SpeechFailure(
            provider: MAISpeechEngine.providerID,
            stage: .handshake,
            kind: .handshakeTimeout,
            reason: .handshakeTimeout
        )
        try await withCheckedThrowingContinuation { cont in
            readyWaiters.append(cont)
            Task {
                try? await Task.sleep(nanoseconds: timeoutNs)
                self.resumeReadyWaiters(error: timeoutFailure)
            }
        }
    }

    func waitUntilOutboundIdle() async {
        guard isDrainingOutbound else { return }
        await withCheckedContinuation { cont in
            outboundIdleWaiters.append(cont)
        }
    }

    func waitForDrainOrDeadline() async {
        if ledger.isDrainSettled || sendFailed { return }
        let timeoutNs = UInt64(max(10, request.drainMaxMs)) * 1_000_000
        await withCheckedContinuation { cont in
            drainWaiters.append(cont)
            Task {
                try? await Task.sleep(nanoseconds: timeoutNs)
                self.resumeDrainWaiters()
            }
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
}
