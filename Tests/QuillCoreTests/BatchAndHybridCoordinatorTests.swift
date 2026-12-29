import Foundation
import QuillCore
import Testing

private struct CoordProcStub: TranscriptPostProcessor {
    let cleanupResult: CleanupResult
    let decisionResult: CleanupResult
    var extractedHotwords: [String] = []
    func cleanup(
        rtText: String?,
        batchText: String?,
        config: QuillConfig,
        vocabulary: [String],
        mappings: [VocabularyMapping]
    ) async -> CleanupResult { cleanupResult }
    func selectWithDecision(rtText: String, batchText: String, config: QuillConfig, vocabulary: [String]) async
        -> CleanupResult { decisionResult }
    func extractHotwords(
        from text: String,
        proposedTerms: [String],
        existing: [String],
        config: QuillConfig
    ) async -> [String] { extractedHotwords }
}

private actor ReadyGateRTClient: RealtimeDictationClient {
    private var ready = false
    private var waiters: [CheckedContinuation<Void, Error>] = []

    func start() async throws {}

    func waitUntilReady() async throws {
        if ready { return }
        try await withCheckedThrowingContinuation { waiters.append($0) }
    }

    func markReady() {
        ready = true
        let list = waiters
        waiters.removeAll()
        for waiter in list { waiter.resume() }
    }

    func appendPCM(_ data: Data) async {}
    func commitSegment() async {}
    func finish() async -> RealtimeTranscriptResult { .empty }
    func abort() async {
        let list = waiters
        waiters.removeAll()
        for waiter in list { waiter.resume(throwing: CancellationError()) }
    }
}

@Suite("BatchAndHybridCoordinator")
struct BatchAndHybridCoordinatorTests {
    private static let proc = CoordProcStub(
        cleanupResult: CleanupResult(text: "最终润色稿", outcome: .cleaned, latencyMs: 110),
        decisionResult: CleanupResult(text: "决策稿", outcome: .decisionSelected, latencyMs: 80)
    )

    private static func makeSnapshot(generation: UInt64 = 0) -> TargetIdentitySnapshot {
        TargetIdentitySnapshot(
            capturedGeneration: generation,
            pid: 77,
            windowToken: "win",
            elementToken: "el",
            securityBlocked: false,
            accessibilityTrusted: true,
            postEventAccess: true,
            axObservation: .opaqueUnsupported
        )
    }

    @Test("coordinator runs batchOnly without live preview and hybrid concurrently")
    @MainActor
    func coordinatorBatchAndHybridHappyPaths() async {
        let baseSnap = Self.makeSnapshot()
        let backend = FakeInsertionBackend(snapshot: baseSnap)
        let transport = NoopCoreSpeechTransport()
        let batchCoord = DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { QuillConfig(engineMode: .batchOnly, llmEnabled: true, activationMode: .toggle) },
            snapshotProvider: { baseSnap },
            geometryProvider: { nil },
            engineRegistry: makeBatchRegistry { _ in
                CoreStubBatchClient(result: .usable(text: "批处理原稿", completeness: .complete))
            },
            credentialSources: InMemorySpeechCredentialSources.withDefaultKey(),
            batchTransport: transport,
            postProcessor: Self.proc
        )
        _ = batchCoord.handleShortcutEvent(.modifierPrimaryDown(nowMs: 0))
        _ = batchCoord.handleShortcutEvent(.primaryUp(nowMs: 80, doubleTapEnabled: false))
        #expect(batchCoord.activeEngineMode == .batchOnly && batchCoord.islandVM.phase == .listeningCompact)
        backend.generation = batchCoord.currentGeneration
        backend.snapshot = Self.makeSnapshot(generation: batchCoord.currentGeneration)
        _ = batchCoord.handleShortcutEvent(.modifierPrimaryDown(nowMs: 400))
        let batchOutcome = await batchCoord.finishActiveSession(wavData: Data([1, 2, 3]), pcmByteCount: 8_000)
        #expect(batchOutcome == .pastedHID && batchCoord.lastInsertedText == "最终润色稿")
        #expect(batchCoord.lastLatencyMetrics?.summaryText.contains("Batch+LLM") == true)

        let hybridCoord = DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { QuillConfig(engineMode: .hybrid, llmEnabled: true, activationMode: .toggle) },
            snapshotProvider: { baseSnap },
            geometryProvider: { nil },
            engineRegistry: makeStubSpeechRegistry(
                realtimeFactory: { _ in CoreStubRealtimeClient(result: .usable(text: "RT稿", completeness: .complete)) },
                batchFactory: { _ in CoreStubBatchClient(result: .usable(text: "Batch稿", completeness: .complete)) }
            ),
            credentialSources: InMemorySpeechCredentialSources.withDefaultKey(),
            realtimeTransport: transport,
            batchTransport: transport,
            postProcessor: Self.proc
        )
        _ = hybridCoord.handleShortcutEvent(.modifierPrimaryDown(nowMs: 0))
        _ = hybridCoord.handleShortcutEvent(.primaryUp(nowMs: 80, doubleTapEnabled: false))
        backend.generation = hybridCoord.currentGeneration
        backend.snapshot = Self.makeSnapshot(generation: hybridCoord.currentGeneration)
        _ = hybridCoord.handleShortcutEvent(.modifierPrimaryDown(nowMs: 500))
        let hybridOutcome = await hybridCoord.finishActiveSession(
            tailPCM: Data([1, 2]),
            wavData: Data([3, 4]),
            pcmByteCount: 8_000
        )
        #expect(hybridOutcome == .pastedHID && hybridCoord.lastInsertedText == "最终润色稿")
        #expect(hybridCoord.lastLatencyMetrics?.summaryText.contains("Hybrid+LLM融合") == true)
    }

    @Test("failed realtime handshake leaves hybrid recording stoppable from the menu")
    @MainActor
    func menuBatchFallback() async {
        let snap = Self.makeSnapshot()
        let backend = FakeInsertionBackend(snapshot: snap)
        let transport = NoopCoreSpeechTransport()
        let coordinator = DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { QuillConfig(engineMode: .hybrid, activationMode: .hold) },
            snapshotProvider: { snap },
            geometryProvider: { nil },
            engineRegistry: makeStubSpeechRegistry(
                realtimeFactory: { _ in
                    CoreStubRealtimeClient(
                        result: .failed(makeStubFailure(stage: .handshake, kind: .handshakeTimeout)),
                        startError: TransportError.handshakeTimeout
                    )
                },
                batchFactory: { _ in CoreStubBatchClient(result: .usable(text: "Batch", completeness: .complete)) }
            ),
            credentialSources: InMemorySpeechCredentialSources.withDefaultKey(),
            realtimeTransport: transport,
            batchTransport: transport
        )
        coordinator.handleShortcutEvent(.uiStartTap)
        for _ in 0..<100 where coordinator.islandVM.isConnecting {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(coordinator.islandVM.isBatchFallback)
        #expect(coordinator.islandVM.isLatched && coordinator.islandVM.phase == .listeningCompact)
        backend.generation = coordinator.currentGeneration
        backend.snapshot = Self.makeSnapshot(generation: coordinator.currentGeneration)
        coordinator.handleShortcutEvent(.uiStopTap)
        let outcome = await coordinator.finishActiveSession(wavData: Data([1]), pcmByteCount: 8_000)
        #expect(outcome == .pastedHID && coordinator.lastInsertedText == "Batch")
        coordinator.handleShortcutEvent(.uiStartTap)
        #expect(!coordinator.islandVM.isBatchFallback)
        coordinator.cancelActiveSession()
    }

    @Test("coordinator guards batchOnly missing provider, missing key, and silence")
    @MainActor
    func coordinatorBatchGuards() async {
        let baseSnap = Self.makeSnapshot()
        let backend = FakeInsertionBackend(snapshot: baseSnap)
        let transport = NoopCoreSpeechTransport()
        let noProvider = DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { QuillConfig(engineMode: .batchOnly, activationMode: .toggle) },
            snapshotProvider: { baseSnap },
            geometryProvider: { nil }
        )
        _ = noProvider.handleShortcutEvent(.modifierPrimaryDown(nowMs: 0))
        _ = noProvider.handleShortcutEvent(.primaryUp(nowMs: 50, doubleTapEnabled: false))
        if case .feedback(_, .warning) = noProvider.islandVM.phase {} else {
            Issue.record("Expected unregistered provider warning")
        }

        let noKey = DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { QuillConfig(engineMode: .batchOnly, activationMode: .toggle) },
            snapshotProvider: { baseSnap },
            geometryProvider: { nil },
            engineRegistry: makeStubSpeechRegistry(),
            credentialSources: InMemorySpeechCredentialSources.withDefaultKey(nil),
            batchTransport: transport
        )
        _ = noKey.handleShortcutEvent(.modifierPrimaryDown(nowMs: 0))
        _ = noKey.handleShortcutEvent(.primaryUp(nowMs: 50, doubleTapEnabled: false))
        if case .feedback(_, .warning) = noKey.islandVM.phase {} else {
            Issue.record("Expected missing key warning")
        }

        let silentBatch = DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { QuillConfig(engineMode: .batchOnly, activationMode: .toggle) },
            snapshotProvider: { baseSnap },
            geometryProvider: { nil },
            engineRegistry: makeStubSpeechRegistry(),
            credentialSources: InMemorySpeechCredentialSources.withDefaultKey(),
            batchTransport: transport
        )
        _ = silentBatch.handleShortcutEvent(.modifierPrimaryDown(nowMs: 0))
        _ = silentBatch.handleShortcutEvent(.primaryUp(nowMs: 50, doubleTapEnabled: false))
        let res = await silentBatch.finishActiveSession(wavData: nil, passesSpeechGate: false, pcmByteCount: 0)
        #expect(res == .deniedNoWrite(.cancelled))
    }

    @Test("coordinator guards hybrid silence and missing batch transport")
    @MainActor
    func coordinatorHybridGuards() async {
        let baseSnap = Self.makeSnapshot()
        let backend = FakeInsertionBackend(snapshot: baseSnap)
        let transport = NoopCoreSpeechTransport()
        let silentHybrid = DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { QuillConfig(engineMode: .hybrid, activationMode: .toggle) },
            snapshotProvider: { baseSnap },
            geometryProvider: { nil },
            engineRegistry: makeStubSpeechRegistry(),
            credentialSources: InMemorySpeechCredentialSources.withDefaultKey(),
            realtimeTransport: transport,
            batchTransport: transport
        )
        _ = silentHybrid.handleShortcutEvent(.modifierPrimaryDown(nowMs: 0))
        _ = silentHybrid.handleShortcutEvent(.primaryUp(nowMs: 50, doubleTapEnabled: false))
        let s2 = await silentHybrid.finishActiveSession(wavData: nil, passesSpeechGate: false, pcmByteCount: 0)
        #expect(s2 == .deniedNoWrite(.cancelled))

        let noBatch = DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { QuillConfig(engineMode: .batchOnly, activationMode: .toggle) },
            snapshotProvider: { baseSnap },
            geometryProvider: { nil },
            engineRegistry: makeStubSpeechRegistry(),
            credentialSources: InMemorySpeechCredentialSources.withDefaultKey()
        )
        _ = noBatch.handleShortcutEvent(.modifierPrimaryDown(nowMs: 0))
        let s3 = await noBatch.finishActiveSession(wavData: Data([1, 2]), passesSpeechGate: true, pcmByteCount: 8_000)
        #expect(s3 == .deniedNoWrite(.cancelled))
    }

    @Test("pressing hotkey during refining immediately commits streaming preview and skips network wait")
    @MainActor
    func commitStreamingNowDuringRefining() async {
        let baseSnap = Self.makeSnapshot()
        let backend = FakeInsertionBackend(snapshot: baseSnap)
        let transport = NoopCoreSpeechTransport()
        let coord = DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { QuillConfig(engineMode: .hybrid, llmEnabled: true, activationMode: .toggle) },
            snapshotProvider: { baseSnap },
            geometryProvider: { nil },
            engineRegistry: makeStubSpeechRegistry(
                realtimeFactory: { _ in
                    CoreStubRealtimeClient(result: .usable(text: "慢速RT", completeness: .complete))
                },
                batchFactory: { _ in CoreStubBatchClient(result: .usable(text: "慢速Batch", completeness: .complete)) }
            ),
            credentialSources: InMemorySpeechCredentialSources.withDefaultKey(),
            realtimeTransport: transport,
            batchTransport: transport,
            postProcessor: Self.proc
        )
        _ = coord.handleShortcutEvent(.modifierPrimaryDown(nowMs: 0))
        _ = coord.handleShortcutEvent(.primaryUp(nowMs: 60, doubleTapEnabled: false))
        backend.generation = coord.currentGeneration
        backend.snapshot = Self.makeSnapshot(generation: coord.currentGeneration)
        coord.islandVM.preview = RealtimeTranscriptPreview(confirmed: "“实时文字”", hypothesis: "")
        _ = coord.handleShortcutEvent(.modifierPrimaryDown(nowMs: 300))
        _ = coord.handleShortcutEvent(.primaryUp(nowMs: 360, doubleTapEnabled: false))

        let skipAction = coord.handleShortcutEvent(.modifierPrimaryDown(nowMs: 500))
        #expect(skipAction == .commitStreamingNow(generation: coord.currentGeneration))
        let outcome = await coord.commitStreamingPreviewNow()
        #expect(outcome == .pastedHID && coord.lastInsertedText == "实时文字")
        #expect(coord.lastLatencyMetrics?.summaryText.contains("RT即刻上屏") == true)
        #expect(coord.currentShortcutState == .idle)

        coord.islandVM.preview = RealtimeTranscriptPreview()
        let emptySkip = await coord.commitStreamingPreviewNow()
        #expect(emptySkip == .deniedNoWrite(.cancelled))
    }

    @Test("coordinator feeds saved vocabulary to batch and triggers background hotword extraction")
    @MainActor
    func hotwordFeedbackLoop() async {
        let baseSnap = Self.makeSnapshot()
        let backend = FakeInsertionBackend(snapshot: baseSnap)
        final class Box: @unchecked Sendable {
            var phrases: [String] = []
            var saved: [String] = []
            var status: String = ""
        }
        let box = Box()
        let vocabProvider: @Sendable () -> [String] = { ["Quill"] }
        let coord = DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { QuillConfig(engineMode: .batchOnly, activationMode: .toggle) },
            snapshotProvider: { baseSnap },
            geometryProvider: { nil },
            engineRegistry: makeBatchRegistry { req in
                box.phrases = req.vocabulary
                return CoreStubBatchClient(result: .usable(text: "Larky 接入完成", completeness: .complete))
            },
            credentialSources: InMemorySpeechCredentialSources.withDefaultKey(),
            batchTransport: NoopCoreSpeechTransport(),
            postProcessor: CoordProcStub(
                cleanupResult: CleanupResult(text: "Larky 接入完成", outcome: .cleaned, latencyMs: 10),
                decisionResult: CleanupResult(text: "Larky 接入完成", outcome: .decisionSelected, latencyMs: 10),
                extractedHotwords: ["Larky"]
            ),
            vocabularyProvider: vocabProvider
        )
        coord.onHotwordsExtracted = { terms in box.saved = terms }
        coord.onHotwordStatus = { msg in box.status = msg }
        _ = coord.handleShortcutEvent(.modifierPrimaryDown(nowMs: 0))
        _ = coord.handleShortcutEvent(.primaryUp(nowMs: 50, doubleTapEnabled: false))
        backend.generation = coord.currentGeneration
        backend.snapshot = Self.makeSnapshot(generation: coord.currentGeneration)
        _ = coord.handleShortcutEvent(.modifierPrimaryDown(nowMs: 300))
        _ = await coord.finishActiveSession(wavData: Data([1, 2]), passesSpeechGate: true, pcmByteCount: 8_000)
        #expect(box.phrases == ["Quill"])
        for _ in 0..<20 where box.saved.isEmpty {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(box.saved == ["Larky"])
        #expect(box.status.contains("Larky"))
    }

    @Test("detached hybrid finish runs shadow fast+decision hotword pipeline without double insertion")
    @MainActor
    func shadowHotwordPipelineAfterSkip() async {
        let baseSnap = Self.makeSnapshot()
        let backend = FakeInsertionBackend(snapshot: baseSnap)
        final class Box: @unchecked Sendable { var saved: [String] = [] }
        let box = Box()
        let coord = makeSkipShadowCoordinator(backend: backend, baseSnap: baseSnap)
        coord.onHotwordsExtracted = { box.saved = $0 }
        _ = coord.handleShortcutEvent(.modifierPrimaryDown(nowMs: 0))
        _ = coord.handleShortcutEvent(.primaryUp(nowMs: 50, doubleTapEnabled: false))
        backend.generation = coord.currentGeneration
        backend.snapshot = Self.makeSnapshot(generation: coord.currentGeneration)
        coord.islandVM.preview = RealtimeTranscriptPreview(confirmed: "流式文字", hypothesis: "")
        _ = coord.handleShortcutEvent(.modifierPrimaryDown(nowMs: 250))
        let finishTask = Task { @MainActor in
            await coord.finishActiveSession(wavData: Data([1, 2]), passesSpeechGate: true, pcmByteCount: 8_000)
        }
        try? await Task.sleep(nanoseconds: 10_000_000)
        _ = coord.handleShortcutEvent(.modifierPrimaryDown(nowMs: 320))
        #expect(await coord.commitStreamingPreviewNow() == .pastedHID && coord.lastInsertedText == "流式文字")
        #expect(await finishTask.value == .deniedNoWrite(.cancelled) && coord.lastInsertedText == "流式文字")
        for _ in 0..<25 where box.saved.isEmpty { try? await Task.sleep(nanoseconds: 10_000_000) }
        #expect(box.saved == ["灵动岛", "飞书"])
    }
}

extension BatchAndHybridCoordinatorTests {
    @MainActor
    private func makeSkipShadowCoordinator(
        backend: FakeInsertionBackend,
        baseSnap: TargetIdentitySnapshot
    ) -> DictationSessionCoordinator {
        struct SlowBatchStub: BatchTranscriptionClient {
            func transcribe(wavData: Data) async -> RealtimeTranscriptResult {
                try? await Task.sleep(nanoseconds: 40_000_000)
                return .usable(text: "灵动岛和飞书通知", completeness: .complete)
            }
        }
        let proc = CoordProcStub(
            cleanupResult: CleanupResult(
                text: "灵动岛和飞书通知", outcome: .cleaned, latencyMs: 15, candidateTerms: ["灵动岛", "飞书"]
            ),
            decisionResult: CleanupResult(text: "决策稿", outcome: .decisionSelected, latencyMs: 10),
            extractedHotwords: ["灵动岛", "飞书"]
        )
        let transport = NoopCoreSpeechTransport()
        return DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { QuillConfig(engineMode: .hybrid, activationMode: .toggle) },
            snapshotProvider: { baseSnap },
            geometryProvider: { nil },
            engineRegistry: makeStubSpeechRegistry(
                realtimeFactory: { _ in
                    CoreStubRealtimeClient(result: .usable(text: "流式文字", completeness: .complete))
                },
                batchFactory: { _ in SlowBatchStub() }
            ),
            credentialSources: InMemorySpeechCredentialSources.withDefaultKey(),
            realtimeTransport: transport,
            batchTransport: transport,
            postProcessor: proc
        )
    }

    @Test("onReadyToSpeak waits for realtime handshake readiness and skips cancelled sessions")
    @MainActor
    func readyToSpeakWaitsForSessionReady() async {
        let snap = Self.makeSnapshot()
        final class Holder: @unchecked Sendable {
            private let lock = NSLock()
            var latest = ReadyGateRTClient()
            func next() -> ReadyGateRTClient {
                lock.withLock {
                    let client = ReadyGateRTClient()
                    latest = client
                    return client
                }
            }
            func current() -> ReadyGateRTClient { lock.withLock { latest } }
        }
        let holder = Holder()
        let coord = DictationSessionCoordinator(
            insertionBackend: FakeInsertionBackend(snapshot: snap),
            configProvider: { QuillConfig(engineMode: .rtOnly, activationMode: .toggle) },
            snapshotProvider: { snap },
            geometryProvider: { nil },
            engineRegistry: makeRealtimeRegistry { _ in holder.next() },
            credentialSources: InMemorySpeechCredentialSources.withDefaultKey(),
            realtimeTransport: NoopCoreSpeechTransport()
        )
        var readyCount = 0
        coord.onReadyToSpeak = { readyCount += 1 }
        coord.handleShortcutEvent(.uiStartTap)
        try? await Task.sleep(for: .milliseconds(25))
        #expect(coord.islandVM.isConnecting && !coord.isReadyToSpeak && readyCount == 0)
        await holder.current().markReady()
        for _ in 0..<40 where readyCount == 0 { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(!coord.islandVM.isConnecting && coord.isReadyToSpeak && readyCount == 1)
        coord.cancelActiveSession()
        coord.handleShortcutEvent(.uiStartTap)
        try? await Task.sleep(for: .milliseconds(15))
        coord.cancelActiveSession()
        await holder.current().markReady()
        try? await Task.sleep(for: .milliseconds(25))
        #expect(readyCount == 1)
    }

    @Test("onReadyToSpeak fires for batchOnly and hybrid fallback, never on rtOnly failure or grace window")
    @MainActor
    func readyToSpeakBatchOnlyAndFallbacks() async {
        let snap = Self.makeSnapshot()
        let transport = NoopCoreSpeechTransport()
        let failReg = makeRealtimeRegistry { _ in CoreStubRealtimeClient(startError: TransportError.handshakeTimeout) }
        func makeCoord(
            _ mode: EngineMode,
            _ act: ActivationMode,
            _ reg: SpeechEngineRegistry
        ) -> DictationSessionCoordinator {
            DictationSessionCoordinator(
                insertionBackend: FakeInsertionBackend(snapshot: snap),
                configProvider: { QuillConfig(engineMode: mode, activationMode: act) },
                snapshotProvider: { snap },
                geometryProvider: { nil },
                engineRegistry: reg,
                credentialSources: InMemorySpeechCredentialSources.withDefaultKey(),
                realtimeTransport: transport,
                batchTransport: transport
            )
        }
        var readyCount = 0
        let batchCoord = makeCoord(.batchOnly, .hold, makeStubSpeechRegistry())
        batchCoord.onReadyToSpeak = { readyCount += 1 }
        _ = batchCoord.handleShortcutEvent(.modifierPrimaryDown(nowMs: 0))
        #expect(!batchCoord.isReadyToSpeak && readyCount == 0)
        _ = batchCoord.handleShortcutEvent(.chordGraceTimeout(nowMs: 150))
        #expect(batchCoord.isReadyToSpeak && readyCount == 1)
        batchCoord.cancelActiveSession()

        var rtFailReady = 0
        let rtFail = makeCoord(.rtOnly, .toggle, failReg)
        rtFail.onReadyToSpeak = { rtFailReady += 1 }
        rtFail.handleShortcutEvent(.uiStartTap)
        for _ in 0..<40 where rtFail.islandVM.isConnecting { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(rtFailReady == 0)

        var hybridReady = 0
        let hybrid = makeCoord(.hybrid, .toggle, failReg)
        hybrid.onReadyToSpeak = { hybridReady += 1 }
        hybrid.handleShortcutEvent(.uiStartTap)
        for _ in 0..<40 where hybrid.islandVM.isConnecting { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(hybrid.islandVM.isBatchFallback && hybridReady == 1)
        hybrid.cancelActiveSession()
    }
}
