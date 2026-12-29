import Foundation
import QuillCore

extension GoogleRealtimeStreamClient {
    enum SettlementEvaluation {
        case settle(SettlementDecision)
        case waitGrace(ms: Int, kind: GraceTimerKind)
        case keepWaiting
    }

    func consumeReusableEvents(_ stream: AsyncStream<ReusableSessionEvent>) async {
        for await event in stream {
            if Task.isCancelled || phase == .closed || phase == .parked { return }
            switch event {
            case .text(let text):
                await handleServerText(text)
            case .failed(let error):
                await handleTransportFailure(error)
                return
            }
        }
    }

    func receiveLoop(session: any RealtimeWebSocketSession) async {
        while !Task.isCancelled && phase != .closed && phase != .parked {
            do {
                let text = try await session.receiveText()
                await handleServerText(text)
            } catch {
                await handleTransportFailure(error)
                return
            }
        }
    }

    func classifyHandshakeFailure(
        _ error: Error,
        endpoints: GoogleResolvedEndpoints,
        headers: [String: String]
    ) async -> SpeechFailure {
        if let existing = error as? SpeechFailure { return existing }
        if case let TransportError.handshakeRejected(status, code, _) = error {
            return GoogleFailureClassifier.classifyHTTPStatus(
                status,
                grpcStatus: code,
                errorReason: code,
                stage: .handshake,
                diagnosticProbeStatus: status
            )
        }
        if case let TransportError.connectionClosed(code, _) = error,
           let decisive = GoogleFailureClassifier.classifyWebSocketClose(code: code, stage: .handshake) {
            return decisive
        }
        if EndpointSafetyValidator.isSameTransportOrigin(
            endpoints.realtimeWebSocketURL,
            endpoints.diagnosticHTTPURL
        ), let diag = await transport.diagnoseHTTP(
            url: endpoints.diagnosticHTTPURL,
            headers: headers,
            timeoutSeconds: 3.0
        ) {
            let info = GoogleFailureClassifier.extractStructuredError(from: diag.body)
            return GoogleFailureClassifier.classifyHTTPStatus(
                diag.statusCode,
                grpcStatus: info.grpcStatus,
                errorReason: info.errorReason,
                stage: .handshake,
                diagnosticProbeStatus: diag.statusCode
            )
        }
        return GoogleFailureClassifier.classifyError(error, stage: .handshake)
    }

    func failHandshakeAndClose(_ failure: SpeechFailure) {
        handshakeFailure = handshakeFailure ?? failure
        lastFailure = lastFailure ?? failure
        phase = .closed
        clearOutboundQueue()
        receiveTask?.cancel()
        receiveTask = nil
        directSession?.close(normal: false)
        directSession = nil
        diagnostics?.recordFailure(failure, kind: .handshakeFailed, sessionToken: sessionToken)
        resumeReadyWaiters(error: failure)
    }

    func handleTransportFailure(_ error: Error) async {
        let wasConnecting = phase == .connecting
        let failure: SpeechFailure
        if wasConnecting, let endpoints = resolvedEndpoints {
            failure = await classifyHandshakeFailure(
                error,
                endpoints: endpoints,
                headers: ["x-goog-api-key": request.apiKey]
            )
        } else {
            failure = GoogleFailureClassifier.classifyError(error, stage: wasConnecting ? .handshake : .stream)
        }
        if wasConnecting {
            failHandshakeAndClose(failure)
            return
        }
        sendFailed = true
        lastFailure = lastFailure ?? failure
        if phase == .draining {
            recheckSettlement(trigger: .transportFailed)
        } else if phase == .ready {
            phase = .closed
            clearOutboundQueue()
        }
    }

    func handleServerText(_ raw: String) async {
        let frame = GoogleRealtimeProtocol.parseServerFrame(raw)
        if frame.isSetupComplete {
            await markSessionReady()
            return
        }
        if frame.isGoAway {
            await handleGoAwayFrame()
            return
        }
        if let err = frame.errorInfo {
            handleServerErrorFrame(err)
            return
        }
        var changed = false
        if frame.hasActivityEnd {
            receivedActivityEnd = true
            changed = true
        }
        if let interim = frame.interimText {
            receivedInterim = true
            currentInterim = interim
            emitPreview()
            changed = true
        }
        if let final = frame.finalText {
            let trimmed = final.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                receivedFinal = true
                confirmedBuffer = Self.appendTranscriptSegment(confirmedBuffer, trimmed)
                currentInterim = ""
                emitPreview()
                changed = true
            }
        }
        if frame.hasGenerationComplete {
            receivedGenComplete = true
            changed = true
        }
        if changed && phase == .draining {
            recheckSettlement(trigger: .frameReceived)
        }
    }

    private func handleGoAwayFrame() async {
        receivedGoAway = true
        diagnostics?.record(SpeechDiagnosticEvent(
            sessionToken: sessionToken,
            provider: GoogleSpeechEngine.providerID,
            stage: phase == .connecting ? .handshake : .stream,
            severity: .warning,
            kind: .goAwayReceived,
            reason: .goAway
        ))
        let goAwayFailure = SpeechFailure(
            provider: GoogleSpeechEngine.providerID,
            stage: phase == .connecting ? .handshake : .stream,
            kind: .connectionInterrupted,
            reason: .goAway
        )
        if phase == .connecting {
            failHandshakeAndClose(goAwayFailure)
            return
        }
        if phase == .ready {
            lastFailure = goAwayFailure
            phase = .closed
            clearOutboundQueue()
            await cleanup(normal: false, canPark: false)
            return
        }
        if phase == .draining {
            recheckSettlement(trigger: .frameReceived)
        }
    }

    private func handleServerErrorFrame(_ info: GoogleFailureClassifier.StructuredErrorInfo) {
        let stage: SpeechStage = phase == .connecting ? .handshake : .stream
        let failure = GoogleFailureClassifier.classifyHTTPStatus(
            400,
            grpcStatus: info.grpcStatus,
            errorReason: info.errorReason,
            stage: stage
        )
        lastFailure = failure
        if phase == .connecting {
            failHandshakeAndClose(failure)
            return
        }
        sendFailed = true
        if phase == .draining {
            recheckSettlement(trigger: .transportFailed)
        }
    }

    static func appendTranscriptSegment(_ existing: String, _ segment: String) -> String {
        guard !existing.isEmpty else { return segment }
        guard let prev = existing.unicodeScalars.last, let next = segment.unicodeScalars.first else {
            return existing + segment
        }
        if prev.isASCII && next.isASCII
            && CharacterSet.alphanumerics.contains(prev)
            && CharacterSet.alphanumerics.contains(next) {
            return existing + " " + segment
        }
        return existing + segment
    }

    func emitPreview() {
        let preview = RealtimeTranscriptPreview(confirmed: confirmedBuffer, hypothesis: currentInterim)
        if firstTextMs == nil && !preview.combined.isEmpty {
            firstTextMs = max(0, Int(Date().timeIntervalSince(startRequestedAt) * 1_000.0))
        }
        onPreview(preview)
    }

    func awaitDrainingSettlement() async -> SettlementDecision {
        switch evaluateSettlement(trigger: .immediate) {
        case .settle(let decision):
            return decision
        case .waitGrace(let ms, let kind):
            armGraceTimer(ms: ms, kind: kind)
        case .keepWaiting:
            break
        }
        armDrainDeadlineTimer()
        return await withCheckedContinuation { cont in
            settlementContinuation = cont
            recheckSettlement(trigger: .immediate)
        }
    }

    func recheckSettlement(trigger: SettlementTrigger) {
        guard settlementContinuation != nil else { return }
        switch evaluateSettlement(trigger: trigger) {
        case .settle(let decision):
            completeSettlement(decision)
        case .waitGrace(let ms, let kind):
            armGraceTimer(ms: ms, kind: kind)
        case .keepWaiting:
            break
        }
    }

    func evaluateSettlement(trigger: SettlementTrigger) -> SettlementEvaluation {
        let trimmed = confirmedBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasFinalText = !trimmed.isEmpty

        if trigger == .transportFailed || sendFailed {
            return .settle(settleInterrupted(trimmed: trimmed, hasFinalText: hasFinalText))
        }
        if trigger == .drainDeadline {
            timedOut = true
            return .settle(settleDrainDeadline(trimmed: trimmed, hasFinalText: hasFinalText))
        }
        guard receivedActivityEnd else {
            return .keepWaiting
        }
        let canReturnComplete = !didOverflowBuffer && !sendFailed && !timedOut && !protocolAmbiguous
        let canPark = canReturnComplete && !receivedGoAway
        return evaluatePostActivityEnd(
            trigger: trigger,
            trimmed: trimmed,
            canReturnComplete: canReturnComplete,
            canPark: canPark
        )
    }

    private func evaluatePostActivityEnd(
        trigger: SettlementTrigger,
        trimmed: String,
        canReturnComplete: Bool,
        canPark: Bool
    ) -> SettlementEvaluation {
        if receivedFinal && receivedGenComplete {
            let result: RealtimeTranscriptResult = trimmed.isEmpty
                ? .empty
                : .usable(text: trimmed, completeness: canReturnComplete ? .complete : .partial)
            return .settle(SettlementDecision(result: result, canPark: canPark))
        }
        if receivedFinal {
            if trigger == .postActivityEndGraceExpired {
                protocolAmbiguous = true
                let result: RealtimeTranscriptResult = trimmed.isEmpty
                    ? .empty
                    : .usable(text: trimmed, completeness: .partial)
                return .settle(SettlementDecision(result: result, canPark: false))
            }
            return .waitGrace(ms: timing.postActivityEndGraceMs, kind: .postActivityEnd)
        }
        if receivedInterim {
            if trigger == .postActivityEndGraceExpired {
                return .settle(SettlementDecision(result: .failed(drainTimeoutFailure()), canPark: false))
            }
            return .waitGrace(ms: timing.postActivityEndGraceMs, kind: .postActivityEnd)
        }
        if receivedGenComplete {
            return .settle(SettlementDecision(result: .empty, canPark: canPark))
        }
        if trigger == .silenceConfirmExpired {
            return .settle(SettlementDecision(result: .empty, canPark: false))
        }
        return .waitGrace(ms: timing.silenceConfirmGraceMs, kind: .silenceConfirm)
    }

    private func settleInterrupted(trimmed: String, hasFinalText: Bool) -> SettlementDecision {
        if hasFinalText {
            return SettlementDecision(result: .usable(text: trimmed, completeness: .partial), canPark: false)
        }
        let failure = lastFailure ?? SpeechFailure(
            provider: GoogleSpeechEngine.providerID,
            stage: .stream,
            kind: .connectionInterrupted,
            reason: .socketClosed
        )
        return SettlementDecision(result: .failed(failure), canPark: false)
    }

    private func settleDrainDeadline(trimmed: String, hasFinalText: Bool) -> SettlementDecision {
        if hasFinalText {
            return SettlementDecision(result: .usable(text: trimmed, completeness: .partial), canPark: false)
        }
        if receivedInterim || !receivedActivityEnd {
            return SettlementDecision(result: .failed(drainTimeoutFailure()), canPark: false)
        }
        return SettlementDecision(result: .empty, canPark: false)
    }

    private func drainTimeoutFailure() -> SpeechFailure {
        SpeechFailure(
            provider: GoogleSpeechEngine.providerID,
            stage: .finish,
            kind: .requestTimeout,
            reason: .drainTimeout
        )
    }

    private func armDrainDeadlineTimer() {
        guard drainDeadlineTask == nil else { return }
        let drainNs = UInt64(max(20, request.drainMaxMs)) * 1_000_000
        drainDeadlineTask = Task {
            try? await Task.sleep(nanoseconds: drainNs)
            guard !Task.isCancelled else { return }
            self.recheckSettlement(trigger: .drainDeadline)
        }
    }

    private func armGraceTimer(ms: Int, kind: GraceTimerKind) {
        if armedGraceKind == kind, graceTask != nil { return }
        graceTask?.cancel()
        armedGraceKind = kind
        let graceNs = UInt64(max(1, ms)) * 1_000_000
        graceTask = Task {
            try? await Task.sleep(nanoseconds: graceNs)
            guard !Task.isCancelled else { return }
            let trigger: SettlementTrigger = kind == .postActivityEnd
                ? .postActivityEndGraceExpired
                : .silenceConfirmExpired
            self.recheckSettlement(trigger: trigger)
        }
    }

    func completeSettlement(_ decision: SettlementDecision) {
        cancelSettlementTimers()
        guard let cont = settlementContinuation else { return }
        settlementContinuation = nil
        cont.resume(returning: decision)
    }

    func cancelSettlementTimers() {
        drainDeadlineTask?.cancel()
        drainDeadlineTask = nil
        graceTask?.cancel()
        graceTask = nil
        armedGraceKind = nil
    }

    func waitForSessionReady() async throws {
        if let err = handshakeFailure { throw err }
        if phase != .connecting {
            if phase == .closed {
                throw lastFailure ?? SpeechFailure(
                    provider: GoogleSpeechEngine.providerID,
                    stage: .handshake,
                    kind: .cancelled,
                    reason: .cancelled
                )
            }
            return
        }
        let timeoutNs = UInt64(max(0.05, request.handshakeTimeoutSeconds) * 1_000_000_000)
        let timeoutFailure = SpeechFailure(
            provider: GoogleSpeechEngine.providerID,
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

    func clearOutboundQueue() {
        outboundQueue.removeAll()
        outboundQueuedBytes = 0
    }

    func resumeReadyWaiters(error: Error?) {
        let waiters = readyWaiters
        readyWaiters.removeAll()
        for cont in waiters {
            if let error {
                cont.resume(throwing: error)
            } else {
                cont.resume()
            }
        }
    }

    func resumeOutboundIdleWaiters() {
        let waiters = outboundIdleWaiters
        outboundIdleWaiters.removeAll()
        for cont in waiters {
            cont.resume()
        }
    }

    func recordFinishDiagnostic(_ result: RealtimeTranscriptResult, latencyMs: Int) {
        switch result {
        case .usable(_, .complete):
            diagnostics?.record(SpeechDiagnosticEvent(
                sessionToken: sessionToken,
                provider: GoogleSpeechEngine.providerID,
                stage: .finish,
                severity: .info,
                kind: .finishSucceeded,
                latencyMs: latencyMs
            ))
        case .usable(_, .partial):
            let reason: SpeechDiagnosticReason = if didOverflowBuffer {
                .bufferOverflow
            } else if protocolAmbiguous {
                .protocolAmbiguity
            } else if timedOut {
                .drainTimeout
            } else {
                .socketClosed
            }
            diagnostics?.record(SpeechDiagnosticEvent(
                sessionToken: sessionToken,
                provider: GoogleSpeechEngine.providerID,
                stage: .finish,
                severity: .warning,
                kind: .finishPartial,
                reason: reason,
                latencyMs: latencyMs
            ))
        case .empty:
            diagnostics?.record(SpeechDiagnosticEvent(
                sessionToken: sessionToken,
                provider: GoogleSpeechEngine.providerID,
                stage: .finish,
                severity: .info,
                kind: .finishEmpty,
                latencyMs: latencyMs
            ))
        case .failed(let failure):
            diagnostics?.recordFailure(failure, kind: .finishFailed, sessionToken: sessionToken, latencyMs: latencyMs)
        }
    }
}
