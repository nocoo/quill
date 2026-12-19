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
    lazy var audioMuteAdapter = AudioMuteAdapter(isTestMode: paths.isTestMode)
    let hotkeyAdapter = CGEventTapAdapter()
    let snapshotCache = AppSnapshotCache()
    var menuBarController: MenuBarPanelController?
    var warmStatus: WarmConnectionStatus = .cold
    var settingsWindow: SettingsWindowController?
    weak var activeSettingsVM: SettingsViewModel?
    var lastHotwordStatusText: String = "暂无提取记录"
    var elapsedTimer: DispatchSourceTimer?
    var audioSessionStartUptime: TimeInterval = 0
    var hasDetectedSpeechInSession = false
    var chordTimer: DispatchSourceTimer?
    var doubleTapTimer: DispatchSourceTimer?
    var permissionPollTimer: DispatchSourceTimer?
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
        refreshSnapshotCache()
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
        refreshSnapshotCache()
        refreshPermissionsAndReattach()
        prewarmRealtimeIfNeeded()
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopTimers()
        stopPermissionPollTimer()
        menuBarController?.dismiss()
        audioAdapter.abort()
        audioMuteAdapter.restoreIfNeeded()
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
        let capturedCache = snapshotCache
        let capturedAdapter = pasteboardAdapter
        let capturedNetwork = networkAdapter
        let capturedPool = warmPool
        let coordinator = DictationSessionCoordinator(
            insertionBackend: capturedAdapter,
            configProvider: { capturedCache.config() },
            snapshotProvider: { capturedAdapter.liveSnapshot() },
            geometryProvider: {
                let mode = capturedCache.config().islandDisplayMode
                return MainActor.assumeIsolated { NSScreenGeometryAdapter.resolveCurrentGeometry(mode: mode) }
            },
            realtimeClientFactory: { [weak self] config, onPreview in
                let token = MainActor.assumeIsolated { self?.coordinator.currentRealtimeSessionToken ?? 0 }
                return MaiRealtimeStreamClient(
                    config: config,
                    transport: capturedNetwork,
                    warmPool: capturedPool,
                    onPreview: onPreview
                ) { [weak self] metrics in
                    Task { @MainActor in
                        self?.coordinator.recordRealtimeMetrics(metrics, forToken: token)
                        self?.refreshTelemetryUI()
                    }
                }
            },
            batchClientFactory: { config in
                MaiBatchTranscribeClient(config: config, transport: capturedNetwork)
            },
            postProcessor: MagpieCleanupClient(transport: capturedNetwork),
            vocabularyProvider: { capturedCache.vocabulary().terms },
            vocabularyMappingsProvider: { capturedCache.vocabulary().mappings },
            pasteSettleDelay: { [weak self] in
                MainActor.assumeIsolated { self?.menuBarController?.dismiss() }
                usleep(30_000)
            },
            restoreScheduler: { work in DispatchQueue.main.asyncAfter(deadline: .now() + 0.65, execute: work) },
            credentialProvider: credentialStore
        )
        bindCoordinatorCallbacks(coordinator)
        return coordinator
    }

    private func bindCoordinatorCallbacks(_ coordinator: DictationSessionCoordinator) {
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
    }

    private func syncSessionControls() {
        if case .feedback = coordinator.islandVM.phase {
            presentStartFailure()
        } else {
            islandController.updateMousePassthrough()
            refreshMenuBarIcon()
        }
    }

    private func makeIslandController() -> NotchIslandController {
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
        case .armDoubleTapTimer(let windowMs):
            startDoubleTapTimer(afterMs: windowMs)
        case .latchToHandsFree:
            cancelDoubleTapTimer()
            activateConnectedSession(initialDelayMs: 360, updatePassthrough: true)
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

    private func presentStartFailure() {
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

    private func activateConnectedSession(initialDelayMs: Int, updatePassthrough: Bool = false) {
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

    private func finishSession() {
        stopTimers()
        activeFinishTask = nil
        finishGeneration &+= 1
        let myGen = finishGeneration
        let mode = coordinator.activeEngineMode
        let needsWAV = mode == .batchOnly || mode == .hybrid
        let summary = audioAdapter.finish(includeWAV: needsWAV)
        audioMuteAdapter.restoreIfNeeded()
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
        } else if let outcome = coordinator.lastOutcome {
            presentFinishOutcome(outcome)
        } else {
            islandController.scheduleCollapse()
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

final class AppSnapshotCache: @unchecked Sendable {
    private let lock = NSLock()
    private var storedConfig = QuillConfig()
    private var storedVocabulary = HotwordVocabulary()

    func config() -> QuillConfig {
        lock.withLock { storedConfig }
    }

    func setConfig(_ config: QuillConfig) {
        lock.withLock { storedConfig = config }
    }

    func vocabulary() -> HotwordVocabulary {
        lock.withLock { storedVocabulary }
    }

    func setVocabulary(_ vocabulary: HotwordVocabulary) {
        lock.withLock { storedVocabulary = vocabulary }
    }
}
