import Foundation

public struct PostInsertObservationRequest: Sendable, Equatable {
    public let insertedText: String
    public let snapshot: TargetIdentitySnapshot

    public init(insertedText: String, snapshot: TargetIdentitySnapshot) {
        self.insertedText = insertedText
        self.snapshot = snapshot
    }
}

public enum PostInsertObservationResult: Sendable, Equatable {
    case unchanged
    case abandoned
    case edited(finalText: String, correction: VocabularyMapping?)
}

public struct PostInsertObservationHooks: Sendable {
    public let observe: @MainActor (
        PostInsertObservationRequest,
        @escaping @MainActor (PostInsertObservationResult) -> Void
    ) -> Void
    public let flush: @MainActor () -> Void

    public init(
        observe: @escaping @MainActor (
            PostInsertObservationRequest,
            @escaping @MainActor (PostInsertObservationResult) -> Void
        ) -> Void,
        flush: @escaping @MainActor () -> Void
    ) {
        self.observe = observe
        self.flush = flush
    }
}

public struct PostInsertAnchor: Sendable, Equatable {
    public static let maxAnchorChars = 24

    public let insertedText: String
    public let prefixAnchor: String
    public let suffixAnchor: String

    public init(insertedText: String, prefixAnchor: String, suffixAnchor: String) {
        self.insertedText = insertedText
        self.prefixAnchor = prefixAnchor
        self.suffixAnchor = suffixAnchor
    }

    public enum SpanResult: Sendable, Equatable {
        case span(String)
        case cleared
        case lost
    }

    public static func capture(
        insertedText: String,
        fieldText: String,
        cursorEndUTF16: Int? = nil
    ) -> PostInsertAnchor? {
        guard !insertedText.isEmpty, !fieldText.isEmpty else { return nil }
        guard let matchRange = bestMatchRange(
            of: insertedText,
            in: fieldText,
            cursorEndUTF16: cursorEndUTF16
        ) else {
            return nil
        }
        let prefix = String(fieldText[..<matchRange.lowerBound].suffix(maxAnchorChars))
        let suffix = String(fieldText[matchRange.upperBound...].prefix(maxAnchorChars))
        return PostInsertAnchor(insertedText: insertedText, prefixAnchor: prefix, suffixAnchor: suffix)
    }

    public func extractCurrentSpan(from fieldText: String) -> SpanResult {
        if fieldText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .cleared
        }
        if prefixAnchor.isEmpty && suffixAnchor.isEmpty {
            return .span(fieldText)
        }
        let startIndex: String.Index
        if prefixAnchor.isEmpty {
            startIndex = fieldText.startIndex
        } else if let prefixRange = fieldText.range(of: prefixAnchor, options: .backwards) {
            startIndex = prefixRange.upperBound
        } else {
            return .lost
        }
        let endIndex: String.Index
        if suffixAnchor.isEmpty {
            endIndex = fieldText.endIndex
        } else if let suffixRange = fieldText.range(of: suffixAnchor, range: startIndex..<fieldText.endIndex) {
            endIndex = suffixRange.lowerBound
        } else {
            return .lost
        }
        let extracted = String(fieldText[startIndex..<endIndex])
        let maxSpanChars = max(insertedText.count * 2 + 40, 80)
        guard extracted.count <= maxSpanChars else { return .lost }
        return .span(extracted)
    }

    private static func bestMatchRange(
        of needle: String,
        in haystack: String,
        cursorEndUTF16: Int?
    ) -> Range<String.Index>? {
        var matches: [Range<String.Index>] = []
        var searchStart = haystack.startIndex
        while searchStart < haystack.endIndex,
              let range = haystack.range(of: needle, range: searchStart..<haystack.endIndex) {
            matches.append(range)
            searchStart = range.upperBound
        }
        guard !matches.isEmpty else { return nil }
        guard let cursorEndUTF16 else { return matches.last }
        let targetStart = max(0, cursorEndUTF16 - needle.utf16.count)
        return matches.min { lhs, rhs in
            let lOffset = haystack.utf16.distance(from: haystack.utf16.startIndex, to: lhs.lowerBound)
            let rOffset = haystack.utf16.distance(from: haystack.utf16.startIndex, to: rhs.lowerBound)
            return abs(lOffset - targetStart) < abs(rOffset - targetStart)
        }
    }
}

public enum PostInsertEditDiff {
    private static let maxMappingTermChars = 24
    private static let disallowedMappingPunctuation = CharacterSet(charactersIn: "。！？；，、,.!?;:\n\r\t")

    public static func evaluate(original: String, edited: String) -> PostInsertObservationResult {
        let orig = original.trimmingCharacters(in: .whitespacesAndNewlines)
        let next = edited.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !orig.isEmpty else { return .unchanged }
        if next.isEmpty { return .abandoned }
        if orig == next { return .unchanged }
        if stripNoise(orig) == stripNoise(next) { return .unchanged }
        let origChars = Array(orig)
        let nextChars = Array(next)
        var prefix = commonPrefixLength(origChars, nextChars)
        var suffix = commonSuffixLength(origChars, nextChars, limit: min(origChars.count, nextChars.count) - prefix)
        expandToASCIIWordBoundaries(orig: origChars, next: nextChars, prefix: &prefix, suffix: &suffix)

        let wrong = String(origChars[prefix..<(origChars.count - suffix)])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let right = String(nextChars[prefix..<(nextChars.count - suffix)])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let mapping = validatedMapping(wrong: wrong, right: right, originalLength: origChars.count) else {
            return .edited(finalText: next, correction: nil)
        }
        return .edited(finalText: next, correction: mapping)
    }

    private static func commonPrefixLength(_ lhs: [Character], _ rhs: [Character]) -> Int {
        var idx = 0
        let limit = min(lhs.count, rhs.count)
        while idx < limit && lhs[idx] == rhs[idx] { idx += 1 }
        return idx
    }

    private static func commonSuffixLength(_ lhs: [Character], _ rhs: [Character], limit: Int) -> Int {
        var count = 0
        while count < limit && lhs[lhs.count - 1 - count] == rhs[rhs.count - 1 - count] { count += 1 }
        return count
    }

    private static func expandToASCIIWordBoundaries(
        orig: [Character],
        next: [Character],
        prefix: inout Int,
        suffix: inout Int
    ) {
        while prefix > 0 && isASCIIWordChar(orig[prefix - 1]) {
            prefix -= 1
        }
        while suffix > 0 {
            let origIdx = orig.count - suffix
            let nextIdx = next.count - suffix
            guard origIdx > prefix, nextIdx > prefix, isASCIIWordChar(orig[origIdx]) else { break }
            suffix -= 1
        }
    }

    private static func validatedMapping(wrong: String, right: String, originalLength: Int) -> VocabularyMapping? {
        guard !wrong.isEmpty, !right.isEmpty,
              wrong.count <= maxMappingTermChars, right.count <= maxMappingTermChars,
              wrong.lowercased() != right.lowercased() else {
            return nil
        }
        guard wrong.rangeOfCharacter(from: disallowedMappingPunctuation) == nil,
              right.rangeOfCharacter(from: disallowedMappingPunctuation) == nil,
              wrong.split(separator: " ").count <= 3,
              right.split(separator: " ").count <= 3 else {
            return nil
        }
        let maxChanged = max(12, originalLength / 2)
        guard max(wrong.count, right.count) <= maxChanged else { return nil }
        return VocabularyMapping(wrong: wrong, right: right)
    }

    private static func isASCIIWordChar(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
        let val = scalar.value
        return (48...57).contains(val) || (65...90).contains(val) || (97...122).contains(val)
            || val == 45 || val == 46 || val == 95
    }

    private static func stripNoise(_ text: String) -> String {
        let noise = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        return String(text.unicodeScalars.filter { !noise.contains($0) })
    }
}
