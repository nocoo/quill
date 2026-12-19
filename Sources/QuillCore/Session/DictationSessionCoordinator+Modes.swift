import Foundation

extension DictationSessionCoordinator {
    public func recordLatencyMetrics(_ metrics: RealtimeLatencyMetrics) {
        lastLatencyMetrics = metrics
        recentLatencyMetrics.append(metrics)
        if recentLatencyMetrics.count > Self.maxRecentLatencySamples {
            recentLatencyMetrics.removeFirst(recentLatencyMetrics.count - Self.maxRecentLatencySamples)
        }
    }

    public func recordRealtimeMetrics(_ metrics: RealtimeLatencyMetrics, forToken token: UInt64) {
        guard let info = activeMetricsSession, info.token == token else { return }
        if info.mode == .hybrid {
            pendingRealtimeMetrics = metrics
            return
        }
        activeMetricsSession = nil
        recordLatencyMetrics(metrics)
    }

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
        let hasEnoughAudio = pcmByteCount >= 6_400
        if !passesSpeechGate && !hasCloudText && !hasEnoughAudio {
            await client.abort()
            guard token == realtimeSessionToken, !Task.isCancelled else { return .deniedNoWrite(.cancelled) }
            resetActiveSessionState(reason: .cancelled)
            _ = islandVM.showFeedback(message: "未检测到清晰语句", tone: .info, geometry: geometryProvider())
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
            return await handleRealtimeResult(result, token: token)
        }
        let cleanedInput = TextNormalizer.cleanRealtimeOutput(rawText)
        guard !cleanedInput.isEmpty else {
            return await handleRealtimeResult(.empty, token: token)
        }
        guard claimToken(&fastClaimedTokens, token) else {
            return .deniedNoWrite(.cancelled)
        }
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
                    proposedTerms: cleaned.candidateTerms,
                    needsFastPass: false,
                    token: token
                )
            }
            return .deniedNoWrite(.cancelled)
        }
        guard !Task.isCancelled else { return .deniedNoWrite(.cancelled) }
        return await handleRealtimeResult(
            .usable(text: finalText, completeness: completeness),
            proposedTerms: cleaned.candidateTerms,
            needsFastPass: false,
            token: token
        )
    }

    func finishBatchOnlySession(
        wavData: Data?,
        passesSpeechGate: Bool,
        pcmByteCount: Int
    ) async -> InsertionOutcome {
        let token = realtimeSessionToken
        guard passesSpeechGate || pcmByteCount >= 6_400, let wavData, !wavData.isEmpty else {
            resetActiveSessionState(reason: .cancelled)
            _ = islandVM.showFeedback(message: "未检测到清晰语句", tone: .info, geometry: geometryProvider())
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
        if !passesSpeechGate && !hasCloudText && pcmByteCount < 6_400 {
            await client.abort()
            guard token == realtimeSessionToken, !Task.isCancelled else { return .deniedNoWrite(.cancelled) }
            resetActiveSessionState(reason: .cancelled)
            _ = islandVM.showFeedback(message: "未检测到清晰语句", tone: .info, geometry: geometryProvider())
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
                    proposedTerms: outcome.candidateTerms,
                    needsFastPass: !ranFast,
                    token: token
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
        return await handleRealtimeResult(
            outcome.result,
            proposedTerms: outcome.candidateTerms,
            needsFastPass: !ranFast,
            token: token
        )
    }

    func captureSkipWaitCommitSynchronously() -> PendingSkipWaitCommit? {
        let text = TextNormalizer.cleanRealtimeOutput(islandVM.preview.combined)
        let token = realtimeSessionToken
        guard !text.isEmpty else {
            resetActiveSessionState(reason: .cancelled)
            _ = islandVM.showFeedback(message: "已跳过等待 · 暂无实时文本", tone: .info, geometry: geometryProvider())
            return nil
        }
        guard claimToken(&claimedInsertTokens, token) else {
            return nil
        }
        let captured = (capturedSnapshot ?? snapshotProvider()).withGeneration(currentGeneration)
        let rtMetrics = pendingRealtimeMetrics
        let ownsFast = claimToken(&fastClaimedTokens, token)
        teardownSession(reason: .committedPreview, clearSnapshot: true, shortcutDisposition: .finish)
        return PendingSkipWaitCommit(
            token: token,
            text: text,
            captured: captured,
            rtMetrics: rtMetrics,
            ownsFast: ownsFast,
            insertID: activeInsertID
        )
    }

    public func executeSkipWaitCommit(_ pending: PendingSkipWaitCommit) async -> InsertionOutcome {
        guard pending.insertID == activeInsertID else {
            return .deniedNoWrite(.cancelled)
        }
        let outcome = await performInsertion(
            text: pending.text,
            capturedOverride: pending.captured,
            ownerInsertID: pending.insertID
        )
        if pending.insertID == activeInsertID {
            recordLatencyMetrics(RealtimeLatencyMetrics(
                connectMs: pending.rtMetrics?.connectMs ?? 0,
                firstTextMs: pending.rtMetrics?.firstTextMs,
                finishMs: 0,
                reusedConnection: pending.rtMetrics?.reusedConnection ?? false,
                strategyLabel: "RT即刻上屏"
            ))
            presentInsertionFeedback(outcome: outcome, text: pending.text, partialWarning: false)
        }
        if pending.ownsFast && configProvider().llmEnabled {
            scheduleHotwordExtraction(from: pending.text, proposedTerms: [], needsFastPass: true, token: pending.token)
        }
        return outcome
    }

    public func commitStreamingPreviewNow() async -> InsertionOutcome {
        if let pending = takePendingSkipWaitCommit() {
            return await executeSkipWaitCommit(pending)
        }
        guard let captured = captureSkipWaitCommitSynchronously() else {
            return .deniedNoWrite(.cancelled)
        }
        return await executeSkipWaitCommit(captured)
    }

    func launchRealtimeClient(_ client: any RealtimeDictationClient, token: UInt64) {
        Task { [weak self] in
            do {
                try await client.start()
                await MainActor.run {
                    guard let self, token == self.realtimeSessionToken else { return }
                    self.islandVM.isConnecting = false
                }
            } catch {
                await MainActor.run {
                    guard let self, token == self.realtimeSessionToken else { return }
                    self.islandVM.isConnecting = false
                    if self.activeEngineMode == .hybrid && self.batchClientFactory != nil {
                        self.islandVM.isBatchFallback = true
                        Task { await client.abort() }
                        return
                    }
                    let msg = Self.formatRealtimeError("\(error)", apiKey: self.activeSessionAPIKey)
                    if case .refining = self.currentShortcutState {
                        self.realtimeStartError = msg
                        Task { await client.abort() }
                        return
                    }
                    self.abortToIdle()
                    self.realtimeStartError = msg
                    _ = self.islandVM.showFeedback(message: msg, tone: .error, geometry: self.geometryProvider())
                    self.onPhaseChanged?()
                }
            }
        }
    }

    func handleRealtimeResult(
        _ result: RealtimeTranscriptResult,
        proposedTerms: [String] = [],
        needsFastPass: Bool = true,
        token: UInt64? = nil
    ) async -> InsertionOutcome {
        let resolvedToken = token ?? realtimeSessionToken
        switch result {
        case .usable(let rawText, let completeness):
            let text = TextNormalizer.cleanRealtimeOutput(rawText)
            guard !text.isEmpty else {
                resetActiveSessionState()
                _ = islandVM.showFeedback(message: "未检测到清晰语句", tone: .info, geometry: geometryProvider())
                return .deniedNoWrite(.cancelled)
            }
            if tryDispatchTriggerWord(text: text) {
                return .deniedNoWrite(.cancelled)
            }
            guard claimToken(&claimedInsertTokens, resolvedToken) else {
                return .deniedNoWrite(.cancelled)
            }
            let myInsertID = activeInsertID
            let captured = (capturedSnapshot ?? snapshotProvider()).withGeneration(currentGeneration)
            let outcome = await performInsertion(text: text, capturedOverride: captured, ownerInsertID: myInsertID)
            guard resolvedToken == realtimeSessionToken, myInsertID == activeInsertID, !Task.isCancelled else {
                return .deniedNoWrite(.cancelled)
            }
            resetActiveSessionState()
            presentInsertionFeedback(outcome: outcome, text: text, partialWarning: completeness == .partial)
            scheduleHotwordExtraction(
                from: text,
                proposedTerms: proposedTerms,
                needsFastPass: needsFastPass,
                token: resolvedToken
            )
            return outcome
        case .empty:
            resetActiveSessionState()
            _ = islandVM.showFeedback(message: "未检测到清晰语句", tone: .info, geometry: geometryProvider())
            return .deniedNoWrite(.cancelled)
        case .failed(let reason):
            let msg = realtimeStartError ?? Self.formatRealtimeError(reason, apiKey: activeSessionAPIKey)
            resetActiveSessionState()
            _ = islandVM.showFeedback(message: msg, tone: .error, geometry: geometryProvider())
            return .deniedNoWrite(.cancelled)
        }
    }

    private func makeBatchClient(config: QuillConfig) -> (any BatchTranscriptionClient)? {
        guard let credentialProvider, let batchClientFactory else { return nil }
        let creds = credentialProvider.resolve(preferredBaseURL: config.larkyBaseURL)
        guard let apiKey = creds.apiKey, !apiKey.isEmpty else { return nil }
        let phrases = vocabularyProvider?() ?? []
        return batchClientFactory(MaiBatchConfig(baseURL: creds.baseURL, apiKey: apiKey, phrases: phrases))
    }

    private func runOptionalBatch(
        wavData: Data?,
        client: (any BatchTranscriptionClient)?
    ) async -> (RealtimeTranscriptResult, Int?) {
        guard let wavData, !wavData.isEmpty, let client else {
            return (.empty, nil)
        }
        let start = Date()
        let result = await client.transcribe(wavData: wavData)
        return (result, max(0, Int(Date().timeIntervalSince(start) * 1_000.0)))
    }
}
