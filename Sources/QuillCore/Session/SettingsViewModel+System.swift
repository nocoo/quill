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

    public func refreshMagpieStatus() {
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

    public func refreshHistory() {
        do {
            historyEntries = try historyStore?.loadHistory() ?? []
            if let playing = playingHistoryEntryID, !historyEntries.contains(where: { $0.id == playing }) {
                stopHistoryPlayback()
            }
        } catch {
            statusMessage = "读取历史记录失败 · \(error)"
        }
    }

    public func applyHistoryEntries(_ entries: [DictationHistoryEntry]) {
        historyEntries = entries
        if let playing = playingHistoryEntryID, !entries.contains(where: { $0.id == playing }) {
            stopHistoryPlayback()
        }
    }

    public func removeHistoryEntry(id: UUID) {
        if playingHistoryEntryID == id { stopHistoryPlayback() }
        guard let historyStore else { return }
        do {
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
        guard !retryingHistoryEntryIDs.contains(entry.id) else { return }
        guard let fileName = entry.audioFileName,
              let historyStore,
              let retranscriber = historyRetranscriber else {
            statusMessage = "该条记录没有可重跑的原始录音"
            return
        }
        let wavData: Data
        do {
            wavData = try historyStore.loadHistoryAudio(fileName: fileName)
        } catch {
            statusMessage = "读取原始录音失败 · 文件可能已被移走或删除"
            return
        }
        retryingHistoryEntryIDs.insert(entry.id)
        statusMessage = nil
        let currentConfig = config
        let currentHotwords = hotwords
        let currentMappings = vocabularyMappings
        Task { @MainActor [weak self] in
            let result = await retranscriber(entry, wavData, currentConfig, currentHotwords, currentMappings)
            guard let self else { return }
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
                    self.refreshHotwords()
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

    public func saveLarkyAPIKey(_ rawKey: String) {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            keyFeedbackMessage = "API Key 不能为空"
            return
        }
        guard let credentialProvider else {
            keyFeedbackMessage = "凭据存储未就绪"
            return
        }
        do {
            let origin = try LarkyEndpointResolver.resolve(config.larkyBaseURL).gatewayOrigin
            try credentialProvider.saveKey(trimmed, forOrigin: origin)
            invalidateProbe()
            keyFeedbackMessage = "已安全写入 ~/.config/larky/keys/quill.env（0600）"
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
            keyFeedbackMessage = "已清除配置文件中的 Key"
            refreshCredentialStatus()
        } catch {
            keyFeedbackMessage = "清除失败：\(error)"
        }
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
