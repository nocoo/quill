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

public enum DecisionRoute: String, Codable, Sendable, Equatable, CaseIterable {
    case googleNative
    case magpieProxy

    public var title: String {
        switch self {
        case .googleNative: "原生（带音频）"
        case .magpieProxy: "Magpie"
        }
    }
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

    public var speechLanguageHints: [String] {
        switch self {
        case .auto, .chinese: ["cmn-Hans-CN", "en-US"]
        case .english: ["en-US"]
        }
    }
}

public struct QuillConfig: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1
    public static let defaultLarkyBaseURL = "https://larky.hexly.ai/mai"
    public static let defaultLLMBaseURL = "http://127.0.0.1:3425/v1"
    public static let defaultLLMModel = "group/fast"
    public static let defaultLLMTimeoutMs = 5_000
    public static let defaultGoogleDecisionBaseURL = "https://generativelanguage.googleapis.com/v1beta"
    public static let defaultAutoStopSilenceSeconds = 3.0

    public var schemaVersion: Int
    public var speechProvider: SpeechProviderID
    public var larkyBaseURL: String
    public var engineMode: EngineMode
    public var hybridMergeStrategy: HybridMergeStrategy
    public var llmEnabled: Bool
    public var llmBaseURL: String
    public var llmModel: String
    public var llmTimeoutMs: Int
    public var decisionRoute: DecisionRoute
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
    public var remoteControlEnabled: Bool
    public var remoteVoiceKeyTarget: RemoteVoiceKeyTarget
    public var remoteButtonBindings: [RemoteButtonBinding]

    public init(
        schemaVersion: Int = QuillConfig.currentSchemaVersion,
        speechProvider: SpeechProviderID = .defaultID,
        larkyBaseURL: String = QuillConfig.defaultLarkyBaseURL,
        engineMode: EngineMode = .hybrid,
        hybridMergeStrategy: HybridMergeStrategy = .llmMerge,
        llmEnabled: Bool = true,
        llmBaseURL: String = QuillConfig.defaultLLMBaseURL,
        llmModel: String = QuillConfig.defaultLLMModel,
        llmTimeoutMs: Int = QuillConfig.defaultLLMTimeoutMs,
        decisionRoute: DecisionRoute = .googleNative,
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
        historyLimit: Int = 100,
        triggerWords: [TriggerWordRule] = [],
        remoteControlEnabled: Bool = true,
        remoteVoiceKeyTarget: RemoteVoiceKeyTarget = .followPrimary,
        remoteButtonBindings: [RemoteButtonBinding] = []
    ) {
        self.schemaVersion = schemaVersion
        self.speechProvider = speechProvider
        self.larkyBaseURL = larkyBaseURL
        self.engineMode = engineMode
        self.hybridMergeStrategy = hybridMergeStrategy
        self.llmEnabled = llmEnabled
        self.llmBaseURL = llmBaseURL
        self.llmModel = llmModel
        self.llmTimeoutMs = llmTimeoutMs
        self.decisionRoute = decisionRoute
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
        self.remoteControlEnabled = remoteControlEnabled
        self.remoteVoiceKeyTarget = remoteVoiceKeyTarget
        self.remoteButtonBindings = remoteButtonBindings
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        let def = QuillConfig()
        schemaVersion = try box.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? def.schemaVersion
        speechProvider = try box.decodeIfPresent(SpeechProviderID.self, forKey: .speechProvider)
            ?? def.speechProvider
        larkyBaseURL = try box.decodeIfPresent(String.self, forKey: .larkyBaseURL) ?? def.larkyBaseURL
        let rawMode = try box.decodeIfPresent(String.self, forKey: .engineMode)
        engineMode = rawMode.map { EngineMode(rawValue: $0) ?? .hybrid } ?? def.engineMode
        hybridMergeStrategy = try box.decodeIfPresent(HybridMergeStrategy.self, forKey: .hybridMergeStrategy)
            ?? def.hybridMergeStrategy
        llmEnabled = try box.decodeIfPresent(Bool.self, forKey: .llmEnabled) ?? def.llmEnabled
        llmBaseURL = try box.decodeIfPresent(String.self, forKey: .llmBaseURL) ?? def.llmBaseURL
        llmModel = try box.decodeIfPresent(String.self, forKey: .llmModel) ?? def.llmModel
        llmTimeoutMs = try box.decodeIfPresent(Int.self, forKey: .llmTimeoutMs) ?? def.llmTimeoutMs
        decisionRoute = try box.decodeIfPresent(DecisionRoute.self, forKey: .decisionRoute) ?? def.decisionRoute
        allowRemoteContext = try box.decodeIfPresent(Bool.self, forKey: .allowRemoteContext) ?? def.allowRemoteContext
        primaryShortcut = try box.decodeIfPresent(ShortcutSpec.self, forKey: .primaryShortcut) ?? def.primaryShortcut
        commandShortcut = try box.decodeIfPresent(ShortcutSpec.self, forKey: .commandShortcut) ?? def.commandShortcut
        activationMode = try box.decodeIfPresent(ActivationMode.self, forKey: .activationMode) ?? def.activationMode
        doubleTapLatchEnabled = try box.decodeIfPresent(Bool.self, forKey: .doubleTapLatchEnabled)
            ?? def.doubleTapLatchEnabled
        autoStopSilenceSeconds = try box.decodeIfPresent(Double.self, forKey: .autoStopSilenceSeconds)
            ?? def.autoStopSilenceSeconds
        islandDisplayMode = try box.decodeIfPresent(IslandDisplayMode.self, forKey: .islandDisplayMode)
            ?? def.islandDisplayMode
        showLiveTranscript = try box.decodeIfPresent(Bool.self, forKey: .showLiveTranscript) ?? def.showLiveTranscript
        muteBackgroundAudio = try box.decodeIfPresent(Bool.self, forKey: .muteBackgroundAudio)
            ?? def.muteBackgroundAudio
        soundEffectsEnabled = try box.decodeIfPresent(Bool.self, forKey: .soundEffectsEnabled)
            ?? def.soundEffectsEnabled
        microphoneMode = try box.decodeIfPresent(MicrophoneMode.self, forKey: .microphoneMode) ?? def.microphoneMode
        selectedMicrophoneUID = try box.decodeIfPresent(String.self, forKey: .selectedMicrophoneUID)
        outputLanguage = try box.decodeIfPresent(OutputLanguage.self, forKey: .outputLanguage) ?? def.outputLanguage
        historyLimit = try box.decodeIfPresent(Int.self, forKey: .historyLimit) ?? def.historyLimit
        triggerWords = try box.decodeIfPresent([TriggerWordRule].self, forKey: .triggerWords) ?? def.triggerWords
        remoteControlEnabled = try box.decodeIfPresent(Bool.self, forKey: .remoteControlEnabled)
            ?? def.remoteControlEnabled
        remoteVoiceKeyTarget = try box.decodeIfPresent(RemoteVoiceKeyTarget.self, forKey: .remoteVoiceKeyTarget)
            ?? def.remoteVoiceKeyTarget
        remoteButtonBindings = try box.decodeIfPresent([RemoteButtonBinding].self, forKey: .remoteButtonBindings)
            ?? def.remoteButtonBindings
    }
}
