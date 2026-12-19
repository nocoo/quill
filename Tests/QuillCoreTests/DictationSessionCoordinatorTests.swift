import Foundation
import QuillCore
import Testing

private final class StubBatchBox: @unchecked Sendable {
    var text: String
    init(_ text: String) { self.text = text }
}

private struct StubBatchClient: BatchTranscriptionClient {
    let box: StubBatchBox
    func transcribe(wavData: Data) async -> RealtimeTranscriptResult {
        .usable(text: box.text, completeness: .complete)
    }
}

private struct StubCredsProvider: LarkyCredentialProviding {
    func resolve(preferredBaseURL: String) -> ResolvedLarkyCredentials {
        ResolvedLarkyCredentials(baseURL: "https://larky.hexly.ai/mai", apiKey: "lky_ok", source: .envFile)
    }
    func saveKey(_ apiKey: String, forOrigin origin: String) throws {}
    func deleteKey(forOrigin origin: String) throws {}
}

@Suite("DictationSessionCoordinator")
struct DictationSessionCoordinatorTests {
    @Test("runs hold lifecycle with spectrum updates and ignores shortcut tap on empty refining")
    @MainActor
    func holdLifecycleAndEmptyRefiningGuard() async {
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
        let coordinator = DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { QuillConfig(engineMode: .batchOnly, llmEnabled: false, activationMode: .hold) },
            snapshotProvider: { snap },
            geometryProvider: { nil },
            batchClientFactory: { _ in StubBatchClient(box: StubBatchBox("Hello Quill")) },
            credentialProvider: StubCredsProvider()
        )

        #expect(coordinator.handleShortcutEvent(.modifierPrimaryDown(nowMs: 0)) ==
            .startLocalBufferOnly(graceWindowMs: 120))
        #expect(coordinator.islandVM.phase == .listeningCompact)
        _ = coordinator.handleShortcutEvent(.chordGraceTimeout(nowMs: 120))
        backend.generation = coordinator.currentGeneration
        backend.snapshot = snap.withGeneration(coordinator.currentGeneration)
        let bands = Array(repeating: Float(0.4), count: 7)
        coordinator.updateSpectrum(AudioSpectrumFrame(bands: bands, level: 0.4, isAudioAlive: true))
        #expect(coordinator.islandVM.spectrum.level == 0.4)

        let finishAction = coordinator.handleShortcutEvent(.primaryUp(nowMs: 800, doubleTapEnabled: true))
        #expect(finishAction == .finishAndTranscribe(isCommand: false, generation: coordinator.currentGeneration))
        #expect(coordinator.handleShortcutEvent(.modifierPrimaryDown(nowMs: 900)) == .none)
        let outcome = await coordinator.finishActiveSession(wavData: Data([1, 2]), pcmByteCount: 8_000)
        #expect(outcome == .pastedHID)
        #expect(coordinator.currentShortcutState == .idle)
        #expect(coordinator.lastInsertedText == "Hello Quill")
    }

    @Test("copy last result keeps the latest transcript after an insertion failure toast expires")
    @MainActor
    func copyAfterFailedInsertion() async {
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
        let textBox = StubBatchBox("First transcript")
        let coordinator = DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { QuillConfig(engineMode: .batchOnly, llmEnabled: false, activationMode: .hold) },
            snapshotProvider: { snap },
            geometryProvider: { nil },
            batchClientFactory: { _ in StubBatchClient(box: textBox) },
            credentialProvider: StubCredsProvider()
        )
        coordinator.handleShortcutEvent(.uiStartTap)
        backend.generation = coordinator.currentGeneration
        backend.snapshot = snap.withGeneration(backend.generation)
        coordinator.handleShortcutEvent(.uiStopTap)
        #expect(await coordinator.finishActiveSession(wavData: Data([1]), pcmByteCount: 8_000) == .pastedHID)
        textBox.text = "Second transcript"
        coordinator.handleShortcutEvent(.uiStartTap)
        backend.generation = coordinator.currentGeneration
        backend.snapshot = snap.withGeneration(backend.generation)
        backend.modifiersCleared = false
        coordinator.handleShortcutEvent(.uiStopTap)
        #expect(
            await coordinator.finishActiveSession(wavData: Data([1]), pcmByteCount: 8_000)
                == .abortedModifiersHeld
        )
        let island = coordinator.islandVM
        #expect(island.finalizeToastIfCurrent(toastGeneration: island.toastGeneration))
        #expect(island.pendingCopyText == nil)
        #expect(coordinator.lastInsertedText == "First transcript")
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

        let n1 = vm.showTransientNotice("正在听写")
        let n2 = vm.showTransientNotice("请先结束")
        vm.clearTransientNoticeIfCurrent(n1)
        #expect(vm.transientNotice == "请先结束")
        vm.clearTransientNoticeIfCurrent(n2)
        #expect(vm.transientNotice == nil)
    }

    @Test("handles command rejection, ui start/stop, and cancel")
    @MainActor
    func manualStartAndCancel() async {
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
            configProvider: { QuillConfig(engineMode: .batchOnly, llmEnabled: false, activationMode: .hold) },
            snapshotProvider: { snap },
            geometryProvider: { nil },
            batchClientFactory: { _ in StubBatchClient(box: StubBatchBox("Test")) },
            credentialProvider: StubCredsProvider()
        )

        #expect(coordinator.handleShortcutEvent(.commandShortcutDown(hasReadableSelection: false, nowMs: 0)) ==
            .rejectCommandBeforeNetwork)
        if case .feedback = coordinator.islandVM.phase {
            #expect(Bool(true))
        } else {
            Issue.record("Expected feedback phase after command rejection")
        }

        coordinator.handleShortcutEvent(.uiStartTap)
        #expect(coordinator.islandVM.isLatched)
        #expect(coordinator.currentShortcutState == .latchedListening)
        if case .finishAndTranscribe = coordinator.handleShortcutEvent(.uiStopTap) {
            #expect(Bool(true))
        } else {
            Issue.record("Expected uiStopTap to finish latched session")
        }
        coordinator.cancelActiveSession()
        coordinator.handleShortcutEvent(.uiStartTap)
        #expect(coordinator.currentShortcutState == .latchedListening)
        coordinator.cancelActiveSession()
        coordinator.restoreOwnedPasteboardOnTerminate()
        #expect(coordinator.islandVM.phase == .committed)
        #expect(await coordinator.finishActiveSession(wavData: Data([1]), pcmByteCount: 8_000)
            == .deniedNoWrite(.cancelled))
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
