import AppKit
import Foundation
import QuillCore
import QuillPlatform

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let paths: QuillPaths
    private let store: FileLockAndAtomicStore
    private let permissionsAdapter = PermissionsAdapter()
    private let audioAdapter = AVAudioCaptureAdapter()
    private let hotkeyAdapter = CGEventTapAdapter()
    private var statusItem: NSStatusItem?
    private var settingsWindow: SettingsWindowController?
    private weak var activeSettingsVM: SettingsViewModel?
    private var demoTimer: DispatchSourceTimer?
    private var elapsedTimer: DispatchSourceTimer?
    private var chordTimer: DispatchSourceTimer?
    private var permissionPollTimer: DispatchSourceTimer?

    private lazy var pasteboardAdapter: AXPasteboardAdapter = makePasteboardAdapter()
    private lazy var coordinator: DictationSessionCoordinator = makeCoordinator()
    private lazy var islandController: NotchIslandController = makeIslandController()

    override init() {
        let resolvedPaths = QuillPaths.resolve()
        self.paths = resolvedPaths
        self.store = FileLockAndAtomicStore(paths: resolvedPaths)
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
        return DictationSessionCoordinator(
            insertionBackend: capturedAdapter,
            configProvider: { (try? capturedStore.loadConfig()) ?? QuillConfig() },
            snapshotProvider: { capturedAdapter.liveSnapshot() },
            geometryProvider: {
                let mode = (try? capturedStore.loadConfig().islandDisplayMode) ?? .followFocusedScreen
                return MainActor.assumeIsolated { NSScreenGeometryAdapter.resolveCurrentGeometry(mode: mode) }
            },
            pasteSettleDelay: { usleep(25_000) },
            restoreScheduler: { work in DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work) }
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
        menu.addItem(withTitle: "Quill M1 就绪（本地演示）", action: nil, keyEquivalent: "")
        menu.addItem(.separator())
        let demoItem = NSMenuItem(title: "运行灵动岛演示自检", action: #selector(runDemoAction), keyEquivalent: "")
        demoItem.target = self
        menu.addItem(demoItem)
        let pasteItem = NSMenuItem(title: "粘贴上一次演示结果", action: #selector(copyLastResult), keyEquivalent: "v")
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
            hotkeyAdapter.setEscapeActive(true)
            islandController.presentIfNeeded()
            startChordGraceTimer(afterMs: graceWindowMs)
            startAudioAndElapsed()
        case .startNetworkSession, .promoteToLockedDictationAndConnect:
            cancelChordTimer()
            hotkeyAdapter.setEscapeActive(true)
            islandController.presentIfNeeded()
            startDemoPreviewTimer(initialDelayMs: 420)
            startAudioAndElapsed()
        case .latchToHandsFree:
            cancelChordTimer()
            hotkeyAdapter.setEscapeActive(true)
            islandController.presentIfNeeded()
            islandController.updateMousePassthrough()
            startDemoPreviewTimer(initialDelayMs: 360)
        case .finishAndTranscribe:
            finishSession()
        case .rejectCommandBeforeNetwork:
            cancelChordTimer()
            islandController.presentIfNeeded()
            islandController.scheduleToastDismiss(toastGeneration: coordinator.islandVM.toastGeneration)
        case .abortAsComboKey, .discardAccidentalTap, .cancelImmediately:
            stopTimers()
            hotkeyAdapter.setEscapeActive(false)
            audioAdapter.abort()
            islandController.scheduleCollapse()
        default:
            break
        }
    }

    private func finishSession() {
        stopTimers()
        hotkeyAdapter.setEscapeActive(false)
        audioAdapter.finish()
        let outcome = coordinator.finishActiveDemo()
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
        audioAdapter.start { [weak self] frame in
            Task { @MainActor in self?.coordinator.updateSpectrum(frame) }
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

    private func startDemoPreviewTimer(initialDelayMs: Int) {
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

    private func startChordGraceTimer(afterMs: Int64) {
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

    private func cancelChordTimer() {
        chordTimer?.cancel()
        chordTimer = nil
    }

    private func stopTimers() {
        cancelChordTimer()
        demoTimer?.cancel()
        demoTimer = nil
        elapsedTimer?.cancel()
        elapsedTimer = nil
    }

    @objc private func runDemoAction() {
        stopTimers()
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

    private func makeSettingsViewModel() -> SettingsViewModel {
        SettingsViewModel(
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
            }
        )
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}

private extension AppDelegate {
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
