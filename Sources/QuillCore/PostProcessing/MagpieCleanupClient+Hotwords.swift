import Foundation

public extension MagpieCleanupClient {
    static func harvestHotwordCandidates(from text: String, existing: [String] = []) -> [String] {
        let existingKeys = Set(existing.map { $0.lowercased() })
        let stopwords: Set<String> = [
            "the", "and", "for", "with", "this", "that", "from", "are", "was", "you", "your",
            "can", "not", "but", "have", "has", "will", "would", "could", "should", "just",
            "also", "then", "into", "onto", "what", "when", "where", "here", "there", "need",
            "want", "make", "use", "get", "let", "run", "test", "yes", "now", "all", "one", "two"
        ]
        var seen = Set<String>()
        var result: [String] = []
        var buffer = ""
        let flush = {
            let trimmed = buffer.trimmingCharacters(in: CharacterSet(charactersIn: "._-/"))
            buffer = ""
            guard trimmed.count >= 2, trimmed.rangeOfCharacter(from: .letters) != nil else { return }
            let key = trimmed.lowercased()
            guard !stopwords.contains(key), !existingKeys.contains(key), seen.insert(key).inserted else { return }
            result.append(trimmed)
        }
        for scalar in text.unicodeScalars {
            if isIdentifierScalar(scalar) {
                buffer.unicodeScalars.append(scalar)
            } else if !buffer.isEmpty {
                flush()
            }
        }
        if !buffer.isEmpty { flush() }
        return Array(result.prefix(40))
    }

    static func mergeHotwordCandidates(proposed: [String], transcript: String, existing: [String] = []) -> [String] {
        let existingKeys = Set(existing.map { $0.lowercased() })
        var seen = Set<String>()
        var merged: [String] = []
        for raw in proposed + harvestHotwordCandidates(from: transcript, existing: existing) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 40 else { continue }
            let key = trimmed.lowercased()
            guard !existingKeys.contains(key), seen.insert(key).inserted else { continue }
            merged.append(trimmed)
        }
        return Array(merged.prefix(40))
    }
}

extension MagpieCleanupClient {
    static func buildAlignedPairs(rt: String, batch: String) -> [(rt: String, batch: String)] {
        let rtParts = splitSentences(rt)
        let batchParts = splitSentences(batch)
        if rtParts.count == batchParts.count && !rtParts.isEmpty {
            return Array(zip(rtParts, batchParts))
        }
        return [(rt: rt, batch: batch)]
    }

    static func buildDecisionPayload(pairs: [(rt: String, batch: String)], vocabulary: [String]) -> [String: Any] {
        var inputLines: [String] = []
        if !vocabulary.isEmpty {
            inputLines.append("Vocabulary: \(vocabulary.joined(separator: ", "))")
        }
        var questions: [[String: Any]] = []
        for (idx, pair) in pairs.enumerated() {
            let num = idx + 1
            inputLines.append("S\(num): A=\(pair.rt) | B=\(pair.batch)")
            questions.append([
                "type": "choice",
                "instructions": "For S\(num), choose the more accurate ASR transcription.",
                "choices": [
                    ["value": "A", "description": "RT candidate A is more accurate"],
                    ["value": "B", "description": "Batch candidate B is more accurate"]
                ]
            ])
        }
        return [
            "model": decisionModelID,
            "input": inputLines.joined(separator: "\n"),
            "questions": questions
        ]
    }

    static func parseDecisionChoices(from data: Data, expectedCount: Int) -> [String]? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let answers = obj["answers"] as? [[String: Any]],
              answers.count == expectedCount else {
            return nil
        }
        let choices = answers.compactMap { $0["choice"] as? String }
        return choices.count == expectedCount ? choices : nil
    }

    static func isIdentifierScalar(_ scalar: UnicodeScalar) -> Bool {
        let val = scalar.value
        return (48...57).contains(val) || (65...90).contains(val) || (97...122).contains(val)
            || val == 46 || val == 45 || val == 47 || val == 95
    }

    static func buildHotwordDecisionPayload(transcript: String, candidates: [String]) -> [String: Any] {
        let questions: [[String: Any]] = candidates.map { token in
            [
                "type": "choice",
                "instructions": "Is '\(token)' a proper noun, product name, identifier, or domain hotword?",
                "choices": [
                    ["value": "keep", "description": "Save as ASR hotword"],
                    ["value": "drop", "description": "Skip ordinary word or noise"]
                ]
            ]
        }
        return [
            "model": decisionModelID,
            "input": "Transcript: \(transcript)\nCandidates: \(candidates.joined(separator: ", "))",
            "questions": questions
        ]
    }

    static func parseHotwordAnswers(from data: Data, candidates: [String], minConfidence: Double) -> [String] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let answers = obj["answers"] as? [[String: Any]],
              answers.count == candidates.count else {
            return []
        }
        var kept: [String] = []
        for (candidate, answer) in zip(candidates, answers) {
            let choice = answer["choice"] as? String
            let confidence = (answer["confidence"] as? Double) ?? 0
            if choice == "keep" && confidence >= minConfidence {
                kept.append(candidate)
            }
        }
        return kept
    }
}
