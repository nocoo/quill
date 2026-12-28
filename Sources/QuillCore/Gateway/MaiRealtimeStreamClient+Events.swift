import Foundation

extension MaiRealtimeStreamClient {
    func consumeReusableEvents(_ stream: AsyncStream<ReusableRealtimeSession.SessionEvent>) async {
        for await event in stream {
            if Task.isCancelled || phase == .closed { return }
            switch event {
            case .text(let text):
                await handleServerEvent(text)
            case .failed(let error):
                handleTransportFailure(error)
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
                handleTransportFailure(error)
                return
            }
        }
    }

    func handleTransportFailure(_ error: Error) {
        if phase == .connecting {
            handshakeFailedError = handshakeFailedError ?? error
            phase = .closed
            outboundQueue.removeAll()
        }
        if phase != .closed || lastError == nil {
            lastError = "\(error)"
        }
        sendFailed = true
        resumeReadyWaiters(error: error)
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
        let message = (errObj["message"] as? String) ?? code
        lastError = "\(code): \(message)"
        if let itemID = json["item_id"] as? String {
            ledger.recordItemFailed(itemID: itemID, code: code)
        } else if phase == .connecting {
            let err = TransportError.connectionClosed(code: nil, reason: lastError ?? code)
            handshakeFailedError = handshakeFailedError ?? err
            phase = .closed
            outboundQueue.removeAll()
            receiveTask?.cancel()
            receiveTask = nil
            directSession?.close(normal: false)
            directSession = nil
            resumeReadyWaiters(error: err)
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

    func waitForSessionReady() async throws {
        if let err = handshakeFailedError { throw err }
        if phase != .connecting {
            if phase == .closed {
                throw TransportError.connectionClosed(code: nil, reason: lastError ?? "cancelled")
            }
            return
        }
        let timeoutNs = UInt64(max(0.1, config.handshakeTimeoutSeconds) * 1_000_000_000)
        try await withCheckedThrowingContinuation { cont in
            readyWaiters.append(cont)
            Task {
                try? await Task.sleep(nanoseconds: timeoutNs)
                self.resumeReadyWaiters(error: TransportError.handshakeTimeout)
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
        let timeoutNs = UInt64(max(10, config.drainMaxMs)) * 1_000_000
        await withCheckedContinuation { cont in
            drainWaiters.append(cont)
            Task {
                try? await Task.sleep(nanoseconds: timeoutNs)
                self.resumeDrainWaiters()
            }
        }
    }
}
