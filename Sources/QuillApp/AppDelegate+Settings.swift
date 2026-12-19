import AppKit
import Foundation
import QuillCore
import QuillPlatform

extension AppDelegate {
    func commitStreamingNow() {
        // Detach rather than cancel so group/fast + gemini-decision-2 still finish transparently in the background.
        activeFinishTask = nil
        finishGeneration &+= 1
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
            islandController.scheduleCollapse(after: 0.04)
        } else if case .pastedHID = outcome {
            islandController.scheduleCollapse(after: 0.04)
        } else {
            islandController.presentIfNeeded()
            islandController.scheduleToastDismiss(toastGeneration: coordinator.islandVM.toastGeneration)
        }
        refreshMenuBarIcon()
    }

    func setupStatusBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = Self.makeTemplateIcon()
            button.toolTip = "Quill"
            button.target = self
            button.action = #selector(toggleMenuBarPopover)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        menuBarController = MenuBarPanelController { [weak self] in
            self?.activeMenuBarVM = nil
        }
        statusItem = item
    }

    @objc func toggleMenuBarPopover() {
        guard let button = statusItem?.button, let controller = menuBarController else { return }
        if controller.isShown {
            controller.dismiss()
            return
        }
        let vm = makePopulatedSettingsVM()
        activeMenuBarVM = vm
        let active = coordinator.isCloudSessionActive || isAudioRunning
        let hasLast = (coordinator.lastInsertedText ?? pasteboardAdapter.heldText) != nil
        let actions = MenuBarPopoverActions(
            onToggleDictation: { [weak self] in
                self?.menuBarController?.dismiss()
                self?.toggleDictationAction()
            },
            onCopyLastResult: { [weak self] in
                self?.menuBarController?.dismiss()
                self?.copyLastResult()
            },
            onRunDemo: { [weak self] in
                self?.menuBarController?.dismiss()
                self?.runDemoAction()
            },
            onOpenSettings: { [weak self] tab in
                self?.menuBarController?.dismiss()
                self?.openSettingsWindow(tab: tab)
            },
            onConfigChanged: { [weak self] in
                self?.activeSettingsVM?.reload()
                self?.updateStatusMenuTitle()
            },
            onQuit: { [weak self] in
                self?.menuBarController?.dismiss()
                self?.quitApp()
            }
        )
        controller.show(
            anchor: button,
            content: MenuBarPopoverView(
                vm: vm,
                isSessionActive: active,
                hasLastResult: hasLast,
                actions: actions
            )
        )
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
        let latency = coordinator.lastLatencyMetrics?.summaryText ?? "暂无记录"
        let warmText = warmStatusLabel()
        activeSettingsVM?.updateTelemetry(
            warmStatus: warmText,
            warmState: warmStatus,
            latencySummary: latency,
            recentLatencies: coordinator.recentLatencyMetrics
        )
        activeMenuBarVM?.updateTelemetry(
            warmStatus: warmText,
            warmState: warmStatus,
            latencySummary: latency,
            recentLatencies: coordinator.recentLatencyMetrics
        )
    }

    func refreshMenuBarIcon() {
        let active = coordinator.isCloudSessionActive || isAudioRunning
        if active {
            startMenuBarAnimationTimer()
        } else {
            stopMenuBarAnimationTimer()
            statusItem?.button?.image = Self.makeTemplateIcon()
        }
    }

    func startMenuBarAnimationTimer() {
        guard menuBarWaveTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(50))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let time = ProcessInfo.processInfo.systemUptime
                let bands = self.coordinator.islandVM.spectrum.bands
                let heights = Self.animatedMenuHeights(time: time, bands: bands)
                self.statusItem?.button?.image = Self.makeTemplateIcon(heights: heights)
            }
        }
        menuBarWaveTimer = timer
        timer.resume()
    }

    func stopMenuBarAnimationTimer() {
        menuBarWaveTimer?.cancel()
        menuBarWaveTimer = nil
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

    func refreshPermissionsAndReattach() {
        var snap = permissionsAdapter.snapshot()
        if snap.accessibilityTrusted && snap.hotkeyBackend == .unavailable {
            startHotkeyMonitor(refreshUI: false)
            snap = permissionsAdapter.snapshot()
        }
        activeSettingsVM?.applyPermissionsSnapshot(snap)
        syncPermissionPollTimer(snapshot: snap)
    }

    func syncPermissionPollTimer(snapshot: PermissionsSnapshot? = nil) {
        let snap = snapshot ?? permissionsAdapter.snapshot()
        let needsPoll = (activeSettingsVM != nil && !snap.isFullyReady) || !snap.canInterceptGlobalHotkey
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

    func stopPermissionPollTimer() {
        permissionPollTimer?.cancel()
        permissionPollTimer = nil
    }

    func cancelChordTimer() {
        chordTimer?.cancel()
        chordTimer = nil
    }

    func startDoubleTapTimer(afterMs: Int64) {
        cancelDoubleTapTimer()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .milliseconds(Int(afterMs)))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let usableMs = self.audioAdapter.currentUsableSpeechMs()
                self.handleShortcut(.doubleTapTimeout(usableSpeechMs: usableMs))
            }
        }
        doubleTapTimer = timer
        timer.resume()
    }

    func cancelDoubleTapTimer() {
        doubleTapTimer?.cancel()
        doubleTapTimer = nil
    }

    func stopTimers() {
        cancelChordTimer()
        cancelDoubleTapTimer()
        demoTimer?.cancel()
        demoTimer = nil
        elapsedTimer?.cancel()
        elapsedTimer = nil
        stopMenuBarAnimationTimer()
    }

    func openSettingsWindow(tab: SettingsTab = .overview) {
        if let settingsWindow {
            activeSettingsVM?.selectedTab = tab
            settingsWindow.show()
            syncPermissionPollTimer()
            return
        }
        let vm = makePopulatedSettingsVM()
        vm.selectedTab = tab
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

    func makePopulatedSettingsVM() -> SettingsViewModel {
        let vm = makeSettingsViewModel()
        vm.updateTelemetry(
            warmStatus: warmStatusLabel(),
            warmState: warmStatus,
            latencySummary: coordinator.lastLatencyMetrics?.summaryText ?? "暂无记录",
            recentLatencies: coordinator.recentLatencyMetrics
        )
        vm.updateHotwordStatus(lastHotwordStatusText)
        return vm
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

    private static let idleMenuHeights: [CGFloat] = [5.0, 9.5, 14.5, 9.5, 5.0]

    static func animatedMenuHeights(time: TimeInterval, bands: [Float]) -> [CGFloat] {
        let crest: [Double] = [0.46, 0.78, 1.00, 0.78, 0.46]
        return (0..<5).map { idx in
            let bandIdx = min(bands.count - 1, idx + 1)
            let raw = bandIdx >= 0 ? max(0, Double(bands[bandIdx])) : 0
            let boosted = pow(raw, 0.72) * 1.35
            let wave = 0.42 + 0.34 * sin(time * 8.0 - Double(idx) * 0.95)
            let level = max(0.22, min(1.0, max(wave * crest[idx], boosted)))
            return CGFloat(3.8 + level * 12.2)
        }
    }

    static func makeTemplateIcon(heights: [CGFloat]? = nil) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let barHeights = heights ?? idleMenuHeights
        let image = NSImage(size: size, flipped: false) { _ in
            // Always template so macOS tints idle and animated bars identically in Dark and Light menu bars.
            NSColor.black.setFill()
            let width: CGFloat = 2.5
            let gap: CGFloat = 1.2
            let totalW = CGFloat(barHeights.count) * width + CGFloat(barHeights.count - 1) * gap
            let startX = (size.width - totalW) * 0.5
            for (index, height) in barHeights.enumerated() {
                let x = startX + CGFloat(index) * (width + gap)
                let rect = NSRect(x: x, y: (size.height - height) * 0.5, width: width, height: height)
                quillSpindlePath(in: rect).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func quillSpindlePath(in rect: NSRect) -> NSBezierPath {
        let midX = rect.midX
        let midY = rect.midY
        let halfH = rect.height * 0.5
        let path = NSBezierPath()
        path.move(to: NSPoint(x: midX, y: rect.maxY))
        path.curve(
            to: NSPoint(x: rect.maxX, y: midY),
            controlPoint1: NSPoint(x: midX + rect.width * 0.36, y: rect.maxY - halfH * 0.34),
            controlPoint2: NSPoint(x: rect.maxX, y: rect.maxY - halfH * 0.68)
        )
        path.curve(
            to: NSPoint(x: midX, y: rect.minY),
            controlPoint1: NSPoint(x: rect.maxX, y: rect.minY + halfH * 0.68),
            controlPoint2: NSPoint(x: midX + rect.width * 0.36, y: rect.minY + halfH * 0.34)
        )
        path.curve(
            to: NSPoint(x: rect.minX, y: midY),
            controlPoint1: NSPoint(x: midX - rect.width * 0.36, y: rect.minY + halfH * 0.34),
            controlPoint2: NSPoint(x: rect.minX, y: rect.minY + halfH * 0.68)
        )
        path.curve(
            to: NSPoint(x: midX, y: rect.maxY),
            controlPoint1: NSPoint(x: rect.minX, y: rect.maxY - halfH * 0.68),
            controlPoint2: NSPoint(x: midX - rect.width * 0.36, y: rect.maxY - halfH * 0.34)
        )
        path.close()
        return path
    }
}
