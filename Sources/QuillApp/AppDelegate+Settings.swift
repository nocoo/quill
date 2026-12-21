import AppKit
import Foundation
import QuillCore
import QuillPlatform

extension AppDelegate {
    func commitStreamingNow() {
        // Detach rather than cancel so group/fast + gemini-decision-2 still finish transparently in the background.
        activeFinishTask = nil
        finishGeneration &+= 1
        let myGen = finishGeneration
        stopTimers()
        audioMuteAdapter.restoreIfNeeded()
        hotkeyAdapter.setEscapeActive(false)
        guard let pending = coordinator.takePendingSkipWaitCommit() else { return }
        coordinator.beginPendingInsertion()
        Task { @MainActor in
            defer { self.coordinator.endPendingInsertion() }
            let outcome = await self.coordinator.executeSkipWaitCommit(pending)
            guard myGen == self.finishGeneration else { return }
            self.refreshTelemetryUI()
            self.presentFinishOutcome(outcome)
            self.prewarmRealtimeIfNeeded()
        }
    }

    func applyFeedbackPresentation(tone: FeedbackTone) {
        if coordinator.islandVM.isPersistentFeedback {
            hotkeyAdapter.setEscapeActive(true)
            if (tone == .warning || tone == .error) && snapshotCache.config().soundEffectsEnabled {
                audioCueAdapter.play(.warning)
            }
        } else if coordinator.currentShortcutState == .idle {
            hotkeyAdapter.setEscapeActive(false)
        }
        islandController.presentIfNeeded()
        islandController.scheduleToastDismiss(toastGeneration: coordinator.islandVM.toastGeneration)
    }

    func presentFinishOutcome(_ outcome: InsertionOutcome) {
        pasteboardAdapter.recordOutcomeDiagnostic(outcome)
        activeSettingsVM?.refreshPermissions()
        refreshMenuBarIcon()
        syncConfirmKeyInterception()
        if case .feedback(_, let tone) = coordinator.islandVM.phase {
            applyFeedbackPresentation(tone: tone)
            return
        }
        if coordinator.currentShortcutState == .idle {
            hotkeyAdapter.setEscapeActive(false)
        }
        if case .insertedAX = outcome {
            islandController.scheduleCollapse(after: 0.04)
        } else if case .pastedHID = outcome {
            islandController.scheduleCollapse(after: 0.04)
        } else if coordinator.islandVM.phase == .committed || coordinator.islandVM.phase == .hidden {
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
        audioSessionStartUptime = ProcessInfo.processInfo.systemUptime
        coordinator.islandVM.noAudioWarning = false
        let cfg = snapshotCache.config()
        let needsWAV = cfg.engineMode == .batchOnly || cfg.engineMode == .hybrid
        let callbacks = makeAudioCallbacks()
        isAudioRunning = true
        deferredMuteTask?.cancel()
        deferredMuteTask = nil
        let gen = audioAdapter.start(
            recordWAV: needsWAV,
            microphoneMode: cfg.microphoneMode,
            selectedMicrophoneUID: cfg.selectedMicrophoneUID,
            callbacks: callbacks
        )
        activeCaptureGeneration = gen
        if cfg.soundEffectsEnabled {
            audioCueAdapter.play(.start)
            if cfg.muteBackgroundAudio {
                deferredMuteTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 140_000_000)
                    guard !Task.isCancelled,
                          let self,
                          self.isAudioRunning,
                          self.activeCaptureGeneration == gen else { return }
                    self.audioMuteAdapter.muteForRecordingIfNeeded(enabled: true)
                }
            }
        } else {
            audioMuteAdapter.muteForRecordingIfNeeded(enabled: cfg.muteBackgroundAudio)
        }
    }

    private func makeAudioCallbacks() -> AudioCaptureCallbacks {
        AudioCaptureCallbacks(
            onStartResult: { [weak self] gen, result in
                Task { @MainActor in self?.handleAudioStartResult(gen: gen, result: result) }
            },
            onSpectrum: { [weak self] gen, frame in
                let now = ProcessInfo.processInfo.systemUptime
                Task { @MainActor in
                    guard let self, gen == self.activeCaptureGeneration else { return }
                    self.coordinator.updateSpectrum(frame, at: now)
                }
            },
            onPCMChunk: { [weak self] gen, _ in
                Task { @MainActor in
                    self?.drainAudioOutbox(for: gen)
                }
            },
            onCommitSegment: { [weak self] gen in
                Task { @MainActor in
                    self?.drainAudioOutbox(for: gen)
                }
            },
            onNoAudioWarning: { [weak self] gen, warning in
                Task { @MainActor in
                    guard let self, gen == self.activeCaptureGeneration else { return }
                    self.coordinator.islandVM.noAudioWarning = warning
                }
            },
            onMaxDurationReached: { [weak self] gen in
                Task { @MainActor in
                    guard let self, gen == self.activeCaptureGeneration, self.isAudioRunning else { return }
                    self.handleShortcut(.uiStopTap)
                }
            }
        )
    }

    private func handleAudioStartResult(gen: UInt64, result: Result<AudioCaptureStartInfo, Error>) {
        guard gen == activeCaptureGeneration else { return }
        switch result {
        case .success(let info):
            if let hwStart = info.hardwareStartUptime {
                audioSessionStartUptime = min(audioSessionStartUptime, hwStart)
            }
            coordinator.islandVM.recordingTimeLimitSeconds = info.recordingTimeLimitSeconds
            handleElapsedTick()
        case .failure(let error):
            activeCaptureGeneration = 0
            stopTimers()
            pendingPCMFrames.removeAll(keepingCapacity: true)
            hotkeyAdapter.setEscapeActive(false)
            audioAdapter.abort()
            audioMuteAdapter.restoreIfNeeded()
            isAudioRunning = false
            coordinator.cancelActiveSession()
            _ = coordinator.islandVM.showFeedback(
                message: error.localizedDescription,
                tone: .error,
                geometry: NSScreenGeometryAdapter.resolveCurrentGeometry(mode: snapshotCache.config().islandDisplayMode)
            )
            refreshMenuBarIcon()
            islandController.presentIfNeeded()
            islandController.scheduleToastDismiss(toastGeneration: coordinator.islandVM.toastGeneration)
        }
    }

    private func drainAudioOutbox(for gen: UInt64) {
        guard gen == activeCaptureGeneration else { return }
        for event in audioAdapter.takeOutboxEvents(for: gen) {
            switch event {
            case .pcm(let chunk):
                forwardPCMChunk(chunk)
            case .commitSegment:
                if coordinator.isRealtimeSessionActive {
                    coordinator.commitRealtimeSegment()
                }
            }
        }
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
        timer.schedule(deadline: .now() + .milliseconds(250), repeating: .milliseconds(250))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.handleElapsedTick() }
        }
        elapsedTimer = timer
        timer.resume()
    }

    private func handleElapsedTick() {
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = max(0, now - audioSessionStartUptime)
        let wholeSeconds = Int(elapsed)
        if wholeSeconds != coordinator.islandVM.elapsedSeconds {
            coordinator.islandVM.elapsedSeconds = wholeSeconds
        }
        if isAudioRunning,
           let limit = coordinator.islandVM.recordingTimeLimitSeconds,
           elapsed >= Double(limit) {
            handleShortcut(.uiStopTap)
            showTransientAudioNotice("遥控器单次录音已达上限 · 已自动收尾")
            return
        }
        if isAudioRunning {
            coordinator.checkEndpointSilence(at: now)
        }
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

    func startSleepObserver() {
        stopSleepObserver()
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isAudioRunning || self.coordinator.currentShortcutState != .idle else { return }
                if self.coordinator.currentShortcutState != .idle {
                    self.handleShortcut(.escapeDown(isAutoRepeat: false))
                } else {
                    self.audioAdapter.abort()
                    self.audioMuteAdapter.restoreIfNeeded()
                    self.isAudioRunning = false
                    self.refreshMenuBarIcon()
                }
            }
        }
    }

    func stopSleepObserver() {
        if let sleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver)
            self.sleepObserver = nil
        }
    }

    func showTransientAudioNotice(_ message: String) {
        let noticeGen = coordinator.islandVM.showTransientNotice(message)
        if coordinator.islandVM.phase != .hidden {
            islandController.presentIfNeeded()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) { [weak self] in
            self?.coordinator.islandVM.clearTransientNoticeIfCurrent(noticeGen)
        }
    }

    func handleAppBecameActive() {
        refreshPermissionsAndReattach()
        activeSettingsVM?.refreshLaunchAtLogin()
        activeSettingsVM?.refreshRemoteStatus()
        if settingsWindow != nil { activeSettingsVM?.refreshMagpieStatus() }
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
            onPreviewCue: { [weak self] in self?.audioCueAdapter.previewPair() },
            onRecordingChanged: { [weak self] active in
                self?.hotkeyAdapter.setRecordingShortcut(active)
            }
        )
        let controller = SettingsWindowController(
            content: content,
            onBecomeKey: { [weak self] in
                guard let self else { return }
                self.refreshPermissionsAndReattach()
                self.activeSettingsVM?.refreshHistory()
                self.activeSettingsVM?.refreshLaunchAtLogin()
                self.activeSettingsVM?.refreshRemoteStatus()
                self.activeSettingsVM?.refreshMagpieStatus()
            },
            onClose: { [weak self] in
                self?.hotkeyAdapter.setRecordingShortcut(false)
                self?.settingsWindow = nil
                self?.syncPermissionPollTimer()
            }
        )
        settingsWindow = controller
        controller.show()
        vm.refreshLaunchAtLogin()
        vm.refreshRemoteStatus()
        vm.refreshMagpieStatus()
        syncPermissionPollTimer()
    }

    func makePopulatedSettingsVM() -> SettingsViewModel {
        refreshSnapshotCache()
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
        let vm = SettingsViewModel(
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
                self?.syncRemoteControlConfiguration()
            },
            hotwordStore: store,
            historyStore: store,
            onConfigUpdated: { [weak self] cfg in self?.snapshotCache.setConfig(cfg) },
            onVocabularyUpdated: { [weak self] vocab in self?.snapshotCache.setVocabulary(vocab) },
            microphonesReader: { [weak self] in self?.readCombinedMicrophones() ?? [] }
        )
        attachSystemHooks(to: vm)
        return vm
    }
}
