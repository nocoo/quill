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
        // merge(_:) prepends newest-first, so replay persisted arrays in reverse to preserve on-disk order.
        self.init(terms: rawTerms.reversed(), mappings: rawMappings.reversed())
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
    public mutating func merge(_ candidates: [String]) -> [String] {
        var added: [String] = []
        for raw in candidates {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= Self.maxTermLength else { continue }
            let key = trimmed.lowercased()
            if let existingIndex = terms.firstIndex(where: { $0.lowercased() == key }) {
                if Self.hasMoreUppercase(trimmed, than: terms[existingIndex]) {
                    terms[existingIndex] = trimmed
                }
                continue
            }
            terms.insert(trimmed, at: 0)
            added.append(trimmed)
        }
        if terms.count > Self.maxTerms {
            terms.removeLast(terms.count - Self.maxTerms)
        }
        return added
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
