import Foundation

public struct HotwordVocabulary: Codable, Sendable, Equatable {
    public static let maxTerms = 500
    public static let maxTermLength = 64
    public private(set) var terms: [String]

    public init(terms: [String] = []) {
        self.terms = []
        merge(terms)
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
