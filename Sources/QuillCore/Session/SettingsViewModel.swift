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
    public private(set) var lastLatencySummary: String = "暂无记录"
    public private(set) var probeReport: LarkyProbeReport?
    public private(set) var isProbing = false
    public private(set) var hotwords: [String] = []
    public private(set) var hotwordStatusText: String = "暂无提取记录"
    public var statusMessage: String?
    public var keyFeedbackMessage: String?

    private let store: any QuillConfigStoreProviding
    private let hotwordStore: (any HotwordStoreProviding)?
    private let permissionsReader: @Sendable () -> PermissionsSnapshot
    private let micRequester: @Sendable () -> Void
    private let axPrompter: @Sendable () -> Void
    private let openSettings: @Sendable (PermissionAction) -> Void
    private let credentialProvider: (any LarkyCredentialProviding)?
    private let probeRunner: (@Sendable (QuillConfig) async -> LarkyProbeReport)?
    private let diagnosticProvider: (@Sendable () -> String)?

    public init(
        store: any QuillConfigStoreProviding,
        permissionsReader: @escaping @Sendable () -> PermissionsSnapshot,
        micRequester: @escaping @Sendable () -> Void,
        axPrompter: @escaping @Sendable () -> Void,
        openSettings: @escaping @Sendable (PermissionAction) -> Void,
        probeRunner: (@Sendable (QuillConfig) async -> LarkyProbeReport)? = nil,
        diagnosticProvider: (@Sendable () -> String)? = nil,
        credentialProvider: (any LarkyCredentialProviding)? = nil,
        hotwordStore: (any HotwordStoreProviding)? = nil
    ) {
        self.store = store
        self.hotwordStore = hotwordStore
        self.permissionsReader = permissionsReader
        self.micRequester = micRequester
        self.axPrompter = axPrompter
        self.openSettings = openSettings
        self.credentialProvider = credentialProvider
        self.probeRunner = probeRunner
        self.diagnosticProvider = diagnosticProvider
        self.config = (try? store.loadConfig()) ?? QuillConfig()
        self.permissions = permissionsReader()
        if let diagnosticProvider {
            self.lastInsertionDiagnostic = diagnosticProvider()
        }
        refreshCredentialStatus()
        refreshHotwords()
    }

    public func reload() {
        config = (try? store.loadConfig()) ?? config
        permissions = permissionsReader()
        refreshCredentialStatus()
        refreshHotwords()
    }

    public func refreshHotwords() {
        hotwords = (try? hotwordStore?.loadVocabulary().terms) ?? []
    }

    public func updateHotwordStatus(_ status: String) {
        hotwordStatusText = status
    }

    public func addHotword(_ raw: String) {
        guard let hotwordStore else { return }
        if let updated = try? hotwordStore.updateVocabulary({ $0.merge([raw]) }) {
            hotwords = updated.terms
        }
    }

    public func removeHotword(_ term: String) {
        guard let hotwordStore else { return }
        if let updated = try? hotwordStore.updateVocabulary({ $0.remove(term) }) {
            hotwords = updated.terms
        }
    }

    public func clearHotwords() {
        guard let hotwordStore else { return }
        if let updated = try? hotwordStore.updateVocabulary({ $0.clear() }) {
            hotwords = updated.terms
        }
    }

    public func refreshPermissions() {
        permissions = permissionsReader()
        if let diagnosticProvider {
            lastInsertionDiagnostic = diagnosticProvider()
        }
    }

    public func updateTelemetry(warmStatus: String, latencySummary: String) {
        warmStatusText = warmStatus
        lastLatencySummary = latencySummary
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
        do {
            config = try store.updateConfig { cfg in
                try cfg.apply(key: key, value: value)
            }
            statusMessage = nil
            if key == "larkyBaseURL" {
                refreshCredentialStatus()
            }
        } catch {
            statusMessage = "\(error)"
        }
    }

    public func updatePrimaryShortcut(_ spec: ShortcutSpec) {
        do {
            config = try store.updateConfig { cfg in
                cfg.primaryShortcut = spec
            }
            statusMessage = nil
        } catch {
            statusMessage = "\(error)"
        }
    }

    public func updateCommandShortcut(_ spec: ShortcutSpec) {
        do {
            config = try store.updateConfig { cfg in
                cfg.commandShortcut = spec
            }
            statusMessage = nil
        } catch {
            statusMessage = "\(error)"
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
            keyFeedbackMessage = "已清除钥匙串中的 Key"
            refreshCredentialStatus()
        } catch {
            keyFeedbackMessage = "清除失败：\(error)"
        }
    }

    public func runRealtimeProbe() async {
        guard let probeRunner, !isProbing else { return }
        isProbing = true
        let currentConfig = config
        let report = await probeRunner(currentConfig)
        probeReport = report
        isProbing = false
    }

    public func handleMicrophoneButton() {
        let machine = PermissionsStateMachine(initial: permissions)
        switch machine.actionForMicrophoneButton() {
        case .requestMicrophoneAccess:
            micRequester()
        case .openMicrophoneSettings:
            openSettings(.openMicrophoneSettings)
        default:
            break
        }
        refreshPermissions()
    }

    public func handleAccessibilityButton() {
        let machine = PermissionsStateMachine(initial: permissions)
        switch machine.actionForAccessibilityButton() {
        case .promptAccessibilityTrust:
            axPrompter()
        default:
            break
        }
        refreshPermissions()
    }
}
