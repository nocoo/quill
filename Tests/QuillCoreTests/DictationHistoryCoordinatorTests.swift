import Foundation
import QuillCore
import Testing

@Suite("DictationHistoryCoordinator")
struct DictationHistoryCoordinatorTests {
    @MainActor
    private static func makeHybridCoordinator(
        backend: FakeInsertionBackend,
        baseSnap: TargetIdentitySnapshot
    ) -> DictationSessionCoordinator {
        let proc = HistoryProcStub(
            cleanupResult: CleanupResult(
                text: "使用 Quill 连接 Magpie",
                outcome: .cleaned,
                latencyMs: 85,
                model: "group/fast",
                candidateTerms: ["Quill", "Magpie"]
            ),
            decisionResult: CleanupResult(text: "决策稿", outcome: .decisionSelected, latencyMs: 50),
            hotwords: ["Magpie"]
        )
        let rtStub = HistoryRTStub(result: .usable(text: "使用 quill 连接", completeness: .complete))
        let batchStub = HistoryBatchStub(result: .usable(text: "使用 Quill 连接 Magpie", completeness: .complete))
        let transport = NoopCoreSpeechTransport()
        return DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { QuillConfig(engineMode: .hybrid, llmEnabled: true, activationMode: .toggle) },
            snapshotProvider: { baseSnap },
            geometryProvider: { nil },
            engineRegistry: makeStubSpeechRegistry(
                realtimeFactory: { _ in rtStub },
                batchFactory: { _ in batchStub }
            ),
            credentialSources: InMemorySpeechCredentialSources.withDefaultKey(),
            realtimeTransport: transport,
            batchTransport: transport,
            postProcessor: proc
        )
    }

    @Test("coordinator records hybrid history, updates Decision asynchronously, and pins copy UI on failure")
    @MainActor
    func coordinatorHistoryAndPersistentCopy() async {
        let baseSnap = HistoryTestFixtures.makeSnapshot()
        let backend = FakeInsertionBackend(snapshot: baseSnap)
        let coordinator = Self.makeHybridCoordinator(backend: backend, baseSnap: baseSnap)
        var recorded: [DictationHistoryEntry] = []
        var update: DecisionUpdateRecord?
        coordinator.onHistoryRecorded = { recorded.append($0) }
        coordinator.onHistoryDecisionUpdated = {
            update = DecisionUpdateRecord(entryID: $0, candidates: $1, kept: $2, summary: $3)
        }

        _ = coordinator.handleShortcutEvent(.uiStartTap)
        backend.generation = coordinator.currentGeneration
        backend.snapshot = HistoryTestFixtures.makeSnapshot(
            generation: coordinator.currentGeneration,
            window: nil,
            element: nil
        )
        _ = coordinator.handleShortcutEvent(.uiStopTap)
        let outcome = await coordinator.finishActiveSession(
            tailPCM: Data([1, 2]),
            wavData: Data([3, 4]),
            pcmByteCount: 8_000
        )
        #expect(outcome == .deniedNoWrite(.targetFocusChanged))
        #expect(coordinator.islandVM.isPersistentFeedback)
        if case .feedback(_, let tone) = coordinator.islandVM.phase {
            #expect(tone == .warning)
        } else {
            Issue.record("expected warning feedback phase on insertion failure")
        }
        #expect(coordinator.islandVM.pendingCopyText == "使用 Quill 连接 Magpie")
        #expect(recorded.count == 1 && !recorded[0].insertionSucceeded)
        #expect(recorded[0].realtimeText == "使用 quill 连接")
        #expect(recorded[0].batchText == "使用 Quill 连接 Magpie")
        #expect(recorded[0].llmTrace?.cleanedText == "使用 Quill 连接 Magpie")

        for _ in 0..<40 where update == nil {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(update?.entryID == recorded[0].id && update?.kept == ["Magpie"])
        #expect(update?.summary.contains("Magpie") == true)
    }

    @MainActor
    private static func makeBatchTriggerCoordinator(
        backend: FakeInsertionBackend,
        historyLimitProvider: @escaping @Sendable () -> Int
    ) -> DictationSessionCoordinator {
        let batchStub = HistoryBatchStub(result: .usable(text: "orca，同步最新状态", completeness: .complete))
        let proc = HistoryProcStub(
            cleanupResult: CleanupResult(text: "orca，同步最新状态", outcome: .cleaned, latencyMs: 40, model: "group/fast"),
            decisionResult: CleanupResult(text: "", outcome: .skipped, latencyMs: 0),
            hotwords: []
        )
        return DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: {
                QuillConfig(
                    engineMode: .batchOnly,
                    llmEnabled: true,
                    historyLimit: historyLimitProvider(),
                    triggerWords: [TriggerWordRule(id: "t1", phrase: "orca", executable: "/usr/bin/true")]
                )
            },
            snapshotProvider: { backend.snapshot },
            geometryProvider: { nil },
            engineRegistry: makeBatchRegistry { _ in batchStub },
            credentialSources: InMemorySpeechCredentialSources.withDefaultKey(),
            batchTransport: NoopCoreSpeechTransport(),
            postProcessor: proc,
            triggerCommandExecutor: HistoryTriggerExecStub(
                result: TriggerCommandResult(succeeded: false, exitCode: 1, detail: "boom")
            )
        )
    }

    @Test("coordinator skips incognito and records command and trigger history")
    @MainActor
    func coordinatorPrivacyCommandAndTrigger() async {
        let backend = FakeInsertionBackend(snapshot: HistoryTestFixtures.makeSnapshot())
        final class LimitBox: @unchecked Sendable { var limit = 100 }
        let limitBox = LimitBox()
        let coord = Self.makeBatchTriggerCoordinator(backend: backend) { limitBox.limit }
        var recorded: [DictationHistoryEntry] = []
        coord.onHistoryRecorded = { recorded.append($0) }

        let probe = CommandSelectionProbe(
            snapshot: .verifiedReadOnly(text: "原文段落"),
            capturedSnapshot: backend.snapshot,
            isEditablePasteCandidate: false,
            isExplicitCommand: true
        )
        coord.setPendingCommandProbe(probe)
        _ = coord.handleShortcutEvent(.commandShortcutDown(hasReadableSelection: true, nowMs: 0))
        backend.generation = coord.currentGeneration
        _ = coord.handleShortcutEvent(.uiStopTap)
        let cmdOutcome = await coord.finishActiveSession(wavData: Data([1, 2]), pcmByteCount: 8_000)
        #expect(cmdOutcome == .heldClipboardCommandPreview && coord.islandVM.isPersistentFeedback)
        #expect(recorded.last?.kind == .command && recorded.last?.selectedSourceText == "原文段落")

        _ = coord.handleShortcutEvent(.uiStartTap)
        backend.generation = coord.currentGeneration
        _ = coord.handleShortcutEvent(.uiStopTap)
        _ = await coord.finishActiveSession(wavData: Data([1, 2]), pcmByteCount: 8_000)
        for _ in 0..<30 where recorded.count < 2 {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(recorded.last?.kind == .trigger && coord.islandVM.isPersistentFeedback)

        limitBox.limit = 0
        _ = coord.handleShortcutEvent(.uiStartTap)
        backend.generation = coord.currentGeneration
        _ = coord.handleShortcutEvent(.uiStopTap)
        _ = await coord.finishActiveSession(wavData: Data([1, 2]), pcmByteCount: 8_000)
        #expect(recorded.count == 2)
    }

    @Test("coordinator skips recording when securityBlocked denies write")
    @MainActor
    func coordinatorSkipsSecurityBlockedHistory() async {
        let secureSnap = HistoryTestFixtures.makeSnapshot(securityBlocked: true)
        let backend = FakeInsertionBackend(snapshot: secureSnap)
        let coord = DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { QuillConfig(engineMode: .batchOnly, llmEnabled: false) },
            snapshotProvider: { secureSnap },
            geometryProvider: { nil },
            engineRegistry: makeBatchRegistry { _ in
                HistoryBatchStub(result: .usable(text: "secret", completeness: .complete))
            },
            credentialSources: InMemorySpeechCredentialSources.withDefaultKey(),
            batchTransport: NoopCoreSpeechTransport()
        )
        var recorded: [DictationHistoryEntry] = []
        coord.onHistoryRecorded = { recorded.append($0) }
        _ = coord.handleShortcutEvent(.uiStartTap)
        backend.generation = coord.currentGeneration
        backend.snapshot = HistoryTestFixtures.makeSnapshot(
            generation: coord.currentGeneration,
            securityBlocked: true
        )
        _ = coord.handleShortcutEvent(.uiStopTap)
        let outcome = await coord.finishActiveSession(wavData: Data([1, 2]), pcmByteCount: 8_000)
        #expect(outcome == .deniedNoWrite(.securityBlocked))
        #expect(recorded.isEmpty)
        #expect(coord.islandVM.isPersistentFeedback)
    }

    @Test("TextInsertionEngine denies focus loss and non-editable targets and IslandViewModel dismisses")
    @MainActor
    func focusLossNonEditableAndIslandDismiss() {
        let engine = TextInsertionEngine()
        let captured = HistoryTestFixtures.makeSnapshot(window: "w1", element: "e1")
        let lostWindow = HistoryTestFixtures.makeSnapshot(window: nil, element: "e1")
        let lostElement = HistoryTestFixtures.makeSnapshot(window: "w1", element: nil)
        let nonEditable = HistoryTestFixtures.makeSnapshot(window: "w1", element: "e1", nonEditable: true)
        let opaque = HistoryTestFixtures.makeSnapshot(window: nil, element: nil, nonEditable: false)

        let wAuth = engine.authorizeWrite(captured: captured, live: lostWindow, currentGeneration: 1, mode: .dictation)
        let eAuth = engine.authorizeWrite(captured: captured, live: lostElement, currentGeneration: 1, mode: .dictation)
        let nAuth = engine.authorizeWrite(captured: captured, live: nonEditable, currentGeneration: 1, mode: .dictation)
        let oAuth = engine.authorizeWrite(captured: opaque, live: opaque, currentGeneration: 1, mode: .dictation)
        #expect(wAuth == .denied(.targetFocusChanged))
        #expect(eAuth == .denied(.targetFocusChanged))
        #expect(nAuth == .denied(.unknownTarget))
        #expect(oAuth == .authorizedDictationPasteChannelB)

        let island = IslandViewModel()
        #expect(!island.markPendingTextCopied())
        _ = island.showFeedback(message: "no copy", tone: .info, geometry: nil, copyableText: nil, persistent: true)
        #expect(!island.isPersistentFeedback && !island.markPendingTextCopied())
        let copyToastGen = island.showFeedback(
            message: "fail", tone: .warning, geometry: nil, copyableText: "keep", persistent: true
        )
        #expect(island.isPersistentFeedback && island.pendingCopyText == "keep" && !island.hasCopiedPendingText)
        #expect(island.markPendingTextCopied())
        #expect(island.hasCopiedPendingText && !island.markPendingTextCopied())
        #expect(island.finalizeToastIfCurrent(toastGeneration: copyToastGen))
        #expect(island.phase == .hidden && !island.hasCopiedPendingText && island.pendingCopyText == nil)
        _ = island.showFeedback(
            message: "fail2", tone: .warning, geometry: nil, copyableText: "keep2", persistent: true
        )
        #expect(island.markPendingTextCopied())
        island.dismissFeedback()
        #expect(
            island.phase == .hidden && !island.isPersistentFeedback
                && !island.hasCopiedPendingText && island.pendingCopyText == nil
        )
    }

    @Test("coordinator attaches audio to history including failed cloud ASR and excludes securityBlocked")
    @MainActor
    func coordinatorAudioCaptureAndFailedASR() async {
        let baseSnap = HistoryTestFixtures.makeSnapshot()
        let backend = FakeInsertionBackend(snapshot: baseSnap)
        let failCoord = DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { QuillConfig(engineMode: .batchOnly, llmEnabled: false) },
            snapshotProvider: { baseSnap },
            geometryProvider: { nil },
            engineRegistry: makeBatchRegistry { _ in
                HistoryBatchStub(result: .failed(makeStubFailure(stage: .batch, kind: .requestTimeout)))
            },
            credentialSources: InMemorySpeechCredentialSources.withDefaultKey(),
            batchTransport: NoopCoreSpeechTransport()
        )
        var captured: [(DictationHistoryEntry, Data?)] = []
        failCoord.onHistoryRecordedWithAudio = { captured.append(($0, $1)) }

        let wav = Data(repeating: 0x02, count: 44 + 16_000)
        _ = failCoord.handleShortcutEvent(.uiStartTap)
        backend.generation = failCoord.currentGeneration
        _ = failCoord.handleShortcutEvent(.uiStopTap)
        _ = await failCoord.finishActiveSession(wavData: wav, pcmByteCount: 16_000)

        #expect(captured.count == 1)
        #expect(captured[0].0.finalText.isEmpty && !captured[0].0.insertionSucceeded)
        #expect(captured[0].0.strategyLabel == "云端识别失败")
        #expect(captured[0].1 == wav)

        let secureSnap = HistoryTestFixtures.makeSnapshot(securityBlocked: true)
        let secureBackend = FakeInsertionBackend(snapshot: secureSnap)
        let secureCoord = DictationSessionCoordinator(
            insertionBackend: secureBackend,
            configProvider: { QuillConfig(engineMode: .batchOnly, llmEnabled: false) },
            snapshotProvider: { secureSnap },
            geometryProvider: { nil },
            engineRegistry: makeBatchRegistry { _ in
                HistoryBatchStub(result: .usable(text: "pw", completeness: .complete))
            },
            credentialSources: InMemorySpeechCredentialSources.withDefaultKey(),
            batchTransport: NoopCoreSpeechTransport()
        )
        var secureAudioCalls = 0
        secureCoord.onHistoryRecordedWithAudio = { _, _ in secureAudioCalls += 1 }
        _ = secureCoord.handleShortcutEvent(.uiStartTap)
        secureBackend.generation = secureCoord.currentGeneration
        secureBackend.snapshot = HistoryTestFixtures.makeSnapshot(
            generation: secureCoord.currentGeneration,
            securityBlocked: true
        )
        _ = secureCoord.handleShortcutEvent(.uiStopTap)
        _ = await secureCoord.finishActiveSession(wavData: wav, pcmByteCount: 16_000)
        #expect(secureAudioCalls == 0)
    }
}
