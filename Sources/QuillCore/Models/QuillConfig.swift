import Foundation

public enum ShortcutKind: String, Codable, Sendable, Equatable {
    case modifierOnly
    case keyCombo
}

public struct ShortcutSpec: Codable, Sendable, Equatable {
    public static let modifierShift: UInt64 = 1 << 17
    public static let modifierControl: UInt64 = 1 << 18
    public static let modifierOption: UInt64 = 1 << 19
    public static let modifierCommand: UInt64 = 1 << 20
    public static let modifierFunction: UInt64 = 1 << 23
    public static let relevantModifierMask: UInt64 =
        modifierShift | modifierControl | modifierOption | modifierCommand | modifierFunction

    public static let defaultPrimary = ShortcutSpec(
        kind: .modifierOnly,
        keyCode: 63,
        modifiers: modifierFunction,
        displayName: "Fn"
    )
    public static let defaultCommand = ShortcutSpec(
        kind: .keyCombo,
        keyCode: 49,
        modifiers: modifierControl | modifierOption,
        displayName: "⌃ + ⌥ + Space"
    )
    public static let rightOption = ShortcutSpec(
        kind: .modifierOnly,
        keyCode: 61,
        modifiers: modifierOption,
        displayName: "Right ⌥"
    )
    public static let optionSpace = ShortcutSpec(
        kind: .keyCombo,
        keyCode: 49,
        modifiers: modifierOption,
        displayName: "⌥ + Space"
    )
    public static let f5Key = ShortcutSpec(
        kind: .keyCombo,
        keyCode: 96,
        modifiers: 0,
        displayName: "F5"
    )

    public let kind: ShortcutKind
    public let keyCode: Int
    public let modifiers: UInt64
    public let displayName: String

    public init(kind: ShortcutKind, keyCode: Int, modifiers: UInt64, displayName: String) {
        self.kind = kind
        self.keyCode = keyCode
        self.modifiers = modifiers & Self.relevantModifierMask
        self.displayName = displayName
    }

    public var isSingleModifier: Bool {
        kind == .modifierOnly
    }

    public static func parseCLI(_ raw: String) -> ShortcutSpec? {
        switch raw {
        case "functionKey", "Fn":
            return .defaultPrimary
        case "rightOption", "Right ⌥":
            return .rightOption
        case "rightCommand", "Right ⌘":
            return ShortcutSpec(kind: .modifierOnly, keyCode: 54, modifiers: modifierCommand, displayName: "Right ⌘")
        case "f5Key", "F5":
            return .f5Key
        case "optionSpace", "⌥ + Space":
            return .optionSpace
        case "controlOptionSpace", "⌃ + ⌥ + Space":
            return .defaultCommand
        default:
            return nil
        }
    }

    public static func modifierLabel(for keyCode: Int) -> String? {
        switch keyCode {
        case 63: return "Fn"
        case 61: return "Right ⌥"
        case 58: return "Left ⌥"
        case 54: return "Right ⌘"
        case 55: return "Left ⌘"
        case 60: return "Right ⇧"
        case 56: return "Left ⇧"
        case 62: return "Right ⌃"
        case 59: return "Left ⌃"
        default: return nil
        }
    }

    public static func modifierFlag(for keyCode: Int) -> UInt64 {
        switch keyCode {
        case 63: return modifierFunction
        case 58, 61: return modifierOption
        case 54, 55: return modifierCommand
        case 56, 60: return modifierShift
        case 59, 62: return modifierControl
        default: return 0
        }
    }

    public static func formatCombo(keyCode: Int, modifiers: UInt64, keyLabel: String) -> String {
        var parts: [String] = []
        if modifiers & modifierFunction != 0 { parts.append("Fn") }
        if modifiers & modifierControl != 0 { parts.append("⌃") }
        if modifiers & modifierOption != 0 { parts.append("⌥") }
        if modifiers & modifierShift != 0 { parts.append("⇧") }
        if modifiers & modifierCommand != 0 { parts.append("⌘") }
        parts.append(keyLabel)
        return parts.joined(separator: " + ")
    }
}

public enum ActivationMode: String, Codable, Sendable, Equatable, CaseIterable {
    case toggle
    case hold
}

public enum EngineMode: String, Codable, Sendable, Equatable, CaseIterable {
    case rtOnly
    case batchOnly
    case hybrid
}

public enum HybridMergeStrategy: String, Codable, Sendable, Equatable, CaseIterable {
    case llmMerge
    case decisionSelect
    case preferBatch
}

public enum IslandDisplayMode: String, Codable, Sendable, Equatable, CaseIterable {
    case followFocusedScreen
    case primaryScreen
}

public enum OutputLanguage: String, Codable, Sendable, Equatable, CaseIterable {
    case auto
    case english
    case chinese

    public var title: String {
        switch self {
        case .auto: "自动"
        case .english: "英文"
        case .chinese: "中文"
        }
    }

    public var badge: String? {
        switch self {
        case .auto: nil
        case .english: "EN"
        case .chinese: "ZH"
        }
    }
}

public struct QuillConfig: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1
    public static let defaultLarkyBaseURL = "https://larky.hexly.ai/mai"
    public static let defaultLLMBaseURL = "http://127.0.0.1:3425/v1"
    public static let defaultLLMModel = "group/fast"
    public static let defaultLLMTimeoutMs = 5_000
    public static let defaultAutoStopSilenceSeconds = 3.0

    public var schemaVersion: Int
    public var larkyBaseURL: String
    public var engineMode: EngineMode
    public var hybridMergeStrategy: HybridMergeStrategy
    public var llmEnabled: Bool
    public var llmBaseURL: String
    public var llmModel: String
    public var llmTimeoutMs: Int
    public var allowRemoteContext: Bool
    public var primaryShortcut: ShortcutSpec
    public var commandShortcut: ShortcutSpec
    public var activationMode: ActivationMode
    public var doubleTapLatchEnabled: Bool
    public var autoStopSilenceSeconds: Double
    public var islandDisplayMode: IslandDisplayMode
    public var showLiveTranscript: Bool
    public var muteBackgroundAudio: Bool
    public var soundEffectsEnabled: Bool
    public var microphoneMode: MicrophoneMode
    public var selectedMicrophoneUID: String?
    public var outputLanguage: OutputLanguage
    public var historyLimit: Int
    public var triggerWords: [TriggerWordRule]

    public init(
        schemaVersion: Int = QuillConfig.currentSchemaVersion,
        larkyBaseURL: String = QuillConfig.defaultLarkyBaseURL,
        engineMode: EngineMode = .hybrid,
        hybridMergeStrategy: HybridMergeStrategy = .llmMerge,
        llmEnabled: Bool = true,
        llmBaseURL: String = QuillConfig.defaultLLMBaseURL,
        llmModel: String = QuillConfig.defaultLLMModel,
        llmTimeoutMs: Int = QuillConfig.defaultLLMTimeoutMs,
        allowRemoteContext: Bool = false,
        primaryShortcut: ShortcutSpec = .defaultPrimary,
        commandShortcut: ShortcutSpec = .defaultCommand,
        activationMode: ActivationMode = .toggle,
        doubleTapLatchEnabled: Bool = true,
        autoStopSilenceSeconds: Double = QuillConfig.defaultAutoStopSilenceSeconds,
        islandDisplayMode: IslandDisplayMode = .followFocusedScreen,
        showLiveTranscript: Bool = true,
        muteBackgroundAudio: Bool = true,
        soundEffectsEnabled: Bool = true,
        microphoneMode: MicrophoneMode = .autoBuiltIn,
        selectedMicrophoneUID: String? = nil,
        outputLanguage: OutputLanguage = .auto,
        historyLimit: Int = 50,
        triggerWords: [TriggerWordRule] = []
    ) {
        self.schemaVersion = schemaVersion
        self.larkyBaseURL = larkyBaseURL
        self.engineMode = engineMode
        self.hybridMergeStrategy = hybridMergeStrategy
        self.llmEnabled = llmEnabled
        self.llmBaseURL = llmBaseURL
        self.llmModel = llmModel
        self.llmTimeoutMs = llmTimeoutMs
        self.allowRemoteContext = allowRemoteContext
        self.primaryShortcut = primaryShortcut
        self.commandShortcut = commandShortcut
        self.activationMode = activationMode
        self.doubleTapLatchEnabled = doubleTapLatchEnabled
        self.autoStopSilenceSeconds = autoStopSilenceSeconds
        self.islandDisplayMode = islandDisplayMode
        self.showLiveTranscript = showLiveTranscript
        self.muteBackgroundAudio = muteBackgroundAudio
        self.soundEffectsEnabled = soundEffectsEnabled
        self.microphoneMode = microphoneMode
        self.selectedMicrophoneUID = selectedMicrophoneUID
        self.outputLanguage = outputLanguage
        self.historyLimit = historyLimit
        self.triggerWords = triggerWords
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = QuillConfig()
        schemaVersion = try box.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? defaults.schemaVersion
        larkyBaseURL = try box.decodeIfPresent(String.self, forKey: .larkyBaseURL) ?? defaults.larkyBaseURL
        if let rawMode = try box.decodeIfPresent(String.self, forKey: .engineMode) {
            engineMode = EngineMode(rawValue: rawMode) ?? .hybrid
        } else {
            engineMode = defaults.engineMode
        }
        hybridMergeStrategy = try box.decodeIfPresent(HybridMergeStrategy.self, forKey: .hybridMergeStrategy)
            ?? defaults.hybridMergeStrategy
        llmEnabled = try box.decodeIfPresent(Bool.self, forKey: .llmEnabled) ?? defaults.llmEnabled
        llmBaseURL = try box.decodeIfPresent(String.self, forKey: .llmBaseURL) ?? defaults.llmBaseURL
        llmModel = try box.decodeIfPresent(String.self, forKey: .llmModel) ?? defaults.llmModel
        llmTimeoutMs = try box.decodeIfPresent(Int.self, forKey: .llmTimeoutMs) ?? defaults.llmTimeoutMs
        allowRemoteContext = try box.decodeIfPresent(Bool.self, forKey: .allowRemoteContext)
            ?? defaults.allowRemoteContext
        primaryShortcut = try box.decodeIfPresent(ShortcutSpec.self, forKey: .primaryShortcut)
            ?? defaults.primaryShortcut
        commandShortcut = try box.decodeIfPresent(ShortcutSpec.self, forKey: .commandShortcut)
            ?? defaults.commandShortcut
        activationMode = try box.decodeIfPresent(ActivationMode.self, forKey: .activationMode)
            ?? defaults.activationMode
        doubleTapLatchEnabled = try box.decodeIfPresent(Bool.self, forKey: .doubleTapLatchEnabled)
            ?? defaults.doubleTapLatchEnabled
        autoStopSilenceSeconds = try box.decodeIfPresent(Double.self, forKey: .autoStopSilenceSeconds)
            ?? defaults.autoStopSilenceSeconds
        islandDisplayMode = try box.decodeIfPresent(IslandDisplayMode.self, forKey: .islandDisplayMode)
            ?? defaults.islandDisplayMode
        showLiveTranscript = try box.decodeIfPresent(Bool.self, forKey: .showLiveTranscript)
            ?? defaults.showLiveTranscript
        muteBackgroundAudio = try box.decodeIfPresent(Bool.self, forKey: .muteBackgroundAudio)
            ?? defaults.muteBackgroundAudio
        soundEffectsEnabled = try box.decodeIfPresent(Bool.self, forKey: .soundEffectsEnabled)
            ?? defaults.soundEffectsEnabled
        microphoneMode = try box.decodeIfPresent(MicrophoneMode.self, forKey: .microphoneMode)
            ?? defaults.microphoneMode
        selectedMicrophoneUID = try box.decodeIfPresent(String.self, forKey: .selectedMicrophoneUID)
        outputLanguage = try box.decodeIfPresent(OutputLanguage.self, forKey: .outputLanguage)
            ?? defaults.outputLanguage
        historyLimit = try box.decodeIfPresent(Int.self, forKey: .historyLimit) ?? defaults.historyLimit
        triggerWords = try box.decodeIfPresent([TriggerWordRule].self, forKey: .triggerWords)
            ?? defaults.triggerWords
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
        let validAutoStop = autoStopSilenceSeconds == 0
            || (autoStopSilenceSeconds.isFinite && (1.0...10.0).contains(autoStopSilenceSeconds))
        guard validAutoStop else {
            throw ConfigError.invalidValue(key: "autoStopSilenceSeconds", value: "\(autoStopSilenceSeconds)")
        }
        guard !primaryShortcut.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ConfigError.invalidValue(key: "primaryShortcut", value: primaryShortcut.displayName)
        }
        guard !commandShortcut.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ConfigError.invalidValue(key: "commandShortcut", value: commandShortcut.displayName)
        }
        guard (try? LarkyEndpointResolver.resolve(larkyBaseURL)) != nil else {
            throw ConfigError.invalidValue(key: "larkyBaseURL", value: larkyBaseURL)
        }
        guard (try? LarkyEndpointResolver.resolve(llmBaseURL)) != nil else {
            throw ConfigError.invalidValue(key: "llmBaseURL", value: llmBaseURL)
        }
        guard triggerWords.count <= TriggerWordRule.maxRules else {
            throw ConfigError.invalidValue(key: "triggerWords", value: "\(triggerWords.count)")
        }
        for rule in triggerWords {
            try rule.validate()
        }
    }

    public mutating func apply(key: String, value: String) throws {
        var candidate = self
        if try candidate.applyScalar(key: key, value: value)
            || candidate.applyEnumKey(key: key, value: value)
            || candidate.applyShortcutKey(key: key, value: value)
            || candidate.applyLLMKey(key: key, value: value) {
            try candidate.validate()
            self = candidate
            return
        }
        throw ConfigError.unknownKey(key)
    }

    private mutating func applyShortcutKey(key: String, value: String) throws -> Bool {
        switch key {
        case "primaryShortcut":
            guard let spec = ShortcutSpec.parseCLI(value) else {
                throw ConfigError.invalidValue(key: key, value: value)
            }
            primaryShortcut = spec
        case "commandShortcut":
            guard let spec = ShortcutSpec.parseCLI(value) else {
                throw ConfigError.invalidValue(key: key, value: value)
            }
            commandShortcut = spec
        default:
            return false
        }
        return true
    }

    private mutating func applyEnumKey(key: String, value: String) throws -> Bool {
        switch key {
        case "engineMode":
            engineMode = try Self.parseRaw(EngineMode.self, key: key, value: value)
        case "hybridMergeStrategy":
            hybridMergeStrategy = try Self.parseRaw(HybridMergeStrategy.self, key: key, value: value)
        case "activationMode":
            activationMode = try Self.parseRaw(ActivationMode.self, key: key, value: value)
        case "islandDisplayMode":
            islandDisplayMode = try Self.parseRaw(IslandDisplayMode.self, key: key, value: value)
        case "microphoneMode":
            microphoneMode = try Self.parseRaw(MicrophoneMode.self, key: key, value: value)
        case "outputLanguage":
            outputLanguage = try Self.parseRaw(OutputLanguage.self, key: key, value: value)
        default:
            return false
        }
        return true
    }

    private mutating func applyLLMKey(key: String, value: String) throws -> Bool {
        switch key {
        case "llmBaseURL":
            llmBaseURL = value
        case "llmModel":
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw ConfigError.invalidValue(key: key, value: value)
            }
            llmModel = trimmed
        case "selectedMicrophoneUID":
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            selectedMicrophoneUID = trimmed.isEmpty ? nil : trimmed
        default:
            return false
        }
        return true
    }

    private mutating func applyScalar(key: String, value: String) throws -> Bool {
        switch key {
        case "historyLimit":
            historyLimit = try Self.parseInt(key: key, value: value)
        case "llmTimeoutMs":
            llmTimeoutMs = try Self.parseInt(key: key, value: value)
        case "autoStopSilenceSeconds":
            autoStopSilenceSeconds = try Self.parseFiniteDouble(key: key, value: value)
        case "doubleTapLatchEnabled":
            doubleTapLatchEnabled = try Self.parseBool(key: key, value: value)
        case "showLiveTranscript":
            showLiveTranscript = try Self.parseBool(key: key, value: value)
        case "muteBackgroundAudio":
            muteBackgroundAudio = try Self.parseBool(key: key, value: value)
        case "soundEffectsEnabled":
            soundEffectsEnabled = try Self.parseBool(key: key, value: value)
        case "llmEnabled":
            llmEnabled = try Self.parseBool(key: key, value: value)
        case "larkyBaseURL":
            larkyBaseURL = value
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

    private static func parseFiniteDouble(key: String, value: String) throws -> Double {
        guard let parsed = Double(value), parsed.isFinite else {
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
            let safeValue = key.lowercased().contains("url")
                ? ErrorSanitizer.endpointSummary(value)
                : ErrorSanitizer.redact(value)
            return "Invalid value '\(safeValue)' for config key '\(key)'"
        case .futureSchemaVersion(let found, let supported):
            return "Config schemaVersion \(found) is newer than supported \(supported)"
        case .lockTimeout:
            return "Timed out acquiring quill.lock"
        }
    }
}
