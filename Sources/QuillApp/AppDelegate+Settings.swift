import AppKit
import Foundation
import QuillCore
import QuillPlatform

extension AppDelegate {
    func commitStreamingNow() {
        activeFinishTask?.cancel()
        activeFinishTask = nil
        stopTimers()
        hotkeyAdapter.setEscapeActive(false)
        let outcome = coordinator.commitStreamingPreviewNow()
        refreshTelemetryUI()
        presentFinishOutcome(outcome)
        prewarmRealtimeIfNeeded()
    }

    func presentFinishOutcome(_ outcome: InsertionOutcome) {
        hotkeyAdapter.setEscapeActive(false)
        pasteboardAdapter.recordOutcomeDiagnostic(outcome)
        activeSettingsVM?.refreshPermissions()
        if case .feedback = coordinator.islandVM.phase {
            islandController.presentIfNeeded()
            islandController.scheduleToastDismiss(toastGeneration: coordinator.islandVM.toastGeneration)
            return
        }
        if case .insertedAX = outcome {
            islandController.scheduleCollapse(after: 0.24)
        } else if case .pastedHID = outcome {
            islandController.scheduleCollapse(after: 0.24)
        } else {
            islandController.presentIfNeeded()
            islandController.scheduleToastDismiss(toastGeneration: coordinator.islandVM.toastGeneration)
        }
        refreshMenuBarIcon()
    }

    func setupStatusBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = Self.makeTemplateIcon()
        item.button?.toolTip = "Quill"

        let menu = NSMenu()
        let titleItem = NSMenuItem(title: statusMenuTitle(), action: nil, keyEquivalent: "")
        menu.addItem(titleItem)
        statusTitleItem = titleItem
        let toggleItem = NSMenuItem(title: "开始语音听写", action: #selector(toggleDictationAction), keyEquivalent: "")
        toggleItem.target = self
        menu.addItem(toggleItem)
        toggleDictationItem = toggleItem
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
        switch mode {
        case .demo: return "Quill 就绪（本地演示 M1）"
        case .rtOnly: return "MAI-2-RT · \(warmStatusLabel())"
        case .batchOnly: return "MAI-2.5 Batch 就绪"
        case .hybrid: return "双擎 Hybrid · \(warmStatusLabel())"
        }
    }

    func warmStatusLabel() -> String {
        switch warmStatus {
        case .ready: "已预热（0ms 直连）"
        case .connecting: "预热中…"
        case .reused: "连接已复用"
        case .cold: "待机（冷启动）"
        }
    }

    func refreshTelemetryUI() {
        statusTitleItem?.title = statusMenuTitle()
        let latency = coordinator.lastLatencyMetrics?.summaryText ?? "暂无记录"
        activeSettingsVM?.updateTelemetry(warmStatus: warmStatusLabel(), latencySummary: latency)
    }

    func refreshMenuBarIcon() {
        let active = coordinator.isCloudSessionActive || isAudioRunning
        let appearance = statusItem?.button?.effectiveAppearance ?? NSApp.effectiveAppearance
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        statusItem?.button?.image = Self.makeTemplateIcon(active: active, isDarkAppearance: isDark)
        toggleDictationItem?.title = active ? "停止听写并插入光标" : "开始语音听写"
    }

    @objc func toggleDictationAction() {
        if coordinator.isCloudSessionActive || isAudioRunning {
            handleShortcut(.uiStopTap)
        } else {
            let nowMs = Int64(ProcessInfo.processInfo.systemUptime * 1_000.0)
            handleShortcut(.nonModifierPrimaryDown(nowMs: nowMs))
        }
    }

    func startAudioAndElapsed() {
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
                                  self.pendingPCMFrames.count < AppDelegate.maxPendingGraceFrames {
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
            onPrewarmTapped: { [weak self] in self?.prewarmRealtimeIfNeeded() },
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
            credentialProvider: capturedCreds,
            hotwordStore: store
        )
    }

    static func makeTemplateIcon(active: Bool = false, isDarkAppearance: Bool = true) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            // When active, isTemplate is false so the red dot stays colored; tint bars explicitly for Dark/Light.
            let barColor: NSColor = active
                ? (isDarkAppearance ? .white : .black)
                : .black
            barColor.setFill()
            let heights: [CGFloat] = active ? [8, 14, 16, 12, 7] : [5, 10, 14, 9, 5]
            let width: CGFloat = 2.0
            let gap: CGFloat = 1.6
            let totalW = CGFloat(heights.count) * width + CGFloat(heights.count - 1) * gap
            let startX = (size.width - totalW) * 0.5
            for (index, height) in heights.enumerated() {
                let x = startX + CGFloat(index) * (width + gap)
                let rect = NSRect(x: x, y: (size.height - height) * 0.5, width: width, height: height)
                NSBezierPath(roundedRect: rect, xRadius: 1, yRadius: 1).fill()
            }
            if active {
                NSColor(red: 0.96, green: 0.36, blue: 0.32, alpha: 1.0).setFill()
                NSBezierPath(ovalIn: NSRect(x: 13.0, y: 13.0, width: 4.5, height: 4.5)).fill()
            }
            return true
        }
        image.isTemplate = !active
        return image
    }
}
