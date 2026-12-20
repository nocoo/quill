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
    lazy var audioCueAdapter = AudioCueAdapter(isTestMode: paths.isTestMode)
    var deferredMuteTask: Task<Void, Never>?
    let hotkeyAdapter = CGEventTapAdapter()
    let snapshotCache = AppSnapshotCache()
    var menuBarController: MenuBarPanelController?
    var warmStatus: WarmConnectionStatus = .cold
    var settingsWindow: SettingsWindowController?
    weak var activeSettingsVM: SettingsViewModel?
    var lastHotwordStatusText: String = "暂无提取记录"
    var elapsedTimer: DispatchSourceTimer?
    var audioSessionStartUptime: TimeInterval = 0
    var activeCaptureGeneration: UInt64 = 0
    var chordTimer: DispatchSourceTimer?
    var doubleTapTimer: DispatchSourceTimer?
    var permissionPollTimer: DispatchSourceTimer?
    var activeFinishTask: Task<Void, Never>?
    var finishGeneration: UInt64 = 0
    var pendingPCMFrames: [Data] = []
    var isAudioRunning = false
    private var configDirWatcher: ConfigDirectoryWatcher?
    private var inputDeviceWatcher: InputDeviceWatcher?
    private var appActivationObserver: NSObjectProtocol?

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
        audioMuteAdapter.onRestoreFailed = { [weak self] in
            guard let self else { return }
            _ = self.coordinator.islandVM.showFeedback(
                message: "系统外放静音未能自动恢复 · 请在控制中心检查",
                tone: .warning,
                geometry: NSScreenGeometryAdapter.resolveCurrentGeometry(
                    mode: self.snapshotCache.config().islandDisplayMode
                )
            )
            self.islandController.presentIfNeeded()
            self.islandController.scheduleToastDismiss(toastGeneration: self.coordinator.islandVM.toastGeneration)
        }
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
        startConfigDirectoryWatcher()
        startInputDeviceWatcher()
        startAppActivationObserver()
        AXPasteboardAdapter.warmAccessibilityTreeIfNeeded(for: NSWorkspace.shared.frontmostApplication)
        prewarmRealtimeIfNeeded()
        islandController.prewarmIfNeeded()
        audioCueAdapter.preload()
    }

    private func startInputDeviceWatcher() {
        inputDeviceWatcher?.stop()
        let watcher = InputDeviceWatcher { [weak self] devices in
            guard let self else { return }
            self.activeSettingsVM?.applyMicrophones(devices)
            if self.isAudioRunning,
               let activeUID = self.audioAdapter.currentActiveDeviceUID(),
               !devices.contains(where: { $0.uid == activeUID }) {
                self.finishSession()
                let noticeGen = self.coordinator.islandVM.showTransientNotice("麦克风已断开 · 已自动收尾")
                self.islandController.presentIfNeeded()
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) { [weak self] in
                    self?.coordinator.islandVM.clearTransientNoticeIfCurrent(noticeGen)
                }
            }
        }
        watcher.start()
        inputDeviceWatcher = watcher
        audioAdapter.onFallbackDevice = { [weak self] gen, fallbackName in
            Task { @MainActor [weak self] in
                guard let self, gen == self.activeCaptureGeneration else { return }
                let noticeGen = self.coordinator.islandVM.showTransientNotice("指定麦克风未连接 · 暂用 \(fallbackName)")
                self.islandController.presentIfNeeded()
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) { [weak self] in
                    self?.coordinator.islandVM.clearTransientNoticeIfCurrent(noticeGen)
                }
            }
        }
    }

    private func startConfigDirectoryWatcher() {
        stopConfigDirectoryWatcher()
        try? paths.ensureDirectoryExists()
        let watcher = ConfigDirectoryWatcher(
            directoryPath: paths.configDirectory.path,
            store: store,
            snapshotCache: snapshotCache
        ) { [weak self] configChanged in
            guard let self else { return }
            self.activeSettingsVM?.reload()
            if configChanged {
                self.refreshTelemetryUI()
                self.prewarmRealtimeIfNeeded()
            }
        }
        watcher?.start()
        configDirWatcher = watcher
    }

    private func startAppActivationObserver() {
        stopAppActivationObserver()
        appActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            AXPasteboardAdapter.warmAccessibilityTreeIfNeeded(for: app)
        }
    }

    private func stopAppActivationObserver() {
        if let appActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(appActivationObserver)
            self.appActivationObserver = nil
        }
    }

    private func stopConfigDirectoryWatcher() {
        configDirWatcher?.stop()
        configDirWatcher = nil
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        refreshSnapshotCache()
        refreshPermissionsAndReattach()
        prewarmRealtimeIfNeeded()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if isAudioRunning || coordinator.currentShortcutState != .idle || coordinator.activeInsertionCount > 0 {
            let noticeGen = coordinator.islandVM.showTransientNotice("正在听写，请先结束后再退出")
            islandController.presentIfNeeded()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) { [weak self] in
                self?.coordinator.islandVM.clearTransientNoticeIfCurrent(noticeGen)
            }
            return .terminateCancel
        }
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopTimers()
        stopPermissionPollTimer()
        stopConfigDirectoryWatcher()
        stopAppActivationObserver()
        inputDeviceWatcher?.stop()
        inputDeviceWatcher = nil
        deferredMuteTask?.cancel()
        deferredMuteTask = nil
        audioCueAdapter.stopAll()
        islandController.shutdown()
        menuBarController?.dismiss()
        audioAdapter.abort()
        if !coordinator.restoreOwnedPasteboardOnTerminate() {
            fputs("quill: failed to restore original pasteboard before exit\n", stderr)
        }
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

    func makeCoordinator() -> DictationSessionCoordinator {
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
            vocabularyProvider: {
                TriggerWordMatcher.effectiveVocabulary(
                    base: capturedCache.vocabulary().terms,
                    triggerWords: capturedCache.config().triggerWords
                )
            },
            vocabularyMappingsProvider: { capturedCache.vocabulary().mappings },
            triggerCommandExecutor: TriggerCommandRunner(),
            pasteSettleDelay: { [weak self] in
                await self?.menuBarController?.dismiss()
                try? await Task.sleep(nanoseconds: 30_000_000)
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
        coordinator.onTriggerCompleted = { [weak self] in
            guard let self else { return }
            self.islandController.presentIfNeeded()
            self.islandController.scheduleToastDismiss(toastGeneration: self.coordinator.islandVM.toastGeneration)
        }
        coordinator.onAutoStopTriggered = { [weak self] in
            guard let self, self.isAudioRunning else { return }
            self.handleShortcut(.uiStopTap)
        }
    }

    private func syncSessionControls() {
        if case .feedback = coordinator.islandVM.phase {
            presentStartFailure()
        } else {
            islandController.updateMousePassthrough()
            refreshMenuBarIcon()
        }
    }

    func finishSession() {
        stopTimers()
        activeFinishTask = nil
        activeCaptureGeneration = 0
        finishGeneration &+= 1
        let myGen = finishGeneration
        let mode = coordinator.activeEngineMode
        let needsWAV = mode == .batchOnly || mode == .hybrid
        let summary = audioAdapter.finish(includeWAV: needsWAV)
        deferredMuteTask?.cancel()
        deferredMuteTask = nil
        audioMuteAdapter.restoreIfNeeded()
        if snapshotCache.config().soundEffectsEnabled {
            audioCueAdapter.play(.stop)
        }
        isAudioRunning = false
        pendingPCMFrames.removeAll(keepingCapacity: true)
        if coordinator.isCloudSessionActive {
            for event in summary.queuedEvents {
                switch event {
                case .pcm(let chunk):
                    coordinator.appendRealtimePCM(chunk)
                case .commitSegment:
                    if coordinator.isRealtimeSessionActive {
                        coordinator.commitRealtimeSegment()
                    }
                }
            }
            islandController.updateMousePassthrough()
            activeFinishTask = Task { @MainActor in
                guard myGen == self.finishGeneration else { return }
                let outcome = await self.coordinator.finishActiveSession(
                    tailPCM: summary.tailChunk,
                    wavData: summary.wavData,
                    passesSpeechGate: summary.passesSpeechGate,
                    pcmByteCount: summary.pcmByteCount
                )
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
}

final class ConfigDirectoryWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.nocoo.quill.config.watch", qos: .utility)
    private let ioQueue = DispatchQueue(label: "com.nocoo.quill.config.io", qos: .utility)
    private let directoryPath: String
    private let store: FileLockAndAtomicStore
    private let snapshotCache: AppSnapshotCache
    private let onChanged: @MainActor (Bool) -> Void
    private var source: DispatchSourceFileSystemObject?
    private var pendingItem: DispatchWorkItem?
    private var stopped = false

    init?(
        directoryPath: String,
        store: FileLockAndAtomicStore,
        snapshotCache: AppSnapshotCache,
        onChanged: @escaping @MainActor (Bool) -> Void
    ) {
        self.directoryPath = directoryPath
        self.store = store
        self.snapshotCache = snapshotCache
        self.onChanged = onChanged
    }

    func start() {
        queue.async { [weak self] in
            guard let self, !self.stopped, self.source == nil else { return }
            let fd = open(self.directoryPath, O_EVTONLY)
            guard fd >= 0 else { return }
            let fsSource = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .rename],
                queue: self.queue
            )
            fsSource.setEventHandler { [weak self] in
                self?.scheduleReloadLocked()
            }
            fsSource.setCancelHandler {
                close(fd)
            }
            self.source = fsSource
            fsSource.resume()
        }
    }

    func stop() {
        queue.sync {
            stopped = true
            pendingItem?.cancel()
            pendingItem = nil
            source?.cancel()
            source = nil
        }
    }

    private func scheduleReloadLocked() {
        guard !stopped else { return }
        pendingItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, !self.stopped else { return }
            self.pendingItem = nil
            self.ioQueue.async { [weak self] in
                guard let self else { return }
                let nextCfg = try? self.store.loadConfig()
                let nextVocab = try? self.store.loadVocabulary()
                self.queue.async { [weak self] in
                    guard let self, !self.stopped else { return }
                    var configChanged = false
                    var vocabChanged = false
                    if let nextCfg, nextCfg != self.snapshotCache.config() {
                        self.snapshotCache.setConfig(nextCfg)
                        configChanged = true
                    }
                    if let nextVocab, nextVocab != self.snapshotCache.vocabulary() {
                        self.snapshotCache.setVocabulary(nextVocab)
                        vocabChanged = true
                    }
                    guard configChanged || vocabChanged else { return }
                    let callback = self.onChanged
                    let cfgChanged = configChanged
                    Task { @MainActor in callback(cfgChanged) }
                }
            }
        }
        pendingItem = item
        queue.asyncAfter(deadline: .now() + .milliseconds(50), execute: item)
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
