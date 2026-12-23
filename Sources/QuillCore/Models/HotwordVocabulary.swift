import Foundation

public struct HotwordVocabulary: Codable, Sendable, Equatable {
    public static let maxTerms = 500
    public static let maxMappings = 200
    public static let maxRetired = 200
    public static let maxTermLength = 64
    public static let autoAuditThreshold = 20

    public internal(set) var entries: [HotwordEntry]
    public private(set) var mappings: [VocabularyMapping]
    public private(set) var retired: [RetiredHotwordEntry]
    public private(set) var autoTermsSinceLastAudit: Int
    public private(set) var lastAuditAt: Date?
    public internal(set) var didBackfillHitsFromHistory: Bool

    public var terms: [String] { entries.map(\.term) }

    public var stablePromptTerms: [String] {
        entries.map(\.term).sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
    }

    public var lockedTermKeys: Set<String> { Set(entries.filter(\.isLocked).map(\.id)) }
    public var retiredTermKeys: Set<String> { Set(retired.map(\.id)) }
    public var unlockedEntries: [HotwordEntry] { entries.filter { !$0.isLocked } }

    public var needsAutoAudit: Bool {
        autoTermsSinceLastAudit >= Self.autoAuditThreshold && !unlockedEntries.isEmpty
    }

    private enum CodingKeys: String, CodingKey {
        case entries, terms, mappings, retired, autoTermsSinceLastAudit, lastAuditAt, didBackfillHitsFromHistory
    }

    public init(
        terms: [String] = [],
        mappings: [VocabularyMapping] = [],
        retired: [RetiredHotwordEntry] = []
    ) {
        self.entries = []
        self.mappings = []
        self.retired = Self.dedupeRetiredPreservingOrder(retired)
        self.autoTermsSinceLastAudit = 0
        self.lastAuditAt = nil
        self.didBackfillHitsFromHistory = false
        merge(terms, source: .auto, countTowardsAudit: false)
        for mapping in mappings {
            mergeMapping(wrong: mapping.wrong, right: mapping.right)
        }
    }

    public init(
        entries: [HotwordEntry],
        mappings: [VocabularyMapping] = [],
        retired: [RetiredHotwordEntry] = [],
        autoTermsSinceLastAudit: Int = 0,
        lastAuditAt: Date? = nil,
        didBackfillHitsFromHistory: Bool = false
    ) {
        self.entries = Self.dedupeEntriesPreservingOrder(entries)
        self.mappings = Self.dedupeMappingsPreservingOrder(mappings)
        self.retired = Self.dedupeRetiredPreservingOrder(retired)
        self.autoTermsSinceLastAudit = max(0, autoTermsSinceLastAudit)
        self.lastAuditAt = lastAuditAt
        self.didBackfillHitsFromHistory = didBackfillHitsFromHistory
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        let rawMappings = try box.decodeIfPresent([VocabularyMapping].self, forKey: .mappings) ?? []
        let rawRetired = try box.decodeIfPresent([RetiredHotwordEntry].self, forKey: .retired) ?? []
        self.mappings = Self.dedupeMappingsPreservingOrder(rawMappings)
        self.retired = Self.dedupeRetiredPreservingOrder(rawRetired)
        self.autoTermsSinceLastAudit = max(0, try box.decodeIfPresent(Int.self, forKey: .autoTermsSinceLastAudit) ?? 0)
        self.lastAuditAt = try box.decodeIfPresent(Date.self, forKey: .lastAuditAt)
        self.didBackfillHitsFromHistory = try box.decodeIfPresent(
            Bool.self,
            forKey: .didBackfillHitsFromHistory
        ) ?? false
        if let decodedEntries = try box.decodeIfPresent([HotwordEntry].self, forKey: .entries) {
            self.entries = Self.dedupeEntriesPreservingOrder(decodedEntries)
        } else {
            let legacyTerms = try box.decodeIfPresent([String].self, forKey: .terms) ?? []
            let upgraded = legacyTerms.map { HotwordEntry(term: $0, source: .auto, isLocked: false) }
            self.entries = Self.dedupeEntriesPreservingOrder(upgraded)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(entries, forKey: .entries)
        try box.encode(mappings, forKey: .mappings)
        try box.encode(retired, forKey: .retired)
        try box.encode(autoTermsSinceLastAudit, forKey: .autoTermsSinceLastAudit)
        try box.encodeIfPresent(lastAuditAt, forKey: .lastAuditAt)
        try box.encode(didBackfillHitsFromHistory, forKey: .didBackfillHitsFromHistory)
    }

    public static func parseMapping(_ raw: String) -> VocabularyMapping? {
        for separator in ["->", "=>", "→"] {
            if let range = raw.range(of: separator) {
                let wrong = String(raw[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let right = String(raw[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !wrong.isEmpty, !right.isEmpty,
                      wrong.count <= maxTermLength, right.count <= maxTermLength else {
                    return nil
                }
                return VocabularyMapping(wrong: wrong, right: right)
            }
        }
        return nil
    }

    @discardableResult
    public mutating func mergeMapping(
        wrong: String,
        right: String,
        source: HotwordSource = .manual,
        now: Date = Date()
    ) -> Bool {
        let cleanWrong = wrong.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanRight = right.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanWrong.isEmpty, !cleanRight.isEmpty,
              cleanWrong.count <= Self.maxTermLength, cleanRight.count <= Self.maxTermLength,
              cleanWrong.lowercased() != cleanRight.lowercased() else {
            return false
        }
        let wrongKey = cleanWrong.lowercased()
        let entry = VocabularyMapping(wrong: cleanWrong, right: cleanRight)
        if let idx = mappings.firstIndex(where: { $0.wrong.lowercased() == wrongKey }) {
            mappings[idx] = entry
        } else {
            mappings.insert(entry, at: 0)
            if mappings.count > Self.maxMappings {
                mappings.removeLast(mappings.count - Self.maxMappings)
            }
        }
        merge([cleanRight], source: source, locked: source == .manual, now: now, countTowardsAudit: false)
        return true
    }

    public mutating func removeMapping(wrong: String) {
        let key = wrong.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        mappings.removeAll { $0.wrong.lowercased() == key }
    }

    @discardableResult
    public mutating func applyLearnedCorrection(_ mapping: VocabularyMapping, now: Date = Date()) -> Bool {
        guard mergeMapping(wrong: mapping.wrong, right: mapping.right, source: .correction, now: now) else {
            return false
        }
        remove(mapping.wrong)
        return true
    }

    @discardableResult
    public mutating func merge(
        _ candidates: [String],
        source: HotwordSource = .auto,
        locked: Bool? = nil,
        now: Date = Date(),
        countTowardsAudit: Bool = true
    ) -> [String] {
        let options = MergeOptions(source: source, shouldLock: locked ?? (source == .manual), now: now)
        var state = MergeState(entries: entries, retired: retired)
        for raw in candidates {
            mergeSingleCandidate(raw, options: options, state: &state)
        }
        if !state.rescuedKeys.isEmpty {
            retired.removeAll { state.rescuedKeys.contains($0.id) }
        }
        let added = state.prepended.map(\.term)
        entries = state.prepended.isEmpty ? state.updated : Array(state.prepended.reversed()) + state.updated
        evictOverflowIfNeeded(at: now)
        if source == .auto && countTowardsAudit && !added.isEmpty {
            autoTermsSinceLastAudit += added.count
        }
        return added
    }

    public mutating func setLocked(_ term: String, locked: Bool) {
        let key = term.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let idx = entries.firstIndex(where: { $0.id == key }) else { return }
        entries[idx].isLocked = locked
    }

    public mutating func toggleLocked(_ term: String) {
        let key = term.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let idx = entries.firstIndex(where: { $0.id == key }) else { return }
        entries[idx].isLocked.toggle()
    }

    @discardableResult
    public mutating func retire(
        _ term: String,
        reason: HotwordRetireReason,
        supersededBy: String? = nil,
        confidence: Double = 1.0,
        now: Date = Date()
    ) -> Bool {
        let key = term.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let idx = entries.firstIndex(where: { $0.id == key }) else { return false }
        let entry = entries[idx]
        guard !entry.isLocked else { return false }
        entries.remove(at: idx)
        insertRetired(RetiredHotwordEntry(
            term: entry.term,
            reason: reason,
            supersededBy: supersededBy,
            confidence: confidence,
            hitCount: entry.hitCount,
            retiredAt: now
        ))
        return true
    }

    @discardableResult
    public mutating func rescue(_ term: String, now: Date = Date()) -> Bool {
        let key = term.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let idx = retired.firstIndex(where: { $0.id == key }) else { return false }
        let item = retired.remove(at: idx)
        if let activeIdx = entries.firstIndex(where: { $0.id == key }) {
            entries[activeIdx].isLocked = true
            entries[activeIdx].hitCount = max(entries[activeIdx].hitCount, item.hitCount)
            return true
        }
        entries.insert(
            HotwordEntry(term: item.term, hitCount: item.hitCount, createdAt: now, source: .manual, isLocked: true),
            at: 0
        )
        evictOverflowIfNeeded(at: now)
        return true
    }

    public mutating func removeRetired(_ term: String) {
        let key = term.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        retired.removeAll { $0.id == key }
    }

    public mutating func clearRetired() { retired.removeAll() }

    public mutating func markAuditCompleted(at now: Date = Date()) {
        autoTermsSinceLastAudit = 0
        lastAuditAt = now
    }

    public mutating func remove(_ term: String) {
        let key = term.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        entries.removeAll { $0.id == key }
    }

    public mutating func clear() {
        entries.removeAll()
        mappings.removeAll()
        retired.removeAll()
        autoTermsSinceLastAudit = 0
    }
}

private extension HotwordVocabulary {
    struct MergeOptions {
        let source: HotwordSource
        let shouldLock: Bool
        let now: Date
    }

    struct MergeState {
        var indexByKey: [String: Int]
        var retiredByKey: [String: Int]
        var updated: [HotwordEntry]
        var prepended: [HotwordEntry] = []
        var rescuedKeys: Set<String> = []

        init(entries: [HotwordEntry], retired: [RetiredHotwordEntry]) {
            self.indexByKey = Dictionary(uniqueKeysWithValues: entries.enumerated().map { ($1.id, $0) })
            self.retiredByKey = Dictionary(uniqueKeysWithValues: retired.enumerated().map { ($1.id, $0) })
            self.updated = entries
        }
    }

    func mergeSingleCandidate(_ raw: String, options: MergeOptions, state: inout MergeState) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= Self.maxTermLength else { return }
        let key = trimmed.lowercased()
        if let existingIdx = state.indexByKey[key] {
            applyExistingMerge(trimmed: trimmed, existingIdx: existingIdx, options: options, state: &state)
            return
        }
        var restoredHits = 0
        if let retiredIdx = state.retiredByKey[key] {
            guard options.source != .auto else { return }
            state.rescuedKeys.insert(key)
            restoredHits = retired[retiredIdx].hitCount
            state.retiredByKey.removeValue(forKey: key)
        }
        state.indexByKey[key] = -(state.prepended.count + 1)
        state.prepended.append(HotwordEntry(
            term: trimmed,
            hitCount: restoredHits,
            createdAt: options.now,
            source: options.source,
            isLocked: options.shouldLock
        ))
    }

    func applyExistingMerge(trimmed: String, existingIdx: Int, options: MergeOptions, state: inout MergeState) {
        if existingIdx >= 0 {
            let canUpdateTerm = !state.updated[existingIdx].isLocked || options.source == .manual
            if canUpdateTerm && Self.hasMoreUppercase(trimmed, than: state.updated[existingIdx].term) {
                state.updated[existingIdx].term = trimmed
            }
            if options.source == .manual {
                state.updated[existingIdx].source = .manual
                if options.shouldLock { state.updated[existingIdx].isLocked = true }
            }
        } else {
            let prepIdx = -existingIdx - 1
            if Self.hasMoreUppercase(trimmed, than: state.prepended[prepIdx].term) {
                state.prepended[prepIdx].term = trimmed
            }
            if options.shouldLock { state.prepended[prepIdx].isLocked = true }
        }
    }

    mutating func evictOverflowIfNeeded(at now: Date) {
        while entries.count > Self.maxTerms {
            let unlockedIndices = entries.indices.filter { !entries[$0].isLocked }
            guard let victimIdx = unlockedIndices.min(by: { lhs, rhs in
                let left = entries[lhs]
                let right = entries[rhs]
                if left.hitCount != right.hitCount { return left.hitCount < right.hitCount }
                let leftDate = left.lastUsedAt ?? left.createdAt
                let rightDate = right.lastUsedAt ?? right.createdAt
                return leftDate != rightDate ? leftDate < rightDate : lhs > rhs
            }) else {
                entries.removeLast()
                continue
            }
            let evicted = entries.remove(at: victimIdx)
            insertRetired(RetiredHotwordEntry(
                term: evicted.term,
                reason: .overflow,
                hitCount: evicted.hitCount,
                retiredAt: now
            ))
        }
    }

    mutating func insertRetired(_ entry: RetiredHotwordEntry) {
        retired.removeAll { $0.id == entry.id }
        retired.insert(entry, at: 0)
        if retired.count > Self.maxRetired {
            retired.removeLast(retired.count - Self.maxRetired)
        }
    }

    static func dedupeEntriesPreservingOrder(_ rawEntries: [HotwordEntry]) -> [HotwordEntry] {
        var indexByKey: [String: Int] = [:]
        var result: [HotwordEntry] = []
        for raw in rawEntries {
            let trimmed = raw.term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= maxTermLength else { continue }
            let key = trimmed.lowercased()
            if let idx = indexByKey[key] {
                if !result[idx].isLocked && hasMoreUppercase(trimmed, than: result[idx].term) {
                    result[idx].term = trimmed
                }
                result[idx].hitCount = max(result[idx].hitCount, raw.hitCount)
                result[idx].isLocked = result[idx].isLocked || raw.isLocked
                continue
            }
            guard result.count < maxTerms else { break }
            indexByKey[key] = result.count
            var clean = raw
            clean.term = trimmed
            result.append(clean)
        }
        return result
    }

    static func dedupeMappingsPreservingOrder(_ rawMappings: [VocabularyMapping]) -> [VocabularyMapping] {
        var seen = Set<String>()
        var result: [VocabularyMapping] = []
        for mapping in rawMappings {
            let wrong = mapping.wrong.trimmingCharacters(in: .whitespacesAndNewlines)
            let right = mapping.right.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !wrong.isEmpty, !right.isEmpty,
                  wrong.count <= maxTermLength, right.count <= maxTermLength,
                  wrong.lowercased() != right.lowercased(),
                  seen.insert(wrong.lowercased()).inserted else { continue }
            guard result.count < maxMappings else { break }
            result.append(VocabularyMapping(wrong: wrong, right: right))
        }
        return result
    }

    static func dedupeRetiredPreservingOrder(_ rawRetired: [RetiredHotwordEntry]) -> [RetiredHotwordEntry] {
        var seen = Set<String>()
        var result: [RetiredHotwordEntry] = []
        for item in rawRetired {
            let trimmed = item.term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= maxTermLength,
                  seen.insert(trimmed.lowercased()).inserted else { continue }
            guard result.count < maxRetired else { break }
            result.append(item)
        }
        return result
    }

    static func hasMoreUppercase(_ lhs: String, than rhs: String) -> Bool {
        let lhsCount = lhs.unicodeScalars.filter { (65...90).contains($0.value) }.count
        let rhsCount = rhs.unicodeScalars.filter { (65...90).contains($0.value) }.count
        return lhsCount > rhsCount
    }
}

public protocol HotwordStoreProviding: Sendable {
    func loadVocabulary() throws -> HotwordVocabulary
    @discardableResult
    func updateVocabulary(_ transform: (inout HotwordVocabulary) throws -> Void) throws -> HotwordVocabulary
}
