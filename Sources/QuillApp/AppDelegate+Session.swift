import AppKit
import Foundation
import QuillCore
import QuillPlatform

extension AppDelegate {
    func bindCoordinatorCallbacks(_ coordinator: DictationSessionCoordinator) {
        coordinator.onHotwordsExtracted = { [weak self] terms in
            guard let self else { return }
            if let updated = try? self.store.updateVocabulary({ $0.merge(terms) }) {
                self.snapshotCache.setVocabulary(updated)
            }
            self.activeSettingsVM?.refreshHotwords()
        }
        coordinator.onHotwordStatus = { [weak self] status in
            self?.lastHotwordStatusText = status
            self?.activeSettingsVM?.updateHotwordStatus(status)
        }
        coordinator.onPhaseChanged = { [weak self] in self?.syncSessionControls() }
        coordinator.onTriggerCompleted = { [weak self] in
            guard let self else { return }
            if case .feedback(_, let tone) = self.coordinator.islandVM.phase {
                self.applyFeedbackPresentation(tone: tone)
                return
            }
            self.islandController.presentIfNeeded()
            self.islandController.scheduleToastDismiss(toastGeneration: self.coordinator.islandVM.toastGeneration)
        }
        coordinator.onAutoStopTriggered = { [weak self] in
            guard let self, self.isAudioRunning else { return }
            self.handleShortcut(.uiStopTap)
        }
        coordinator.onHistoryRecordedWithAudio = { [weak self] entry, audioData in
            guard let self else { return }
            if let updated = try? self.store.appendHistory(entry, audioData: audioData) {
                self.activeSettingsVM?.applyHistoryEntries(updated)
            }
        }
        coordinator.onHistoryDecisionUpdated = { [weak self] entryID, candidates, kept, summary in
            guard let self else { return }
            if let updated = try? self.store.updateHistoryDecision(
                entryID: entryID,
                candidates: candidates,
                kept: kept,
                statusSummary: summary
            ) {
                self.activeSettingsVM?.applyHistoryEntries(updated)
            }
        }
    }

    func makeIslandController() -> NotchIslandController {
        let cache = snapshotCache
        let actions = IslandControllerActions(
            onStopTapped: { [weak self] in self?.handleShortcut(.uiStopTap) },
            onCopyTapped: { [weak self] in
                guard let self, let text = self.coordinator.islandVM.pendingCopyText else { return }
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(text, forType: .string)
                let toastGen = self.coordinator.islandVM.toastGeneration
                self.islandController.scheduleToastDismiss(toastGeneration: toastGen, after: 0.75)
            },
            onDismissTapped: { [weak self] in
                self?.islandController.dismissFeedbackNow()
            },
            onFeedbackDismissed: { [weak self] in
                guard let self, self.coordinator.currentShortcutState == .idle else { return }
                self.hotkeyAdapter.setEscapeActive(false)
            }
        )
        return NotchIslandController(
            vm: coordinator.islandVM,
            modeProvider: { cache.config().islandDisplayMode },
            actions: actions
        )
    }

    func configurationChanged() {
        refreshSnapshotCache()
        refreshTelemetryUI()
        prewarmRealtimeIfNeeded()
        syncRemoteControlConfiguration()
    }

    func refreshSnapshotCache() {
        if let cfg = try? store.loadConfig() {
            snapshotCache.setConfig(cfg)
        }
        if let vocab = try? store.loadVocabulary() {
            snapshotCache.setVocabulary(vocab)
        }
    }

    func prewarmRealtimeIfNeeded() {
        guard !paths.isTestMode else { return }
        let cfg = snapshotCache.config()
        let pool = warmPool
        guard cfg.engineMode == .rtOnly || cfg.engineMode == .hybrid else {
            Task { await pool.invalidate() }
            return
        }
        let creds = credentialStore.resolve(preferredBaseURL: cfg.larkyBaseURL)
        guard let apiKey = creds.apiKey, !apiKey.isEmpty else {
            Task { await pool.invalidate() }
            return
        }
        let rtConfig = MaiRealtimeConfig(baseURL: creds.baseURL, apiKey: apiKey)
        Task { await pool.prewarm(config: rtConfig) }
    }

    func startHotkeyMonitor(refreshUI: Bool = true) {
        let cfg = snapshotCache.config()
        let status = hotkeyAdapter.start(
            primary: cfg.primaryShortcut,
            command: cfg.commandShortcut
        ) { [weak self] event in
            Task { @MainActor in self?.handleShortcut(event) }
        }
        let resolvedRemote = RemoteVoiceMappingResolver.resolve(
            enabled: cfg.remoteControlEnabled,
            target: cfg.remoteVoiceKeyTarget,
            primaryShortcut: cfg.primaryShortcut
        )
        hotkeyAdapter.updateRemoteTriggerKeyCode(resolvedRemote?.directTriggerKeyCode)
        permissionsAdapter.updateHotkeyBackend(status)
        if refreshUI {
            activeSettingsVM?.refreshPermissions()
        }
    }

    nonisolated func readCombinedMicrophones() -> [AudioInputDeviceInfo] {
        MainActor.assumeIsolated { combinedInputDevices() }
    }

    func combinedInputDevices(coreAudio: [AudioInputDeviceInfo]? = nil) -> [AudioInputDeviceInfo] {
        var list = coreAudio ?? AudioInputDeviceManager.listInputDevices()
        if let bleMic = remoteControlManager.bleMicrophoneDevice {
            list.append(bleMic)
        }
        return list
    }

    func startRemoteControlManager() {
        audioAdapter.remoteAudioSource = remoteControlManager.bleAudioAdapter
        remoteControlManager.isSessionActive = { [weak self] in
            guard let self else { return false }
            return self.isAudioRunning || self.coordinator.currentShortcutState != .idle
        }
        remoteControlManager.shouldFallbackConfirmStop = { [weak self] in
            guard let self, self.hotkeyAdapter.backendStatus == .unavailable else { return false }
            return RemoteConfirmStopPolicy.shouldInterceptReturn(
                remoteEnabled: self.snapshotCache.config().remoteControlEnabled,
                remoteConnected: true,
                shortcutState: self.coordinator.currentShortcutState,
                hasCommitablePreview: self.coordinator.islandVM.islandAction == .insertPreview
            )
        }
        remoteControlManager.onStatusChanged = { [weak self] status in
            guard let self else { return }
            self.activeSettingsVM?.applyRemoteStatus(status)
            self.activeSettingsVM?.applyMicrophones(self.combinedInputDevices())
            self.syncConfirmKeyInterception()
        }
        remoteControlManager.onFallbackDictationEvent = { [weak self] event in
            self?.handleShortcut(event)
        }
        let cfg = snapshotCache.config()
        remoteControlManager.start(config: cfg)
        syncRemoteControlConfiguration()
    }

    func syncRemoteControlConfiguration() {
        let cfg = snapshotCache.config()
        let resolved = RemoteVoiceMappingResolver.resolve(
            enabled: cfg.remoteControlEnabled,
            target: cfg.remoteVoiceKeyTarget,
            primaryShortcut: cfg.primaryShortcut
        )
        hotkeyAdapter.updateRemoteTriggerKeyCode(resolved?.directTriggerKeyCode)
        remoteControlManager.updateConfiguration(cfg)
        syncConfirmKeyInterception()
    }

    func syncConfirmKeyInterception() {
        let cfg = snapshotCache.config()
        let connected = remoteControlManager.status.isDeviceConnected
            || audioAdapter.currentActiveDeviceUID() == AudioInputDeviceInfo.xiaomiRemoteBLEUID
        let active = RemoteConfirmStopPolicy.shouldInterceptReturn(
            remoteEnabled: cfg.remoteControlEnabled,
            remoteConnected: connected,
            shortcutState: coordinator.currentShortcutState,
            hasCommitablePreview: coordinator.islandVM.islandAction == .insertPreview
        )
        hotkeyAdapter.setConfirmStopActive(active)
    }

    func attachSystemHooks(to vm: SettingsViewModel) {
        let isTestMode = paths.isTestMode
        vm.permissionsRefresher = { [weak self] in
            MainActor.assumeIsolated { self?.refreshPermissionsAndReattach() }
        }
        vm.launchAtLoginReader = {
            MainActor.assumeIsolated { LaunchAtLoginAdapter.status(isTestMode: isTestMode) }
        }
        vm.launchAtLoginSetter = { enabled in
            try MainActor.assumeIsolated { try LaunchAtLoginAdapter.setEnabled(enabled, isTestMode: isTestMode) }
        }
        vm.magpieChecker = { config in
            guard !isTestMode, config.llmEnabled else { return true }
            return await Self.checkMagpieReachable(baseURL: config.llmBaseURL)
        }
        attachRemoteHooks(to: vm)
        attachHistoryHooks(to: vm)
    }

    private func attachHistoryHooks(to vm: SettingsViewModel) {
        historyAudioPlayer.onStateChanged = { [weak self] entryID in
            self?.activeSettingsVM?.applyPlayingHistoryEntry(entryID)
        }
        vm.historyAudioToggler = { [weak self] entry in
            guard let self,
                  let name = entry.audioFileName,
                  let url = self.store.audioFileURL(fileName: name) else {
                self?.activeSettingsVM?.statusMessage = "未找到该条目的原始录音文件"
                return
            }
            if !self.historyAudioPlayer.toggle(entryID: entry.id, url: url) {
                self.activeSettingsVM?.statusMessage = "无法播放该条原始录音，文件可能已被移走或损坏"
            }
        }
        vm.historyAudioStopper = { [weak self] in self?.historyAudioPlayer.stop() }
        vm.historyFolderOpener = { [weak self] in
            guard let self, let dir = self.store.recordingsDirectoryURL else { return }
            try? self.paths.ensureRecordingsDirectoryExists()
            NSWorkspace.shared.open(dir)
        }
        let creds = credentialStore
        let network = networkAdapter
        vm.historyRetranscriber = { entry, wavData, cfg, vocab, mappings in
            let resolved = creds.resolve(preferredBaseURL: cfg.larkyBaseURL)
            guard let apiKey = resolved.apiKey, !apiKey.isEmpty else {
                return DualEnginePostProcessor.HistoryRetranscribeResult(
                    errorMessage: "未配置 Larky API Key，无法使用批量模型重跑"
                )
            }
            let batchClient = MaiBatchTranscribeClient(
                config: MaiBatchConfig(baseURL: resolved.baseURL, apiKey: apiKey, phrases: vocab),
                transport: network
            )
            let postProcessor = MagpieCleanupClient(transport: network)
            return await DualEnginePostProcessor.retranscribeHistoryEntry(
                entry,
                wavData: wavData,
                batchClient: batchClient,
                postProcessor: postProcessor,
                config: cfg,
                vocabulary: vocab,
                mappings: mappings
            )
        }
    }

    private static func checkMagpieReachable(baseURL: String) async -> Bool {
        let trimmed = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: "\(trimmed)/models") else { return false }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 1.5)
        request.httpMethod = "GET"
        do {
            let (_, response) = try await URLSession(configuration: .ephemeral).data(for: request)
            return response is HTTPURLResponse
        } catch {
            return false
        }
    }

    func attachRemoteHooks(to vm: SettingsViewModel) {
        vm.remoteStatusRefresher = { [weak self] in
            MainActor.assumeIsolated { self?.remoteControlManager.refreshStatus() ?? .disconnected }
        }
        vm.remoteInputMonitoringRequester = { [weak self] in
            Task { @MainActor in self?.remoteControlManager.requestInputMonitoringPermission() }
        }
        vm.remoteAudioReconnectRequester = { [weak self] in
            Task { @MainActor in self?.remoteControlManager.reconnectAudio() }
        }
    }

    private func handleIdleFeedbackEscape(_ event: ShortcutEvent) -> Bool {
        guard case .escapeDown(let isAutoRepeat) = event,
              coordinator.currentShortcutState == .idle,
              case .feedback = coordinator.islandVM.phase else {
            return false
        }
        if !isAutoRepeat {
            islandController.dismissFeedbackNow()
        }
        return true
    }

    func handleShortcut(_ event: ShortcutEvent) {
        if handleIdleFeedbackEscape(event) { return }
        let effectiveEvent = enrichCommandEventIfNeeded(event)
        let wasIdle = coordinator.currentShortcutState == .idle
        let action = coordinator.handleShortcutEvent(effectiveEvent)
        if wasIdle && coordinator.currentShortcutState != .idle {
            activeFinishTask = nil
            finishGeneration &+= 1
        }
        applyShortcutAction(action)
        syncConfirmKeyInterception()
    }

    private func applyShortcutAction(_ action: ShortcutAction) {
        switch action {
        case .startLocalBufferOnly(let graceWindowMs):
            pendingPCMFrames.removeAll(keepingCapacity: true)
            hotkeyAdapter.setEscapeActive(true)
            islandController.presentIfNeeded()
            startChordGraceTimer(afterMs: graceWindowMs)
            startAudioAndElapsed()
            prewarmRealtimeIfNeeded()
            refreshMenuBarIcon()
        case .startNetworkSession, .promoteToLockedDictationAndConnect:
            activateConnectedSession()
        case .armDoubleTapTimer(let windowMs):
            startDoubleTapTimer(afterMs: windowMs)
        case .latchToHandsFree:
            cancelDoubleTapTimer()
            activateConnectedSession(updatePassthrough: true)
        case .finishAndTranscribe:
            finishSession()
        case .commitStreamingNow:
            commitStreamingNow()
        case .rejectCommandBeforeNetwork:
            presentStartFailure()
        case .abortAsComboKey, .discardAccidentalTap, .cancelImmediately:
            abortShortcutSession()
        default:
            break
        }
    }

    private func abortShortcutSession() {
        activeFinishTask?.cancel()
        activeFinishTask = nil
        finishGeneration &+= 1
        activeCaptureGeneration = 0
        stopTimers()
        pendingPCMFrames.removeAll(keepingCapacity: true)
        hotkeyAdapter.setEscapeActive(false)
        hotkeyAdapter.setConfirmStopActive(false)
        deferredMuteTask?.cancel()
        deferredMuteTask = nil
        audioAdapter.abort()
        audioMuteAdapter.restoreIfNeeded()
        isAudioRunning = false
        refreshMenuBarIcon()
        islandController.scheduleCollapse()
    }

    func presentStartFailure() {
        activeCaptureGeneration = 0
        stopTimers()
        pendingPCMFrames.removeAll(keepingCapacity: true)
        hotkeyAdapter.setEscapeActive(false)
        hotkeyAdapter.setConfirmStopActive(false)
        deferredMuteTask?.cancel()
        deferredMuteTask = nil
        audioAdapter.abort()
        audioMuteAdapter.restoreIfNeeded()
        isAudioRunning = false
        refreshMenuBarIcon()
        islandController.presentIfNeeded()
        islandController.scheduleToastDismiss(toastGeneration: coordinator.islandVM.toastGeneration)
    }

    private func activateConnectedSession(updatePassthrough: Bool = false) {
        if case .feedback = coordinator.islandVM.phase {
            presentStartFailure()
            return
        }
        cancelChordTimer()
        hotkeyAdapter.setEscapeActive(true)
        islandController.presentIfNeeded()
        if updatePassthrough {
            islandController.updateMousePassthrough()
        }
        flushPendingPCMIfRealtime()
        startAudioAndElapsed()
        refreshMenuBarIcon()
        syncConfirmKeyInterception()
    }

    private func flushPendingPCMIfRealtime() {
        guard coordinator.isRealtimeSessionActive else {
            pendingPCMFrames.removeAll(keepingCapacity: true)
            return
        }
        let queued = pendingPCMFrames
        pendingPCMFrames.removeAll(keepingCapacity: true)
        for chunk in queued {
            coordinator.appendRealtimePCM(chunk)
        }
    }

    private func enrichCommandEventIfNeeded(_ event: ShortcutEvent) -> ShortcutEvent {
        guard coordinator.currentShortcutState == .idle else { return event }
        switch event {
        case .commandShortcutDown(_, let nowMs):
            let probe = prepareCommandProbe()
            return .commandShortcutDown(hasReadableSelection: probe, nowMs: nowMs)
        case .commandChordCompleted(_, let nowMs):
            let probe = prepareCommandProbe()
            return .commandChordCompleted(hasReadableSelection: probe, nowMs: nowMs)
        case .modifierPrimaryDown, .nonModifierPrimaryDown, .uiStartTap:
            prepareAutoSelectionProbe()
            return event
        default:
            return event
        }
    }

    private func prepareAutoSelectionProbe() {
        guard snapshotCache.config().llmEnabled else {
            coordinator.setPendingCommandProbe(nil)
            return
        }
        let probe = pasteboardAdapter.probeCommandSelection(
            generation: coordinator.currentGeneration,
            isExplicitCommand: false
        )
        if probe.rejectionMessage == nil, let selected = probe.selectedText, !selected.isEmpty {
            coordinator.setPendingCommandProbe(probe)
        } else {
            coordinator.setPendingCommandProbe(nil)
        }
    }

    private func prepareCommandProbe() -> Bool {
        let probe = pasteboardAdapter.probeCommandSelection(generation: coordinator.currentGeneration)
        if probe.rejectionMessage != nil {
            coordinator.setPendingCommandProbe(probe)
            return false
        }
        guard let selected = probe.selectedText, !selected.isEmpty else {
            coordinator.setPendingCommandProbe(probe)
            return false
        }
        if !snapshotCache.config().llmEnabled {
            let blocked = CommandSelectionProbe(
                snapshot: .none,
                capturedSnapshot: probe.capturedSnapshot,
                rejectionMessage: "指令模式需要启用本机精校"
            )
            coordinator.setPendingCommandProbe(blocked)
            return false
        }
        coordinator.setPendingCommandProbe(probe)
        return true
    }

    func makePasteboardAdapter() -> AXPasteboardAdapter {
        AXPasteboardAdapter(
            generationProvider: { [weak self] in
                MainActor.assumeIsolated { self?.coordinator.currentGeneration ?? 0 }
            },
            postEventFallbackActive: { [weak self] in
                MainActor.assumeIsolated { self?.hotkeyAdapter.backendStatus != .unavailable }
            }
        )
    }

    func refreshPermissionsAndReattach() {
        var snap = permissionsAdapter.snapshot()
        if snap.accessibilityTrusted && snap.hotkeyBackend == .unavailable {
            startHotkeyMonitor(refreshUI: false)
            snap = permissionsAdapter.snapshot()
        }
        activeSettingsVM?.applyPermissionsSnapshot(snap)
        syncPermissionPollTimer(snapshot: snap)
        if !paths.isTestMode && permissionsAdapter.consumeRestartPromptIfNeeded(for: snap) {
            permissionsAdapter.promptRestartForAccessibility { [weak self] in self?.relaunchApp() }
        }
    }

    func relaunchApp() {
        if isAudioRunning || coordinator.currentShortcutState != .idle || coordinator.activeInsertionCount > 0 {
            showTransientAudioNotice("正在听写，请先结束后再重启")
            return
        }
        if !permissionsAdapter.scheduleRelaunchAndTerminate() {
            showTransientAudioNotice("重启失败，请手动重新打开 Quill")
        }
    }
}
