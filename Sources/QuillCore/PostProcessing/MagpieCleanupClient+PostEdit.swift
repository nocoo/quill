import Foundation

public extension MagpieCleanupClient {
    static let googleDecisionModelID = "gemini-decision-2"
    static let maxDecisionAudioBytes = 4 * 1_024 * 1_024
    static let minHotwordConfidence = 0.60
    static let minCorrectionConfidence = 0.75

    static let postEditProposalSystemPrompt = """
        You analyze a macOS voice-dictation post-edit trace to propose clean whole-word dictionary candidates.
        Output ONLY valid minified JSON with exact keys "terms" and "mappings":
        {"terms":["<proper noun or tech term>"],"mappings":[{"wrong":"<wrong word>","right":"<right word>"}]}
        Hard contract:
        1. Extract ONLY complete whole words or phrases (especially Chinese/English proper nouns, brand names,
           device names, person names, or technical terms) — NEVER output partial character fragments.
           Example: "小灭火器" -> "小米遥控器", "张伟" -> "张玮", "TypeBliss" -> "Typeless".
        2. "terms": 0 to 10 proper nouns, brands, products, or technical terms appearing verbatim in <user_final>.
           Exclude ordinary words, time/number words, XML tag labels, and terms already in <existing_vocabulary>.
        3. "mappings": 0 to 5 concise whole-word pairs where the user replaced <wrong> (appearing in <inserted>,
           <rt>, or <batch>) with <right> (appearing in <user_final>). Skip full-sentence rewrites.
        4. No markdown fences, no extra keys, no explanations.
        """

    func proposePostEditCandidates(
        _ request: PostEditProposalRequest,
        config: QuillConfig
    ) async -> PostEditProposalResult? {
        guard config.llmEnabled, !Task.isCancelled,
              let url = resolveEndpoint(baseURL: config.llmBaseURL, path: "/chat/completions") else {
            return nil
        }
        var payload: [String: Any] = [
            "model": config.llmModel,
            "temperature": 0,
            "messages": [
                ["role": "system", "content": Self.postEditProposalSystemPrompt],
                ["role": "user", "content": Self.buildPostEditProposalMessage(request)]
            ]
        ]
        if Self.supportsReasoningNone(model: config.llmModel) {
            payload["reasoning_effort"] = "none"
        }
        guard let body = try? JSONSerialization.data(withJSONObject: payload),
              let response = try? await transport.post(
                url: url,
                headers: ["Content-Type": "application/json"],
                body: body,
                timeoutSeconds: TimeInterval(config.llmTimeoutMs) / 1_000.0
              ),
              !Task.isCancelled,
              response.statusCode == 200,
              let content = Self.parseChatContent(from: response.body) else {
            return nil
        }
        return Self.parsePostEditProposal(from: content, request: request)
    }

    func evaluatePostEdit(
        _ request: PostEditDecisionRequest,
        config: QuillConfig
    ) async -> PostEditDecisionOutcome {
        let hasWork = !request.candidates.isEmpty
            || !request.corrections.isEmpty
            || !request.overlappingExisting.isEmpty
        guard config.llmEnabled, hasWork, !Task.isCancelled else {
            return PostEditDecisionOutcome()
        }
        if config.decisionRoute == .googleNative,
           let creds = googleDecisionCredentials?.resolveGoogleDecision(),
           let apiKey = creds.apiKey, !apiKey.isEmpty,
           let googleURL = resolveEndpoint(baseURL: creds.baseURL, path: "/decisions"),
           let direct = await evaluateViaGoogleDecision(
            request: request,
            url: googleURL,
            apiKey: apiKey,
            config: config
           ) {
            return direct
        }
        return await evaluateViaMagpieDecision(request: request, config: config)
    }
}

extension MagpieCleanupClient {
    private static let disallowedMappingPunctuation = CharacterSet(charactersIn: "。！？；，、,.!?;:\n\r\t")

    private func evaluateViaGoogleDecision(
        request: PostEditDecisionRequest,
        url: URL,
        apiKey: String,
        config: QuillConfig
    ) async -> PostEditDecisionOutcome? {
        let hasUsableAudio = Self.usableAudioData(from: request.audioData) != nil
        let payload = Self.buildGooglePostEditDecisionPayload(
            request: request,
            model: Self.googleDecisionModelID
        )
        guard let body = try? JSONSerialization.data(
            withJSONObject: payload,
            options: [.withoutEscapingSlashes]
        ) else { return nil }
        let timeout = max(TimeInterval(config.llmTimeoutMs) / 1_000.0, 10.0)
        guard let response = try? await transport.post(
            url: url,
            headers: [
                "Content-Type": "application/json",
                "x-goog-api-key": apiKey
            ],
            body: body,
            timeoutSeconds: timeout
        ), !Task.isCancelled, response.statusCode == 200 else {
            return nil
        }
        return Self.parseGooglePostEditDecisionAnswers(
            from: response.body,
            request: request,
            backend: hasUsableAudio ? .googleAudio : .googleText
        )
    }

    private func evaluateViaMagpieDecision(
        request: PostEditDecisionRequest,
        config: QuillConfig
    ) async -> PostEditDecisionOutcome {
        guard !Task.isCancelled,
              let url = resolveEndpoint(baseURL: config.llmBaseURL, path: "/decisions") else {
            return PostEditDecisionOutcome()
        }
        let payload = Self.buildMagpiePostEditDecisionPayload(request: request)
        guard let body = try? JSONSerialization.data(withJSONObject: payload),
              let response = try? await transport.post(
                url: url,
                headers: ["Content-Type": "application/json"],
                body: body,
                timeoutSeconds: TimeInterval(config.llmTimeoutMs) / 1_000.0
              ),
              !Task.isCancelled,
              response.statusCode == 200 else {
            return PostEditDecisionOutcome()
        }
        return Self.parseMagpiePostEditDecisionAnswers(
            from: response.body,
            request: request
        )
    }

    static func usableAudioData(from data: Data?) -> Data? {
        guard let data,
              data.count > DictationHistoryEntry.wavHeaderBytes,
              data.count <= maxDecisionAudioBytes else {
            return nil
        }
        return data
    }

    static func buildPostEditProposalMessage(_ request: PostEditProposalRequest) -> String {
        var lines: [String] = []
        if let rt = trimmedNonEmpty(request.rtText) {
            lines.append("<rt>\(escapeXML(rt))</rt>")
        }
        if let batch = trimmedNonEmpty(request.batchText) {
            lines.append("<batch>\(escapeXML(batch))</batch>")
        }
        lines.append("<inserted>\(escapeXML(request.insertedText))</inserted>")
        lines.append("<user_final>\(escapeXML(request.editedText))</user_final>")
        if !request.existingVocabulary.isEmpty {
            let vocab = request.existingVocabulary.prefix(80).map(escapeXML).joined(separator: ", ")
            lines.append("<existing_vocabulary>\(vocab)</existing_vocabulary>")
        }
        return lines.joined(separator: "\n")
    }

    static func parsePostEditProposal(
        from raw: String,
        request: PostEditProposalRequest
    ) -> PostEditProposalResult? {
        let stripped = stripCodeFences(raw)
        guard let data = stripped.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let existingKeys = Set(request.existingVocabulary.map { $0.lowercased() })
        let sanitizedTerms = sanitizeProposedTerms(
            obj["terms"] as? [String] ?? [],
            editedText: request.editedText,
            existingKeys: existingKeys
        )
        let sanitizedMappings = sanitizeProposedMappings(
            obj["mappings"] as? [[String: Any]] ?? [],
            request: request
        )
        return PostEditProposalResult(terms: sanitizedTerms, mappings: sanitizedMappings)
    }

    private static func sanitizeProposedTerms(
        _ rawTerms: [String],
        editedText: String,
        existingKeys: Set<String>
    ) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in rawTerms {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 40,
                  editedText.localizedCaseInsensitiveContains(trimmed) else {
                continue
            }
            let key = trimmed.lowercased()
            guard !existingKeys.contains(key), seen.insert(key).inserted else { continue }
            result.append(trimmed)
            if result.count >= 12 { break }
        }
        return result
    }

    private static func sanitizeProposedMappings(
        _ rawMappings: [[String: Any]],
        request: PostEditProposalRequest
    ) -> [VocabularyMapping] {
        let sourceTexts = [request.insertedText, request.rtText ?? "", request.batchText ?? ""]
        var seen = Set<String>()
        var result: [VocabularyMapping] = []
        for item in rawMappings {
            guard let rawWrong = item["wrong"] as? String,
                  let rawRight = item["right"] as? String else { continue }
            let wrong = rawWrong.trimmingCharacters(in: .whitespacesAndNewlines)
            let right = rawRight.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isValidProposedMapping(
                wrong: wrong,
                right: right,
                editedText: request.editedText,
                sourceTexts: sourceTexts
            ) else { continue }
            guard seen.insert(wrong.lowercased()).inserted else { continue }
            result.append(VocabularyMapping(wrong: wrong, right: right))
            if result.count >= 5 { break }
        }
        return result
    }

    private static func isValidProposedMapping(
        wrong: String,
        right: String,
        editedText: String,
        sourceTexts: [String]
    ) -> Bool {
        guard !wrong.isEmpty, !right.isEmpty,
              wrong.count <= 24, right.count <= 24,
              wrong.lowercased() != right.lowercased(),
              wrong.rangeOfCharacter(from: disallowedMappingPunctuation) == nil,
              right.rangeOfCharacter(from: disallowedMappingPunctuation) == nil,
              wrong.split(separator: " ").count <= 3,
              right.split(separator: " ").count <= 3 else {
            return false
        }
        guard editedText.localizedCaseInsensitiveContains(right),
              sourceTexts.contains(where: { $0.localizedCaseInsensitiveContains(wrong) }) else {
            return false
        }
        return true
    }

    static func buildFourStageTrace(request: PostEditDecisionRequest) -> String {
        let rtLine = trimmedNonEmpty(request.rtText) ?? "(none)"
        let batchLine = trimmedNonEmpty(request.batchText) ?? "(none)"
        let finalLine = request.editedText == request.originalText ? "(unchanged)" : request.editedText
        var lines = [
            "Dictation Pipeline Trace:",
            "[1] Streaming ASR (MAI-2-RT): \(rtLine)",
            "[2] Batch ASR (MAI-2.5):      \(batchLine)",
            "[3] LLM Cleaned (Inserted):   \(request.originalText)",
            "[4] User Post-Edit Final:     \(finalLine)"
        ]
        if !request.existingVocabulary.isEmpty {
            let formatted = request.existingVocabulary.map { term -> String in
                request.lockedTerms.contains(term.lowercased()) ? "\(term) [locked]" : term
            }
            lines.append("Existing Vocabulary: \(formatted.joined(separator: ", "))")
        }
        return lines.joined(separator: "\n")
    }

    static func buildMagpiePostEditDecisionPayload(request: PostEditDecisionRequest) -> [String: Any] {
        var questions: [[String: Any]] = request.candidates.map { token in
            [
                "type": "choice",
                "instructions": hotwordInstructions(for: token, hasAudio: false),
                "choices": hotwordCriteriaList().map { ["value": $0.key, "description": $0.description] }
            ]
        }
        for mapping in request.corrections {
            questions.append([
                "type": "choice",
                "instructions": correctionInstructions(for: mapping, hasAudio: false),
                "choices": correctionCriteriaList().map { ["value": $0.key, "description": $0.description] }
            ])
        }
        let auditChoices = auditCriteriaList().map { ["value": $0.key, "description": $0.description] }
        for overlap in request.overlappingExisting {
            questions.append([
                "type": "choice",
                "instructions": overlapInstructions(for: overlap),
                "choices": auditChoices
            ])
        }
        return [
            "model": decisionModelID,
            "input": buildFourStageTrace(request: request),
            "questions": questions
        ]
    }

    static func buildGooglePostEditDecisionPayload(
        request: PostEditDecisionRequest,
        model: String
    ) -> [String: Any] {
        let trace = buildFourStageTrace(request: request)
        let audio = usableAudioData(from: request.audioData)
        let hasAudio = audio != nil
        var inputBlocks: [[String: Any]] = []
        if let audio {
            inputBlocks.append([
                "type": "audio",
                "mime_type": "audio/wav",
                "data": audio.base64EncodedString()
            ])
        }
        inputBlocks.append(["type": "text", "text": trace])
        let hotwordCriteria = Dictionary(uniqueKeysWithValues: hotwordCriteriaList().map { ($0.key, $0.description) })
        let editCriteria = Dictionary(uniqueKeysWithValues: correctionCriteriaList().map { ($0.key, $0.description) })
        let overlapCriteria = Dictionary(uniqueKeysWithValues: auditCriteriaList().map { ($0.key, $0.description) })
        var questions: [String: Any] = [:]
        for (idx, token) in request.candidates.enumerated() {
            questions["term_\(idx)"] = [
                "type": "choice",
                "instructions": hotwordInstructions(for: token, hasAudio: hasAudio),
                "criteria": hotwordCriteria
            ]
        }
        for (idx, mapping) in request.corrections.enumerated() {
            questions["edit_\(idx)"] = [
                "type": "choice",
                "instructions": correctionInstructions(for: mapping, hasAudio: hasAudio),
                "criteria": editCriteria
            ]
        }
        for (idx, overlap) in request.overlappingExisting.enumerated() {
            questions["overlap_\(idx)"] = [
                "type": "choice",
                "instructions": overlapInstructions(for: overlap),
                "criteria": overlapCriteria
            ]
        }
        return [
            "model": model,
            "input": inputBlocks,
            "questions": questions
        ]
    }

    static func parseMagpiePostEditDecisionAnswers(
        from data: Data,
        request: PostEditDecisionRequest,
        minHotwordConfidence: Double = minHotwordConfidence,
        minCorrectionConfidence: Double = minCorrectionConfidence,
        minRetireConfidence: Double = minRetireConfidence
    ) -> PostEditDecisionOutcome {
        let expectedCount = request.candidates.count + request.corrections.count + request.overlappingExisting.count
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let answers = obj["answers"] as? [[String: Any]],
              answers.count == expectedCount else {
            return PostEditDecisionOutcome()
        }
        var kept: [String] = []
        for idx in 0..<request.candidates.count {
            let choice = answers[idx]["choice"] as? String
            let confidence = (answers[idx]["confidence"] as? Double) ?? 0
            if choice == "save_hotword" && confidence >= minHotwordConfidence {
                kept.append(request.candidates[idx])
            }
        }
        var approved: [VocabularyMapping] = []
        let corrOffset = request.candidates.count
        for idx in 0..<request.corrections.count {
            let answer = answers[corrOffset + idx]
            let choice = answer["choice"] as? String
            let confidence = (answer["confidence"] as? Double) ?? 0
            if choice == "asr_misrecognition" && confidence >= minCorrectionConfidence {
                approved.append(request.corrections[idx])
            }
        }
        let overlapAnswers = Array(answers.dropFirst(corrOffset + request.corrections.count))
        let retired = resolveOverlapRetirements(
            checks: request.overlappingExisting,
            answers: overlapAnswers,
            keptTerms: kept,
            minRetireConfidence: minRetireConfidence
        )
        return PostEditDecisionOutcome(
            keptTerms: kept,
            approvedCorrections: approved,
            retiredTerms: retired,
            backend: .magpie
        )
    }

    static func parseGooglePostEditDecisionAnswers(
        from data: Data,
        request: PostEditDecisionRequest,
        backend: DecisionBackend,
        minHotwordConfidence: Double = minHotwordConfidence,
        minCorrectionConfidence: Double = minCorrectionConfidence,
        minRetireConfidence: Double = minRetireConfidence
    ) -> PostEditDecisionOutcome? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let answers = obj["answers"] as? [String: [String: Any]] else {
            return nil
        }
        var kept: [String] = []
        for (idx, token) in request.candidates.enumerated() {
            guard let answer = answers["term_\(idx)"] else { continue }
            let choice = answer["choice"] as? String
            let confidence = (answer["confidence"] as? Double) ?? 0
            if choice == "save_hotword" && confidence >= minHotwordConfidence {
                kept.append(token)
            }
        }
        var approved: [VocabularyMapping] = []
        for (idx, mapping) in request.corrections.enumerated() {
            guard let answer = answers["edit_\(idx)"] else { continue }
            let choice = answer["choice"] as? String
            let confidence = (answer["confidence"] as? Double) ?? 0
            if choice == "asr_misrecognition" && confidence >= minCorrectionConfidence {
                approved.append(mapping)
            }
        }
        let overlapAnswers: [[String: Any]] = request.overlappingExisting.indices.map {
            answers["overlap_\($0)"] ?? [:]
        }
        let retired = resolveOverlapRetirements(
            checks: request.overlappingExisting,
            answers: overlapAnswers,
            keptTerms: kept,
            minRetireConfidence: minRetireConfidence
        )
        return PostEditDecisionOutcome(
            keptTerms: kept,
            approvedCorrections: approved,
            retiredTerms: retired,
            backend: backend
        )
    }

    private static func hotwordInstructions(for token: String, hasAudio: Bool) -> String {
        let base = "Classify candidate term '\(token)' for the personal ASR hotword dictionary."
        return hasAudio ? "\(base) If audio is provided, verify pronunciation when unchanged." : base
    }

    private static func correctionInstructions(for mapping: VocabularyMapping, hasAudio: Bool) -> String {
        let base = "Classify why the user edited '\(mapping.wrong)' to '\(mapping.right)' right after dictation."
        return hasAudio ? "\(base) Listen to the audio to verify what the speaker actually pronounced." : base
    }

    private static func trimmedNonEmpty(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func stripCodeFences(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("```") else { return trimmed }
        let lines = trimmed.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count >= 3 else { return trimmed }
        return lines.dropFirst().dropLast().joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
