import Foundation
import Observation

@Observable
@MainActor
public final class SettingsViewModel {
    public private(set) var config: QuillConfig
    public private(set) var permissions: PermissionsSnapshot
    public private(set) var larkyKeyStatus: String = "未配置"
    public private(set) var lastInsertionDiagnostic: String = "暂无插入记录"
    public private(set) var warmStatusText: String = "待机"
    public private(set) var warmStatusState: WarmConnectionStatus = .cold
    public private(set) var lastLatencySummary: String = "暂无记录"
    public private(set) var recentLatencies: [RealtimeLatencyMetrics] = []
    public private(set) var telemetry = SettingsTelemetrySummary.empty
    public private(set) var probeReport: LarkyProbeReport?
    public private(set) var isProbing = false
    public private(set) var hotwords: [String] = []
    public private(set) var vocabularyMappings: [VocabularyMapping] = []
    public private(set) var hotwordStatusText: String = "暂无提取记录"
    public private(set) var availableMicrophones: [AudioInputDeviceInfo] = []
    public internal(set) var historyEntries: [DictationHistoryEntry] = []
    public internal(set) var playingHistoryEntryID: UUID?
    public internal(set) var retryingHistoryEntryIDs: Set<UUID> = []
    public internal(set) var launchAtLoginStatus: LaunchAtLoginStatus = .disabled
    public internal(set) var magpieReachable: Bool?
    public internal(set) var isCheckingMagpie = false
    public internal(set) var remoteStatus: RemoteConnectionStatus = .disconnected
    public var selectedTab: SettingsTab = .overview
    public var statusMessage: String?
    public var keyFeedbackMessage: String?
    public var permissionsRefresher: (@Sendable () -> Void)?
    public var launchAtLoginReader: (@Sendable () -> LaunchAtLoginStatus)?
    public var launchAtLoginSetter: (@Sendable (Bool) throws -> LaunchAtLoginStatus)?
    public var magpieChecker: (@Sendable (QuillConfig) async -> Bool)?
    public var remoteStatusRefresher: (@Sendable () -> RemoteConnectionStatus)?
    public var remoteInputMonitoringRequester: (@Sendable () -> Void)?
    public var remoteAudioReconnectRequester: (@Sendable () -> Void)?
    public var historyAudioToggler: (@MainActor (DictationHistoryEntry) -> Void)?
    public var historyAudioStopper: (@MainActor () -> Void)?
    public var historyFolderOpener: (@MainActor () -> Void)?
    public var historyRetranscriber: (
        @Sendable (
            DictationHistoryEntry,
            Data,
            QuillConfig,
            [String],
            [VocabularyMapping]
        ) async -> DualEnginePostProcessor.HistoryRetranscribeResult
    )?
    var magpieCheckGeneration: UInt64 = 0

    private let store: any QuillConfigStoreProviding
    let hotwordStore: (any HotwordStoreProviding)?
    let historyStore: (any HistoryStoreProviding)?
    private let onShortcutChanged: ((ShortcutSpec, ShortcutSpec) -> Void)?
    private let onConfigUpdated: ((QuillConfig) -> Void)?
    let onVocabularyUpdated: ((HotwordVocabulary) -> Void)?
    private let permissionsReader: @Sendable () -> PermissionsSnapshot
    let micRequester: @Sendable () -> Void
    let axPrompter: @Sendable () -> Void
    let openSettings: @Sendable (PermissionAction) -> Void
    private let credentialProvider: (any LarkyCredentialProviding)?
    private let probeRunner: (@Sendable (QuillConfig) async -> LarkyProbeReport)?
    private let diagnosticProvider: (@Sendable () -> String)?
    private let microphonesReader: (@Sendable () -> [AudioInputDeviceInfo])?
    private var probeGeneration: UInt64 = 0

    public init(
        store: any QuillConfigStoreProviding,
        permissionsReader: @escaping @Sendable () -> PermissionsSnapshot,
        micRequester: @escaping @Sendable () -> Void,
        axPrompter: @escaping @Sendable () -> Void,
        openSettings: @escaping @Sendable (PermissionAction) -> Void,
        probeRunner: (@Sendable (QuillConfig) async -> LarkyProbeReport)? = nil,
        diagnosticProvider: (@Sendable () -> String)? = nil,
        credentialProvider: (any LarkyCredentialProviding)? = nil,
        onShortcutChanged: ((ShortcutSpec, ShortcutSpec) -> Void)? = nil,
        hotwordStore: (any HotwordStoreProviding)? = nil,
        historyStore: (any HistoryStoreProviding)? = nil,
        onConfigUpdated: ((QuillConfig) -> Void)? = nil,
        onVocabularyUpdated: ((HotwordVocabulary) -> Void)? = nil,
        microphonesReader: (@Sendable () -> [AudioInputDeviceInfo])? = nil
    ) {
        self.store = store
        self.hotwordStore = hotwordStore
        self.historyStore = historyStore
        self.onShortcutChanged = onShortcutChanged
        self.onConfigUpdated = onConfigUpdated
        self.onVocabularyUpdated = onVocabularyUpdated
        self.permissionsReader = permissionsReader
        self.micRequester = micRequester
        self.axPrompter = axPrompter
        self.openSettings = openSettings
        self.credentialProvider = credentialProvider
        self.probeRunner = probeRunner
        self.diagnosticProvider = diagnosticProvider
        self.microphonesReader = microphonesReader
        let savedConfig = try? store.loadConfig()
        self.config = savedConfig ?? QuillConfig()
        self.permissions = permissionsReader()
        if let diagnosticProvider {
            self.lastInsertionDiagnostic = diagnosticProvider()
        }
        if let savedConfig { onShortcutChanged?(savedConfig.primaryShortcut, savedConfig.commandShortcut) }
        refreshCredentialStatus()
        refreshHotwords()
        refreshHistory()
        refreshMicrophones()
    }

    public func reload() {
        applyStoredConfig((try? store.loadConfig()) ?? config, reloading: true)
        refreshPermissions()
        refreshHotwords()
        refreshHistory()
        refreshMicrophones()
        refreshLaunchAtLogin()
    }

    public func refreshMicrophones() {
        if let microphonesReader {
            availableMicrophones = microphonesReader()
        }
    }

    public func applyMicrophones(_ devices: [AudioInputDeviceInfo]) {
        availableMicrophones = devices
    }

    public var resolvedMicrophone: ResolvedMicrophone {
        MicrophoneSelectionResolver.resolve(
            mode: config.microphoneMode,
            selectedUID: config.selectedMicrophoneUID,
            devices: availableMicrophones
        )
    }

    public var resolvedMicrophoneName: String {
        resolvedMicrophone.device?.name ?? "未检测到输入设备"
    }

    public func refreshHotwords() {
        do {
            let vocab = try hotwordStore?.loadVocabulary() ?? HotwordVocabulary()
            hotwords = vocab.terms
            vocabularyMappings = vocab.mappings
        } catch {
            statusMessage = "读取热词失败 · \(error)"
        }
    }

    public func updateHotwordStatus(_ status: String) {
        hotwordStatusText = status
    }

    public func addHotword(_ raw: String) {
        if let mapping = HotwordVocabulary.parseMapping(raw) {
            updateVocabulary { $0.mergeMapping(wrong: mapping.wrong, right: mapping.right) }
        } else {
            updateVocabulary { $0.merge([raw]) }
        }
    }

    public func removeHotword(_ term: String) {
        updateVocabulary { $0.remove(term) }
    }

    public func removeMapping(wrong: String) {
        updateVocabulary { $0.removeMapping(wrong: wrong) }
    }

    public func clearHotwords() {
        updateVocabulary { $0.clear() }
    }

    private func updateVocabulary(_ transform: (inout HotwordVocabulary) -> Void) {
        guard let hotwordStore else { return }
        do {
            let updated = try hotwordStore.updateVocabulary(transform)
            hotwords = updated.terms
            vocabularyMappings = updated.mappings
            onVocabularyUpdated?(updated)
            statusMessage = nil
        } catch {
            statusMessage = "保存热词失败 · \(error)"
        }
    }

    public func refreshPermissions() {
        if let permissionsRefresher {
            permissionsRefresher()
            return
        }
        applyPermissionsSnapshot(permissionsReader())
    }

    public func applyPermissionsSnapshot(_ snapshot: PermissionsSnapshot) {
        permissions = snapshot
        if let diagnosticProvider {
            lastInsertionDiagnostic = diagnosticProvider()
        }
    }

    public var isCredentialConfigured: Bool {
        larkyKeyStatus != "未配置"
    }

    public var gatewayHost: String {
        SettingsTelemetrySummary.gatewayHost(from: config.larkyBaseURL)
    }

    public func updateTelemetry(
        warmStatus: String,
        warmState: WarmConnectionStatus = .cold,
        latencySummary: String,
        recentLatencies: [RealtimeLatencyMetrics] = []
    ) {
        warmStatusText = warmStatus
        warmStatusState = warmState
        lastLatencySummary = latencySummary
        self.recentLatencies = recentLatencies
        telemetry = SettingsTelemetrySummary(metrics: recentLatencies)
    }

    public func refreshCredentialStatus() {
        guard let credentialProvider else {
            larkyKeyStatus = "未配置"
            return
        }
        let creds = credentialProvider.resolve(preferredBaseURL: config.larkyBaseURL)
        if creds.apiKey == nil || creds.source == .unset {
            larkyKeyStatus = "未配置"
        } else {
            larkyKeyStatus = "\(creds.source.rawValue) · \(creds.maskedKey)"
        }
    }

    public func applyConfig(key: String, value: String) {
        updateConfig { try $0.apply(key: key, value: value) }
    }

    public func updatePrimaryShortcut(_ spec: ShortcutSpec) {
        updateConfig { $0.primaryShortcut = spec }
    }

    public func updateCommandShortcut(_ spec: ShortcutSpec) {
        updateConfig { $0.commandShortcut = spec }
    }

    public func upsertTriggerWord(_ rule: TriggerWordRule) {
        updateConfig { cfg in
            try rule.validate()
            if let index = cfg.triggerWords.firstIndex(where: { $0.id == rule.id }) {
                cfg.triggerWords[index] = rule
            } else {
                guard cfg.triggerWords.count < TriggerWordRule.maxRules else {
                    throw ConfigError.invalidValue(key: "triggerWords", value: "\(cfg.triggerWords.count + 1)")
                }
                cfg.triggerWords.append(rule)
            }
        }
    }

    public func toggleTriggerWord(id: String, enabled: Bool) {
        updateConfig { cfg in
            guard let index = cfg.triggerWords.firstIndex(where: { $0.id == id }) else { return }
            cfg.triggerWords[index].enabled = enabled
        }
    }

    public func removeTriggerWord(id: String) {
        updateConfig { cfg in
            cfg.triggerWords.removeAll { $0.id == id }
        }
    }

    private func updateConfig(_ transform: (inout QuillConfig) throws -> Void) {
        do {
            applyStoredConfig(try store.updateConfig(transform))
            statusMessage = nil
        } catch {
            statusMessage = "\(error)"
        }
    }

    private func applyStoredConfig(_ updated: QuillConfig, reloading: Bool = false) {
        let previous = config
        config = updated
        onConfigUpdated?(updated)
        let gatewayChanged = previous.larkyBaseURL != updated.larkyBaseURL
        if gatewayChanged || previous.engineMode != updated.engineMode { invalidateProbe() }
        if previous.llmBaseURL != updated.llmBaseURL || previous.llmEnabled != updated.llmEnabled {
            invalidateMagpieStatus()
        }
        if gatewayChanged { keyFeedbackMessage = nil }
        if gatewayChanged || reloading { refreshCredentialStatus() }
        if previous.primaryShortcut != updated.primaryShortcut || previous.commandShortcut != updated.commandShortcut {
            onShortcutChanged?(updated.primaryShortcut, updated.commandShortcut)
        }
        if previous.historyLimit != updated.historyLimit {
            refreshHistory()
        }
    }

    public func saveLarkyAPIKey(_ rawKey: String) {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            keyFeedbackMessage = "API Key 不能为空"
            return
        }
        guard let credentialProvider else {
            keyFeedbackMessage = "钥匙串适配器未就绪"
            return
        }
        do {
            let origin = try LarkyEndpointResolver.resolve(config.larkyBaseURL).gatewayOrigin
            try credentialProvider.saveKey(trimmed, forOrigin: origin)
            invalidateProbe()
            keyFeedbackMessage = "已安全写入钥匙串（绑定 \(origin)）"
            refreshCredentialStatus()
        } catch {
            keyFeedbackMessage = "保存失败：\(error)"
        }
    }

    public func deleteLarkyAPIKey() {
        guard let credentialProvider else { return }
        do {
            let origin = try LarkyEndpointResolver.resolve(config.larkyBaseURL).gatewayOrigin
            try credentialProvider.deleteKey(forOrigin: origin)
            invalidateProbe()
            keyFeedbackMessage = "已清除钥匙串中的 Key"
            refreshCredentialStatus()
        } catch {
            keyFeedbackMessage = "清除失败：\(error)"
        }
    }

    public func runRealtimeProbe() async {
        guard let probeRunner, !isProbing else { return }
        probeGeneration &+= 1
        let expectedGeneration = probeGeneration
        isProbing = true
        let currentConfig = config
        let report = await probeRunner(currentConfig)
        isProbing = false
        guard expectedGeneration == probeGeneration else { return }
        probeReport = report
    }

    private func invalidateProbe() {
        probeGeneration &+= 1
        probeReport = nil
    }
}
