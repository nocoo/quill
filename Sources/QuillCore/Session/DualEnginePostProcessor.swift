import Foundation

public struct DualEngineOutcome: Sendable, Equatable {
    public let result: RealtimeTranscriptResult
    public let batchMs: Int?
    public let llmMs: Int?
    public let strategyLabel: String
    public let candidateTerms: [String]
    public let didAttemptLLM: Bool
    public let realtimeText: String?
    public let batchText: String?
    public let llmTrace: HistoryLLMTrace?
    public let decisionMergeText: String?

    public init(
        result: RealtimeTranscriptResult,
        batchMs: Int?,
        llmMs: Int?,
        strategyLabel: String,
        candidateTerms: [String] = [],
        didAttemptLLM: Bool = false,
        realtimeText: String? = nil,
        batchText: String? = nil,
        llmTrace: HistoryLLMTrace? = nil,
        decisionMergeText: String? = nil
    ) {
        self.result = result
        self.batchMs = batchMs
        self.llmMs = llmMs
        self.strategyLabel = strategyLabel
        self.candidateTerms = candidateTerms
        self.didAttemptLLM = didAttemptLLM
        self.realtimeText = realtimeText
        self.batchText = batchText
        self.llmTrace = llmTrace
        self.decisionMergeText = decisionMergeText
    }
}

public enum DualEnginePostProcessor {
    private struct MergeRequest {
        let rt: String
        let batch: String
        let completeness: RealtimeCompleteness
        let batchMs: Int?
        let config: QuillConfig
        let vocabulary: [String]
        let mappings: [VocabularyMapping]
    }

    private struct CleanupRequest {
        let rtText: String?
        let batchText: String?
        let config: QuillConfig
        let vocabulary: [String]
        let mappings: [VocabularyMapping]
    }

    public static func runBatchOnly(
        wavData: Data,
        batchClient: any BatchTranscriptionClient,
        postProcessor: (any TranscriptPostProcessor)?,
        config: QuillConfig,
        vocabulary: [String] = [],
        mappings: [VocabularyMapping] = []
    ) async -> DualEngineOutcome {
        let batchStart = Date()
        let batchResult = await batchClient.transcribe(wavData: wavData)
        let batchMs = elapsedMs(since: batchStart)
        guard case .usable(let rawText, let completeness) = batchResult else {
            return DualEngineOutcome(result: batchResult, batchMs: batchMs, llmMs: nil, strategyLabel: "Batch")
        }
        let req = CleanupRequest(
            rtText: nil,
            batchText: rawText,
            config: config,
            vocabulary: vocabulary,
            mappings: mappings
        )
        let cleaned = await maybeCleanup(req, postProcessor: postProcessor)
        let label = cleaned.outcome == .cleaned ? "Batch+LLM" : "Batch"
        let llmMs = cleaned.outcome == .skipped ? nil : cleaned.latencyMs
        let attempted = cleaned.outcome != .skipped
        return DualEngineOutcome(
            result: .usable(text: cleaned.text, completeness: completeness),
            batchMs: batchMs,
            llmMs: llmMs,
            strategyLabel: label,
            candidateTerms: cleaned.candidateTerms,
            didAttemptLLM: attempted,
            batchText: TextNormalizer.cleanRealtimeOutput(rawText),
            llmTrace: makeLLMTrace(from: cleaned, fallbackModel: config.llmModel)
        )
    }

    public static func runHybrid(
        rtResult: RealtimeTranscriptResult,
        batchResult: RealtimeTranscriptResult,
        batchMs: Int?,
        postProcessor: (any TranscriptPostProcessor)?,
        config: QuillConfig,
        vocabulary: [String] = [],
        mappings: [VocabularyMapping] = []
    ) async -> DualEngineOutcome {
        let rtText = usableText(rtResult)
        let batchText = usableText(batchResult)
        let completeness: RealtimeCompleteness =
            isComplete(batchResult) || isComplete(rtResult) ? .complete : .partial
        guard rtText != nil || batchText != nil else {
            let fallback: RealtimeTranscriptResult =
                isFailure(batchResult) ? batchResult : (isFailure(rtResult) ? rtResult : .empty)
            return DualEngineOutcome(result: fallback, batchMs: batchMs, llmMs: nil, strategyLabel: "Hybrid")
        }
        if let rt = rtText, let batch = batchText {
            let req = MergeRequest(
                rt: rt,
                batch: batch,
                completeness: completeness,
                batchMs: batchMs,
                config: config,
                vocabulary: vocabulary,
                mappings: mappings
            )
            return await mergeBoth(req, postProcessor: postProcessor)
        }
        let single = batchText ?? rtText ?? ""
        let req = CleanupRequest(
            rtText: rtText,
            batchText: batchText,
            config: config,
            vocabulary: vocabulary,
            mappings: mappings
        )
        let cleaned = await maybeCleanup(req, postProcessor: postProcessor)
        let llmMs = cleaned.outcome == .skipped ? nil : cleaned.latencyMs
        let text = cleaned.text.isEmpty ? single : cleaned.text
        let label = cleaned.outcome == .cleaned ? "Hybrid单路+LLM" : "Hybrid单路"
        let attempted = cleaned.outcome != .skipped
        return DualEngineOutcome(
            result: .usable(text: text, completeness: completeness),
            batchMs: batchMs,
            llmMs: llmMs,
            strategyLabel: label,
            candidateTerms: cleaned.candidateTerms,
            didAttemptLLM: attempted,
            realtimeText: rtText,
            batchText: batchText,
            llmTrace: makeLLMTrace(from: cleaned, fallbackModel: config.llmModel)
        )
    }

    private static func mergeBoth(
        _ req: MergeRequest,
        postProcessor: (any TranscriptPostProcessor)?
    ) async -> DualEngineOutcome {
        guard let postProcessor, req.config.llmEnabled else {
            return DualEngineOutcome(
                result: .usable(text: req.batch, completeness: req.completeness),
                batchMs: req.batchMs,
                llmMs: nil,
                strategyLabel: "Hybrid(Batch)",
                realtimeText: req.rt,
                batchText: req.batch,
                llmTrace: HistoryLLMTrace(model: nil, outcome: CleanupOutcome.skipped.rawValue, cleanedText: nil)
            )
        }
        let hasExplicitLangCue = MagpieCleanupClient.detectExplicitLanguageDirective(req.batch) != nil
            || MagpieCleanupClient.detectExplicitLanguageDirective(req.rt) != nil
        let useLLMMerge = req.config.hybridMergeStrategy == .llmMerge
            || (req.config.hybridMergeStrategy == .decisionSelect
                && (req.config.outputLanguage != .auto || hasExplicitLangCue))
        if useLLMMerge {
            return await executeLLMMerge(req, postProcessor: postProcessor)
        }
        if req.config.hybridMergeStrategy == .decisionSelect {
            return await executeDecisionMerge(req, postProcessor: postProcessor)
        }
        return await executeBatchPreferredMerge(req, postProcessor: postProcessor)
    }

    private static func executeLLMMerge(
        _ req: MergeRequest,
        postProcessor: any TranscriptPostProcessor
    ) async -> DualEngineOutcome {
        let res = await postProcessor.cleanup(
            rtText: req.rt,
            batchText: req.batch,
            config: req.config,
            vocabulary: req.vocabulary,
            mappings: req.mappings
        )
        let label = res.outcome == .cleaned ? "Hybrid+LLM融合" : "Hybrid(回退)"
        return wrap(
            req,
            text: res.text,
            llmMs: res.latencyMs,
            label: label,
            terms: res.candidateTerms,
            didAttemptLLM: res.outcome != .skipped,
            llmTrace: makeLLMTrace(from: res, fallbackModel: req.config.llmModel)
        )
    }

    private static func executeDecisionMerge(
        _ req: MergeRequest,
        postProcessor: any TranscriptPostProcessor
    ) async -> DualEngineOutcome {
        let res = await postProcessor.selectWithDecision(
            rtText: req.rt,
            batchText: req.batch,
            config: req.config,
            vocabulary: req.vocabulary
        )
        let label = res.outcome == .decisionSelected ? "Hybrid+Decision" : "Hybrid(回退)"
        let decisionText = res.outcome == .decisionSelected ? res.text : nil
        return wrap(
            req,
            text: res.text,
            llmMs: res.latencyMs,
            label: label,
            llmTrace: makeLLMTrace(from: res, fallbackModel: MagpieCleanupClient.decisionModelID),
            decisionMergeText: decisionText
        )
    }

    private static func executeBatchPreferredMerge(
        _ req: MergeRequest,
        postProcessor: any TranscriptPostProcessor
    ) async -> DualEngineOutcome {
        let cleanupReq = CleanupRequest(
            rtText: nil,
            batchText: req.batch,
            config: req.config,
            vocabulary: req.vocabulary,
            mappings: req.mappings
        )
        let res = await maybeCleanup(cleanupReq, postProcessor: postProcessor)
        let llmMs = res.outcome == .skipped ? nil : res.latencyMs
        let label = res.outcome == .cleaned ? "Hybrid(Batch+LLM)" : "Hybrid(Batch)"
        return wrap(
            req,
            text: res.text,
            llmMs: llmMs,
            label: label,
            terms: res.candidateTerms,
            didAttemptLLM: res.outcome != .skipped,
            llmTrace: makeLLMTrace(from: res, fallbackModel: req.config.llmModel)
        )
    }

    private static func wrap(
        _ req: MergeRequest,
        text: String,
        llmMs: Int?,
        label: String,
        terms: [String] = [],
        didAttemptLLM: Bool = false,
        llmTrace: HistoryLLMTrace? = nil,
        decisionMergeText: String? = nil
    ) -> DualEngineOutcome {
        DualEngineOutcome(
            result: .usable(text: text, completeness: req.completeness),
            batchMs: req.batchMs,
            llmMs: llmMs,
            strategyLabel: label,
            candidateTerms: terms,
            didAttemptLLM: didAttemptLLM,
            realtimeText: req.rt,
            batchText: req.batch,
            llmTrace: llmTrace,
            decisionMergeText: decisionMergeText
        )
    }

    static func makeLLMTrace(from result: CleanupResult, fallbackModel: String?) -> HistoryLLMTrace {
        let cleanedText: String? = switch result.outcome {
        case .cleaned, .decisionSelected:
            result.text.isEmpty ? nil : result.text
        case .rawFallback, .skipped:
            nil
        }
        let failureReason = result.outcome == .rawFallback ? result.failureReason : nil
        return HistoryLLMTrace(
            model: result.model ?? (result.outcome == .skipped ? nil : fallbackModel),
            outcome: result.outcome.rawValue,
            cleanedText: cleanedText,
            latencyMs: result.outcome == .skipped ? nil : result.latencyMs,
            failureReason: failureReason
        )
    }

    private static func maybeCleanup(
        _ req: CleanupRequest,
        postProcessor: (any TranscriptPostProcessor)?
    ) async -> CleanupResult {
        let raw = TextNormalizer.cleanRealtimeOutput(req.batchText ?? req.rtText ?? "")
        guard !raw.isEmpty, let postProcessor, req.config.llmEnabled else {
            return CleanupResult(text: raw, outcome: .skipped)
        }
        return await postProcessor.cleanup(
            rtText: req.rtText,
            batchText: req.batchText,
            config: req.config,
            vocabulary: req.vocabulary,
            mappings: req.mappings
        )
    }

    private static func usableText(_ result: RealtimeTranscriptResult) -> String? {
        if case .usable(let text, _) = result {
            let clean = TextNormalizer.cleanRealtimeOutput(text)
            return clean.isEmpty ? nil : clean
        }
        return nil
    }

    private static func isComplete(_ result: RealtimeTranscriptResult) -> Bool {
        if case .usable(_, .complete) = result { return true }
        return false
    }

    private static func isFailure(_ result: RealtimeTranscriptResult) -> Bool {
        if case .failed = result { return true }
        return false
    }

    private static func elapsedMs(since start: Date) -> Int {
        max(0, Int(Date().timeIntervalSince(start) * 1_000.0))
    }
}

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
        mappings: [VocabularyMapping] = []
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
        case .failed(let reason):
            return HistoryRetranscribeResult(errorMessage: "批量转写失败 · \(reason)")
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
            let updated = DictationHistoryEntry(
                id: entry.id,
                createdAt: entry.createdAt,
                engineMode: entry.engineMode,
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
            return HistoryRetranscribeResult(updatedEntry: updated, keptHotwords: kept)
        }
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
