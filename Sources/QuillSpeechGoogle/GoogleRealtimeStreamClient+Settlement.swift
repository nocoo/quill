import Foundation
import QuillCore

extension GoogleRealtimeStreamClient {
    enum SettlementEvaluation {
        case settle(SettlementDecision)
        case waitGrace(ms: Int, kind: GraceTimerKind)
        case keepWaiting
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
            if trigger == .interimFinalizationGraceExpired {
                timedOut = true
                return .settle(salvageInterimOrFail())
            }
            let waitMs = min(timing.interimFinalizationGraceMs, max(1, request.drainMaxMs))
            return .waitGrace(ms: waitMs, kind: .interimFinalization)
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
        if receivedInterim {
            return salvageInterimOrFail()
        }
        if !receivedActivityEnd {
            return SettlementDecision(result: .failed(drainTimeoutFailure()), canPark: false)
        }
        return SettlementDecision(result: .empty, canPark: false)
    }

    private func salvageInterimOrFail() -> SettlementDecision {
        let salvaged = TextNormalizer.cleanRealtimeOutput(currentInterim)
        if !salvaged.isEmpty {
            return SettlementDecision(result: .usable(text: salvaged, completeness: .partial), canPark: false)
        }
        return SettlementDecision(result: .failed(drainTimeoutFailure()), canPark: false)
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
            let trigger: SettlementTrigger = switch kind {
            case .postActivityEnd: .postActivityEndGraceExpired
            case .interimFinalization: .interimFinalizationGraceExpired
            case .silenceConfirm: .silenceConfirmExpired
            }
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
}
