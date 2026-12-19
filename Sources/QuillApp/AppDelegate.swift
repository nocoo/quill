import AppKit
import Foundation
import QuillCore
import QuillPlatform

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let maxPendingGraceFrames = 16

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
    var settingsWindow: SettingsWindowController?
    weak var activeSettingsVM: SettingsViewModel?
    var demoTimer: DispatchSourceTimer?
    var elapsedTimer: DispatchSourceTimer?
    var chordTimer: DispatchSourceTimer?
    var permissionPollTimer: DispatchSourceTimer?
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
        return DictationSessionCoordinator(
            insertionBackend: capturedAdapter,
            configProvider: { (try? capturedStore.loadConfig()) ?? QuillConfig() },
            snapshotProvider: { capturedAdapter.liveSnapshot() },
            geometryProvider: {
                let mode = (try? capturedStore.loadConfig().islandDisplayMode) ?? .followFocusedScreen
                return MainActor.assumeIsolated { NSScreenGeometryAdapter.resolveCurrentGeometry(mode: mode) }
            },
            realtimeClientFactory: { config, onPreview in
                MaiRealtimeStreamClient(
                    config: config,
                    transport: capturedNetwork,
                    warmPool: capturedPool,
                    onPreview: onPreview
                )
            },
            pasteSettleDelay: { usleep(30_000) },
            restoreScheduler: { work in DispatchQueue.main.asyncAfter(deadline: .now() + 0.65, execute: work) },
            credentialProvider: credentialStore
        )
    }

    private func makeIslandController() -> NotchIslandController {
        NotchIslandController(
            vm: coordinator.islandVM,
            modeProvider: { [weak self] in
                (try? self?.store.loadConfig().islandDisplayMode) ?? .followFocusedScreen
            },
            onStopTapped: { [weak self] in self?.finishSession() }
        )
    }

    func updateStatusMenuTitle() {
        statusTitleItem?.title = statusMenuTitle()
        prewarmRealtimeIfNeeded()
    }

    private func prewarmRealtimeIfNeeded() {
        guard !paths.isTestMode else { return }
        let cfg = (try? store.loadConfig()) ?? QuillConfig()
        let pool = warmPool
        guard cfg.engineMode != .demo else {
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
        case .startNetworkSession, .promoteToLockedDictationAndConnect:
            activateConnectedSession(initialDelayMs: 420)
        case .latchToHandsFree:
            activateConnectedSession(initialDelayMs: 360, updatePassthrough: true)
        case .finishAndTranscribe:
            finishSession()
        case .rejectCommandBeforeNetwork:
            cancelChordTimer()
            pendingPCMFrames.removeAll(keepingCapacity: true)
            islandController.presentIfNeeded()
            islandController.scheduleToastDismiss(toastGeneration: coordinator.islandVM.toastGeneration)
        case .abortAsComboKey, .discardAccidentalTap, .cancelImmediately:
            stopTimers()
            pendingPCMFrames.removeAll(keepingCapacity: true)
            hotkeyAdapter.setEscapeActive(false)
            audioAdapter.abort()
            isAudioRunning = false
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
        hotkeyAdapter.setEscapeActive(false)
        let summary = audioAdapter.finish()
        isAudioRunning = false
        pendingPCMFrames.removeAll(keepingCapacity: true)
        if coordinator.isRealtimeSessionActive {
            Task { @MainActor in
                let outcome = await self.coordinator.finishActiveSession(
                    tailPCM: summary.tailChunk,
                    passesSpeechGate: summary.passesSpeechGate,
                    pcmByteCount: summary.pcmByteCount
                )
                self.presentFinishOutcome(outcome)
                self.prewarmRealtimeIfNeeded()
            }
        } else {
            let outcome = coordinator.finishActiveDemo()
            presentFinishOutcome(outcome)
        }
    }

    private func presentFinishOutcome(_ outcome: InsertionOutcome) {
        pasteboardAdapter.recordOutcomeDiagnostic(outcome)
        activeSettingsVM?.refreshPermissions()
        if case .feedback = coordinator.islandVM.phase {
            islandController.presentIfNeeded()
            islandController.scheduleToastDismiss(toastGeneration: coordinator.islandVM.toastGeneration)
            return
        }
        if case .insertedAX = outcome {
            islandController.scheduleCollapse()
        } else if case .pastedHID = outcome {
            islandController.scheduleCollapse()
        } else {
            islandController.presentIfNeeded()
            islandController.scheduleToastDismiss(toastGeneration: coordinator.islandVM.toastGeneration)
        }
    }

    private func startAudioAndElapsed() {
        if !isAudioRunning {
            isAudioRunning = true
            audioAdapter.start(
                onSpectrum: { [weak self] frame in
                    Task { @MainActor in self?.coordinator.updateSpectrum(frame) }
                },
                onPCMChunk: { [weak self] chunk in
                    Task { @MainActor in
                        guard let self else { return }
                        if self.coordinator.isRealtimeSessionActive {
                            self.coordinator.appendRealtimePCM(chunk)
                        } else if self.coordinator.activeEngineMode == nil,
                                  self.pendingPCMFrames.count < Self.maxPendingGraceFrames {
                            self.pendingPCMFrames.append(chunk)
                        }
                    }
                },
                onCommitSegment: { [weak self] in
                    Task { @MainActor in
                        guard let self, self.coordinator.isRealtimeSessionActive else { return }
                        self.coordinator.commitRealtimeSegment()
                    }
                }
            )
        }
        guard elapsedTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 1.0, repeating: 1.0)
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.coordinator.islandVM.elapsedSeconds += 1 }
        }
        elapsedTimer = timer
        timer.resume()
    }

    @objc func runDemoAction() {
        stopTimers()
        pendingPCMFrames.removeAll(keepingCapacity: true)
        coordinator.startManualDemo()
        hotkeyAdapter.setEscapeActive(true)
        islandController.presentIfNeeded()
        startDemoPreviewTimer(initialDelayMs: 520)
        startAudioAndElapsed()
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
