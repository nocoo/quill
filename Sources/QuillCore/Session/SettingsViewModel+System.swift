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
        } catch {
            statusMessage = "读取历史记录失败 · \(error)"
        }
    }

    public func applyHistoryEntries(_ entries: [DictationHistoryEntry]) {
        historyEntries = entries
    }

    public func removeHistoryEntry(id: UUID) {
        guard let historyStore else { return }
        do {
            historyEntries = try historyStore.removeHistory(id: id)
            statusMessage = nil
        } catch {
            statusMessage = "删除历史记录失败 · \(error)"
        }
    }

    public func clearHistory() {
        guard let historyStore else { return }
        do {
            try historyStore.clearHistory()
            historyEntries = []
            statusMessage = nil
        } catch {
            statusMessage = "清空历史记录失败 · \(error)"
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
}
