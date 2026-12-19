import AppKit
import Foundation
import QuillCore
import QuillPlatform

extension AppDelegate {
    func setupStatusBarItem() {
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

    func statusMenuTitle() -> String {
        let mode = (try? store.loadConfig().engineMode) ?? .demo
        return mode == .demo ? "Quill 就绪（本地演示 M1）" : "Quill 就绪（MAI-2-RT M2）"
    }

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
        let capturedAdapter = pasteboardAdapter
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
            diagnosticProvider: { capturedAdapter.lastDiagnostic },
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
