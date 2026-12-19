import AppKit
import Foundation
import QuillCore
import QuillPlatform

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static let maxPendingGraceFrames = 16

    let paths: QuillPaths
    let store: FileLockAndAtomicStore
    let credentialStore: LarkyCredentialStore
    let networkAdapter: EphemeralNetworkAdapter
    let warmPool: LarkyWarmConnectionPool
    let permissionsAdapter = PermissionsAdapter()
    let audioAdapter = AVAudioCaptureAdapter()
    let hotkeyAdapter = CGEventTapAdapter()
    var statusItem: NSStatusItem?
    var statusTitleItem: NSMenuItem?
    var toggleDictationItem: NSMenuItem?
    var warmStatus: WarmConnectionStatus = .cold
    var settingsWindow: SettingsWindowController?
    weak var activeSettingsVM: SettingsViewModel?
    var demoTimer: DispatchSourceTimer?
    var elapsedTimer: DispatchSourceTimer?
    var chordTimer: DispatchSourceTimer?
    var permissionPollTimer: DispatchSourceTimer?
    var menuBarWaveTimer: DispatchSourceTimer?
    var activeFinishTask: Task<Void, Never>?
    var finishGeneration: UInt64 = 0
    var pendingPCMFrames: [Data] = []
    var isAudioRunning = false

    lazy var pasteboardAdapter: AXPasteboardAdapter = makePasteboardAdapter()
    lazy var coordinator: DictationSessionCoordinator = makeCoordinator()
    lazy var islandController: NotchIslandController = makeIslandController()

    override init() {
        let resolvedPaths = QuillPaths.resolve()
        self.paths = resolvedPaths
        self.store = FileLockAndAtomicStore(paths: resolvedPaths)
        self.credentialStore = LarkyCredentialStore(isTestMode: resolvedPaths.isTestMode)
        let adapter = EphemeralNetworkAdapter(isTestMode: resolvedPaths.isTestMode)
        self.networkAdapter = adapter
        self.warmPool = LarkyWarmConnectionPool(transport: adapter, isTestMode: resolvedPaths.isTestMode)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let pool = warmPool
        Task { [weak self] in
            await pool.setStatusObserver { [weak self] status in
                Task { @MainActor in
                    self?.warmStatus = status
                    self?.refreshTelemetryUI()
                }
            }
        }
        setupStatusBarItem()
        startHotkeyMonitor()
        syncPermissionPollTimer()
        prewarmRealtimeIfNeeded()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        refreshPermissionsAndReattach()
        prewarmRealtimeIfNeeded()
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopTimers()
        stopPermissionPollTimer()
        audioAdapter.abort()
        isAudioRunning = false
        hotkeyAdapter.stop()
        let pool = warmPool
        Task { await pool.invalidate() }
    }

    private func makePasteboardAdapter() -> AXPasteboardAdapter {
        AXPasteboardAdapter { [weak self] in
            MainActor.assumeIsolated { self?.coordinator.currentGeneration ?? 0 }
        }
    }

    private func makeCoordinator() -> DictationSessionCoordinator {
        let capturedStore = store
        let capturedAdapter = pasteboardAdapter
        let capturedNetwork = networkAdapter
        let capturedPool = warmPool
        let coordinator = DictationSessionCoordinator(
            insertionBackend: capturedAdapter,
            configProvider: { (try? capturedStore.loadConfig()) ?? QuillConfig() },
            snapshotProvider: { capturedAdapter.liveSnapshot() },
            geometryProvider: {
                let mode = (try? capturedStore.loadConfig().islandDisplayMode) ?? .followFocusedScreen
                return MainActor.assumeIsolated { NSScreenGeometryAdapter.resolveCurrentGeometry(mode: mode) }
            },
            realtimeClientFactory: { [weak self] config, onPreview in
                MaiRealtimeStreamClient(
                    config: config,
                    transport: capturedNetwork,
                    warmPool: capturedPool,
                    onPreview: onPreview
                ) { [weak self] metrics in
                    Task { @MainActor in
                        self?.coordinator.recordLatencyMetrics(metrics)
                        self?.refreshTelemetryUI()
                    }
                }
            },
            batchClientFactory: { config in
                MaiBatchTranscribeClient(config: config, transport: capturedNetwork)
            },
            postProcessor: MagpieCleanupClient(transport: capturedNetwork),
            vocabularyProvider: { (try? capturedStore.loadVocabulary().terms) ?? [] },
            pasteSettleDelay: { usleep(30_000) },
            restoreScheduler: { work in DispatchQueue.main.asyncAfter(deadline: .now() + 0.65, execute: work) },
            credentialProvider: credentialStore
        )
        coordinator.onHotwordsExtracted = { [weak self] terms in
            guard let self else { return }
            _ = try? self.store.updateVocabulary { $0.merge(terms) }
            self.activeSettingsVM?.refreshHotwords()
        }
        coordinator.onHotwordStatus = { [weak self] status in
            self?.activeSettingsVM?.updateHotwordStatus(status)
        }
        coordinator.onPhaseChanged = { [weak self] in
            self?.islandController.updateMousePassthrough()
            self?.refreshMenuBarIcon()
        }
        return coordinator
    }

    private func makeIslandController() -> NotchIslandController {
        NotchIslandController(
            vm: coordinator.islandVM,
            modeProvider: { [weak self] in
                (try? self?.store.loadConfig().islandDisplayMode) ?? .followFocusedScreen
            },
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

    func updateStatusMenuTitle() {
        refreshTelemetryUI()
        prewarmRealtimeIfNeeded()
    }

    func prewarmRealtimeIfNeeded() {
        guard !paths.isTestMode else { return }
        let cfg = (try? store.loadConfig()) ?? QuillConfig()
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

    private func startHotkeyMonitor() {
        let cfg = (try? store.loadConfig()) ?? QuillConfig()
        let status = hotkeyAdapter.start(
            primary: cfg.primaryShortcut,
            command: cfg.commandShortcut
        ) { [weak self] event in
            Task { @MainActor in self?.handleShortcut(event) }
        }
        permissionsAdapter.updateHotkeyBackend(status)
        activeSettingsVM?.refreshPermissions()
    }

    private func refreshPermissionsAndReattach() {
        let snap = permissionsAdapter.snapshot()
        if snap.accessibilityTrusted && snap.hotkeyBackend == .unavailable {
            startHotkeyMonitor()
        }
        activeSettingsVM?.refreshPermissions()
        syncPermissionPollTimer()
    }

    func syncPermissionPollTimer() {
        let needsPoll = activeSettingsVM != nil || !permissionsAdapter.snapshot().canInterceptGlobalHotkey
        if !needsPoll {
            stopPermissionPollTimer()
            return
        }
        guard permissionPollTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 1.0, repeating: 1.0)
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.refreshPermissionsAndReattach() }
        }
        permissionPollTimer = timer
        timer.resume()
    }

    private func stopPermissionPollTimer() {
        permissionPollTimer?.cancel()
        permissionPollTimer = nil
    }

    func handleShortcut(_ event: ShortcutEvent) {
        let action = coordinator.handleShortcutEvent(event)
        switch action {
        case .startLocalBufferOnly(let graceWindowMs):
            pendingPCMFrames.removeAll(keepingCapacity: true)
            hotkeyAdapter.setEscapeActive(true)
            islandController.presentIfNeeded()
            startChordGraceTimer(afterMs: graceWindowMs)
            startAudioAndElapsed()
            prewarmRealtimeIfNeeded() // Kick off parallel WS connect at t=0ms before the 120ms chord window ends.
            refreshMenuBarIcon()
        case .startNetworkSession, .promoteToLockedDictationAndConnect:
            activateConnectedSession(initialDelayMs: 420)
        case .latchToHandsFree:
            activateConnectedSession(initialDelayMs: 360, updatePassthrough: true)
        case .finishAndTranscribe:
            finishSession()
        case .commitStreamingNow:
            commitStreamingNow()
        case .rejectCommandBeforeNetwork:
            cancelChordTimer()
            pendingPCMFrames.removeAll(keepingCapacity: true)
            islandController.presentIfNeeded()
            islandController.scheduleToastDismiss(toastGeneration: coordinator.islandVM.toastGeneration)
        case .abortAsComboKey, .discardAccidentalTap, .cancelImmediately:
            activeFinishTask?.cancel()
            activeFinishTask = nil
            finishGeneration &+= 1
            stopTimers()
            pendingPCMFrames.removeAll(keepingCapacity: true)
            hotkeyAdapter.setEscapeActive(false)
            audioAdapter.abort()
            isAudioRunning = false
            refreshMenuBarIcon()
            islandController.scheduleCollapse()
        default:
            break
        }
    }

    private func activateConnectedSession(initialDelayMs: Int, updatePassthrough: Bool = false) {
        cancelChordTimer()
        hotkeyAdapter.setEscapeActive(true)
        islandController.presentIfNeeded()
        if case .feedback = coordinator.islandVM.phase {
            pendingPCMFrames.removeAll(keepingCapacity: true)
            audioAdapter.abort()
            isAudioRunning = false
            islandController.scheduleToastDismiss(toastGeneration: coordinator.islandVM.toastGeneration)
            return
        }
        if updatePassthrough {
            islandController.updateMousePassthrough()
        }
        flushPendingPCMIfRealtime()
        if coordinator.activeEngineMode == .demo {
            startDemoPreviewTimer(initialDelayMs: initialDelayMs)
        }
        startAudioAndElapsed()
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

    private func finishSession() {
        stopTimers()
        activeFinishTask = nil
        finishGeneration &+= 1
        let myGen = finishGeneration
        let mode = coordinator.activeEngineMode
        let needsWAV = mode == .batchOnly || mode == .hybrid
        let summary = audioAdapter.finish(includeWAV: needsWAV)
        isAudioRunning = false
        pendingPCMFrames.removeAll(keepingCapacity: true)
        if coordinator.isCloudSessionActive {
            islandController.updateMousePassthrough()
            activeFinishTask = Task { @MainActor in
                let outcome = await self.coordinator.finishActiveSession(
                    tailPCM: summary.tailChunk,
                    wavData: summary.wavData,
                    passesSpeechGate: summary.passesSpeechGate,
                    pcmByteCount: summary.pcmByteCount
                )
                // If user skipped waiting (commitStreamingNow), let shadow fast+decision finish with zero UI updates.
                guard myGen == self.finishGeneration else { return }
                self.activeFinishTask = nil
                self.refreshTelemetryUI()
                self.presentFinishOutcome(outcome)
                self.prewarmRealtimeIfNeeded()
            }
        } else {
            let outcome = coordinator.finishActiveDemo()
            presentFinishOutcome(outcome)
        }
    }

    @objc func runDemoAction() {
        stopTimers()
        pendingPCMFrames.removeAll(keepingCapacity: true)
        coordinator.startManualDemo()
        hotkeyAdapter.setEscapeActive(true)
        islandController.presentIfNeeded()
        startDemoPreviewTimer(initialDelayMs: 520)
        startAudioAndElapsed()
        refreshMenuBarIcon()
    }

    @objc func copyLastResult() {
        guard let text = coordinator.lastInsertedText ?? pasteboardAdapter.heldText else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    @objc func openSettings() {
        openSettingsWindow()
    }

    @objc func quitApp() {
        NSApp.terminate(nil)
    }
}
