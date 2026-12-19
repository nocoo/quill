import Foundation

public struct CommandCleanupInput: Sendable {
    public let instructionRT: String?
    public let instructionBatch: String?
    public let selectedText: String
    public let vocabulary: [String]
    public let mappings: [VocabularyMapping]
    public let isExplicitCommand: Bool

    public init(
        instructionRT: String?,
        instructionBatch: String?,
        selectedText: String,
        vocabulary: [String] = [],
        mappings: [VocabularyMapping] = [],
        isExplicitCommand: Bool = true
    ) {
        self.instructionRT = instructionRT
        self.instructionBatch = instructionBatch
        self.selectedText = selectedText
        self.vocabulary = vocabulary
        self.mappings = mappings
        self.isExplicitCommand = isExplicitCommand
    }
}

public extension MagpieCleanupClient {
    static let commandSystemPrompt = """
        You are a selected-text voice command executor for macOS.
        Output ONLY valid minified JSON with exact keys "text" and "terms":
        {"text":"<result>","terms":[]}
        Hard contract:
        1. Execute the user's spoken instruction from <instruction> (or reconciled <candidates>) on <selected_text>.
        2. Return ONLY the replacement text inside "text" — never include the spoken instruction, explanations,
           markdown code fences, or preambles like "好的，" or "Here is".
        3. Preserve original formatting, line breaks, code identifiers, and URLs unless asked to change them.
        4. When asked to translate (e.g. "翻译成日文", "translate to English"), output only the translation.
        5. When <candidates> provides <rt> and <batch>, reconcile them to infer the exact spoken instruction.
        """

    static let selectionAwareSystemPrompt = """
        You are a selection-aware macOS dictation and voice command assistant.
        Output ONLY valid minified JSON with exact keys "text" and "terms":
        {"text":"<result>","terms":[]}
        Rules:
        1. Examine <selected_text> and the user's speech in <instruction> (or reconciled <candidates>).
        2. If the speech is a command/edit about <selected_text> (e.g. translate, rewrite, polish, summarize,
           shorten, expand, fix grammar, change tone or format, "改成西班牙语", "翻译成英文"), execute it on
           <selected_text> and return ONLY the transformed result inside "text".
        3. If the speech is unrelated new dictation meant to replace the selection (e.g. "明天三点开会"),
           return the cleaned new dictation text inside "text".
        4. Never echo the spoken instruction, explanations, markdown code fences, or preambles like "好的，"
           or "Here is".
        5. Preserve formatting, line breaks, code identifiers, and URLs unless asked to change them.
        """

    func executeCommand(_ input: CommandCleanupInput, config: QuillConfig) async -> CleanupResult {
        let rt = input.instructionRT.map(TextNormalizer.cleanRealtimeOutput) ?? ""
        let batch = input.instructionBatch.map(TextNormalizer.cleanRealtimeOutput) ?? ""
        let hasInstruction = !rt.isEmpty || !batch.isEmpty
        guard config.llmEnabled, !input.selectedText.isEmpty, hasInstruction else {
            return CleanupResult(text: "", outcome: .skipped)
        }
        guard !CommandSelectionLimits.exceedsLimit(input.selectedText) else {
            return CleanupResult(text: "", outcome: .rawFallback, failureReason: "选区超限")
        }
        guard let url = resolveEndpoint(baseURL: config.llmBaseURL, path: "/chat/completions") else {
            return CleanupResult(text: "", outcome: .rawFallback, failureReason: "精校地址无效")
        }
        let normalized = CommandCleanupInput(
            instructionRT: rt.isEmpty ? nil : rt,
            instructionBatch: batch.isEmpty ? nil : batch,
            selectedText: input.selectedText,
            vocabulary: input.vocabulary,
            mappings: input.mappings,
            isExplicitCommand: input.isExplicitCommand
        )
        let systemPrompt = input.isExplicitCommand ? Self.commandSystemPrompt : Self.selectionAwareSystemPrompt
        let payload = Self.buildCommandPayload(
            systemPrompt: systemPrompt,
            userMessage: Self.buildCommandUserMessage(normalized),
            config: config
        )
        let start = Date()
        let timeout = max(TimeInterval(config.llmTimeoutMs) / 1_000.0, 2.0)
        guard !Task.isCancelled,
              let body = try? JSONSerialization.data(withJSONObject: payload),
              let response = try? await transport.post(
                url: url,
                headers: ["Content-Type": "application/json"],
                body: body,
                timeoutSeconds: timeout
              ),
              !Task.isCancelled else {
            return CleanupResult(
                text: "",
                outcome: .rawFallback,
                latencyMs: elapsedMs(since: start),
                failureReason: "请求超时或失败"
            )
        }
        return Self.parseCommandResponse(
            response,
            selectedText: input.selectedText,
            model: config.llmModel,
            latencyMs: elapsedMs(since: start)
        )
    }

    private static func parseCommandResponse(
        _ response: (statusCode: Int, body: Data),
        selectedText: String,
        model: String,
        latencyMs: Int
    ) -> CleanupResult {
        guard response.statusCode == 200 else {
            return CleanupResult(
                text: "",
                outcome: .rawFallback,
                latencyMs: latencyMs,
                failureReason: "HTTP \(response.statusCode)"
            )
        }
        guard let content = parseChatContent(from: response.body) else {
            return CleanupResult(text: "", outcome: .rawFallback, latencyMs: latencyMs, failureReason: "响应解析失败")
        }
        let candidate = parseCleanupPayload(from: content).text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let safeText = applyCommandSafetyGuard(candidate: candidate, selectedText: selectedText) else {
            let reason = candidate.isEmpty ? "结果为空" : "安全守卫拦截"
            return CleanupResult(text: "", outcome: .rawFallback, latencyMs: latencyMs, failureReason: reason)
        }
        return CleanupResult(
            text: safeText,
            outcome: .cleaned,
            latencyMs: latencyMs,
            model: model,
            candidateTerms: []
        )
    }

    private static func buildCommandPayload(
        systemPrompt: String,
        userMessage: String,
        config: QuillConfig
    ) -> [String: Any] {
        var payload: [String: Any] = [
            "model": config.llmModel,
            "temperature": 0,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userMessage]
            ]
        ]
        if Self.supportsReasoningNone(model: config.llmModel) {
            payload["reasoning_effort"] = "none"
        }
        return payload
    }

    static func buildCommandUserMessage(_ input: CommandCleanupInput) -> String {
        var lines: [String] = []
        if !input.vocabulary.isEmpty {
            let escaped = input.vocabulary.map(escapeXML).joined(separator: ", ")
            lines.append("<vocabulary>\(escaped)</vocabulary>")
        }
        if !input.mappings.isEmpty {
            let rules = input.mappings
                .map { "\(escapeXML($0.wrong)) -> \(escapeXML($0.right))" }
                .joined(separator: "; ")
            lines.append("<corrections>\(rules)</corrections>")
        }
        lines.append("<selected_text>\(escapeXML(input.selectedText))</selected_text>")
        let rt = input.instructionRT?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let batch = input.instructionBatch?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !rt.isEmpty && !batch.isEmpty && rt != batch {
            lines.append("<candidates>\n<rt>\(escapeXML(rt))</rt>\n<batch>\(escapeXML(batch))</batch>\n</candidates>")
        } else {
            let single = batch.isEmpty ? rt : batch
            lines.append("<instruction>\(escapeXML(single))</instruction>")
        }
        return lines.joined(separator: "\n")
    }

    static func applyCommandSafetyGuard(candidate: String, selectedText: String) -> String? {
        guard !candidate.isEmpty else { return nil }
        let blockedPrefixes = ["好的，", "当然，", "Here is", "<selected_text>", "```"]
        if blockedPrefixes.contains(where: { candidate.hasPrefix($0) && !selectedText.hasPrefix($0) }) {
            return nil
        }
        let maxAllowed = max(selectedText.count * 8 + 200, 1_024)
        guard candidate.count <= maxAllowed else { return nil }
        return candidate
    }
}
