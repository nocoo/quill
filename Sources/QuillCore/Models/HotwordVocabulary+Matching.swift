import Foundation

public struct VocabularyOverlapCheck: Sendable, Equatable {
    public let existing: String
    public let candidate: String

    public init(existing: String, candidate: String) {
        self.existing = existing
        self.candidate = candidate
    }
}

public extension HotwordVocabulary {
    @discardableResult
    mutating func recordHits(in text: String, at now: Date = Date()) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !entries.isEmpty else { return [] }
        let matchedIndices = Self.longestMatchEntryIndices(in: trimmed, entries: entries)
        guard !matchedIndices.isEmpty else { return [] }
        var matchedTerms: [String] = []
        for idx in matchedIndices {
            entries[idx].hitCount += 1
            if let existingLast = entries[idx].lastUsedAt {
                entries[idx].lastUsedAt = max(existingLast, now)
            } else {
                entries[idx].lastUsedAt = now
            }
            matchedTerms.append(entries[idx].term)
        }
        return matchedTerms
    }

    mutating func backfillHits(from historyEntries: [DictationHistoryEntry]) {
        guard !didBackfillHitsFromHistory else { return }
        let chronological = historyEntries.sorted { $0.createdAt < $1.createdAt }
        for item in chronological {
            let text = item.finalText.isEmpty ? (item.batchText ?? item.realtimeText ?? "") : item.finalText
            if !text.isEmpty {
                _ = recordHits(in: text, at: item.createdAt)
            }
        }
        didBackfillHitsFromHistory = true
    }

    func overlappingUnlockedTerms(for candidates: [String], limit: Int = 8) -> [VocabularyOverlapCheck] {
        guard !candidates.isEmpty, !entries.isEmpty, limit > 0 else { return [] }
        let candidateTokens: [(term: String, tokens: Set<String>)] = candidates.compactMap { raw in
            let tokens = Self.normalizedTokens(for: raw)
            guard tokens.count >= 2 else { return nil }
            return (raw, tokens)
        }
        guard !candidateTokens.isEmpty else { return [] }
        var seenExisting = Set<String>()
        var checks: [VocabularyOverlapCheck] = []
        for entry in entries where !entry.isLocked {
            let existingTokens = Self.normalizedTokens(for: entry.term)
            guard !existingTokens.isEmpty else { continue }
            for cand in candidateTokens {
                guard existingTokens.count < cand.tokens.count,
                      existingTokens.isSubset(of: cand.tokens),
                      seenExisting.insert(entry.id).inserted else {
                    continue
                }
                checks.append(VocabularyOverlapCheck(existing: entry.term, candidate: cand.term))
                if checks.count >= limit { return checks }
                break
            }
        }
        return checks
    }

    static func sortAndFilter(
        _ entries: [HotwordEntry],
        query: String,
        order: HotwordSortOrder,
        referenceDate: Date = Date()
    ) -> [HotwordEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = trimmed.isEmpty
            ? entries
            : entries.filter { $0.term.lowercased().contains(trimmed) }
        return filtered.sorted { lhs, rhs in
            compareEntries(lhs, rhs, order: order, referenceDate: referenceDate)
        }
    }
}

private extension HotwordVocabulary {
    static func compareEntries(
        _ lhs: HotwordEntry,
        _ rhs: HotwordEntry,
        order: HotwordSortOrder,
        referenceDate: Date
    ) -> Bool {
        switch order {
        case .heat:
            compareByHeat(lhs, rhs, referenceDate: referenceDate)
        case .recent:
            compareByRecent(lhs, rhs)
        case .newest:
            lhs.createdAt != rhs.createdAt
                ? lhs.createdAt > rhs.createdAt
                : lhs.term.localizedCaseInsensitiveCompare(rhs.term) == .orderedAscending
        case .name:
            lhs.term.localizedCaseInsensitiveCompare(rhs.term) == .orderedAscending
        }
    }

    static func compareByHeat(_ lhs: HotwordEntry, _ rhs: HotwordEntry, referenceDate: Date) -> Bool {
        let leftScore = lhs.heatScore(referenceDate: referenceDate)
        let rightScore = rhs.heatScore(referenceDate: referenceDate)
        if abs(leftScore - rightScore) > 0.0001 { return leftScore > rightScore }
        if lhs.isLocked != rhs.isLocked { return lhs.isLocked }
        return lhs.term.localizedCaseInsensitiveCompare(rhs.term) == .orderedAscending
    }

    static func compareByRecent(_ lhs: HotwordEntry, _ rhs: HotwordEntry) -> Bool {
        switch (lhs.lastUsedAt, rhs.lastUsedAt) {
        case (let lDate?, let rDate?) where lDate != rDate: lDate > rDate
        case (.some, .none): true
        case (.none, .some): false
        default: lhs.createdAt > rhs.createdAt
        }
    }

    static func longestMatchEntryIndices(in text: String, entries: [HotwordEntry]) -> [Int] {
        let orderedIndices = entries.indices.sorted { lhs, rhs in
            let lLen = entries[lhs].term.count
            let rLen = entries[rhs].term.count
            return lLen != rLen ? lLen > rLen : lhs < rhs
        }
        var claimedSpans: [Range<String.Index>] = []
        var matched: [Int] = []
        for idx in orderedIndices {
            let term = entries[idx].term
            guard !term.isEmpty else { continue }
            let requireASCIIBoundary = isASCIIOnly(term)
            var searchStart = text.startIndex
            var didMatch = false
            while searchStart < text.endIndex,
                  let range = text.range(
                    of: term,
                    options: [.caseInsensitive],
                    range: searchStart..<text.endIndex
                  ) {
                searchStart = range.upperBound
                if requireASCIIBoundary && !hasASCIIWordBoundaries(in: text, range: range) {
                    continue
                }
                if claimedSpans.contains(where: { $0.overlaps(range) }) {
                    continue
                }
                claimedSpans.append(range)
                didMatch = true
            }
            if didMatch { matched.append(idx) }
        }
        return matched
    }

    static func isASCIIOnly(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy(\.isASCII)
    }

    static func hasASCIIWordBoundaries(in text: String, range: Range<String.Index>) -> Bool {
        if range.lowerBound > text.startIndex {
            let prev = text[text.index(before: range.lowerBound)]
            if isASCIIAlphaNum(prev) { return false }
        }
        if range.upperBound < text.endIndex {
            let next = text[range.upperBound]
            if isASCIIAlphaNum(next) { return false }
        }
        return true
    }

    static func isASCIIAlphaNum(_ ch: Character) -> Bool {
        guard ch.unicodeScalars.count == 1, let scalar = ch.unicodeScalars.first else { return false }
        let val = scalar.value
        return (48...57).contains(val) || (65...90).contains(val) || (97...122).contains(val)
    }

    static func normalizedTokens(for text: String) -> Set<String> {
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-_/"))
        let parts = text.lowercased()
            .components(separatedBy: separators)
            .filter { !$0.isEmpty }
        return Set(parts)
    }
}
