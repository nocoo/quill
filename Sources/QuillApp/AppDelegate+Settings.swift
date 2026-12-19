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
        audioMuteAdapter.restoreIfNeeded()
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
        refreshMenuBarIcon()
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
    }

    func setupStatusBarItem() {
        menuBarController = MenuBarPanelController(island: coordinator.islandVM) { [weak self] in
            guard let self else { return nil }
            return MenuBarPopoverView(
                vm: self.makePopulatedSettingsVM(),
                island: self.coordinator.islandVM,
                hasResult: { [weak self] in self?.lastResult != nil },
                perform: { [weak self] action in self?.performMenuAction(action) }
            )
        }
    }

    private func performMenuAction(_ action: MenuBarAction) {
        if action != .modeChanged { menuBarController?.dismiss() }
        switch action {
        case .toggleDictation:
            handleShortcut(coordinator.currentShortcutState == .idle ? .uiStartTap : .uiStopTap)
        case .copyLast: copyLastResult()
        case .demo: runDemoAction()
        case .settings(let tab): openSettingsWindow(tab: tab)
        case .modeChanged: configurationChanged()
        case .quit: NSApp.terminate(nil)
        }
    }

    func refreshTelemetryUI() {
        activeSettingsVM?.updateTelemetry(
            warmStatus: warmStatus.title,
            warmState: warmStatus,
            latencySummary: coordinator.lastLatencyMetrics?.summaryText ?? "暂无记录",
            recentLatencies: coordinator.recentLatencyMetrics
        )
    }

    func refreshMenuBarIcon() {
        menuBarController?.setRecording(isAudioRunning || coordinator.isCloudSessionActive)
    }

    func startAudioAndElapsed() {
        if !isAudioRunning {
            startAudioCapture()
        }
        startElapsedTimerIfNeeded()
    }

    private func startAudioCapture() {
        isAudioRunning = true
        audioSessionStartUptime = ProcessInfo.processInfo.systemUptime
        hasDetectedSpeechInSession = false
        coordinator.islandVM.noAudioWarning = false
        let cfg = (try? store.loadConfig()) ?? QuillConfig()
        if coordinator.activeEngineMode != .demo && cfg.engineMode != .demo {
            audioMuteAdapter.muteForRecordingIfNeeded(enabled: cfg.muteBackgroundAudio)
        }
        audioAdapter.start(
            onSpectrum: { [weak self] frame in
                Task { @MainActor in self?.coordinator.updateSpectrum(frame) }
            },
            onPCMChunk: { [weak self] chunk in
                Task { @MainActor in self?.forwardPCMChunk(chunk) }
            },
            onCommitSegment: { [weak self] in
                Task { @MainActor in
                    guard let self, self.coordinator.isRealtimeSessionActive else { return }
                    self.coordinator.commitRealtimeSegment()
                }
            },
            onSpeechDetected: { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    self.hasDetectedSpeechInSession = true
                    self.coordinator.islandVM.noAudioWarning = false
                }
            }
        )
    }

    private func forwardPCMChunk(_ chunk: Data) {
        if coordinator.isRealtimeSessionActive {
            coordinator.appendRealtimePCM(chunk)
        } else if coordinator.activeEngineMode == nil,
                  pendingPCMFrames.count < AppDelegate.maxPendingGraceFrames {
            pendingPCMFrames.append(chunk)
        }
    }

    private func startElapsedTimerIfNeeded() {
        guard elapsedTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .milliseconds(500), repeating: .milliseconds(500))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.handleElapsedTick() }
        }
        elapsedTimer = timer
        timer.resume()
    }

    private func handleElapsedTick() {
        let elapsed = max(0, ProcessInfo.processInfo.systemUptime - audioSessionStartUptime)
        let wholeSeconds = Int(elapsed)
        if wholeSeconds != coordinator.islandVM.elapsedSeconds {
            coordinator.islandVM.elapsedSeconds = wholeSeconds
        }
        if !hasDetectedSpeechInSession
            && coordinator.activeEngineMode != .demo
            && elapsed >= NoAudioSpeechMonitor.warningDelaySeconds {
            coordinator.islandVM.noAudioWarning = true
        }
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
        menuBarController?.setRecording(false)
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
        let content = SettingsRootView(
            vm: vm,
            island: coordinator.islandVM,
            onConfigChanged: { [weak self] in self?.configurationChanged() },
            onPrewarmTapped: { [weak self] in self?.prewarmRealtimeIfNeeded() },
            onRevealApp: { [weak self] in self?.permissionsAdapter.revealAppInFinder() },
            onOpenAccessibilitySettings: { [weak self] in
                self?.permissionsAdapter.openPrivacyPane(.openAccessibilitySettings)
            },
            onRunDemo: { [weak self] in self?.runDemoAction() },
            onRecordingChanged: { [weak self] active in
                self?.hotkeyAdapter.setRecordingShortcut(active)
            }
        )
        let controller = SettingsWindowController(content: content) { [weak self] in
            self?.hotkeyAdapter.setRecordingShortcut(false)
            self?.settingsWindow = nil
            self?.syncPermissionPollTimer()
        }
        settingsWindow = controller
        controller.show()
        syncPermissionPollTimer()
    }

    func makePopulatedSettingsVM() -> SettingsViewModel {
        if let activeSettingsVM {
            activeSettingsVM.reload()
            return activeSettingsVM
        }
        let vm = makeSettingsViewModel()
        activeSettingsVM = vm
        refreshTelemetryUI()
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
            onShortcutChanged: { [weak self] primary, command in
                self?.hotkeyAdapter.updateBindings(primary: primary, command: command)
            },
            hotwordStore: store
        )
    }
}
