import Foundation

public extension DualEnginePostProcessor {
    struct HistoryRetranscribeResult: Sendable, Equatable {
        public let updatedEntry: DictationHistoryEntry?
        public let keptHotwords: [String]
        public let errorMessage: String?

        public init(
            updatedEntry: DictationHistoryEntry? = nil,
            keptHotwords: [String] = [],
            errorMessage: String? = nil
        ) {
            self.updatedEntry = updatedEntry
            self.keptHotwords = keptHotwords
            self.errorMessage = errorMessage
        }
    }

    static func retranscribeHistoryEntry(
        _ entry: DictationHistoryEntry,
        wavData: Data,
        batchClient: any BatchTranscriptionClient,
        postProcessor: (any TranscriptPostProcessor)?,
        config: QuillConfig,
        vocabulary: [String] = [],
        mappings: [VocabularyMapping] = [],
        providerDisplayName: String? = nil
    ) async -> HistoryRetranscribeResult {
        let outcome = await runBatchOnly(
            wavData: wavData,
            batchClient: batchClient,
            postProcessor: postProcessor,
            config: config,
            vocabulary: vocabulary,
            mappings: mappings
        )
        switch outcome.result {
        case .failed(let failure):
            let name = providerDisplayName ?? failure.provider.rawValue.uppercased()
            let alert = SpeechErrorPresenter.present(
                failure: failure,
                context: SpeechErrorPresentationContext(providerName: name)
            )
            return HistoryRetranscribeResult(errorMessage: alert.islandMessage ?? alert.detailGuidance)
        case .empty:
            return HistoryRetranscribeResult(errorMessage: "批量转写未识别到有效语音")
        case .usable(let rawText, _):
            let finalText = TextNormalizer.cleanRealtimeOutput(rawText)
            guard !finalText.isEmpty else {
                return HistoryRetranscribeResult(errorMessage: "批量转写未识别到有效语音")
            }
            let decisionInput = RetranscribeDecisionInput(
                rtText: entry.realtimeText,
                batchText: outcome.batchText,
                finalText: finalText,
                proposedTerms: outcome.candidateTerms,
                wavData: wavData
            )
            let (decisionTrace, kept) = await buildRetranscribeDecision(
                decisionInput, postProcessor: postProcessor, config: config, vocabulary: vocabulary
            )
            let updated = makeRetranscribedEntry(
                from: entry,
                outcome: outcome,
                finalText: finalText,
                decisionTrace: decisionTrace,
                provider: config.speechProvider
            )
            return HistoryRetranscribeResult(updatedEntry: updated, keptHotwords: kept)
        }
    }

    private static func makeRetranscribedEntry(
        from entry: DictationHistoryEntry,
        outcome: DualEngineOutcome,
        finalText: String,
        decisionTrace: HistoryDecisionTrace,
        provider: SpeechProviderID
    ) -> DictationHistoryEntry {
        DictationHistoryEntry(
            id: entry.id,
            createdAt: entry.createdAt,
            engineMode: entry.engineMode,
            realtimeProvider: entry.realtimeProvider,
            batchProvider: provider,
            kind: entry.kind,
            strategyLabel: "重跑 · \(outcome.strategyLabel)",
            finalText: finalText,
            realtimeText: entry.realtimeText,
            batchText: outcome.batchText ?? finalText,
            selectedSourceText: entry.selectedSourceText,
            llmTrace: outcome.llmTrace,
            decisionTrace: decisionTrace,
            insertionStatus: "已重跑 · 待复制",
            insertionSucceeded: true,
            latencySummary: makeRetranscribeLatencySummary(outcome),
            audioFileName: entry.audioFileName,
            audioDurationSeconds: entry.audioDurationSeconds
        )
    }

    private struct RetranscribeDecisionInput {
        let rtText: String?
        let batchText: String?
        let finalText: String
        let proposedTerms: [String]
        let wavData: Data
    }

    private static func buildRetranscribeDecision(
        _ input: RetranscribeDecisionInput,
        postProcessor: (any TranscriptPostProcessor)?,
        config: QuillConfig,
        vocabulary: [String]
    ) async -> (HistoryDecisionTrace, [String]) {
        guard config.llmEnabled, let postProcessor else {
            return (HistoryDecisionTrace(statusSummary: config.llmEnabled ? "未触发" : "未启用"), [])
        }
        let candidates = MagpieCleanupClient.mergeHotwordCandidates(
            proposed: input.proposedTerms,
            transcript: input.finalText,
            existing: vocabulary
        )
        guard !candidates.isEmpty else {
            return (HistoryDecisionTrace(statusSummary: "未发现候选热词"), [])
        }
        let req = PostEditDecisionRequest(
            rtText: input.rtText,
            batchText: input.batchText,
            originalText: input.finalText,
            editedText: input.finalText,
            candidates: candidates,
            audioData: input.wavData
        )
        let decision = await postProcessor.evaluatePostEdit(req, config: config)
        let kept = decision.keptTerms
        let prefix = decision.backend == .googleAudio ? "音频裁决 · " : ""
        let summary = kept.isEmpty
            ? "\(prefix)候选 \(candidates.count) → 保留 0（Decision 未保留）"
            : "\(prefix)候选 \(candidates.count) → 保留 \(kept.count)（\(kept.joined(separator: ", "))）"
        let trace = HistoryDecisionTrace(
            hotwordCandidates: candidates,
            keptHotwords: kept,
            statusSummary: summary
        )
        return (trace, kept)
    }

    private static func makeRetranscribeLatencySummary(_ outcome: DualEngineOutcome) -> String {
        var parts = ["重跑(\(outcome.strategyLabel))"]
        if let batchMs = outcome.batchMs { parts.append("Batch \(batchMs)ms") }
        if let llmMs = outcome.llmMs { parts.append("整理 \(llmMs)ms") }
        return parts.joined(separator: " · ")
    }
}
