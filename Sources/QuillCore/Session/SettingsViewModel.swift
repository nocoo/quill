import Foundation
import Observation

@Observable
@MainActor
public final class SettingsViewModel {
    public private(set) var config: QuillConfig
    public private(set) var permissions: PermissionsSnapshot
    public internal(set) var activeProviderCredentialStatus: String = "未配置"
    public internal(set) var activeGatewayHost: String = ""
    public internal(set) var googleDecisionKeyStatus: String = "未配置"
    public private(set) var lastInsertionDiagnostic: String = "暂无插入记录"
    public private(set) var warmStatusText: String = "待机"
    public private(set) var warmStatusState: WarmConnectionStatus = .cold
    public private(set) var lastLatencySummary: String = "暂无记录"
    public private(set) var recentLatencies: [RealtimeLatencyMetrics] = []
    public private(set) var telemetry = SettingsTelemetrySummary.empty
    public private(set) var probeReport: SpeechProbeReport?
    public private(set) var isProbing = false
    public internal(set) var recentDiagnosticEvents: [SpeechDiagnosticEvent] = []
    public internal(set) var droppedDiagnosticWrites = 0
    public internal(set) var hotwords: [String] = []
    public internal(set) var hotwordEntries: [HotwordEntry] = []
    public internal(set) var vocabularyMappings: [VocabularyMapping] = []
    public internal(set) var retiredHotwords: [RetiredHotwordEntry] = []
    public internal(set) var isAuditingVocabulary = false
    public var hotwordSortOrder: HotwordSortOrder = .heat
    public private(set) var hotwordStatusText: String = "暂无提取记录"
    public private(set) var availableMicrophones: [AudioInputDeviceInfo] = []
    public internal(set) var historyEntries: [DictationHistoryEntry] = []
    public internal(set) var hasLoadedHistory = false
    public internal(set) var historyMutationEpoch: UInt64 = 0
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
    public var onForceMagpieRefresh: (@MainActor () -> Void)?
    public var remoteStatusRefresher: (@Sendable () -> RemoteConnectionStatus)?
    public var remoteInputMonitoringRequester: (@Sendable () -> Void)?
    public var remoteAudioReconnectRequester: (@Sendable () -> Void)?
    public var historyAudioToggler: (@MainActor (DictationHistoryEntry) -> Void)?
    public var historyAudioStopper: (@MainActor () -> Void)?
    public var historyFolderOpener: (@MainActor () -> Void)?
    public var vocabularyAuditor: (@MainActor () -> Void)?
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
    let engineRegistry: SpeechEngineRegistry
    let credentialSources: (any SpeechCredentialSourceAccess)?
    let googleDecisionCredentialProvider: (any GoogleDecisionCredentialProviding)?
    let diagnostics: (any SpeechDiagnosticsSink)?
    private let probeRunner: (@Sendable (QuillConfig) async -> SpeechProbeReport)?
    private let diagnosticProvider: (@Sendable () -> String)?
    private let microphonesReader: (@Sendable () -> [AudioInputDeviceInfo])?
    private var probeGeneration: UInt64 = 0

    public init(
        store: any QuillConfigStoreProviding,
        permissionsReader: @escaping @Sendable () -> PermissionsSnapshot,
        micRequester: @escaping @Sendable () -> Void,
        axPrompter: @escaping @Sendable () -> Void,
        openSettings: @escaping @Sendable (PermissionAction) -> Void,
        probeRunner: (@Sendable (QuillConfig) async -> SpeechProbeReport)? = nil,
        diagnosticProvider: (@Sendable () -> String)? = nil,
        engineRegistry: SpeechEngineRegistry = SpeechEngineRegistry.makeValidated([]),
        credentialSources: (any SpeechCredentialSourceAccess)? = nil,
        googleDecisionCredentialProvider: (any GoogleDecisionCredentialProviding)? = nil,
        diagnostics: (any SpeechDiagnosticsSink)? = nil,
        onShortcutChanged: ((ShortcutSpec, ShortcutSpec) -> Void)? = nil,
        hotwordStore: (any HotwordStoreProviding)? = nil,
        historyStore: (any HistoryStoreProviding)? = nil,
        onConfigUpdated: ((QuillConfig) -> Void)? = nil,
        onVocabularyUpdated: ((HotwordVocabulary) -> Void)? = nil,
        microphonesReader: (@Sendable () -> [AudioInputDeviceInfo])? = nil,
        eagerLoadHistory: Bool = true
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
        self.engineRegistry = engineRegistry
        self.credentialSources = credentialSources
        self.googleDecisionCredentialProvider = googleDecisionCredentialProvider
            ?? (credentialSources as? (any GoogleDecisionCredentialProviding))
        self.diagnostics = diagnostics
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
        refreshGoogleDecisionCredentialStatus()
        refreshDiagnostics()
        refreshHotwords()
        if eagerLoadHistory {
            refreshHistory()
        }
        refreshMicrophones()
    }

    public func reload() {
        applyStoredConfig((try? store.loadConfig()) ?? config, reloading: true)
        refreshPermissions()
        refreshDiagnostics()
        refreshHotwords()
        if hasLoadedHistory || selectedTab == .history {
            refreshHistory()
        }
        refreshMicrophones()
        refreshLaunchAtLogin()
    }

    public func refreshMicrophones() {
        if let microphonesReader { availableMicrophones = microphonesReader() }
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
            applyVocabularySnapshot(vocab)
        } catch {
            statusMessage = "读取热词失败 · \(error)"
        }
    }

    public func updateHotwordStatus(_ status: String) { hotwordStatusText = status }

    public func applyVocabularySnapshot(_ vocab: HotwordVocabulary) {
        hotwordEntries = vocab.entries
        hotwords = vocab.terms
        vocabularyMappings = vocab.mappings
        retiredHotwords = vocab.retired
    }

    func updateVocabulary(_ transform: (inout HotwordVocabulary) -> Void) {
        guard let hotwordStore else { return }
        do {
            let updated = try hotwordStore.updateVocabulary(transform)
            applyVocabularySnapshot(updated)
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
        if let diagnosticProvider { lastInsertionDiagnostic = diagnosticProvider() }
    }

    public var isCredentialConfigured: Bool {
        activeProviderDescriptor != nil && activeProviderCredentialStatus != "未配置"
    }

    public var gatewayHost: String {
        activeGatewayHost.isEmpty ? SettingsTelemetrySummary.gatewayHost(from: config.larkyBaseURL) : activeGatewayHost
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
        refreshDiagnostics()
    }

    public func applyConfig(key: String, value: String) {
        let allowed: Set<SpeechProviderID>? = engineRegistry.registeredIDs.isEmpty
            ? nil
            : Set(engineRegistry.registeredIDs)
        updateConfig { try $0.apply(key: key, value: value, allowedProviders: allowed) }
    }

    public func switchSpeechProvider(_ providerID: SpeechProviderID) {
        applyConfig(key: "speechProvider", value: providerID.rawValue)
    }

    public func selectMicrophoneOption(_ option: MicrophoneQuickOption) {
        updateConfig { cfg in
            switch option {
            case .autoBuiltIn:
                cfg.microphoneMode = .autoBuiltIn
            case .systemDefault:
                cfg.microphoneMode = .systemDefault
            case .specific(let uid):
                cfg.microphoneMode = .specific
                cfg.selectedMicrophoneUID = uid
            }
        }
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
        updateConfig { cfg in cfg.triggerWords.removeAll { $0.id == id } }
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
        let providerChanged = previous.speechProvider != updated.speechProvider
        let gatewayChanged = previous.larkyBaseURL != updated.larkyBaseURL
        if providerChanged || gatewayChanged || previous.engineMode != updated.engineMode {
            invalidateProbe()
        }
        if previous.llmBaseURL != updated.llmBaseURL || previous.llmEnabled != updated.llmEnabled {
            invalidateMagpieStatus()
        }
        if providerChanged || gatewayChanged { keyFeedbackMessage = nil }
        if providerChanged || gatewayChanged || reloading { refreshCredentialStatus() }
        if reloading || previous.decisionRoute != updated.decisionRoute {
            refreshGoogleDecisionCredentialStatus()
        }
        if previous.primaryShortcut != updated.primaryShortcut || previous.commandShortcut != updated.commandShortcut {
            onShortcutChanged?(updated.primaryShortcut, updated.commandShortcut)
        }
        if previous.historyLimit != updated.historyLimit && hasLoadedHistory {
            refreshHistory()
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
        refreshDiagnostics()
    }

    func invalidateProbe() {
        probeGeneration &+= 1
        probeReport = nil
    }
}
