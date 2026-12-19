import QuillCore
import Testing

@Suite("DictationSessionCoordinator")
struct DictationSessionCoordinatorTests {
    @Test("runs full M1 demo lifecycle with zero outbound network calls")
    @MainActor
    func demoLifecycleZeroNetwork() {
        let snap = TargetIdentitySnapshot(
            capturedGeneration: 0,
            pid: 77,
            windowToken: "win",
            elementToken: "el",
            securityBlocked: false,
            accessibilityTrusted: true,
            postEventAccess: true,
            axObservation: .opaqueUnsupported
        )
        let backend = FakeInsertionBackend(snapshot: snap)
        let networkGuard = RejectingNetworkGuard()
        let coordinator = DictationSessionCoordinator(
            networkGuard: networkGuard,
            insertionBackend: backend,
            configProvider: { QuillConfig(activationMode: .hold) },
            snapshotProvider: { snap },
            geometryProvider: { nil }
        )

        #expect(coordinator.handleShortcutEvent(.modifierPrimaryDown(nowMs: 0)) ==
            .startLocalBufferOnly(graceWindowMs: 120))
        #expect(coordinator.islandVM.phase == .listeningCompact)
        _ = coordinator.handleShortcutEvent(.chordGraceTimeout(nowMs: 120))
        backend.generation = coordinator.currentGeneration
        let syncedSnap = TargetIdentitySnapshot(
            capturedGeneration: coordinator.currentGeneration,
            pid: 77,
            windowToken: "win",
            elementToken: "el",
            securityBlocked: false,
            accessibilityTrusted: true,
            postEventAccess: true,
            axObservation: .opaqueUnsupported
        )
        backend.snapshot = syncedSnap
        #expect(coordinator.advanceDemoPreviewStep())
        #expect(coordinator.islandVM.phase == .listeningExpanded)
        let bands = Array(repeating: Float(0.4), count: 7)
        coordinator.updateSpectrum(AudioSpectrumFrame(bands: bands, level: 0.4, isAudioAlive: true))
        #expect(coordinator.islandVM.spectrum.level == 0.4)

        let finishAction = coordinator.handleShortcutEvent(.primaryUp(nowMs: 800, doubleTapEnabled: true))
        #expect(finishAction == .finishAndTranscribe(isCommand: false, generation: coordinator.currentGeneration))
        #expect(coordinator.currentShortcutState == .idle)
        #expect(coordinator.lastInsertedText == QuillConfig.defaultDemoPhrase)
        #expect(networkGuard.attemptCount == 0)
        #expect(throws: M1NetworkDisabledError(endpoint: "https://example.com")) {
            try networkGuard.rejectOutboundRequest(endpoint: "https://example.com")
        }
        #expect(networkGuard.attemptCount == 1)
    }

    @Test("copy last result keeps the latest transcript after an insertion failure toast expires")
    @MainActor
    func copyAfterFailedInsertion() {
        let snap = TargetIdentitySnapshot(
            capturedGeneration: 1,
            pid: 77,
            windowToken: "win",
            elementToken: "el",
            securityBlocked: false,
            accessibilityTrusted: true,
            postEventAccess: true,
            axObservation: .opaqueUnsupported
        )
        let backend = FakeInsertionBackend(snapshot: snap)
        let store = InMemoryConfigStore()
        let coordinator = DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { store.config },
            snapshotProvider: { snap },
            geometryProvider: { nil }
        )
        coordinator.startManualDemo()
        #expect(coordinator.finishActiveDemo() == .pastedHID)
        store.config.demoPhrase = "Second transcript"
        coordinator.startManualDemo()
        backend.generation = coordinator.currentGeneration
        backend.snapshot = snap.withGeneration(backend.generation)
        backend.modifiersCleared = false
        #expect(coordinator.finishActiveDemo() == .abortedModifiersHeld)
        let island = coordinator.islandVM
        #expect(island.finalizeToastIfCurrent(toastGeneration: island.toastGeneration))
        #expect(island.pendingCopyText == nil)
        #expect(coordinator.lastInsertedText == QuillConfig.defaultDemoPhrase)
        #expect(coordinator.lastTranscript == "Second transcript")
    }

    @Test("mountGeneration and toastGeneration guard stale teardown callbacks")
    @MainActor
    func generationGuards() {
        let vm = IslandViewModel()
        let gen1 = vm.beginPresentation(phase: .listeningCompact, geometry: nil)
        _ = vm.beginCollapse()
        let gen2 = vm.beginPresentation(phase: .listeningCompact, geometry: nil)
        #expect(!vm.finalizeTeardownIfCurrent(generation: gen1))
        #expect(vm.phase == .listeningCompact)
        _ = vm.beginCollapse()
        #expect(vm.finalizeTeardownIfCurrent(generation: gen2))
        #expect(vm.phase == .hidden)

        let toast1 = vm.showFeedback(message: "one", tone: .info, geometry: nil, copyableText: "暂存文字")
        #expect(vm.pendingCopyText == "暂存文字")
        let toast2 = vm.showFeedback(message: "two", tone: .warning, geometry: nil)
        #expect(vm.pendingCopyText == nil)
        #expect(!vm.finalizeToastIfCurrent(toastGeneration: toast1))
        #expect(vm.finalizeToastIfCurrent(toastGeneration: toast2))
        #expect(vm.phase == .hidden)
    }

    @Test("handles manual demo, command rejection, and cancel")
    @MainActor
    func manualDemoAndCancel() {
        let snap = TargetIdentitySnapshot(
            capturedGeneration: 0,
            pid: 9,
            windowToken: "w",
            elementToken: "e",
            securityBlocked: false,
            accessibilityTrusted: true,
            postEventAccess: true,
            axObservation: .opaqueUnsupported
        )
        let backend = FakeInsertionBackend(snapshot: snap)
        let coordinator = DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { QuillConfig(activationMode: .hold) },
            snapshotProvider: { snap },
            geometryProvider: { nil }
        )

        #expect(coordinator.handleShortcutEvent(.commandShortcutDown(hasReadableSelection: false, nowMs: 0)) ==
            .rejectCommandBeforeNetwork)
        if case .feedback = coordinator.islandVM.phase {
            #expect(Bool(true))
        } else {
            Issue.record("Expected feedback phase after command rejection")
        }

        coordinator.startManualDemo()
        #expect(coordinator.islandVM.isLatched)
        #expect(coordinator.currentShortcutState == .latchedListening)
        if case .finishAndTranscribe = coordinator.handleShortcutEvent(.uiStopTap) {
            #expect(Bool(true))
        } else {
            Issue.record("Expected uiStopTap to finish latched manual demo")
        }
        coordinator.startManualDemo()
        #expect(coordinator.currentShortcutState == .latchedListening)
        coordinator.cancelActiveSession()
        #expect(coordinator.islandVM.phase == .committed)
        #expect(coordinator.finishActiveDemo() == .deniedNoWrite(.cancelled))
    }

    @Test("settings view model reloads config and routes permission buttons")
    @MainActor
    func settingsViewModel() {
        final class Flag: @unchecked Sendable { var count = 0 }
        let micCount = Flag()
        let axCount = Flag()
        let store = InMemoryConfigStore()
        let settingsVM = SettingsViewModel(
            store: store,
            permissionsReader: {
                PermissionsSnapshot(
                    microphone: .notDetermined,
                    accessibilityTrusted: false,
                    postEventAccess: false,
                    hotkeyBackend: .unavailable
                )
            },
            micRequester: { micCount.count += 1 },
            axPrompter: { axCount.count += 1 },
            openSettings: { _ in }
        )
        settingsVM.reload()
        settingsVM.applyConfig(key: "historyLimit", value: "20")
        #expect(settingsVM.config.historyLimit == 20 && settingsVM.statusMessage == nil)
        settingsVM.applyConfig(key: "historyLimit", value: "bad")
        #expect(settingsVM.statusMessage != nil)
        settingsVM.updatePrimaryShortcut(.rightOption)
        settingsVM.updateCommandShortcut(.optionSpace)
        #expect(settingsVM.config.primaryShortcut == .rightOption)
        #expect(settingsVM.config.commandShortcut == .optionSpace)
        settingsVM.handleMicrophoneButton()
        settingsVM.handleAccessibilityButton()
        #expect(micCount.count == 1 && axCount.count == 1)
    }
}
