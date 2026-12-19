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
        cancelRunningClientOnly()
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
        realtimeSessionToken &+= 1
        activeEngineMode = .batchOnly
        realtimeStartError = nil
        _ = islandVM.beginPresentation(phase: .listeningCompact, geometry: geometryProvider())
        islandVM.outputLanguageBadge = config.outputLanguage.badge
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
            resetActiveSessionState()
            _ = islandVM.showFeedback(message: msg, tone: .error, geometry: geometryProvider())
            return .deniedNoWrite(.cancelled)
        }
        let token = realtimeSessionToken
        let hasCloudText = !islandVM.preview.combined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasEnoughAudio = pcmByteCount >= 6_400
        if !passesSpeechGate && !hasCloudText && !hasEnoughAudio {
            await client.abort()
            guard token == realtimeSessionToken else { return .deniedNoWrite(.cancelled) }
            resetActiveSessionState()
            _ = islandVM.showFeedback(message: "未检测到清晰语句", tone: .info, geometry: geometryProvider())
            return .deniedNoWrite(.cancelled)
        }
        if let tailPCM, !tailPCM.isEmpty {
            await client.appendPCM(tailPCM)
        }
        islandVM.phase = .refining
        let result = await client.finish()
        guard token == realtimeSessionToken else { return .deniedNoWrite(.cancelled) }
        return await refineRealtimeResult(result, token: token)
    }

    private func refineRealtimeResult(_ result: RealtimeTranscriptResult, token: UInt64) async -> InsertionOutcome {
        let config = configProvider()
        guard case .usable(let rawText, let completeness) = result,
              let postProcessor, config.llmEnabled else {
            return handleRealtimeResult(result)
        }
        let cleanedInput = TextNormalizer.cleanRealtimeOutput(rawText)
        guard !cleanedInput.isEmpty else {
            return handleRealtimeResult(.empty)
        }
        let cleaned = await postProcessor.cleanup(
            rtText: cleanedInput,
            batchText: nil,
            config: config,
            vocabulary: vocabularyProvider?() ?? [],
            mappings: vocabularyMappingsProvider?() ?? []
        )
        let finalText = cleaned.text.isEmpty ? cleanedInput : cleaned.text
        // Shadow path: if user already committed streaming text, harvest hotwords silently with zero translation/paste.
        guard token == realtimeSessionToken else {
            scheduleHotwordExtraction(from: finalText, proposedTerms: cleaned.candidateTerms, needsFastPass: false)
            return .deniedNoWrite(.cancelled)
        }
        return handleRealtimeResult(
            .usable(text: finalText, completeness: completeness),
            proposedTerms: cleaned.candidateTerms,
            needsFastPass: false
        )
    }

    func finishBatchOnlySession(
        wavData: Data?,
        passesSpeechGate: Bool,
        pcmByteCount: Int
    ) async -> InsertionOutcome {
        let token = realtimeSessionToken
        guard passesSpeechGate || pcmByteCount >= 6_400, let wavData, !wavData.isEmpty else {
            resetActiveSessionState()
            _ = islandVM.showFeedback(message: "未检测到清晰语句", tone: .info, geometry: geometryProvider())
            return .deniedNoWrite(.cancelled)
        }
        let config = configProvider()
        guard let batchClient = makeBatchClient(config: config) else {
            resetActiveSessionState()
            _ = islandVM.showFeedback(message: "Batch 引擎未配置", tone: .error, geometry: geometryProvider())
            return .deniedNoWrite(.cancelled)
        }
        islandVM.phase = .refining
        let vocabulary = vocabularyProvider?() ?? []
        let mappings = vocabularyMappingsProvider?() ?? []
        let start = Date()
        let outcome = await DualEnginePostProcessor.runBatchOnly(
            wavData: wavData,
            batchClient: batchClient,
            postProcessor: postProcessor,
            config: config,
            vocabulary: vocabulary,
            mappings: mappings
        )
        return finalizeDualOutcome(outcome, token: token, startedAt: start, isHybrid: false)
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
            guard token == realtimeSessionToken else { return .deniedNoWrite(.cancelled) }
            resetActiveSessionState()
            _ = islandVM.showFeedback(message: "未检测到清晰语句", tone: .info, geometry: geometryProvider())
            return .deniedNoWrite(.cancelled)
        }
        if let tailPCM, !tailPCM.isEmpty {
            await client.appendPCM(tailPCM)
        }
        islandVM.phase = .refining
        let config = configProvider()
        let batchClient = makeBatchClient(config: config)
        let start = Date()
        async let rtTask = client.finish()
        async let batchTask: (RealtimeTranscriptResult, Int?) = runOptionalBatch(
            wavData: wavData,
            client: batchClient
        )
        let (rtResult, (batchResult, batchMs)) = await (rtTask, batchTask)
        let outcome = await DualEnginePostProcessor.runHybrid(
            rtResult: rtResult,
            batchResult: batchResult,
            batchMs: batchMs,
            postProcessor: postProcessor,
            config: config,
            vocabulary: vocabularyProvider?() ?? [],
            mappings: vocabularyMappingsProvider?() ?? []
        )
        return finalizeDualOutcome(outcome, token: token, startedAt: start, isHybrid: true)
    }

    private func finalizeDualOutcome(
        _ outcome: DualEngineOutcome,
        token: UInt64,
        startedAt: Date,
        isHybrid: Bool
    ) -> InsertionOutcome {
        let ranFast = isHybrid
            ? outcome.strategyLabel.contains("LLM")
            : !(outcome.candidateTerms.isEmpty && outcome.llmMs == nil)
        // Shadow path: if user already committed streaming text, finish fast+decision silently with zero cursor write.
        guard token == realtimeSessionToken else {
            if case .usable(let finalText, _) = outcome.result {
                scheduleHotwordExtraction(
                    from: finalText,
                    proposedTerms: outcome.candidateTerms,
                    needsFastPass: !ranFast
                )
            }
            return .deniedNoWrite(.cancelled)
        }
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
        return handleRealtimeResult(outcome.result, proposedTerms: outcome.candidateTerms, needsFastPass: !ranFast)
    }

    public func commitStreamingPreviewNow() -> InsertionOutcome {
        let raw = islandVM.preview.combined
        let text = TextNormalizer.cleanRealtimeOutput(raw)
        let client = activeRealtimeClient
        guard !text.isEmpty else {
            resetActiveSessionState()
            if let client { Task { await client.abort() } }
            _ = islandVM.showFeedback(message: "已跳过等待 · 暂无实时文本", tone: .info, geometry: geometryProvider())
            return .deniedNoWrite(.cancelled)
        }
        let rtMetrics = pendingRealtimeMetrics
        pendingRealtimeMetrics = nil
        activeMetricsSession = nil
        let hadCloudSession = activeEngineMode == .batchOnly || activeEngineMode == .hybrid
        let outcome = performInsertion(text: text)
        resetActiveSessionState()
        if let client { Task { await client.abort() } }
        recordLatencyMetrics(RealtimeLatencyMetrics(
            connectMs: rtMetrics?.connectMs ?? 0,
            firstTextMs: rtMetrics?.firstTextMs,
            finishMs: 0,
            reusedConnection: rtMetrics?.reusedConnection ?? false,
            strategyLabel: "RT即刻上屏"
        ))
        presentInsertionFeedback(outcome: outcome, text: text, partialWarning: false)
        // For rtOnly there is no detached batch+fast task; run background fast+decision directly.
        if !hadCloudSession {
            scheduleHotwordExtraction(from: text, proposedTerms: [], needsFastPass: true)
        }
        return outcome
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
                    let msg = Self.formatRealtimeError("\(error)")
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
        needsFastPass: Bool = true
    ) -> InsertionOutcome {
        switch result {
        case .usable(let rawText, let completeness):
            let text = TextNormalizer.cleanRealtimeOutput(rawText)
            guard !text.isEmpty else {
                resetActiveSessionState()
                _ = islandVM.showFeedback(message: "未检测到清晰语句", tone: .info, geometry: geometryProvider())
                return .deniedNoWrite(.cancelled)
            }
            let outcome = performInsertion(text: text)
            resetActiveSessionState()
            presentInsertionFeedback(outcome: outcome, text: text, partialWarning: completeness == .partial)
            scheduleHotwordExtraction(from: text, proposedTerms: proposedTerms, needsFastPass: needsFastPass)
            return outcome
        case .empty:
            resetActiveSessionState()
            _ = islandVM.showFeedback(message: "未检测到清晰语句", tone: .info, geometry: geometryProvider())
            return .deniedNoWrite(.cancelled)
        case .failed(let reason):
            let msg = realtimeStartError ?? Self.formatRealtimeError(reason)
            resetActiveSessionState()
            _ = islandVM.showFeedback(message: msg, tone: .error, geometry: geometryProvider())
            return .deniedNoWrite(.cancelled)
        }
    }

    private func scheduleHotwordExtraction(
        from text: String,
        proposedTerms: [String],
        needsFastPass: Bool
    ) {
        guard let postProcessor, let onHotwordsExtracted else { return }
        let config = configProvider()
        let existing = vocabularyProvider?() ?? []
        let mappings = vocabularyMappingsProvider?() ?? []
        let statusCB = onHotwordStatus
        Task.detached(priority: .utility) {
            var workingText = text
            var terms = proposedTerms
            if needsFastPass {
                let fast = await postProcessor.cleanup(
                    rtText: nil,
                    batchText: text,
                    config: config,
                    vocabulary: existing,
                    mappings: mappings
                )
                if !fast.text.isEmpty { workingText = fast.text }
                terms.append(contentsOf: fast.candidateTerms)
            }
            let candidates = MagpieCleanupClient.mergeHotwordCandidates(
                proposed: terms,
                transcript: workingText,
                existing: existing
            )
            guard !candidates.isEmpty else {
                await MainActor.run { statusCB?("上次提取：未发现新候选热词") }
                return
            }
            let extracted = await postProcessor.extractHotwords(
                from: workingText,
                proposedTerms: terms,
                existing: existing,
                config: config
            )
            await MainActor.run {
                if !extracted.isEmpty {
                    onHotwordsExtracted(extracted)
                }
                let detail = extracted.isEmpty ? "Decision 未保留" : extracted.joined(separator: ", ")
                statusCB?("上次提取：候选 \(candidates.count) → 保留 \(extracted.count)（\(detail)）")
            }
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
