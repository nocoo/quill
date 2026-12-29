import Foundation

extension DictationSessionCoordinator {
    func handleRealtimeResult(
        _ result: RealtimeTranscriptResult,
        proposedTerms: [String] = [],
        needsFastPass: Bool = true,
        token: UInt64? = nil,
        historyTrace: SessionHistoryTrace? = nil
    ) async -> InsertionOutcome {
        let resolvedToken = token ?? realtimeSessionToken
        let fallbackMode = activeEngineMode ?? configProvider().engineMode
        switch result {
        case .usable(let rawText, let completeness):
            return await finishUsableRealtimeResult(
                UsableRealtimePayload(
                    rawText: rawText,
                    partialWarning: completeness == .partial,
                    proposedTerms: proposedTerms,
                    needsFastPass: needsFastPass,
                    resolvedToken: resolvedToken,
                    fallbackMode: fallbackMode,
                    historyTrace: historyTrace
                )
            )
        case .empty:
            _ = takeSessionAudio(forToken: resolvedToken)
            resetActiveSessionState()
            _ = islandVM.showFeedback(message: "未检测到清晰语句", tone: .info, geometry: geometryProvider())
            return .deniedNoWrite(.cancelled)
        case .failed(let failure):
            return handleFailedRealtimeResult(
                failure,
                resolvedToken: resolvedToken,
                fallbackMode: fallbackMode
            )
        }
    }

    private func handleFailedRealtimeResult(
        _ failure: SpeechFailure,
        resolvedToken: UInt64,
        fallbackMode: EngineMode
    ) -> InsertionOutcome {
        recordSessionFailure(failure, forToken: resolvedToken)
        let alert = arbitrateSessionWarning(forToken: resolvedToken, allowMinorFailures: true)
            ?? presentSpeechFailure(failure, token: resolvedToken)
        let audioData = takeSessionAudio(forToken: resolvedToken)
        let snap = snapshot(forToken: resolvedToken)
        resetActiveSessionState()
        if let message = alert.islandMessage {
            recordFailedSessionAudioHistory(
                message: message,
                engineMode: fallbackMode,
                providerID: snap?.providerID,
                audioData: audioData
            )
            _ = islandVM.showFeedback(message: message, tone: alert.tone, geometry: geometryProvider())
        } else {
            _ = islandVM.beginCollapse()
        }
        onSpeechAlert?(alert)
        return .deniedNoWrite(.cancelled)
    }

    private struct UsableRealtimePayload {
        let rawText: String
        let partialWarning: Bool
        let proposedTerms: [String]
        let needsFastPass: Bool
        let resolvedToken: UInt64
        let fallbackMode: EngineMode
        let historyTrace: SessionHistoryTrace?
    }

    private func finishUsableRealtimeResult(_ payload: UsableRealtimePayload) async -> InsertionOutcome {
        let text = TextNormalizer.cleanRealtimeOutput(payload.rawText)
        guard !text.isEmpty else {
            _ = takeSessionAudio(forToken: payload.resolvedToken)
            resetActiveSessionState()
            _ = islandVM.showFeedback(message: "未检测到清晰语句", tone: .info, geometry: geometryProvider())
            return .deniedNoWrite(.cancelled)
        }
        let snap = snapshot(forToken: payload.resolvedToken)
        let effectiveTrace = payload.historyTrace ?? SessionHistoryTrace(
            engineMode: payload.fallbackMode,
            realtimeProvider: snap?.providerID,
            strategyLabel: payload.fallbackMode.rawValue,
            realtimeText: text,
            willRunHotwordDecision: (snap?.config ?? configProvider()).llmEnabled
        )
        if tryDispatchTriggerWord(text: text, trace: effectiveTrace, token: payload.resolvedToken) {
            return .deniedNoWrite(.cancelled)
        }
        guard claimToken(&claimedInsertTokens, payload.resolvedToken) else { return .deniedNoWrite(.cancelled) }
        return await insertAndScheduleHotwords(text: text, trace: effectiveTrace, payload: payload)
    }

    private func insertAndScheduleHotwords(
        text: String,
        trace: SessionHistoryTrace,
        payload: UsableRealtimePayload
    ) async -> InsertionOutcome {
        let myInsertID = activeInsertID
        let captured = (capturedSnapshot ?? snapshotProvider()).withGeneration(currentGeneration)
        let outcome = await performInsertion(text: text, capturedOverride: captured, ownerInsertID: myInsertID)
        guard payload.resolvedToken == realtimeSessionToken, myInsertID == activeInsertID, !Task.isCancelled else {
            return .deniedNoWrite(.cancelled)
        }
        let audioData = takeSessionAudio(forToken: payload.resolvedToken)
        let warningAlert = arbitrateSessionWarning(forToken: payload.resolvedToken, allowMinorFailures: false)
        resetActiveSessionState()
        let observation = (outcome == .insertedAX || outcome == .pastedHID)
            ? PostInsertObservationRequest(insertedText: text, snapshot: captured)
            : nil
        let entryID = recordSessionHistory(
            finalText: text,
            outcome: outcome,
            trace: trace.withObservePostEdit(observation != nil),
            audioData: audioData
        )
        presentInsertionFeedback(
            outcome: outcome,
            text: text,
            partialWarning: payload.partialWarning,
            nonBlockingAlert: warningAlert
        )
        let seeded = entryID != nil && observation != nil
            && (onHistoryRecorded != nil || onHistoryRecordedWithAudio != nil)
        let scheduleOpts = HotwordScheduleOptions(
            proposedTerms: payload.proposedTerms,
            needsFastPass: payload.needsFastPass,
            historyEntryID: entryID,
            observation: observation,
            rtText: trace.realtimeText,
            batchText: trace.batchText,
            audioData: audioData,
            historyStatusSeeded: seeded
        )
        scheduleHotwordExtraction(from: text, token: payload.resolvedToken, options: scheduleOpts)
        return outcome
    }
}
