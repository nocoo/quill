import Foundation

public enum LaunchAtLoginStatus: String, Sendable, Equatable {
    case disabled
    case enabled
    case requiresApproval
    case unavailable

    public var isEnabled: Bool {
        self == .enabled || self == .requiresApproval
    }
}

extension SettingsViewModel {
    public var registeredProviders: [SpeechProviderDescriptor] {
        engineRegistry.allDescriptors
    }

    public var activeProviderDescriptor: SpeechProviderDescriptor? {
        engineRegistry.descriptor(for: config.speechProvider)
    }

    public var activeProviderDisplayName: String {
        activeProviderDescriptor?.displayName ?? config.speechProvider.rawValue
    }

    public var activeProviderShortName: String {
        activeProviderDescriptor?.shortName ?? config.speechProvider.rawValue.uppercased()
    }

    public var isActiveProviderEditable: Bool {
        engineRegistry.engine(for: config.speechProvider) is (any SpeechCredentialEditableEngine)
    }

    public var alternateReadyProvider: SpeechProviderDescriptor? {
        guard let credentialSources else { return nil }
        for alt in engineRegistry.alternateEngines(excluding: config.speechProvider)
        where alt.resolveCredentials(from: credentialSources, config: config).isConfigured {
            return alt.descriptor
        }
        return nil
    }

    public func refreshLaunchAtLogin() {
        guard let launchAtLoginReader else { return }
        launchAtLoginStatus = launchAtLoginReader()
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        guard let launchAtLoginSetter else { return }
        do {
            launchAtLoginStatus = try launchAtLoginSetter(enabled)
            statusMessage = nil
        } catch {
            refreshLaunchAtLogin()
            statusMessage = "更新开机自启失败 · \(error.localizedDescription)"
        }
    }

    public static let maxConcurrentRetries = 2

    public var isRetryCapacityFull: Bool {
        retryingHistoryEntryIDs.count >= Self.maxConcurrentRetries
    }

    public func refreshMagpieStatus(force: Bool = false) {
        if force { onForceMagpieRefresh?() }
        guard let magpieChecker, !isCheckingMagpie else { return }
        magpieCheckGeneration &+= 1
        let expected = magpieCheckGeneration
        isCheckingMagpie = true
        let currentConfig = config
        Task { @MainActor [weak self] in
            let reachable = await magpieChecker(currentConfig)
            guard let self, expected == self.magpieCheckGeneration else { return }
            self.magpieReachable = reachable
            self.isCheckingMagpie = false
        }
    }

    func invalidateMagpieStatus() {
        magpieCheckGeneration &+= 1
        magpieReachable = nil
        isCheckingMagpie = false
    }

    public var resolvedRemoteVoiceMapping: ResolvedRemoteVoiceMapping? {
        RemoteVoiceMappingResolver.resolve(
            enabled: config.remoteControlEnabled,
            target: config.remoteVoiceKeyTarget,
            primaryShortcut: config.primaryShortcut
        )
    }

    public func applyRemoteStatus(_ status: RemoteConnectionStatus) {
        remoteStatus = status
    }

    public func refreshRemoteStatus() {
        guard let remoteStatusRefresher else { return }
        remoteStatus = remoteStatusRefresher()
    }

    public func requestRemoteInputMonitoring() {
        remoteInputMonitoringRequester?()
    }

    public func requestRemoteAudioReconnect() {
        remoteAudioReconnectRequester?()
    }

    public func ensureHistoryLoaded() {
        guard !hasLoadedHistory else { return }
        refreshHistory()
    }

    public func refreshHistory() {
        do {
            historyEntries = try historyStore?.loadHistory() ?? []
            hasLoadedHistory = true
            if let playing = playingHistoryEntryID, !historyEntries.contains(where: { $0.id == playing }) {
                stopHistoryPlayback()
            }
        } catch {
            statusMessage = "读取历史记录失败 · \(error)"
        }
    }

    public func applyHistoryEntries(_ entries: [DictationHistoryEntry]) {
        historyEntries = entries
        hasLoadedHistory = true
        if let playing = playingHistoryEntryID, !entries.contains(where: { $0.id == playing }) {
            stopHistoryPlayback()
        }
    }

    public func removeHistoryEntry(id: UUID) {
        if playingHistoryEntryID == id { stopHistoryPlayback() }
        guard let historyStore else { return }
        do {
            historyMutationEpoch &+= 1
            historyEntries = try historyStore.removeHistory(id: id)
            statusMessage = nil
        } catch {
            statusMessage = "删除历史记录失败 · \(error)"
        }
    }

    public func clearHistory() {
        stopHistoryPlayback()
        guard let historyStore else { return }
        do {
            historyMutationEpoch &+= 1
            try historyStore.clearHistory()
            historyEntries = []
            statusMessage = nil
        } catch {
            statusMessage = "清空历史记录失败 · \(error)"
        }
    }

    public func toggleHistoryPlayback(for entry: DictationHistoryEntry) {
        historyAudioToggler?(entry)
    }

    public func stopHistoryPlayback() {
        historyAudioStopper?()
        playingHistoryEntryID = nil
    }

    public func applyPlayingHistoryEntry(_ id: UUID?) {
        playingHistoryEntryID = id
    }

    public func openRecordingsFolder() {
        historyFolderOpener?()
    }

    public func retranscribeHistoryEntry(_ entry: DictationHistoryEntry) {
        guard !retryingHistoryEntryIDs.contains(entry.id), !isRetryCapacityFull else { return }
        guard let fileName = entry.audioFileName,
              let historyStore,
              let retranscriber = historyRetranscriber else {
            statusMessage = "该条记录没有可重跑的原始录音"
            return
        }
        retryingHistoryEntryIDs.insert(entry.id)
        statusMessage = nil
        let currentConfig = config
        let currentHotwords = hotwords
        let currentMappings = vocabularyMappings
        Task { @MainActor [weak self] in
            let loadedWAV: Result<Data, Error> = await Task.detached(priority: .userInitiated) {
                Result { try historyStore.loadHistoryAudio(fileName: fileName) }
            }.value
            guard let self else { return }
            let wavData: Data
            switch loadedWAV {
            case .success(let data):
                wavData = data
            case .failure:
                self.retryingHistoryEntryIDs.remove(entry.id)
                self.statusMessage = "读取原始录音失败 · 文件可能已被移走或删除"
                return
            }
            let result = await retranscriber(entry, wavData, currentConfig, currentHotwords, currentMappings)
            self.retryingHistoryEntryIDs.remove(entry.id)
            if let error = result.errorMessage {
                self.statusMessage = error
                return
            }
            guard let updated = result.updatedEntry else { return }
            do {
                self.historyEntries = try historyStore.replaceHistoryEntry(updated)
                if !result.keptHotwords.isEmpty, let vocab = try self.hotwordStore?.updateVocabulary({
                    $0.merge(result.keptHotwords)
                }) {
                    self.onVocabularyUpdated?(vocab)
                    self.applyVocabularySnapshot(vocab)
                }
                self.statusMessage = nil
            } catch {
                self.statusMessage = "保存重跑结果失败 · \(error)"
            }
        }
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

    public func refreshCredentialStatus() {
        guard let engine = engineRegistry.engine(for: config.speechProvider),
              let credentialSources else {
            activeProviderCredentialStatus = "未配置"
            activeGatewayHost = SettingsTelemetrySummary.gatewayHost(from: config.larkyBaseURL)
            return
        }
        let creds = engine.resolveCredentials(from: credentialSources, config: config)
        activeGatewayHost = SettingsTelemetrySummary.gatewayHost(from: creds.baseURL)
        if !creds.isConfigured || creds.source == .unset {
            activeProviderCredentialStatus = "未配置"
        } else {
            activeProviderCredentialStatus = "\(creds.source.rawValue) · \(creds.maskedKey)"
        }
    }

    public func saveAPIKey(_ rawKey: String) {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            keyFeedbackMessage = "API Key 不能为空"
            return
        }
        guard let editable = engineRegistry.engine(for: config.speechProvider) as? any SpeechCredentialEditableEngine,
              let credentialSources else {
            keyFeedbackMessage = "当前语音服务商不支持应用内修改密钥"
            return
        }
        do {
            try editable.saveAPIKey(trimmed, config: config, using: credentialSources)
            invalidateProbe()
            keyFeedbackMessage = "已安全写入本地凭据文件（0600）"
            refreshCredentialStatus()
        } catch {
            keyFeedbackMessage = "保存失败：\(error)"
        }
    }

    public func deleteAPIKey() {
        guard let editable = engineRegistry.engine(for: config.speechProvider) as? any SpeechCredentialEditableEngine,
              let credentialSources else {
            return
        }
        do {
            try editable.deleteAPIKey(config: config, using: credentialSources)
            invalidateProbe()
            keyFeedbackMessage = "已清除配置文件中的 Key"
            refreshCredentialStatus()
        } catch {
            keyFeedbackMessage = "清除失败：\(error)"
        }
    }

    public func refreshDiagnostics(limit: Int = 40) {
        guard let diagnostics else {
            recentDiagnosticEvents = []
            droppedDiagnosticWrites = 0
            return
        }
        recentDiagnosticEvents = diagnostics.recentEvents(limit: limit)
        droppedDiagnosticWrites = diagnostics.droppedWriteCount()
    }

    public func formattedDiagnosticsLog(limit: Int = 40) -> String {
        refreshDiagnostics(limit: limit)
        let formatter = ISO8601DateFormatter()
        let lines = recentDiagnosticEvents.map { event -> String in
            let ts = formatter.string(from: event.timestamp)
            var parts = [
                ts,
                event.provider.rawValue,
                event.stage.rawValue,
                event.severity.rawValue,
                event.kind.rawValue
            ]
            if event.reason != .none { parts.append("reason=\(event.reason.rawValue)") }
            if let latency = event.latencyMs { parts.append("\(latency)ms") }
            if let http = event.httpStatus { parts.append("http=\(http)") }
            if let ws = event.wsCloseCode { parts.append("ws=\(ws)") }
            return parts.joined(separator: " ")
        }
        if droppedDiagnosticWrites > 0 {
            return (lines + ["# droppedWriteCount=\(droppedDiagnosticWrites)"]).joined(separator: "\n")
        }
        return lines.joined(separator: "\n")
    }

    public var isGoogleDecisionKeyConfigured: Bool {
        googleDecisionKeyStatus != "未配置"
    }

    public func refreshGoogleDecisionCredentialStatus() {
        guard let provider = googleDecisionCredentialProvider else {
            googleDecisionKeyStatus = "未配置"
            return
        }
        let creds = provider.resolveGoogleDecision()
        if creds.apiKey == nil || creds.source == .unset {
            googleDecisionKeyStatus = "未配置"
        } else {
            googleDecisionKeyStatus = "\(creds.source.rawValue) · \(creds.maskedKey)"
        }
    }
}
