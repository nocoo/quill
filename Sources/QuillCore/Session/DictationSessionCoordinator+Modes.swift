import Foundation

extension DictationSessionCoordinator {
    func beginBatchOnlySession(config: QuillConfig, isLatched: Bool) {
        teardownSession(reason: .superseded, clearSnapshot: false, shortcutDisposition: .none)
        let base = capturedSnapshot ?? snapshotProvider()
        capturedSnapshot = base.withGeneration(currentGeneration)
        let token = realtimeSessionToken
        guard let (_, snapshot) = resolveTurnEngineAndSnapshot(config: config, token: token),
              batchTransport != nil else {
            if batchTransport == nil && activeSessionSnapshot != nil {
                let failure = SpeechFailure(
                    provider: config.speechProvider,
                    stage: .batch,
                    kind: .unknownProvider,
                    reason: .unregisteredProvider
                )
                recordSessionFailure(failure, forToken: token)
                let alert = presentSpeechFailure(failure, token: token)
                abortToIdle()
                if let msg = alert.islandMessage {
                    _ = islandVM.showFeedback(message: msg, tone: alert.tone, geometry: geometryProvider())
                }
                onSpeechAlert?(alert)
            }
            return
        }
        activeEngineMode = .batchOnly
        _ = islandVM.beginPresentation(phase: .listeningCompact, geometry: geometryProvider())
        islandVM.outputLanguageBadge = snapshot.config.outputLanguage.badge
        applyCommandPresentationIfNeeded()
        islandVM.isLocalOnly = true
        islandVM.isLatched = isLatched
        islandVM.isConnecting = false
        onPhaseChanged?()
        diagnostics?.record(SpeechDiagnosticEvent(
            sessionToken: token,
            provider: snapshot.providerID,
            stage: .batch,
            severity: .info,
            kind: .sessionStarted
        ))
        notifyReadyToSpeakIfListening(token: token)
    }

    func finishRealtimeOnlySession(
        tailPCM: Data?,
        passesSpeechGate: Bool,
        pcmByteCount: Int
    ) async -> InsertionOutcome {
        let token = realtimeSessionToken
        guard let client = activeRealtimeClient else {
            let alert = arbitrateSessionWarning(forToken: token, allowMinorFailures: true)
            resetActiveSessionState(reason: .cancelled)
            let msg = alert?.islandMessage ?? "实时连接尚未就绪"
            _ = islandVM.showFeedback(message: msg, tone: alert?.tone ?? .error, geometry: geometryProvider())
            if let alert { onSpeechAlert?(alert) }
            return .deniedNoWrite(.cancelled)
        }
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
        onPhaseChanged?()
        let result = await client.finish()
        if case .failed(let failure) = result {
            recordSessionFailure(failure, forToken: token)
        }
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
        let turnSnapshot = snapshot(forToken: token)
        let config = turnSnapshot?.config ?? configProvider()
        guard case .usable(let rawText, let completeness) = result,
              let postProcessor, config.llmEnabled else {
            return await handleUnrefinedRealtimeResult(
                result,
                token: token,
                provider: turnSnapshot?.providerID ?? config.speechProvider,
                config: config
            )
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
            snapshot: turnSnapshot,
            token: token
        )
    }

    private func handleUnrefinedRealtimeResult(
        _ result: RealtimeTranscriptResult,
        token: UInt64,
        provider: SpeechProviderID,
        config: QuillConfig
    ) async -> InsertionOutcome {
        let rtText: String? = if case .usable(let text, _) = result {
            TextNormalizer.cleanRealtimeOutput(text)
        } else {
            nil
        }
        let trace = SessionHistoryTrace(
            engineMode: .rtOnly,
            realtimeProvider: provider,
            strategyLabel: "RT",
            realtimeText: rtText,
            llmTrace: HistoryLLMTrace(model: nil, outcome: CleanupOutcome.skipped.rawValue, cleanedText: nil),
            willRunHotwordDecision: config.llmEnabled
        )
        return await handleRealtimeResult(result, token: token, historyTrace: trace)
    }

    private struct ResolvedTurnValues {
        let config: QuillConfig
        let provider: SpeechProviderID
        let vocab: [String]
        let mappings: [VocabularyMapping]
    }

    private func resolvedTurnValues(from snapshot: SpeechSessionSnapshot?) -> ResolvedTurnValues {
        if let snapshot {
            return ResolvedTurnValues(
                config: snapshot.config,
                provider: snapshot.providerID,
                vocab: snapshot.effectiveVocabulary,
                mappings: snapshot.vocabularyMappings
            )
        }
        let cfg = configProvider()
        return ResolvedTurnValues(
            config: cfg,
            provider: cfg.speechProvider,
            vocab: vocabularyProvider?() ?? [],
            mappings: vocabularyMappingsProvider?() ?? []
        )
    }

    private func runRealtimeCleanup(
        cleanedInput: String,
        completeness: RealtimeCompleteness,
        postProcessor: any TranscriptPostProcessor,
        snapshot: SpeechSessionSnapshot?,
        token: UInt64
    ) async -> InsertionOutcome {
        let values = resolvedTurnValues(from: snapshot)
        let cleaned = await postProcessor.cleanup(
            rtText: cleanedInput,
            batchText: nil,
            config: values.config,
            vocabulary: values.vocab,
            mappings: values.mappings
        )
        let finalText = cleaned.text.isEmpty ? cleanedInput : cleaned.text
        guard token == realtimeSessionToken else {
            if endedReasons[token] == .committedPreview, !Task.isCancelled, values.config.llmEnabled {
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
            realtimeProvider: values.provider,
            strategyLabel: cleaned.outcome == .cleaned ? "RT+LLM" : "RT",
            realtimeText: cleanedInput,
            llmTrace: DualEnginePostProcessor.makeLLMTrace(from: cleaned, fallbackModel: values.config.llmModel),
            willRunHotwordDecision: values.config.llmEnabled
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
        guard let turnSnapshot = snapshot(forToken: token),
              let batchClient = makeBatchClient(for: turnSnapshot, token: token) else {
            resetActiveSessionState(reason: .cancelled)
            _ = islandVM.showFeedback(message: "批量语音引擎未就绪", tone: .error, geometry: geometryProvider())
            return .deniedNoWrite(.cancelled)
        }
        islandVM.phase = .refining
        onPhaseChanged?()
        let start = Date()
        if activeCommandContext != nil {
            let batchResult = await batchClient.transcribe(wavData: wavData)
            if case .failed(let failure) = batchResult {
                recordSessionFailure(failure, forToken: token)
            }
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
            config: turnSnapshot.config,
            vocabulary: turnSnapshot.effectiveVocabulary,
            mappings: turnSnapshot.vocabularyMappings
        )
        if case .failed(let failure) = outcome.result {
            recordSessionFailure(failure, forToken: token)
        }
        return await finalizeDualOutcome(
            outcome,
            token: token,
            startedAt: start,
            isHybrid: false,
            snapshot: turnSnapshot
        )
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
        onPhaseChanged?()
        let turnSnapshot = snapshot(forToken: token)
        let batchClient = turnSnapshot.flatMap { makeBatchClient(for: $0, token: token) }
        let start = Date()
        let (rtResult, (batchResult, batchMs)) = await runHybridPair(
            client: client,
            wavData: wavData,
            batchClient: batchClient
        )
        if case .failed(let failure) = rtResult { recordSessionFailure(failure, forToken: token) }
        if case .failed(let failure) = batchResult { recordSessionFailure(failure, forToken: token) }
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
        let turnSnapshot = snapshot(forToken: token)
        if endedReasons[token] == .committedPreview,
           let alert = arbitrateSessionWarning(forToken: token, allowMinorFailures: false),
           currentShortcutState == .idle,
           let message = alert.islandMessage {
            _ = islandVM.showFeedback(message: message, tone: alert.tone, geometry: geometryProvider())
            onSpeechAlert?(alert)
        }
        guard claimToken(&fastClaimedTokens, token) else {
            return .deniedNoWrite(.cancelled)
        }
        let values = resolvedTurnValues(from: turnSnapshot)
        let outcome = await DualEnginePostProcessor.runHybrid(
            rtResult: rtResult,
            batchResult: batchResult,
            batchMs: batchMs,
            postProcessor: postProcessor,
            config: values.config,
            vocabulary: values.vocab,
            mappings: values.mappings
        )
        return await finalizeDualOutcome(
            outcome,
            token: token,
            startedAt: startedAt,
            isHybrid: true,
            snapshot: turnSnapshot
        )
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
        snapshot: SpeechSessionSnapshot?
    ) async -> InsertionOutcome {
        let values = resolvedTurnValues(from: snapshot)
        let ranFast = outcome.didAttemptLLM
        guard token == realtimeSessionToken else {
            if endedReasons[token] == .committedPreview, !Task.isCancelled, values.config.llmEnabled,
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
            realtimeProvider: isHybrid ? values.provider : nil,
            batchProvider: values.provider,
            strategyLabel: outcome.strategyLabel,
            realtimeText: outcome.realtimeText,
            batchText: outcome.batchText,
            llmTrace: outcome.llmTrace,
            decisionMergeText: outcome.decisionMergeText,
            willRunHotwordDecision: values.config.llmEnabled
        )
        return await handleRealtimeResult(
            outcome.result,
            proposedTerms: outcome.candidateTerms,
            needsFastPass: !ranFast,
            token: token,
            historyTrace: trace
        )
    }
}
