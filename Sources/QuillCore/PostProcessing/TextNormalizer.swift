import Foundation

public enum TextNormalizer {
    public static func cleanRealtimeOutput(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let unquoted = stripOuterWrappingQuotes(trimmed)
        return normalizeCjkSpacing(unquoted)
    }

    public static func stripOuterWrappingQuotes(_ input: String) -> String {
        guard input.count >= 2, input.first == "\u{201C}", input.last == "\u{201D}" else {
            return input
        }
        let inner = input.dropFirst().dropLast()
        if inner.contains("\u{201D}") || inner.contains("\u{201C}") {
            return input
        }
        return String(inner).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func normalizeCjkSpacing(_ input: String) -> String {
        let chars = Array(input)
        guard !chars.isEmpty else { return "" }
        var out: [Character] = []
        out.reserveCapacity(chars.count)

        var idx = 0
        while idx < chars.count {
            let ch = chars[idx]
            if ch == " " || ch == "\t" {
                let prev = out.last
                var nextIdx = idx + 1
                while nextIdx < chars.count && (chars[nextIdx] == " " || chars[nextIdx] == "\t") {
                    nextIdx += 1
                }
                let next = nextIdx < chars.count ? chars[nextIdx] : nil
                if shouldDropSpace(prev: prev, next: next) {
                    idx = nextIdx
                    continue
                }
                if prev != nil && next != nil {
                    out.append(" ")
                }
                idx = nextIdx
                continue
            }
            out.append(ch)
            idx += 1
        }
        return String(out).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func shouldDropSpace(prev: Character?, next: Character?) -> Bool {
        guard let prev, let next else { return true }
        if isCjk(prev) && isCjk(next) { return true }
        if isFullwidthPunctuation(prev) || isFullwidthPunctuation(next) { return true }
        return false
    }

    private static func isCjk(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first else { return false }
        let value = scalar.value
        return (0x4E00...0x9FFF).contains(value)
            || (0x3400...0x4DBF).contains(value)
            || (0x3040...0x30FF).contains(value)
            || (0xAC00...0xD7AF).contains(value)
    }

    private static func isFullwidthPunctuation(_ ch: Character) -> Bool {
        let punct: Set<Character> = [
            "，", "。", "！", "？", "；", "：", "、", "（", "）", "【", "】", "《", "》", "“", "”", "‘", "’"
        ]
        return punct.contains(ch)
    }
}
