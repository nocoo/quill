import Foundation

extension MagpieCleanupClient {
    struct ChunkBatchConfig {
        let url: URL
        let config: QuillConfig
        let vocabulary: [String]
        let mappings: [VocabularyMapping]
    }

    struct SingleCleanupRequest {
        let rtText: String?
        let batchText: String?
        let fallback: String
        let batch: ChunkBatchConfig
        let chunk: TranscriptChunk?
    }

    func runSingleCleanup(_ req: SingleCleanupRequest, timeoutOverride: TimeInterval? = nil) async -> CleanupResult {
        let userMessage = Self.buildUserMessage(for: req)
        var payload: [String: Any] = [
            "model": req.batch.config.llmModel,
            "temperature": 0,
            "messages": [
                ["role": "system", "content": Self.systemPrompt],
                ["role": "user", "content": userMessage]
            ]
        ]
        if Self.supportsReasoningNone(model: req.batch.config.llmModel) {
            payload["reasoning_effort"] = "none"
        }
        let start = Date()
        let timeout = timeoutOverride ?? (TimeInterval(req.batch.config.llmTimeoutMs) / 1_000.0)
        guard timeout > 0.05, !Task.isCancelled,
              let body = try? JSONSerialization.data(withJSONObject: payload),
              let response = try? await transport.post(
                url: req.batch.url,
                headers: ["Content-Type": "application/json"],
                body: body,
                timeoutSeconds: timeout
              ),
              !Task.isCancelled,
              response.statusCode == 200,
              let content = Self.parseChatContent(from: response.body) else {
            return CleanupResult(text: req.fallback, outcome: .rawFallback, latencyMs: elapsedMs(since: start))
        }
        let parsed = Self.parseCleanupPayload(from: content)
        let normalized = TextNormalizer.cleanRealtimeOutput(parsed.text)
        let guarded = Self.applySafetyGuard(
            candidate: normalized,
            rawReference: req.fallback,
            outputLanguage: req.batch.config.outputLanguage
        )
        guard let safeText = guarded else {
            return CleanupResult(text: req.fallback, outcome: .rawFallback, latencyMs: elapsedMs(since: start))
        }
        return CleanupResult(
            text: safeText,
            outcome: .cleaned,
            latencyMs: elapsedMs(since: start),
            model: req.batch.config.llmModel,
            candidateTerms: parsed.terms
        )
    }

    func runChunkedCleanup(
        chunks: [TranscriptChunk],
        rtChunks: [String?],
        fallback: String,
        batch: ChunkBatchConfig
    ) async -> CleanupResult {
        let start = Date()
        let totalBudget = max(TimeInterval(batch.config.llmTimeoutMs) / 1_000.0 * 1.8, 2.0)
        let deadline = start.addingTimeInterval(totalBudget)
        let clock = ContinuousClock()
        let monoDeadline = clock.now.advanced(by: .milliseconds(Int(totalBudget * 1_000)))
        var ordered = Array(repeating: "", count: chunks.count)
        var terms: [String] = []
        let plan = ChunkCollectionPlan(
            chunks: chunks,
            rtChunks: rtChunks,
            deadline: deadline,
            monoDeadline: monoDeadline,
            batch: batch
        )
        let failed = await collectChunks(plan: plan, ordered: &ordered, terms: &terms)
        let elapsed = elapsedMs(since: start)
        let merged = TranscriptChunker.merge(
            chunks: chunks,
            outputs: ordered,
            outputLanguage: batch.config.outputLanguage
        )
        guard !failed, !merged.isEmpty else {
            return CleanupResult(text: fallback, outcome: .rawFallback, latencyMs: elapsed)
        }
        return CleanupResult(
            text: merged,
            outcome: .cleaned,
            latencyMs: elapsed,
            model: batch.config.llmModel,
            candidateTerms: Array(terms.prefix(24))
        )
    }

    private struct ChunkCollectionPlan {
        let chunks: [TranscriptChunk]
        let rtChunks: [String?]
        let deadline: Date
        let monoDeadline: ContinuousClock.Instant
        let batch: ChunkBatchConfig
    }

    private func collectChunks(
        plan: ChunkCollectionPlan,
        ordered: inout [String],
        terms: inout [String]
    ) async -> Bool {
        let clock = ContinuousClock()
        var nextIndex = 0
        var failed = false
        await withTaskGroup(of: (Int, CleanupResult).self) { group in
            group.addTask {
                try? await clock.sleep(until: plan.monoDeadline)
                return (-1, CleanupResult(text: "", outcome: .skipped))
            }
            let addNext: (inout TaskGroup<(Int, CleanupResult)>) -> Void = { grp in
                guard nextIndex < plan.chunks.count else { return }
                let idx = nextIndex
                nextIndex += 1
                self.enqueueChunk(
                    plan.chunks[idx],
                    rtText: plan.rtChunks[idx],
                    deadline: plan.deadline,
                    batch: plan.batch,
                    into: &grp
                )
            }
            for _ in 0..<min(Self.maxConcurrentChunks, plan.chunks.count) { addNext(&group) }
            while let (idx, res) = await group.next() {
                guard idx >= 0, res.outcome == .cleaned, clock.now < plan.monoDeadline else {
                    failed = true
                    group.cancelAll()
                    break
                }
                ordered[idx] = res.text
                terms.append(contentsOf: res.candidateTerms)
                if nextIndex < plan.chunks.count {
                    addNext(&group)
                } else if ordered.allSatisfy({ !$0.isEmpty }) {
                    group.cancelAll()
                    break
                }
            }
        }
        return failed
    }

    func enqueueChunk(
        _ chunk: TranscriptChunk,
        rtText: String?,
        deadline: Date,
        batch: ChunkBatchConfig,
        into group: inout TaskGroup<(Int, CleanupResult)>
    ) {
        group.addTask {
            let remaining = deadline.timeIntervalSinceNow
            let req = SingleCleanupRequest(
                rtText: rtText,
                batchText: chunk.text,
                fallback: chunk.text,
                batch: batch,
                chunk: chunk
            )
            let timeout = min(TimeInterval(batch.config.llmTimeoutMs) / 1_000.0, remaining)
            return (chunk.index, await self.runSingleCleanup(req, timeoutOverride: timeout))
        }
    }

    static func alignChunkRTCandidates(
        rtText: String?,
        batchText: String?,
        chunks: [TranscriptChunk]
    ) -> [String?] {
        let hasHardSlice = chunks.contains { $0.leadingSeam == .hardSlice || $0.trailingSeam == .hardSlice }
        guard !hasHardSlice,
              let rtClean = rtText.map(TextNormalizer.cleanRealtimeOutput), !rtClean.isEmpty,
              let batchClean = batchText.map(TextNormalizer.cleanRealtimeOutput), !batchClean.isEmpty,
              rtClean != batchClean else {
            return Array(repeating: nil, count: chunks.count)
        }
        let rtSentences = splitAlignmentSentences(rtClean)
        let batchSentences = splitAlignmentSentences(batchClean)
        guard !rtSentences.isEmpty, rtSentences.count == batchSentences.count else {
            return Array(repeating: nil, count: chunks.count)
        }
        var offset = 0
        var aligned: [String?] = []
        for chunk in chunks {
            let chunkCount = splitAlignmentSentences(chunk.text).count
            guard chunkCount > 0, offset + chunkCount <= rtSentences.count else {
                return Array(repeating: nil, count: chunks.count)
            }
            aligned.append(rtSentences[offset..<(offset + chunkCount)].joined())
            offset += chunkCount
        }
        return offset == rtSentences.count ? aligned : Array(repeating: nil, count: chunks.count)
    }

    static func splitAlignmentSentences(_ text: String) -> [String] {
        let chars = Array(text)
        var result: [String] = []
        var start = 0
        var idx = 0
        while idx < chars.count {
            let ch = chars[idx]
            let next = idx + 1 < chars.count ? chars[idx + 1] : nil
            let isASCIIEnd = ".!?".contains(ch) && (next == nil || next?.isWhitespace == true)
            idx += 1
            if "。！？；;\n".contains(ch) || isASCIIEnd {
                let piece = String(chars[start..<idx]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !piece.isEmpty { result.append(piece) }
                start = idx
            }
        }
        if start < chars.count {
            let tail = String(chars[start...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !tail.isEmpty { result.append(tail) }
        }
        return result
    }

    func preferredFallback(rtText: String?, batchText: String?) -> String {
        let batch = batchText.map(TextNormalizer.cleanRealtimeOutput) ?? ""
        if !batch.isEmpty { return batch }
        return rtText.map(TextNormalizer.cleanRealtimeOutput) ?? ""
    }

    func resolveEndpoint(baseURL: String, path: String) -> URL? {
        let trimmed = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty, (try? LarkyEndpointResolver.resolve(trimmed)) != nil else {
            return nil
        }
        return URL(string: "\(trimmed)\(path)")
    }

    func elapsedMs(since start: Date) -> Int {
        max(0, Int(Date().timeIntervalSince(start) * 1_000.0))
    }

    static func supportsReasoningNone(model: String) -> Bool {
        model == "group/fast"
            || model == "group/steering"
            || model == "auto/deepseek-v4-pro"
            || model == "auto/gpt-6-luna"
    }

    static func buildUserMessage(for req: SingleCleanupRequest) -> String {
        var lines: [String] = []
        let langTag: String = switch req.batch.config.outputLanguage {
        case .auto: "auto"
        case .english: "English"
        case .chinese: "Simplified Chinese"
        }
        lines.append("<output_language>\(langTag)</output_language>")
        if !req.batch.vocabulary.isEmpty {
            let escaped = req.batch.vocabulary.map(escapeXML).joined(separator: ", ")
            lines.append("<vocabulary>\(escaped)</vocabulary>")
        }
        if !req.batch.mappings.isEmpty {
            let rules = req.batch.mappings
                .map { "\(escapeXML($0.wrong)) -> \(escapeXML($0.right))" }
                .joined(separator: "; ")
            lines.append("<corrections>\(rules)</corrections>")
        }
        if let context = req.chunk?.precedingContext, !context.isEmpty {
            lines.append("<context>\(escapeXML(context))</context>")
        }
        if req.chunk?.leadingSeam?.isMidSentence == true || req.chunk?.trailingSeam?.isMidSentence == true {
            lines.append("<seam>mid-sentence split; preserve boundary clauses</seam>")
        }
        let rt = req.rtText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let batch = req.batchText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !rt.isEmpty && !batch.isEmpty && rt != batch {
            lines.append("<candidates>\n<rt>\(escapeXML(rt))</rt>\n<batch>\(escapeXML(batch))</batch>\n</candidates>")
        } else {
            let single = batch.isEmpty ? rt : batch
            lines.append("<transcript>\(escapeXML(single))</transcript>")
        }
        return lines.joined(separator: "\n")
    }

    static func parseChatContent(from data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              obj["error"] == nil,
              let choices = obj["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else {
            return nil
        }
        return content
    }
}
