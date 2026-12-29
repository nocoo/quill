import Foundation

extension QuillConfig {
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
        guard (try? EndpointSafetyValidator.validateBaseURL(larkyBaseURL)) != nil else {
            throw ConfigError.invalidValue(key: "larkyBaseURL", value: larkyBaseURL)
        }
        guard (try? EndpointSafetyValidator.validateBaseURL(llmBaseURL)) != nil else {
            throw ConfigError.invalidValue(key: "llmBaseURL", value: llmBaseURL)
        }
        guard triggerWords.count <= TriggerWordRule.maxRules else {
            throw ConfigError.invalidValue(key: "triggerWords", value: "\(triggerWords.count)")
        }
        for rule in triggerWords {
            try rule.validate()
        }
        try validateRemoteBindings()
    }

    private func validateRemoteBindings() throws {
        var seen = Set<RemoteControlButton>()
        for binding in remoteButtonBindings {
            guard seen.insert(binding.button).inserted else {
                throw ConfigError.invalidValue(key: "remoteButtonBindings", value: binding.button.rawValue)
            }
            try binding.action.validate()
        }
    }

    public mutating func apply(
        key: String,
        value: String,
        allowedProviders: Set<SpeechProviderID>? = nil
    ) throws {
        var candidate = self
        if key == "speechProvider" {
            guard let parsed = SpeechProviderID(rawValue: value) else {
                throw ConfigError.invalidValue(key: key, value: value)
            }
            if let allowedProviders, !allowedProviders.contains(parsed) {
                throw ConfigError.invalidValue(key: key, value: value)
            }
            candidate.speechProvider = parsed
            try candidate.validate()
            self = candidate
            return
        }
        if try candidate.applyScalar(key: key, value: value)
            || candidate.applyEnumKey(key: key, value: value)
            || candidate.applyShortcutKey(key: key, value: value)
            || candidate.applyLLMKey(key: key, value: value)
            || candidate.applyRemoteKey(key: key, value: value) {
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
        case "decisionRoute":
            decisionRoute = try Self.parseRaw(DecisionRoute.self, key: key, value: value)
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

    private mutating func applyRemoteKey(key: String, value: String) throws -> Bool {
        switch key {
        case "remoteControlEnabled":
            remoteControlEnabled = try Self.parseBool(key: key, value: value)
        case "remoteVoiceKeyTarget":
            remoteVoiceKeyTarget = try Self.parseRaw(RemoteVoiceKeyTarget.self, key: key, value: value)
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
