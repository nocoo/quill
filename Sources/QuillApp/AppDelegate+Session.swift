import AppKit
import Foundation
import QuillCore
import QuillPlatform

extension AppDelegate {
    func makeIslandController() -> NotchIslandController {
        let cache = snapshotCache
        return NotchIslandController(
            vm: coordinator.islandVM,
            modeProvider: { cache.config().islandDisplayMode },
            onStopTapped: { [weak self] in self?.handleShortcut(.uiStopTap) },
            onCopyTapped: { [weak self] in
                guard let self, let text = self.coordinator.islandVM.pendingCopyText else { return }
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(text, forType: .string)
                let toastGen = self.coordinator.islandVM.toastGeneration
                self.islandController.scheduleToastDismiss(toastGeneration: toastGen, after: 0.65)
            }
        )
    }

    func configurationChanged() {
        refreshSnapshotCache()
        refreshTelemetryUI()
        prewarmRealtimeIfNeeded()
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
        permissionsAdapter.updateHotkeyBackend(status)
        if refreshUI {
            activeSettingsVM?.refreshPermissions()
        }
    }

    func handleShortcut(_ event: ShortcutEvent) {
        let wasIdle = coordinator.currentShortcutState == .idle
        let action = coordinator.handleShortcutEvent(event)
        if wasIdle && coordinator.currentShortcutState != .idle {
            activeFinishTask = nil
            finishGeneration &+= 1
        }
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
            activeFinishTask?.cancel()
            activeFinishTask = nil
            finishGeneration &+= 1
            activeCaptureGeneration = 0
            stopTimers()
            pendingPCMFrames.removeAll(keepingCapacity: true)
            hotkeyAdapter.setEscapeActive(false)
            audioAdapter.abort()
            audioMuteAdapter.restoreIfNeeded()
            isAudioRunning = false
            refreshMenuBarIcon()
            islandController.scheduleCollapse()
        default:
            break
        }
    }

    func presentStartFailure() {
        activeCaptureGeneration = 0
        stopTimers()
        pendingPCMFrames.removeAll(keepingCapacity: true)
        hotkeyAdapter.setEscapeActive(false)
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

    var lastResult: String? {
        coordinator.lastTranscript ?? pasteboardAdapter.heldText
    }

    func copyLastResult() {
        guard let text = lastResult else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }
}
