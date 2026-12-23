import Foundation

public struct VocabularyMapping: Codable, Sendable, Equatable {
    public let wrong: String
    public let right: String

    public init(wrong: String, right: String) {
        self.wrong = wrong
        self.right = right
    }

    public var displayText: String {
        "\(wrong) → \(right)"
    }
}

public struct HotwordVocabulary: Codable, Sendable, Equatable {
    public static let maxTerms = 500
    public static let maxMappings = 200
    public static let maxTermLength = 64
    public private(set) var terms: [String]
    public private(set) var mappings: [VocabularyMapping]

    public init(terms: [String] = [], mappings: [VocabularyMapping] = []) {
        self.terms = []
        self.mappings = []
        merge(terms)
        for mapping in mappings {
            mergeMapping(wrong: mapping.wrong, right: mapping.right)
        }
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        let rawTerms = try box.decodeIfPresent([String].self, forKey: .terms) ?? []
        let rawMappings = try box.decodeIfPresent([VocabularyMapping].self, forKey: .mappings) ?? []
        // Decode persisted order linearly without re-running mergeMapping so deleted target terms stay deleted.
        self.terms = Self.dedupeTermsPreservingOrder(rawTerms)
        self.mappings = Self.dedupeMappingsPreservingOrder(rawMappings)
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
    public mutating func mergeMapping(wrong: String, right: String) -> Bool {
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
        merge([cleanRight])
        return true
    }

    public mutating func removeMapping(wrong: String) {
        let key = wrong.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        mappings.removeAll { $0.wrong.lowercased() == key }
    }

    @discardableResult
    public mutating func applyLearnedCorrection(_ mapping: VocabularyMapping) -> Bool {
        guard mergeMapping(wrong: mapping.wrong, right: mapping.right) else { return false }
        remove(mapping.wrong)
        return true
    }

    @discardableResult
    public mutating func merge(_ candidates: [String]) -> [String] {
        var indexByKey: [String: Int] = [:]
        indexByKey.reserveCapacity(terms.count + candidates.count)
        for (idx, term) in terms.enumerated() {
            indexByKey[term.lowercased()] = idx
        }
        var prepended: [String] = []
        var updatedTerms = terms
        for raw in candidates {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= Self.maxTermLength else { continue }
            let key = trimmed.lowercased()
            if let existingIndex = indexByKey[key] {
                if existingIndex >= 0, Self.hasMoreUppercase(trimmed, than: updatedTerms[existingIndex]) {
                    updatedTerms[existingIndex] = trimmed
                } else if existingIndex < 0 {
                    let prepIdx = -existingIndex - 1
                    if Self.hasMoreUppercase(trimmed, than: prepended[prepIdx]) {
                        prepended[prepIdx] = trimmed
                    }
                }
                continue
            }
            indexByKey[key] = -(prepended.count + 1)
            prepended.append(trimmed)
        }
        let added = prepended
        if !prepended.isEmpty {
            updatedTerms = Array(prepended.reversed()) + updatedTerms
        }
        if updatedTerms.count > Self.maxTerms {
            updatedTerms.removeLast(updatedTerms.count - Self.maxTerms)
        }
        terms = updatedTerms
        return added
    }

    private static func dedupeTermsPreservingOrder(_ rawTerms: [String]) -> [String] {
        var indexByKey: [String: Int] = [:]
        var result: [String] = []
        for raw in rawTerms {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= maxTermLength else { continue }
            let key = trimmed.lowercased()
            if let idx = indexByKey[key] {
                if hasMoreUppercase(trimmed, than: result[idx]) { result[idx] = trimmed }
                continue
            }
            guard result.count < maxTerms else { break }
            indexByKey[key] = result.count
            result.append(trimmed)
        }
        return result
    }

    private static func dedupeMappingsPreservingOrder(_ rawMappings: [VocabularyMapping]) -> [VocabularyMapping] {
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

    public mutating func remove(_ term: String) {
        let key = term.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        terms.removeAll { $0.lowercased() == key }
    }

    public mutating func clear() {
        terms.removeAll()
        mappings.removeAll()
    }

    private static func hasMoreUppercase(_ lhs: String, than rhs: String) -> Bool {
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
