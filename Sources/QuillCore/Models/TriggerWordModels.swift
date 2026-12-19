import Foundation

public enum TriggerStdinMode: String, Codable, Sendable, Equatable, CaseIterable {
    case none
    case transcript

    public var title: String {
        switch self {
        case .none: "{text} 参数"
        case .transcript: "标准输入 stdin"
        }
    }
}

public struct TriggerWordRule: Codable, Sendable, Equatable, Identifiable {
    public static let maxRules = 32
    public static let maxPhraseLength = 48
    public static let maxArguments = 32
    public static let defaultTimeoutMs = 10_000
    public static let minTimeoutMs = 1_000
    public static let maxTimeoutMs = 60_000
    public static let placeholder = "{text}"

    public let id: String
    public var phrase: String
    public var executable: String
    public var arguments: [String]
    public var stdinMode: TriggerStdinMode
    public var timeoutMs: Int
    public var enabled: Bool

    public init(
        id: String = UUID().uuidString,
        phrase: String,
        executable: String,
        arguments: [String] = [],
        stdinMode: TriggerStdinMode = .none,
        timeoutMs: Int = TriggerWordRule.defaultTimeoutMs,
        enabled: Bool = true
    ) {
        self.id = id
        self.phrase = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        self.executable = executable.trimmingCharacters(in: .whitespacesAndNewlines)
        self.arguments = arguments
        self.stdinMode = stdinMode
        self.timeoutMs = timeoutMs
        self.enabled = enabled
    }

    public func validate() throws {
        let trimmedPhrase = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPhrase.isEmpty, trimmedPhrase.count <= Self.maxPhraseLength else {
            throw ConfigError.invalidValue(key: "triggerWords.phrase", value: phrase)
        }
        let trimmedExec = executable.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedExec.isEmpty, !trimmedExec.contains("\0"), !trimmedExec.contains("\n") else {
            throw ConfigError.invalidValue(key: "triggerWords.executable", value: executable)
        }
        guard arguments.count <= Self.maxArguments else {
            throw ConfigError.invalidValue(key: "triggerWords.arguments", value: "\(arguments.count)")
        }
        guard (Self.minTimeoutMs...Self.maxTimeoutMs).contains(timeoutMs) else {
            throw ConfigError.invalidValue(key: "triggerWords.timeoutMs", value: "\(timeoutMs)")
        }
    }
}

public struct TriggerMatch: Sendable, Equatable {
    public let rule: TriggerWordRule
    public let payload: String

    public init(rule: TriggerWordRule, payload: String) {
        self.rule = rule
        self.payload = payload
    }
}

public struct TriggerCommandResult: Sendable, Equatable {
    public let succeeded: Bool
    public let exitCode: Int32?
    public let detail: String
    public let timedOut: Bool
    public let launchFailed: Bool

    public init(
        succeeded: Bool,
        exitCode: Int32? = nil,
        detail: String = "",
        timedOut: Bool = false,
        launchFailed: Bool = false
    ) {
        self.succeeded = succeeded
        self.exitCode = exitCode
        self.detail = detail
        self.timedOut = timedOut
        self.launchFailed = launchFailed
    }
}

public protocol TriggerCommandExecuting: Sendable {
    func execute(rule: TriggerWordRule, payload: String) async -> TriggerCommandResult
}

public enum TriggerWordMatcher {
    private static let leadingSeparators = CharacterSet(
        charactersIn: " \t\r\n,，:：、;；.。!！?？-—"
    )

    public static func match(transcript: String, rules: [TriggerWordRule]) -> TriggerMatch? {
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let candidates = rules
            .filter { $0.enabled && !$0.phrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.phrase.count > $1.phrase.count }
        for rule in candidates {
            let phrase = rule.phrase.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let range = trimmed.range(of: phrase, options: [.anchored, .caseInsensitive]) else {
                continue
            }
            if needsWordBoundary(after: phrase), let nextChar = trimmed[range.upperBound...].first,
               isASCIIAlphanumeric(nextChar) {
                continue
            }
            let tail = String(trimmed[range.upperBound...])
            let payload = stripLeadingSeparators(tail).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !payload.isEmpty else { continue }
            return TriggerMatch(rule: rule, payload: payload)
        }
        return nil
    }

    public static func effectiveVocabulary(base: [String], triggerWords: [TriggerWordRule]) -> [String] {
        let activePhrases = triggerWords
            .filter(\.enabled)
            .map { $0.phrase.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !activePhrases.isEmpty else { return base }
        var seen = Set<String>()
        var result: [String] = []
        result.reserveCapacity(min(HotwordVocabulary.maxTerms, activePhrases.count + base.count))
        for term in activePhrases + base {
            let key = term.lowercased()
            if seen.insert(key).inserted {
                result.append(term)
                if result.count >= HotwordVocabulary.maxTerms { break }
            }
        }
        return result
    }

    private static func needsWordBoundary(after phrase: String) -> Bool {
        guard let last = phrase.last else { return false }
        return isASCIIAlphanumeric(last)
    }

    private static func isASCIIAlphanumeric(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1 else {
            return false
        }
        let value = scalar.value
        return (0x30...0x39).contains(value)
            || (0x41...0x5A).contains(value)
            || (0x61...0x7A).contains(value)
    }

    private static func stripLeadingSeparators(_ text: String) -> String {
        var index = text.startIndex
        while index < text.endIndex {
            let scalarSet = text[index].unicodeScalars
            guard scalarSet.allSatisfy({ leadingSeparators.contains($0) }) else { break }
            index = text.index(after: index)
        }
        return String(text[index...])
    }
}

public enum TriggerArgumentBuilder {
    public static func buildArguments(rule: TriggerWordRule, payload: String) -> [String] {
        rule.arguments.map { $0.replacingOccurrences(of: TriggerWordRule.placeholder, with: payload) }
    }

    public static func parseArgumentsLine(_ raw: String) -> [String]? {
        var tokens: [String] = []
        var current = ""
        var inToken = false
        var activeQuote: Character?
        var escaping = false

        for character in raw {
            if escaping {
                current.append(character)
                inToken = true
                escaping = false
                continue
            }
            if character == "\\", activeQuote != "'" {
                escaping = true
                inToken = true
                continue
            }
            if let quote = activeQuote {
                if character == quote { activeQuote = nil } else { current.append(character) }
                continue
            }
            if character == "\"" || character == "'" {
                activeQuote = character
                inToken = true
                continue
            }
            if character.isWhitespace {
                if inToken {
                    tokens.append(current)
                    current.removeAll(keepingCapacity: true)
                    inToken = false
                }
                continue
            }
            current.append(character)
            inToken = true
        }
        guard !escaping, activeQuote == nil else { return nil }
        if inToken { tokens.append(current) }
        return tokens
    }

    public static func formatArgumentsLine(_ arguments: [String]) -> String {
        arguments.map { arg in
            let needsQuoting = arg.isEmpty
                || arg.contains { $0.isWhitespace || $0 == "\"" || $0 == "'" || $0 == "\\" }
            guard needsQuoting else {
                return arg
            }
            let escaped = arg.replacingOccurrences(of: "'", with: "'\\''")
            return "'\(escaped)'"
        }
        .joined(separator: " ")
    }
}
