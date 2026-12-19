import Foundation

extension DictationSessionCoordinator {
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
        return handleRealtimeResult(result)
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
        let start = Date()
        let outcome = await DualEnginePostProcessor.runBatchOnly(
            wavData: wavData,
            batchClient: batchClient,
            postProcessor: postProcessor,
            config: config,
            vocabulary: vocabulary
        )
        guard token == realtimeSessionToken else { return .deniedNoWrite(.cancelled) }
        recordLatencyMetrics(RealtimeLatencyMetrics(
            connectMs: 0,
            firstTextMs: nil,
            finishMs: max(0, Int(Date().timeIntervalSince(start) * 1_000.0)),
            reusedConnection: false,
            batchMs: outcome.batchMs,
            llmMs: outcome.llmMs,
            strategyLabel: outcome.strategyLabel
        ))
        return handleRealtimeResult(outcome.result)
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
        guard token == realtimeSessionToken else { return .deniedNoWrite(.cancelled) }
        let outcome = await DualEnginePostProcessor.runHybrid(
            rtResult: rtResult,
            batchResult: batchResult,
            batchMs: batchMs,
            postProcessor: postProcessor,
            config: config,
            vocabulary: vocabularyProvider?() ?? []
        )
        guard token == realtimeSessionToken else { return .deniedNoWrite(.cancelled) }
        recordLatencyMetrics(RealtimeLatencyMetrics(
            connectMs: lastLatencyMetrics?.connectMs ?? 0,
            firstTextMs: lastLatencyMetrics?.firstTextMs,
            finishMs: max(0, Int(Date().timeIntervalSince(start) * 1_000.0)),
            reusedConnection: lastLatencyMetrics?.reusedConnection ?? false,
            batchMs: outcome.batchMs,
            llmMs: outcome.llmMs,
            strategyLabel: outcome.strategyLabel
        ))
        return handleRealtimeResult(outcome.result)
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
        let outcome = performInsertion(text: text)
        resetActiveSessionState()
        if let client { Task { await client.abort() } }
        recordLatencyMetrics(RealtimeLatencyMetrics(
            connectMs: lastLatencyMetrics?.connectMs ?? 0,
            firstTextMs: lastLatencyMetrics?.firstTextMs,
            finishMs: 0,
            reusedConnection: lastLatencyMetrics?.reusedConnection ?? false,
            strategyLabel: "RT即刻上屏"
        ))
        presentInsertionFeedback(outcome: outcome, text: text, partialWarning: false)
        scheduleHotwordExtraction(from: text)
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
                    let msg = Self.formatRealtimeError("\(error)")
                    self.realtimeStartError = msg
                    _ = self.islandVM.showFeedback(message: msg, tone: .error, geometry: self.geometryProvider())
                    self.onPhaseChanged?()
                }
            }
        }
    }

    func handleRealtimeResult(_ result: RealtimeTranscriptResult) -> InsertionOutcome {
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
            scheduleHotwordExtraction(from: text)
            return outcome
        case .empty:
            resetActiveSessionState()
            _ = islandVM.showFeedback(message: "未检测到清晰语句", tone: .info, geometry: geometryProvider())
            return .deniedNoWrite(.cancelled)
        case .failed(let reason):
            let msg = Self.formatRealtimeError(realtimeStartError ?? reason)
            resetActiveSessionState()
            _ = islandVM.showFeedback(message: msg, tone: .error, geometry: geometryProvider())
            return .deniedNoWrite(.cancelled)
        }
    }

    private func scheduleHotwordExtraction(from text: String) {
        guard let postProcessor, let onHotwordsExtracted else { return }
        let config = configProvider()
        let existing = vocabularyProvider?() ?? []
        let candidates = MagpieCleanupClient.harvestHotwordCandidates(from: text, existing: existing)
        guard !candidates.isEmpty else {
            onHotwordStatus?("上次提取：无新候选词（当前仅扫英文/技术标识）")
            return
        }
        let statusCB = onHotwordStatus
        Task.detached(priority: .utility) {
            let extracted = await postProcessor.extractHotwords(
                from: text,
                existing: existing,
                config: config
            )
            await MainActor.run {
                if !extracted.isEmpty {
                    onHotwordsExtracted(extracted)
                }
                let detail = extracted.isEmpty ? "无高置信度热词" : extracted.joined(separator: ", ")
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
