import Foundation

public struct VocabularyRetirementSuggestion: Sendable, Equatable {
    public let term: String
    public let reason: HotwordRetireReason
    public let supersededBy: String?
    public let confidence: Double

    public init(
        term: String,
        reason: HotwordRetireReason,
        supersededBy: String? = nil,
        confidence: Double = 1.0
    ) {
        self.term = term
        self.reason = reason
        self.supersededBy = supersededBy
        self.confidence = confidence
    }
}

public struct VocabularyAuditRequest: Sendable, Equatable {
    public let entries: [HotwordEntry]

    public init(entries: [HotwordEntry]) {
        self.entries = entries
    }
}

public struct VocabularyAuditOutcome: Sendable, Equatable {
    public let retired: [VocabularyRetirementSuggestion]
    public let auditedCount: Int
    public let backend: DecisionBackend?
    public let succeeded: Bool

    public init(
        retired: [VocabularyRetirementSuggestion] = [],
        auditedCount: Int = 0,
        backend: DecisionBackend? = nil,
        succeeded: Bool = false
    ) {
        self.retired = retired
        self.auditedCount = auditedCount
        self.backend = backend
        self.succeeded = succeeded
    }
}

public extension MagpieCleanupClient {
    static let minRetireConfidence = 0.70

    func auditVocabulary(
        _ request: VocabularyAuditRequest,
        config: QuillConfig
    ) async -> VocabularyAuditOutcome {
        let unlocked = request.entries.filter { !$0.isLocked }
        guard config.llmEnabled, !unlocked.isEmpty, !Task.isCancelled else {
            return VocabularyAuditOutcome(auditedCount: 0, succeeded: unlocked.isEmpty && config.llmEnabled)
        }
        if config.decisionRoute == .googleNative,
           let creds = googleDecisionCredentials?.resolveGoogleDecision(),
           let apiKey = creds.apiKey, !apiKey.isEmpty,
           let googleURL = resolveEndpoint(baseURL: creds.baseURL, path: "/decisions"),
           let direct = await auditViaGoogleDecision(
            entries: request.entries,
            unlocked: unlocked,
            url: googleURL,
            apiKey: apiKey,
            config: config
           ) {
            return direct
        }
        return await auditViaMagpieDecision(entries: request.entries, unlocked: unlocked, config: config)
    }
}

extension MagpieCleanupClient {
    static func hotwordCriteriaList() -> [(key: String, description: String)] {
        [
            (
                "save_hotword",
                "Specific brand, product, proper noun, or code identifier confirmed in User Post-Edit Final"
                    + " (or clearly spoken when unchanged)"
            ),
            (
                "redundant_with_existing",
                "Already covered as a sub-word, variant, or duplicate of a term in Existing Vocabulary"
            ),
            ("generic_word", "Common word, verb, number, or general term not needing a custom hotword"),
            (
                "asr_conflict",
                "Misheard ASR word, unconfirmed RT/Batch conflict, or word absent from User Post-Edit Final"
            )
        ]
    }

    static func correctionCriteriaList() -> [(key: String, description: String)] {
        [
            (
                "asr_misrecognition",
                "Speaker actually said something matching the new word, and ASR misrecognized it — save mapping"
            ),
            (
                "meaning_change",
                "Speaker actually said the original word, then intentionally changed facts, numbers, or wording"
            ),
            ("unclear", "Not enough evidence to determine")
        ]
    }

    static func auditCriteriaList() -> [(key: String, description: String)] {
        [
            (
                "keep_hotword",
                "Distinct project, brand, product, person, or code hotword that benefits ASR/LLM recognition on its own"
                    + " (keep rare domain names even if hits=0)"
            ),
            (
                "prune_redundant",
                "Sub-word, fragment, or duplicate already covered by a fuller compound term in the vocabulary"
                    + " (e.g. Base or CI when Base CI exists)"
            ),
            (
                "prune_generic",
                "Common everyday word or mainstream tech term (e.g. Google, API, push, Mac, Chrome)"
                    + " that ASR already recognizes accurately"
            ),
            (
                "prune_noise",
                "Garbled fragment, standalone number, keyboard key name (fn, ESC), or accidental artifact"
            )
        ]
    }

    static func overlapInstructions(for check: VocabularyOverlapCheck) -> String {
        "Audit existing term '\(check.existing)' alongside candidate compound '\(check.candidate)' in the dictionary."
    }

    static func resolveOverlapRetirements(
        checks: [VocabularyOverlapCheck],
        answers: [[String: Any]],
        keptTerms: [String],
        minRetireConfidence: Double
    ) -> [VocabularyRetirementSuggestion] {
        guard checks.count == answers.count else { return [] }
        let keptKeys = Set(keptTerms.map { $0.lowercased() })
        var retired: [VocabularyRetirementSuggestion] = []
        for (check, answer) in zip(checks, answers) {
            guard let reason = retireReason(for: answer["choice"] as? String) else { continue }
            let confidence = (answer["confidence"] as? Double) ?? 0
            guard confidence >= minRetireConfidence else { continue }
            if reason == .redundant && !keptKeys.contains(check.candidate.lowercased()) {
                continue
            }
            retired.append(VocabularyRetirementSuggestion(
                term: check.existing,
                reason: reason,
                supersededBy: reason == .redundant ? check.candidate : nil,
                confidence: confidence
            ))
        }
        return retired
    }

    static func retireReason(for choice: String?) -> HotwordRetireReason? {
        switch choice {
        case "prune_redundant": .redundant
        case "prune_generic": .generic
        case "prune_noise": .noise
        default: nil
        }
    }

    static func buildVocabularyAuditContext(entries: [HotwordEntry]) -> String {
        let items = entries.map { entry -> String in
            let lockTag = entry.isLocked ? " [locked]" : ""
            return "\(entry.term) (hits=\(entry.hitCount)\(lockTag))"
        }
        return """
        Audit this CN+EN developer ASR hotword dictionary (max \(HotwordVocabulary.maxTerms) terms).
        Retired terms move to a reversible Retired list, so keep a clean, non-redundant active dictionary.
        Note: hits=0 alone is NOT a reason to retire rare brand, project, or code names.

        Active Vocabulary:
        \(items.joined(separator: ", "))
        """
    }

    static func buildGoogleVocabularyAuditPayload(
        entries: [HotwordEntry],
        unlocked: [HotwordEntry],
        model: String
    ) -> [String: Any] {
        let criteria = Dictionary(uniqueKeysWithValues: auditCriteriaList().map { ($0.key, $0.description) })
        var questions: [String: Any] = [:]
        for (idx, entry) in unlocked.enumerated() {
            questions["audit_\(idx)"] = [
                "type": "choice",
                "instructions": "Should '\(entry.term)' stay active or move to the Retired list?",
                "criteria": criteria
            ]
        }
        return [
            "model": model,
            "input": [["type": "text", "text": buildVocabularyAuditContext(entries: entries)]],
            "questions": questions
        ]
    }

    static func buildMagpieVocabularyAuditPayload(
        entries: [HotwordEntry],
        unlocked: [HotwordEntry]
    ) -> [String: Any] {
        let choices = auditCriteriaList().map { ["value": $0.key, "description": $0.description] }
        let questions: [[String: Any]] = unlocked.map { entry in
            [
                "type": "choice",
                "instructions": "Should '\(entry.term)' stay active or move to the Retired list?",
                "choices": choices
            ]
        }
        return [
            "model": decisionModelID,
            "input": buildVocabularyAuditContext(entries: entries),
            "questions": questions
        ]
    }

    static func parseGoogleVocabularyAuditAnswers(
        from data: Data,
        unlocked: [HotwordEntry],
        minRetireConfidence: Double = minRetireConfidence
    ) -> VocabularyAuditOutcome? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let answers = obj["answers"] as? [String: [String: Any]] else {
            return nil
        }
        var retired: [VocabularyRetirementSuggestion] = []
        for (idx, entry) in unlocked.enumerated() {
            guard let answer = answers["audit_\(idx)"],
                  let reason = retireReason(for: answer["choice"] as? String) else {
                continue
            }
            let confidence = (answer["confidence"] as? Double) ?? 0
            if confidence >= minRetireConfidence {
                retired.append(VocabularyRetirementSuggestion(
                    term: entry.term,
                    reason: reason,
                    confidence: confidence
                ))
            }
        }
        return VocabularyAuditOutcome(
            retired: retired,
            auditedCount: unlocked.count,
            backend: .googleText,
            succeeded: true
        )
    }

    static func parseMagpieVocabularyAuditAnswers(
        from data: Data,
        unlocked: [HotwordEntry],
        minRetireConfidence: Double = minRetireConfidence
    ) -> VocabularyAuditOutcome? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let answers = obj["answers"] as? [[String: Any]],
              answers.count == unlocked.count else {
            return nil
        }
        var retired: [VocabularyRetirementSuggestion] = []
        for (idx, entry) in unlocked.enumerated() {
            guard let reason = retireReason(for: answers[idx]["choice"] as? String) else { continue }
            let confidence = (answers[idx]["confidence"] as? Double) ?? 0
            if confidence >= minRetireConfidence {
                retired.append(VocabularyRetirementSuggestion(
                    term: entry.term,
                    reason: reason,
                    confidence: confidence
                ))
            }
        }
        return VocabularyAuditOutcome(
            retired: retired,
            auditedCount: unlocked.count,
            backend: .magpie,
            succeeded: true
        )
    }

    private func auditViaGoogleDecision(
        entries: [HotwordEntry],
        unlocked: [HotwordEntry],
        url: URL,
        apiKey: String,
        config: QuillConfig
    ) async -> VocabularyAuditOutcome? {
        let payload = Self.buildGoogleVocabularyAuditPayload(
            entries: entries,
            unlocked: unlocked,
            model: Self.googleDecisionModelID
        )
        guard let body = try? JSONSerialization.data(
            withJSONObject: payload,
            options: [.withoutEscapingSlashes]
        ) else { return nil }
        let timeout = max(TimeInterval(config.llmTimeoutMs) / 1_000.0, 20.0)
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
        return Self.parseGoogleVocabularyAuditAnswers(from: response.body, unlocked: unlocked)
    }

    private func auditViaMagpieDecision(
        entries: [HotwordEntry],
        unlocked: [HotwordEntry],
        config: QuillConfig
    ) async -> VocabularyAuditOutcome {
        guard !Task.isCancelled,
              let url = resolveEndpoint(baseURL: config.llmBaseURL, path: "/decisions") else {
            return VocabularyAuditOutcome()
        }
        let payload = Self.buildMagpieVocabularyAuditPayload(entries: entries, unlocked: unlocked)
        let timeout = max(TimeInterval(config.llmTimeoutMs) / 1_000.0, 20.0)
        guard let body = try? JSONSerialization.data(withJSONObject: payload),
              let response = try? await transport.post(
                url: url,
                headers: ["Content-Type": "application/json"],
                body: body,
                timeoutSeconds: timeout
              ),
              !Task.isCancelled,
              response.statusCode == 200,
              let parsed = Self.parseMagpieVocabularyAuditAnswers(from: response.body, unlocked: unlocked) else {
            return VocabularyAuditOutcome()
        }
        return parsed
    }
}
