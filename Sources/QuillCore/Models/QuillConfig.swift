import Foundation

public enum ShortcutBinding: String, Codable, Sendable, Equatable, CaseIterable {
    case functionKey
    case rightOption
    case rightCommand
    case f5Key
    case optionSpace
    case controlOptionSpace

    public var isSingleModifier: Bool {
        switch self {
        case .functionKey, .rightOption, .rightCommand:
            return true
        case .f5Key, .optionSpace, .controlOptionSpace:
            return false
        }
    }

    public var displayName: String {
        switch self {
        case .functionKey:
            return "Fn"
        case .rightOption:
            return "Right ⌥"
        case .rightCommand:
            return "Right ⌘"
        case .f5Key:
            return "F5"
        case .optionSpace:
            return "⌥ + Space"
        case .controlOptionSpace:
            return "⌃ + ⌥ + Space"
        }
    }
}

public enum EngineMode: String, Codable, Sendable, Equatable, CaseIterable {
    case demo
    case rtOnly
    case batchOnly
    case hybrid
}

public enum IslandDisplayMode: String, Codable, Sendable, Equatable, CaseIterable {
    case followFocusedScreen
    case primaryScreen
}

public struct QuillConfig: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1
    public static let defaultDemoPhrase = "你好，这是 Quill 灵动岛演示输出。"
    public static let defaultLarkyBaseURL = "https://larky.hexly.ai/mai"
    public static let defaultLLMBaseURL = "http://127.0.0.1:3425/v1"
    public static let defaultLLMModel = "group/coding"
    public static let defaultLLMTimeoutMs = 5_000

    public var schemaVersion: Int
    public var larkyBaseURL: String
    public var engineMode: EngineMode
    public var llmEnabled: Bool
    public var llmBaseURL: String
    public var llmModel: String
    public var llmTimeoutMs: Int
    public var allowRemoteContext: Bool
    public var primaryShortcut: ShortcutBinding
    public var commandShortcut: ShortcutBinding
    public var doubleTapLatchEnabled: Bool
    public var islandDisplayMode: IslandDisplayMode
    public var showLiveTranscript: Bool
    public var historyLimit: Int
    public var demoPhrase: String

    public init(
        schemaVersion: Int = QuillConfig.currentSchemaVersion,
        larkyBaseURL: String = QuillConfig.defaultLarkyBaseURL,
        engineMode: EngineMode = .demo,
        llmEnabled: Bool = false,
        llmBaseURL: String = QuillConfig.defaultLLMBaseURL,
        llmModel: String = QuillConfig.defaultLLMModel,
        llmTimeoutMs: Int = QuillConfig.defaultLLMTimeoutMs,
        allowRemoteContext: Bool = false,
        primaryShortcut: ShortcutBinding = .functionKey,
        commandShortcut: ShortcutBinding = .controlOptionSpace,
        doubleTapLatchEnabled: Bool = true,
        islandDisplayMode: IslandDisplayMode = .followFocusedScreen,
        showLiveTranscript: Bool = true,
        historyLimit: Int = 50,
        demoPhrase: String = QuillConfig.defaultDemoPhrase
    ) {
        self.schemaVersion = schemaVersion
        self.larkyBaseURL = larkyBaseURL
        self.engineMode = engineMode
        self.llmEnabled = llmEnabled
        self.llmBaseURL = llmBaseURL
        self.llmModel = llmModel
        self.llmTimeoutMs = llmTimeoutMs
        self.allowRemoteContext = allowRemoteContext
        self.primaryShortcut = primaryShortcut
        self.commandShortcut = commandShortcut
        self.doubleTapLatchEnabled = doubleTapLatchEnabled
        self.islandDisplayMode = islandDisplayMode
        self.showLiveTranscript = showLiveTranscript
        self.historyLimit = historyLimit
        self.demoPhrase = demoPhrase
    }

    public func validate() throws {
        guard schemaVersion >= 1 else {
            throw ConfigError.invalidValue(key: "schemaVersion", value: "\(schemaVersion)")
        }
        guard (0...500).contains(historyLimit) else {
            throw ConfigError.invalidValue(key: "historyLimit", value: "\(historyLimit)")
        }
        guard (1_000...10_000).contains(llmTimeoutMs) else {
            throw ConfigError.invalidValue(key: "llmTimeoutMs", value: "\(llmTimeoutMs)")
        }
        guard !demoPhrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ConfigError.invalidValue(key: "demoPhrase", value: demoPhrase)
        }
    }

    public mutating func apply(key: String, value: String) throws {
        var candidate = self
        if try candidate.applyScalar(key: key, value: value) {
            try candidate.validate()
            self = candidate
            return
        }
        switch key {
        case "engineMode":
            candidate.engineMode = try Self.parseRaw(EngineMode.self, key: key, value: value)
        case "primaryShortcut":
            candidate.primaryShortcut = try Self.parseRaw(ShortcutBinding.self, key: key, value: value)
        case "commandShortcut":
            candidate.commandShortcut = try Self.parseRaw(ShortcutBinding.self, key: key, value: value)
        case "islandDisplayMode":
            candidate.islandDisplayMode = try Self.parseRaw(IslandDisplayMode.self, key: key, value: value)
        default:
            throw ConfigError.unknownKey(key)
        }
        try candidate.validate()
        self = candidate
    }

    private mutating func applyScalar(key: String, value: String) throws -> Bool {
        switch key {
        case "historyLimit":
            historyLimit = try Self.parseInt(key: key, value: value)
        case "llmTimeoutMs":
            llmTimeoutMs = try Self.parseInt(key: key, value: value)
        case "doubleTapLatchEnabled":
            doubleTapLatchEnabled = try Self.parseBool(key: key, value: value)
        case "showLiveTranscript":
            showLiveTranscript = try Self.parseBool(key: key, value: value)
        case "llmEnabled":
            llmEnabled = try Self.parseBool(key: key, value: value)
        case "demoPhrase":
            demoPhrase = value
        default:
            return false
        }
        return true
    }

    private static func parseInt(key: String, value: String) throws -> Int {
        guard let parsed = Int(value) else {
            throw ConfigError.invalidValue(key: key, value: value)
        }
        return parsed
    }

    private static func parseRaw<T: RawRepresentable>(_ type: T.Type, key: String, value: String) throws -> T
    where T.RawValue == String {
        guard let parsed = type.init(rawValue: value) else {
            throw ConfigError.invalidValue(key: key, value: value)
        }
        return parsed
    }

    private static func parseBool(key: String, value: String) throws -> Bool {
        switch value.lowercased() {
        case "true", "1", "yes":
            return true
        case "false", "0", "no":
            return false
        default:
            throw ConfigError.invalidValue(key: key, value: value)
        }
    }
}

public enum ConfigError: Error, Sendable, Equatable, CustomStringConvertible {
    case unknownKey(String)
    case invalidValue(key: String, value: String)
    case futureSchemaVersion(found: Int, supported: Int)
    case lockTimeout

    public var description: String {
        switch self {
        case .unknownKey(let key):
            return "Unknown config key: \(key)"
        case .invalidValue(let key, let value):
            return "Invalid value '\(value)' for config key '\(key)'"
        case .futureSchemaVersion(let found, let supported):
            return "Config schemaVersion \(found) is newer than supported \(supported)"
        case .lockTimeout:
            return "Timed out acquiring quill.lock"
        }
    }
}
