import AppKit
import Foundation
import QuillCore
import QuillPlatform

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let maxPendingGraceFrames = 16

    private let paths: QuillPaths
    private let store: FileLockAndAtomicStore
    private let credentialStore: LarkyCredentialStore
    private let networkAdapter: EphemeralNetworkAdapter
    private let permissionsAdapter = PermissionsAdapter()
    private let audioAdapter = AVAudioCaptureAdapter()
    private let hotkeyAdapter = CGEventTapAdapter()
    private var statusItem: NSStatusItem?
    private var statusTitleItem: NSMenuItem?
    private var settingsWindow: SettingsWindowController?
    private weak var activeSettingsVM: SettingsViewModel?
    private var demoTimer: DispatchSourceTimer?
    private var elapsedTimer: DispatchSourceTimer?
    private var chordTimer: DispatchSourceTimer?
    private var permissionPollTimer: DispatchSourceTimer?
    private var pendingPCMFrames: [Data] = []
    private var isAudioRunning = false

    private lazy var pasteboardAdapter: AXPasteboardAdapter = makePasteboardAdapter()
    private lazy var coordinator: DictationSessionCoordinator = makeCoordinator()
    private lazy var islandController: NotchIslandController = makeIslandController()

    override init() {
        let resolvedPaths = QuillPaths.resolve()
        self.paths = resolvedPaths
        self.store = FileLockAndAtomicStore(paths: resolvedPaths)
        self.credentialStore = LarkyCredentialStore(isTestMode: resolvedPaths.isTestMode)
        self.networkAdapter = EphemeralNetworkAdapter(isTestMode: resolvedPaths.isTestMode)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusBarItem()
        startHotkeyMonitor()
        syncPermissionPollTimer()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        refreshPermissionsAndReattach()
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopTimers()
        stopPermissionPollTimer()
        audioAdapter.abort()
        isAudioRunning = false
        hotkeyAdapter.stop()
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
        return DictationSessionCoordinator(
            insertionBackend: capturedAdapter,
            configProvider: { (try? capturedStore.loadConfig()) ?? QuillConfig() },
            snapshotProvider: { capturedAdapter.liveSnapshot() },
            geometryProvider: {
                let mode = (try? capturedStore.loadConfig().islandDisplayMode) ?? .followFocusedScreen
                return MainActor.assumeIsolated { NSScreenGeometryAdapter.resolveCurrentGeometry(mode: mode) }
            },
            realtimeClientFactory: { config, onPreview in
                MaiRealtimeStreamClient(config: config, transport: capturedNetwork, onPreview: onPreview)
            },
            pasteSettleDelay: { usleep(25_000) },
            restoreScheduler: { work in DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work) },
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

    private func setupStatusBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = Self.makeTemplateIcon()
        item.button?.toolTip = "Quill"

        let menu = NSMenu()
        let titleItem = NSMenuItem(title: statusMenuTitle(), action: nil, keyEquivalent: "")
        menu.addItem(titleItem)
        statusTitleItem = titleItem
        menu.addItem(.separator())
        let demoItem = NSMenuItem(title: "运行灵动岛演示自检", action: #selector(runDemoAction), keyEquivalent: "")
        demoItem.target = self
        menu.addItem(demoItem)
        let pasteItem = NSMenuItem(title: "粘贴上一次识别结果", action: #selector(copyLastResult), keyEquivalent: "v")
        pasteItem.keyEquivalentModifierMask = [.option, .command]
        pasteItem.target = self
        menu.addItem(pasteItem)
        menu.addItem(.separator())
        let settingsItem = NSMenuItem(title: "偏好设置…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)
        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "退出 Quill", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
        item.menu = menu
        statusItem = item
    }

    private func statusMenuTitle() -> String {
        let mode = (try? store.loadConfig().engineMode) ?? .demo
        return mode == .demo ? "Quill 就绪（本地演示 M1）" : "Quill 就绪（MAI-2-RT M2）"
    }

    private func updateStatusMenuTitle() {
        statusTitleItem?.title = statusMenuTitle()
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

    private func syncPermissionPollTimer() {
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

    private func handleShortcut(_ event: ShortcutEvent) {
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
                    passesSpeechGate: summary.passesSpeechGate
                )
                self.presentFinishOutcome(outcome)
            }
        } else {
            let outcome = coordinator.finishActiveDemo()
            presentFinishOutcome(outcome)
        }
    }

    private func presentFinishOutcome(_ outcome: InsertionOutcome) {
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

    @objc private func runDemoAction() {
        stopTimers()
        pendingPCMFrames.removeAll(keepingCapacity: true)
        coordinator.startManualDemo()
        hotkeyAdapter.setEscapeActive(true)
        islandController.presentIfNeeded()
        startDemoPreviewTimer(initialDelayMs: 520)
        startAudioAndElapsed()
    }

    @objc private func copyLastResult() {
        guard let text = coordinator.lastInsertedText ?? pasteboardAdapter.heldText else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    @objc private func openSettings() {
        openSettingsWindow()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}

private extension AppDelegate {
    func startDemoPreviewTimer(initialDelayMs: Int) {
        demoTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .milliseconds(initialDelayMs), repeating: .milliseconds(135))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.coordinator.advanceDemoPreviewStep() {
                    self.islandController.updateMousePassthrough()
                } else {
                    self.demoTimer?.cancel()
                    self.demoTimer = nil
                }
            }
        }
        demoTimer = timer
        timer.resume()
    }

    func startChordGraceTimer(afterMs: Int64) {
        cancelChordTimer()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .milliseconds(Int(afterMs)))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                let nowMs = Int64(ProcessInfo.processInfo.systemUptime * 1_000.0)
                self?.handleShortcut(.chordGraceTimeout(nowMs: nowMs))
            }
        }
        chordTimer = timer
        timer.resume()
    }

    func cancelChordTimer() {
        chordTimer?.cancel()
        chordTimer = nil
    }

    func stopTimers() {
        cancelChordTimer()
        demoTimer?.cancel()
        demoTimer = nil
        elapsedTimer?.cancel()
        elapsedTimer = nil
    }

    func openSettingsWindow() {
        if let settingsWindow {
            settingsWindow.show()
            syncPermissionPollTimer()
            return
        }
        let vm = makeSettingsViewModel()
        activeSettingsVM = vm
        let controller = SettingsWindowController(
            vm: vm,
            onShortcutChanged: { [weak self] primary, command in
                self?.hotkeyAdapter.updateBindings(primary: primary, command: command)
            },
            onConfigChanged: { [weak self] in self?.updateStatusMenuTitle() },
            onRevealApp: { [weak self] in self?.permissionsAdapter.revealAppInFinder() },
            onOpenAccessibilitySettings: { [weak self] in
                self?.permissionsAdapter.openPrivacyPane(.openAccessibilitySettings)
            },
            onRunDemo: { [weak self] in self?.runDemoAction() },
            onClose: { [weak self] in
                self?.settingsWindow = nil
                self?.activeSettingsVM = nil
                self?.syncPermissionPollTimer()
            }
        )
        settingsWindow = controller
        controller.show()
        syncPermissionPollTimer()
    }

    func makeSettingsViewModel() -> SettingsViewModel {
        let capturedCreds = credentialStore
        let capturedNetwork = networkAdapter
        return SettingsViewModel(
            store: store,
            permissionsReader: { [weak self] in
                MainActor.assumeIsolated {
                    self?.permissionsAdapter.snapshot() ?? PermissionsSnapshot(
                        microphone: .notDetermined,
                        accessibilityTrusted: false,
                        postEventAccess: false,
                        hotkeyBackend: .unavailable
                    )
                }
            },
            micRequester: { [weak self] in
                Task { @MainActor in
                    self?.permissionsAdapter.requestMicrophoneAccess { _ in
                        self?.activeSettingsVM?.refreshPermissions()
                    }
                }
            },
            axPrompter: { [weak self] in
                Task { @MainActor in
                    self?.permissionsAdapter.promptAccessibilityTrust()
                    self?.syncPermissionPollTimer()
                }
            },
            openSettings: { [weak self] action in
                Task { @MainActor in self?.permissionsAdapter.openPrivacyPane(action) }
            },
            probeRunner: { config in
                let creds = capturedCreds.resolve(preferredBaseURL: config.larkyBaseURL)
                return await LarkyProbeService.probeRealtime(credentials: creds, transport: capturedNetwork)
            },
            credentialProvider: capturedCreds
        )
    }

    static func makeTemplateIcon() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            NSColor.black.setFill()
            let heights: [CGFloat] = [5, 10, 14, 9, 5]
            let width: CGFloat = 2.0
            let gap: CGFloat = 1.6
            let totalW = CGFloat(heights.count) * width + CGFloat(heights.count - 1) * gap
            let startX = (size.width - totalW) * 0.5
            for (index, height) in heights.enumerated() {
                let x = startX + CGFloat(index) * (width + gap)
                let rect = NSRect(x: x, y: (size.height - height) * 0.5, width: width, height: height)
                NSBezierPath(roundedRect: rect, xRadius: 1, yRadius: 1).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
