import Foundation

extension DictationSessionCoordinator {
    func beginBatchOnlySession(config: QuillConfig, isLatched: Bool) {
        teardownSession(reason: .superseded, clearSnapshot: false, shortcutDisposition: .none)
        let base = capturedSnapshot ?? snapshotProvider()
        capturedSnapshot = base.withGeneration(currentGeneration)
        guard let credentialProvider, batchClientFactory != nil else {
            abortToIdle()
            _ = islandVM.showFeedback(message: "Batch 引擎未配置", tone: .error, geometry: geometryProvider())
            return
        }
        let creds = credentialProvider.resolve(preferredBaseURL: config.larkyBaseURL)
        guard let apiKey = creds.apiKey, !apiKey.isEmpty else {
            abortToIdle()
            let msg = "未配置 Larky API Key · 请在偏好设置录入"
            _ = islandVM.showFeedback(message: msg, tone: .warning, geometry: geometryProvider())
            return
        }
        activeSessionAPIKey = apiKey
        activeEngineMode = .batchOnly
        realtimeStartError = nil
        _ = islandVM.beginPresentation(phase: .listeningCompact, geometry: geometryProvider())
        islandVM.outputLanguageBadge = config.outputLanguage.badge
        applyCommandPresentationIfNeeded()
        islandVM.isLocalOnly = true
        islandVM.isLatched = isLatched
        islandVM.isConnecting = false
        onPhaseChanged?()
        notifyReadyToSpeakIfListening(token: realtimeSessionToken)
    }

    func finishRealtimeOnlySession(
        tailPCM: Data?,
        passesSpeechGate: Bool,
        pcmByteCount: Int
    ) async -> InsertionOutcome {
        guard let client = activeRealtimeClient else {
            let msg = realtimeStartError ?? "实时连接尚未就绪"
            resetActiveSessionState(reason: .cancelled)
            _ = islandVM.showFeedback(message: msg, tone: .error, geometry: geometryProvider())
            return .deniedNoWrite(.cancelled)
        }
        let token = realtimeSessionToken
        let hasCloudText = !islandVM.preview.combined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if !passesSpeechGate && !hasCloudText {
            await client.abort()
            guard token == realtimeSessionToken, !Task.isCancelled else { return .deniedNoWrite(.cancelled) }
            resetActiveSessionState(reason: .cancelled)
            _ = islandVM.beginCollapse()
            return .deniedNoWrite(.cancelled)
        }
        if let tailPCM, !tailPCM.isEmpty {
            appendRealtimePCM(tailPCM)
        }
        await flushOutboundQueueAndStop()
        guard token == realtimeSessionToken, !Task.isCancelled else { return .deniedNoWrite(.cancelled) }
        islandVM.phase = .refining
        let result = await client.finish()
        guard token == realtimeSessionToken, !Task.isCancelled else { return .deniedNoWrite(.cancelled) }
        return await refineRealtimeResult(result, token: token)
    }

    private func refineRealtimeResult(_ result: RealtimeTranscriptResult, token: UInt64) async -> InsertionOutcome {
        let start = Date()
        if activeCommandContext != nil {
            let rtText: String? = if case .usable(let text, _) = result { text } else { nil }
            return await finishCommandSession(
                rtText: rtText,
                batchText: nil,
                batchMs: nil,
                startedAt: start,
                token: token
            )
        }
        let config = configProvider()
        guard case .usable(let rawText, let completeness) = result,
              let postProcessor, config.llmEnabled else {
            return await handleUnrefinedRealtimeResult(result, token: token, config: config)
        }
        let cleanedInput = TextNormalizer.cleanRealtimeOutput(rawText)
        guard !cleanedInput.isEmpty else {
            return await handleRealtimeResult(.empty, token: token)
        }
        guard claimToken(&fastClaimedTokens, token) else {
            return .deniedNoWrite(.cancelled)
        }
        return await runRealtimeCleanup(
            cleanedInput: cleanedInput,
            completeness: completeness,
            postProcessor: postProcessor,
            config: config,
            token: token
        )
    }

    private func handleUnrefinedRealtimeResult(
        _ result: RealtimeTranscriptResult,
        token: UInt64,
        config: QuillConfig
    ) async -> InsertionOutcome {
        let rtText: String? = if case .usable(let text, _) = result {
            TextNormalizer.cleanRealtimeOutput(text)
        } else {
            nil
        }
        let trace = SessionHistoryTrace(
            engineMode: .rtOnly,
            strategyLabel: "RT",
            realtimeText: rtText,
            llmTrace: HistoryLLMTrace(model: nil, outcome: CleanupOutcome.skipped.rawValue, cleanedText: nil),
            willRunHotwordDecision: config.llmEnabled
        )
        return await handleRealtimeResult(result, token: token, historyTrace: trace)
    }

    private func runRealtimeCleanup(
        cleanedInput: String,
        completeness: RealtimeCompleteness,
        postProcessor: any TranscriptPostProcessor,
        config: QuillConfig,
        token: UInt64
    ) async -> InsertionOutcome {
        let cleaned = await postProcessor.cleanup(
            rtText: cleanedInput,
            batchText: nil,
            config: config,
            vocabulary: vocabularyProvider?() ?? [],
            mappings: vocabularyMappingsProvider?() ?? []
        )
        let finalText = cleaned.text.isEmpty ? cleanedInput : cleaned.text
        guard token == realtimeSessionToken else {
            if endedReasons[token] == .committedPreview, !Task.isCancelled, config.llmEnabled {
                scheduleHotwordExtraction(
                    from: finalText,
                    token: token,
                    options: HotwordScheduleOptions(
                        proposedTerms: cleaned.candidateTerms,
                        needsFastPass: false,
                        rtText: cleanedInput
                    )
                )
            }
            return .deniedNoWrite(.cancelled)
        }
        guard !Task.isCancelled else { return .deniedNoWrite(.cancelled) }
        let trace = SessionHistoryTrace(
            engineMode: .rtOnly,
            strategyLabel: cleaned.outcome == .cleaned ? "RT+LLM" : "RT",
            realtimeText: cleanedInput,
            llmTrace: DualEnginePostProcessor.makeLLMTrace(from: cleaned, fallbackModel: config.llmModel),
            willRunHotwordDecision: config.llmEnabled
        )
        return await handleRealtimeResult(
            .usable(text: finalText, completeness: completeness),
            proposedTerms: cleaned.candidateTerms,
            needsFastPass: false,
            token: token,
            historyTrace: trace
        )
    }

    func finishBatchOnlySession(
        wavData: Data?,
        passesSpeechGate: Bool,
        pcmByteCount: Int
    ) async -> InsertionOutcome {
        let token = realtimeSessionToken
        guard passesSpeechGate, let wavData, !wavData.isEmpty else {
            resetActiveSessionState(reason: .cancelled)
            _ = islandVM.beginCollapse()
            return .deniedNoWrite(.cancelled)
        }
        let config = configProvider()
        guard let batchClient = makeBatchClient(config: config) else {
            resetActiveSessionState(reason: .cancelled)
            _ = islandVM.showFeedback(message: "Batch 引擎未配置", tone: .error, geometry: geometryProvider())
            return .deniedNoWrite(.cancelled)
        }
        islandVM.phase = .refining
        let vocabulary = vocabularyProvider?() ?? []
        let mappings = vocabularyMappingsProvider?() ?? []
        let start = Date()
        if activeCommandContext != nil {
            let batchResult = await batchClient.transcribe(wavData: wavData)
            let batchMs = max(0, Int(Date().timeIntervalSince(start) * 1_000.0))
            let batchText: String? = if case .usable(let text, _) = batchResult { text } else { nil }
            guard token == realtimeSessionToken, !Task.isCancelled else { return .deniedNoWrite(.cancelled) }
            return await finishCommandSession(
                rtText: nil,
                batchText: batchText,
                batchMs: batchMs,
                startedAt: start,
                token: token
            )
        }
        let outcome = await DualEnginePostProcessor.runBatchOnly(
            wavData: wavData,
            batchClient: batchClient,
            postProcessor: postProcessor,
            config: config,
            vocabulary: vocabulary,
            mappings: mappings
        )
        return await finalizeDualOutcome(outcome, token: token, startedAt: start, isHybrid: false, config: config)
    }

    func finishHybridSession(
        tailPCM: Data?,
        wavData: Data?,
        passesSpeechGate: Bool,
        pcmByteCount: Int
    ) async -> InsertionOutcome {
        guard let client = activeRealtimeClient else {
            return await finishBatchOnlySession(
                wavData: wavData,
                passesSpeechGate: passesSpeechGate,
                pcmByteCount: pcmByteCount
            )
        }
        let token = realtimeSessionToken
        let hasCloudText = !islandVM.preview.combined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if !passesSpeechGate && !hasCloudText {
            await client.abort()
            guard token == realtimeSessionToken, !Task.isCancelled else { return .deniedNoWrite(.cancelled) }
            resetActiveSessionState(reason: .cancelled)
            _ = islandVM.beginCollapse()
            return .deniedNoWrite(.cancelled)
        }
        if let tailPCM, !tailPCM.isEmpty {
            appendRealtimePCM(tailPCM)
        }
        await flushOutboundQueueAndStop()
        guard token == realtimeSessionToken, !Task.isCancelled else { return .deniedNoWrite(.cancelled) }
        islandVM.phase = .refining
        let config = configProvider()
        let batchClient = makeBatchClient(config: config)
        let start = Date()
        let (rtResult, (batchResult, batchMs)) = await runHybridPair(
            client: client,
            wavData: wavData,
            batchClient: batchClient
        )
        guard token == realtimeSessionToken || endedReasons[token] == .committedPreview, !Task.isCancelled else {
            return .deniedNoWrite(.cancelled)
        }
        return await finalizeHybridResults(
            rtResult: rtResult,
            batchResult: batchResult,
            batchMs: batchMs,
            token: token,
            startedAt: start
        )
    }

    private func finalizeHybridResults(
        rtResult: RealtimeTranscriptResult,
        batchResult: RealtimeTranscriptResult,
        batchMs: Int?,
        token: UInt64,
        startedAt: Date
    ) async -> InsertionOutcome {
        if activeCommandContext != nil {
            let rtText: String? = if case .usable(let text, _) = rtResult { text } else { nil }
            let batchText: String? = if case .usable(let text, _) = batchResult { text } else { nil }
            return await finishCommandSession(
                rtText: rtText,
                batchText: batchText,
                batchMs: batchMs,
                startedAt: startedAt,
                token: token
            )
        }
        guard claimToken(&fastClaimedTokens, token) else {
            return .deniedNoWrite(.cancelled)
        }
        let config = configProvider()
        let outcome = await DualEnginePostProcessor.runHybrid(
            rtResult: rtResult,
            batchResult: batchResult,
            batchMs: batchMs,
            postProcessor: postProcessor,
            config: config,
            vocabulary: vocabularyProvider?() ?? [],
            mappings: vocabularyMappingsProvider?() ?? []
        )
        return await finalizeDualOutcome(outcome, token: token, startedAt: startedAt, isHybrid: true, config: config)
    }

    private func runHybridPair(
        client: any RealtimeDictationClient,
        wavData: Data?,
        batchClient: (any BatchTranscriptionClient)?
    ) async -> (RealtimeTranscriptResult, (RealtimeTranscriptResult, Int?)) {
        let rtTask = Task { await client.finish() }
        let batchTask = Task { await self.runOptionalBatch(wavData: wavData, client: batchClient) }
        return await withTaskCancellationHandler {
            let rtResult = await rtTask.value
            if Task.isCancelled {
                batchTask.cancel()
                return (rtResult, (.empty, nil))
            }
            guard case .usable(_, .complete) = rtResult else {
                return (rtResult, await batchTask.value)
            }
            let boundedBatch = await withTaskGroup(of: (RealtimeTranscriptResult, Int?)?.self) { group in
                group.addTask { await batchTask.value }
                group.addTask {
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                    return nil
                }
                let first = (await group.next()).flatMap { $0 }
                group.cancelAll()
                if let first { return first }
                batchTask.cancel()
                return (.empty, nil)
            }
            return (rtResult, boundedBatch)
        } onCancel: {
            rtTask.cancel()
            batchTask.cancel()
        }
    }

    private func finalizeDualOutcome(
        _ outcome: DualEngineOutcome,
        token: UInt64,
        startedAt: Date,
        isHybrid: Bool,
        config: QuillConfig
    ) async -> InsertionOutcome {
        let ranFast = outcome.didAttemptLLM
        guard token == realtimeSessionToken else {
            if endedReasons[token] == .committedPreview, !Task.isCancelled, config.llmEnabled,
               case .usable(let finalText, _) = outcome.result {
                scheduleHotwordExtraction(
                    from: finalText,
                    token: token,
                    options: HotwordScheduleOptions(
                        proposedTerms: outcome.candidateTerms,
                        needsFastPass: !ranFast,
                        rtText: outcome.realtimeText,
                        batchText: outcome.batchText
                    )
                )
            }
            return .deniedNoWrite(.cancelled)
        }
        guard !Task.isCancelled else { return .deniedNoWrite(.cancelled) }
        let rtMetrics = isHybrid ? pendingRealtimeMetrics : nil
        pendingRealtimeMetrics = nil
        activeMetricsSession = nil
        recordLatencyMetrics(RealtimeLatencyMetrics(
            connectMs: rtMetrics?.connectMs ?? 0,
            firstTextMs: rtMetrics?.firstTextMs,
            finishMs: max(0, Int(Date().timeIntervalSince(startedAt) * 1_000.0)),
            reusedConnection: rtMetrics?.reusedConnection ?? false,
            batchMs: outcome.batchMs,
            llmMs: outcome.llmMs,
            strategyLabel: outcome.strategyLabel
        ))
        let trace = SessionHistoryTrace(
            engineMode: isHybrid ? .hybrid : .batchOnly,
            strategyLabel: outcome.strategyLabel,
            realtimeText: outcome.realtimeText,
            batchText: outcome.batchText,
            llmTrace: outcome.llmTrace,
            decisionMergeText: outcome.decisionMergeText,
            willRunHotwordDecision: config.llmEnabled
        )
        return await handleRealtimeResult(
            outcome.result,
            proposedTerms: outcome.candidateTerms,
            needsFastPass: !ranFast,
            token: token,
            historyTrace: trace
        )
    }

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
        case .failed(let reason):
            let msg = realtimeStartError ?? Self.formatRealtimeError(reason, apiKey: activeSessionAPIKey)
            let audioData = takeSessionAudio(forToken: resolvedToken)
            resetActiveSessionState()
            recordFailedSessionAudioHistory(message: msg, engineMode: fallbackMode, audioData: audioData)
            _ = islandVM.showFeedback(message: msg, tone: .error, geometry: geometryProvider())
            return .deniedNoWrite(.cancelled)
        }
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
        let effectiveTrace = payload.historyTrace ?? SessionHistoryTrace(
            engineMode: payload.fallbackMode,
            strategyLabel: payload.fallbackMode.rawValue,
            realtimeText: text,
            willRunHotwordDecision: configProvider().llmEnabled
        )
        if tryDispatchTriggerWord(text: text, trace: effectiveTrace, token: payload.resolvedToken) {
            return .deniedNoWrite(.cancelled)
        }
        guard claimToken(&claimedInsertTokens, payload.resolvedToken) else { return .deniedNoWrite(.cancelled) }
        let myInsertID = activeInsertID
        let captured = (capturedSnapshot ?? snapshotProvider()).withGeneration(currentGeneration)
        let outcome = await performInsertion(text: text, capturedOverride: captured, ownerInsertID: myInsertID)
        guard payload.resolvedToken == realtimeSessionToken, myInsertID == activeInsertID, !Task.isCancelled else {
            return .deniedNoWrite(.cancelled)
        }
        let audioData = takeSessionAudio(forToken: payload.resolvedToken)
        resetActiveSessionState()
        let observation = (outcome == .insertedAX || outcome == .pastedHID)
            ? PostInsertObservationRequest(insertedText: text, snapshot: captured)
            : nil
        let entryID = recordSessionHistory(
            finalText: text,
            outcome: outcome,
            trace: effectiveTrace.withObservePostEdit(observation != nil),
            audioData: audioData
        )
        presentInsertionFeedback(outcome: outcome, text: text, partialWarning: payload.partialWarning)
        let seeded = entryID != nil && observation != nil
            && (onHistoryRecorded != nil || onHistoryRecordedWithAudio != nil)
        let scheduleOpts = HotwordScheduleOptions(
            proposedTerms: payload.proposedTerms,
            needsFastPass: payload.needsFastPass,
            historyEntryID: entryID,
            observation: observation,
            rtText: effectiveTrace.realtimeText,
            batchText: effectiveTrace.batchText,
            audioData: audioData,
            historyStatusSeeded: seeded
        )
        scheduleHotwordExtraction(from: text, token: payload.resolvedToken, options: scheduleOpts)
        return outcome
    }
}
