import Foundation

public extension RealtimeDictationClient {
    func waitUntilReady() async throws {}
}

extension DictationSessionCoordinator {
    func presentInsertionFeedback(outcome: InsertionOutcome, text: String, partialWarning: Bool) {
        lastTranscript = text
        switch outcome {
        case .insertedAX, .pastedHID:
            lastInsertedText = text
            if partialWarning {
                _ = islandVM.showFeedback(
                    message: "连接超时 · 已保留已确认片段",
                    tone: .warning,
                    geometry: geometryProvider()
                )
            } else {
                _ = islandVM.beginCollapse()
            }
        default:
            let detail = Self.denialFeedback(for: outcome)
            _ = islandVM.showFeedback(
                message: detail.message,
                tone: detail.tone,
                geometry: geometryProvider(),
                copyableText: text,
                persistent: true
            )
        }
    }

    private static func denialFeedback(for outcome: InsertionOutcome) -> (message: String, tone: FeedbackTone) {
        switch outcome {
        case .deniedNoWrite(.securityBlocked):
            return ("安全输入已锁定 · 未自动写入", .warning)
        case .deniedNoWrite(.targetFocusChanged), .deniedNoWrite(.targetSnapshotDrifted):
            return ("焦点已切换 · 未能自动写入", .warning)
        case .deniedNoWrite(.commandReplacementUnprovable):
            return ("未能验证原选区 · 请手动复制", .warning)
        case .deniedNoWrite(.permissionMissing):
            return ("缺少辅助功能/发键权限 · 请手动复制", .warning)
        case .deniedNoWrite(.unknownTarget):
            return ("未检测到活跃输入框 · 请手动复制", .warning)
        case .abortedModifiersHeld:
            return ("修饰键未松开 · 请手动复制", .warning)
        case .heldOnClipboardUnverified:
            return ("输入框未确认写入 · 请手动复制", .warning)
        default:
            return ("未能自动写入 · 请手动复制", .warning)
        }
    }

    public static func formatRealtimeError(_ raw: String, apiKey: String = "") -> String {
        if raw.contains("ip_not_allowed") {
            return "网关拦截 (403) · 请检查 IP/IPv6 白名单"
        }
        if raw.contains("401") || raw.contains("unauthorized") {
            return "API Key 无效 (401) · 请重新保存"
        }
        if raw.contains("missingAPIKey") || raw.contains("missing_api_key") || raw.contains("Missing") {
            return "未配置 Larky API Key"
        }
        if raw.contains("handshakeTimeout") || raw.contains("Timed out") {
            return "Larky 握手超时 · 请检查网络"
        }
        return "实时识别失败 · \(ErrorSanitizer.redact(raw, apiKey: apiKey).prefix(40))"
    }

    static func isSkipWaitEvent(_ event: ShortcutEvent) -> Bool {
        switch event {
        case .modifierPrimaryDown, .nonModifierPrimaryDown, .uiStopTap:
            return true
        default:
            return false
        }
    }

    private struct HotwordExtractionRequest: Sendable {
        let rtText: String?
        let batchText: String?
        let originalText: String
        let text: String
        let proposedTerms: [String]
        let correction: VocabularyMapping?
        let didUserEdit: Bool
        let needsFastPass: Bool
        let audioData: Data?
        let postProcessor: any TranscriptPostProcessor
        let config: QuillConfig
        let vocabularySnapshot: HotwordVocabulary
        let existing: [String]
        let mappings: [VocabularyMapping]
        let historyEntryID: UUID?
        let decisionCB: (@MainActor (PostEditDecisionOutcome) -> Void)?
        let hotwordCB: (@MainActor ([String]) -> Void)?
        let retiredCB: (@MainActor ([VocabularyRetirementSuggestion]) -> Void)?
        let correctionCB: (@MainActor (VocabularyMapping) -> Void)?
        let statusCB: (@MainActor (String) -> Void)?
        let historyDecisionCB: (@MainActor (UUID, [String], [String], String) -> Void)?
    }

    struct HotwordScheduleOptions {
        let proposedTerms: [String]
        let needsFastPass: Bool
        let historyEntryID: UUID?
        let observation: PostInsertObservationRequest?
        let rtText: String?
        let batchText: String?
        let audioData: Data?
        let historyStatusSeeded: Bool

        init(
            proposedTerms: [String] = [],
            needsFastPass: Bool = false,
            historyEntryID: UUID? = nil,
            observation: PostInsertObservationRequest? = nil,
            rtText: String? = nil,
            batchText: String? = nil,
            audioData: Data? = nil,
            historyStatusSeeded: Bool = false
        ) {
            self.proposedTerms = proposedTerms
            self.needsFastPass = needsFastPass
            self.historyEntryID = historyEntryID
            self.observation = observation
            self.rtText = rtText
            self.batchText = batchText
            self.audioData = audioData
            self.historyStatusSeeded = historyStatusSeeded
        }
    }

    func scheduleHotwordExtraction(
        from text: String,
        token: UInt64,
        options: HotwordScheduleOptions = HotwordScheduleOptions()
    ) {
        let config = configProvider()
        let hasSink = onVocabularyDecisionApplied != nil || onHotwordsExtracted != nil || onHotwordsRetired != nil
            || onVocabularyCorrectionLearned != nil || onHistoryDecisionUpdated != nil
        guard config.llmEnabled, let postProcessor, hasSink else { return }
        guard claimToken(&shadowOwnerTokens, token) else { return }
        let vocabSnapshot = vocabularySnapshotProvider?()
            ?? HotwordVocabulary(
                terms: vocabularyProvider?() ?? [],
                mappings: vocabularyMappingsProvider?() ?? []
            )
        let retainedAudio: Data? = config.decisionRoute == .googleNative
            ? MagpieCleanupClient.usableAudioData(from: options.audioData)
            : nil
        let baseRequest = HotwordExtractionRequest(
            rtText: options.rtText,
            batchText: options.batchText,
            originalText: text,
            text: text,
            proposedTerms: options.proposedTerms,
            correction: nil,
            didUserEdit: false,
            needsFastPass: options.needsFastPass,
            audioData: retainedAudio,
            postProcessor: postProcessor,
            config: config,
            vocabularySnapshot: vocabSnapshot,
            existing: vocabularyProvider?() ?? vocabSnapshot.terms,
            mappings: vocabularyMappingsProvider?() ?? vocabSnapshot.mappings,
            historyEntryID: options.historyEntryID,
            decisionCB: onVocabularyDecisionApplied,
            hotwordCB: onHotwordsExtracted,
            retiredCB: onHotwordsRetired,
            correctionCB: onVocabularyCorrectionLearned,
            statusCB: onHotwordStatus,
            historyDecisionCB: onHistoryDecisionUpdated
        )
        guard let observation = options.observation, let hooks = postInsertHooks else {
            Self.launchHotwordTask(baseRequest)
            return
        }
        if !options.historyStatusSeeded, let entryID = options.historyEntryID {
            onHistoryDecisionUpdated?(entryID, [], [], "观察编辑中…")
        }
        hooks.observe(observation) { [baseRequest] result in
            Self.handleObservationResult(result, base: baseRequest)
        }
    }

    private static func handleObservationResult(
        _ result: PostInsertObservationResult,
        base: HotwordExtractionRequest
    ) {
        switch result {
        case .unchanged:
            launchHotwordTask(base)
        case .abandoned:
            base.statusCB?("上次提取：已跳过（文本已删除）")
            if let entryID = base.historyEntryID {
                base.historyDecisionCB?(entryID, [], [], "未提取（文本已删除）")
            }
        case .edited(let finalText, let correction):
            let validProposed = base.proposedTerms.filter { finalText.localizedCaseInsensitiveContains($0) }
            let adjusted = HotwordExtractionRequest(
                rtText: base.rtText,
                batchText: base.batchText,
                originalText: base.originalText,
                text: finalText,
                proposedTerms: validProposed,
                correction: correction,
                didUserEdit: true,
                needsFastPass: false,
                audioData: base.audioData,
                postProcessor: base.postProcessor,
                config: base.config,
                vocabularySnapshot: base.vocabularySnapshot,
                existing: base.existing,
                mappings: base.mappings,
                historyEntryID: base.historyEntryID,
                decisionCB: base.decisionCB,
                hotwordCB: base.hotwordCB,
                retiredCB: base.retiredCB,
                correctionCB: base.correctionCB,
                statusCB: base.statusCB,
                historyDecisionCB: base.historyDecisionCB
            )
            launchHotwordTask(adjusted)
        }
    }

    private static func launchHotwordTask(_ request: HotwordExtractionRequest) {
        Task.detached(priority: .utility) {
            await Self.runHotwordExtraction(request)
        }
    }

    private static func runHotwordExtraction(_ req: HotwordExtractionRequest) async {
        guard !Task.isCancelled else { return }
        let prepared = await preparePostEditDecisionInputs(for: req)
        guard !Task.isCancelled else { return }
        guard !prepared.candidates.isEmpty || !prepared.corrections.isEmpty else {
            await MainActor.run {
                req.statusCB?("上次提取：未发现新候选热词")
                if let entryID = req.historyEntryID {
                    req.historyDecisionCB?(entryID, [], [], "未发现候选热词")
                }
            }
            return
        }
        let overlapping = req.vocabularySnapshot.overlappingUnlockedTerms(for: prepared.candidates)
        let decisionReq = PostEditDecisionRequest(
            rtText: req.rtText,
            batchText: req.batchText,
            originalText: req.originalText,
            editedText: prepared.workingText,
            candidates: prepared.candidates,
            corrections: prepared.corrections,
            existingVocabulary: req.vocabularySnapshot.stablePromptTerms,
            lockedTerms: req.vocabularySnapshot.lockedTermKeys,
            overlappingExisting: overlapping,
            audioData: req.audioData
        )
        let outcome = await req.postProcessor.evaluatePostEdit(decisionReq, config: req.config)
        guard !Task.isCancelled else { return }
        await MainActor.run {
            let hasMutations = !outcome.approvedCorrections.isEmpty
                || !outcome.keptTerms.isEmpty
                || !outcome.retiredTerms.isEmpty
            if hasMutations, let decisionCB = req.decisionCB {
                decisionCB(outcome)
            } else {
                for approved in outcome.approvedCorrections { req.correctionCB?(approved) }
                if !outcome.keptTerms.isEmpty { req.hotwordCB?(outcome.keptTerms) }
                if !outcome.retiredTerms.isEmpty { req.retiredCB?(outcome.retiredTerms) }
            }
            let summary = Self.formatDecisionSummary(candidates: prepared.candidates, outcome: outcome)
            req.statusCB?("上次提取：\(summary)")
            if let entryID = req.historyEntryID {
                req.historyDecisionCB?(entryID, prepared.candidates, outcome.keptTerms, summary)
            }
        }
    }

    private struct PreparedPostEditDecision {
        let workingText: String
        let candidates: [String]
        let corrections: [VocabularyMapping]
    }

    private static func preparePostEditDecisionInputs(
        for req: HotwordExtractionRequest
    ) async -> PreparedPostEditDecision {
        var workingText = req.text
        var terms = req.proposedTerms
        var corrections: [VocabularyMapping] = []
        if req.didUserEdit {
            let proposalReq = PostEditProposalRequest(
                rtText: req.rtText,
                batchText: req.batchText,
                insertedText: req.originalText,
                editedText: req.text,
                existingVocabulary: req.existing
            )
            if let proposed = await req.postProcessor.proposePostEditCandidates(proposalReq, config: req.config) {
                terms.append(contentsOf: proposed.terms)
                terms.append(contentsOf: proposed.mappings.map(\.right))
                corrections = proposed.mappings
            } else if let localCorrection = req.correction {
                terms.append(localCorrection.right)
                corrections = [localCorrection]
            }
        } else if req.needsFastPass {
            let fast = await req.postProcessor.cleanup(
                rtText: nil,
                batchText: req.text,
                config: req.config,
                vocabulary: req.existing,
                mappings: req.mappings
            )
            if !fast.text.isEmpty { workingText = fast.text }
            terms.append(contentsOf: fast.candidateTerms)
        }
        let candidates = MagpieCleanupClient.mergeHotwordCandidates(
            proposed: terms,
            transcript: workingText,
            existing: req.existing,
            excluded: req.vocabularySnapshot.retiredTermKeys
        )
        return PreparedPostEditDecision(workingText: workingText, candidates: candidates, corrections: corrections)
    }

    private static func formatDecisionSummary(
        candidates: [String],
        outcome: PostEditDecisionOutcome
    ) -> String {
        var parts: [String] = []
        if outcome.backend == .googleAudio {
            parts.append("音频裁决")
        } else if outcome.backend == .googleText {
            parts.append("Google 裁决")
        }
        if !outcome.approvedCorrections.isEmpty {
            let text = outcome.approvedCorrections.map(\.displayText).joined(separator: "，")
            parts.append("已学习纠错：\(text)")
        }
        if !candidates.isEmpty {
            let detail = outcome.keptTerms.isEmpty ? "Decision 未保留" : outcome.keptTerms.joined(separator: ", ")
            parts.append("候选 \(candidates.count) → 保留 \(outcome.keptTerms.count)（\(detail)）")
        }
        if !outcome.retiredTerms.isEmpty {
            let retiredNames = outcome.retiredTerms.map(\.term).joined(separator: ", ")
            parts.append("移出冗余：\(retiredNames)")
        }
        return parts.isEmpty ? "未保留新词或纠错" : parts.joined(separator: " · ")
    }

    func tryDispatchTriggerWord(
        text: String,
        trace: SessionHistoryTrace? = nil,
        token: UInt64? = nil
    ) -> Bool {
        guard let executor = triggerCommandExecutor,
              let match = TriggerWordMatcher.match(transcript: text, rules: configProvider().triggerWords) else {
            return false
        }
        let effectiveTrace = trace ?? SessionHistoryTrace(
            engineMode: activeEngineMode ?? configProvider().engineMode,
            kind: .trigger,
            strategyLabel: "触发词「\(match.rule.phrase)」",
            realtimeText: text
        )
        let audioData = takeSessionAudio(forToken: token ?? realtimeSessionToken)
        lastTranscript = match.payload
        resetActiveSessionState()
        let phrase = match.rule.phrase
        _ = islandVM.showFeedback(
            message: "已触发「\(phrase)」· 发送中",
            tone: .info,
            geometry: geometryProvider(),
            copyableText: match.payload
        )
        let onCompleted = onTriggerCompleted
        Task { @MainActor [weak self] in
            let result = await executor.execute(rule: match.rule, payload: match.payload)
            guard let self else { return }
            self.recordTriggerHistory(
                phrase: phrase,
                payload: match.payload,
                trace: effectiveTrace,
                succeeded: result.succeeded,
                detail: result.detail,
                audioData: audioData
            )
            self.presentTriggerResult(phrase: phrase, payload: match.payload, result: result)
            onCompleted?()
        }
        return true
    }

    private func presentTriggerResult(phrase: String, payload: String, result: TriggerCommandResult) {
        if result.succeeded {
            _ = islandVM.showFeedback(
                message: "已发送至「\(phrase)」",
                tone: .info,
                geometry: geometryProvider(),
                copyableText: payload
            )
        } else {
            let reason = result.detail.isEmpty ? "执行失败" : result.detail
            _ = islandVM.showFeedback(
                message: "触发「\(phrase)」失败 · \(reason)",
                tone: .error,
                geometry: geometryProvider(),
                copyableText: payload,
                persistent: true
            )
        }
    }

    public var isReadyToSpeak: Bool {
        let isListening = islandVM.phase == .listeningCompact || islandVM.phase == .listeningExpanded
        return isListening && isCloudSessionActive && !islandVM.isConnecting
    }

    func notifyReadyToSpeakIfListening(token: UInt64) {
        guard token == realtimeSessionToken, isReadyToSpeak, readyNotifiedToken != token else { return }
        readyNotifiedToken = token
        onReadyToSpeak?()
    }

    func launchRealtimeClient(_ client: any RealtimeDictationClient, token: UInt64) {
        Task { [weak self] in
            do {
                try await client.start()
                try await client.waitUntilReady()
                await MainActor.run {
                    guard let self, token == self.realtimeSessionToken else { return }
                    self.islandVM.isConnecting = false
                    self.notifyReadyToSpeakIfListening(token: token)
                }
            } catch {
                await MainActor.run {
                    guard let self, token == self.realtimeSessionToken else { return }
                    self.islandVM.isConnecting = false
                    if self.activeEngineMode == .hybrid && self.batchClientFactory != nil {
                        self.islandVM.isBatchFallback = true
                        self.notifyReadyToSpeakIfListening(token: token)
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

    func makeBatchClient(config: QuillConfig) -> (any BatchTranscriptionClient)? {
        guard let credentialProvider, let batchClientFactory else { return nil }
        let creds = credentialProvider.resolve(preferredBaseURL: config.larkyBaseURL)
        guard let apiKey = creds.apiKey, !apiKey.isEmpty else { return nil }
        let phrases = vocabularyProvider?() ?? []
        return batchClientFactory(MaiBatchConfig(baseURL: creds.baseURL, apiKey: apiKey, phrases: phrases))
    }

    func runOptionalBatch(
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
