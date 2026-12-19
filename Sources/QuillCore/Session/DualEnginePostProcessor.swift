import Foundation

public struct DualEngineOutcome: Sendable, Equatable {
    public let result: RealtimeTranscriptResult
    public let batchMs: Int?
    public let llmMs: Int?
    public let strategyLabel: String
    public let candidateTerms: [String]
    public let didAttemptLLM: Bool

    public init(
        result: RealtimeTranscriptResult,
        batchMs: Int?,
        llmMs: Int?,
        strategyLabel: String,
        candidateTerms: [String] = [],
        didAttemptLLM: Bool = false
    ) {
        self.result = result
        self.batchMs = batchMs
        self.llmMs = llmMs
        self.strategyLabel = strategyLabel
        self.candidateTerms = candidateTerms
        self.didAttemptLLM = didAttemptLLM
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
            didAttemptLLM: attempted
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
            didAttemptLLM: attempted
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
                strategyLabel: "Hybrid(Batch)"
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
            didAttemptLLM: res.outcome != .skipped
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
        return wrap(req, text: res.text, llmMs: res.latencyMs, label: label)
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
            didAttemptLLM: res.outcome != .skipped
        )
    }

    private static func wrap(
        _ req: MergeRequest,
        text: String,
        llmMs: Int?,
        label: String,
        terms: [String] = [],
        didAttemptLLM: Bool = false
    ) -> DualEngineOutcome {
        DualEngineOutcome(
            result: .usable(text: text, completeness: req.completeness),
            batchMs: req.batchMs,
            llmMs: llmMs,
            strategyLabel: label,
            candidateTerms: terms,
            didAttemptLLM: didAttemptLLM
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
