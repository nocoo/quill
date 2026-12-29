import Foundation
@testable import QuillCore
import Testing

@Suite("AuditRegressions")
struct AuditRegressionsTests {
    private actor SpyPostProcessor: TranscriptPostProcessor {
        private(set) var cleanupCalls = 0
        private(set) var decisionCalls = 0
        private(set) var hotwordCalls = 0
        private var cleanupCont: CheckedContinuation<Void, Never>?

        func cleanup(
            rtText: String?,
            batchText: String?,
            config: QuillConfig,
            vocabulary: [String],
            mappings: [VocabularyMapping]
        ) async -> CleanupResult {
            cleanupCalls += 1
            await withCheckedContinuation { cleanupCont = $0 }
            return CleanupResult(text: "Meeting tomorrow.", outcome: .cleaned, model: "group/fast")
        }

        func releaseCleanup() {
            cleanupCont?.resume()
            cleanupCont = nil
        }

        func selectWithDecision(
            rtText: String,
            batchText: String,
            config: QuillConfig,
            vocabulary: [String]
        ) async -> CleanupResult {
            decisionCalls += 1
            return CleanupResult(text: batchText, outcome: .decisionSelected)
        }

        func extractHotwords(
            from text: String,
            proposedTerms: [String],
            existing: [String],
            config: QuillConfig
        ) async -> [String] {
            hotwordCalls += 1
            return ["Larky"]
        }
    }

    private struct InstantCleanupSpy: TranscriptPostProcessor {
        let onCleanup: @Sendable () -> Void
        let onDecision: @Sendable () -> Void

        func cleanup(
            rtText: String?,
            batchText: String?,
            config: QuillConfig,
            vocabulary: [String],
            mappings: [VocabularyMapping]
        ) async -> CleanupResult {
            onCleanup()
            return CleanupResult(text: "Meeting tomorrow.", outcome: .cleaned, model: "group/fast")
        }

        func selectWithDecision(
            rtText: String,
            batchText: String,
            config: QuillConfig,
            vocabulary: [String]
        ) async -> CleanupResult {
            onDecision()
            return CleanupResult(text: batchText, outcome: .decisionSelected)
        }
    }

    @Test("llmEnabled=false emits zero LLM/Decision requests and spoken directive routes decisionSelect")
    func llmGateAndSpokenLanguageDirective() async {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            var cleanup = 0
            var decision = 0
            func incCleanup() { lock.withLock { cleanup += 1 } }
            func incDecision() { lock.withLock { decision += 1 } }
        }
        let counter = Counter()
        let spy = InstantCleanupSpy(
            onCleanup: { counter.incCleanup() },
            onDecision: { counter.incDecision() }
        )
        for strategy in HybridMergeStrategy.allCases {
            let disabledCfg = QuillConfig(engineMode: .hybrid, hybridMergeStrategy: strategy, llmEnabled: false)
            _ = await DualEnginePostProcessor.runHybrid(
                rtResult: .usable(text: "你好", completeness: .complete),
                batchResult: .usable(text: "你好。", completeness: .complete),
                batchMs: 50,
                postProcessor: spy,
                config: disabledCfg
            )
        }
        #expect(counter.cleanup == 0 && counter.decision == 0)

        let autoDecision = QuillConfig(engineMode: .hybrid, hybridMergeStrategy: .decisionSelect, outputLanguage: .auto)
        let routed = await DualEnginePostProcessor.runHybrid(
            rtResult: .usable(text: "输出为英文，明天开会", completeness: .complete),
            batchResult: .usable(text: "输出为英文，明天开会。", completeness: .complete),
            batchMs: 50,
            postProcessor: spy,
            config: autoDecision
        )
        #expect(counter.cleanup == 1 && counter.decision == 0)
        #expect(routed.didAttemptLLM)
    }

    @Test("explicit language directive triggers only on standalone boundary meta-clauses")
    func explicitLanguageDirectiveBoundaryRules() {
        let nonDirectives = [
            "我觉得英文文档不错",
            "翻译成英文，你好",
            "参照 PPT 设计拿过来，包括把东西改成英文，然后用 Three.js 好好做一个。",
            "可能是我们这个要求可以输出为英文，有点误触发。",
            "明天把 PPT 输出为英文。",
            "昨天讨论了，输出为英文，明天继续",
            "输出为英文"
        ]
        for text in nonDirectives {
            #expect(MagpieCleanupClient.detectExplicitLanguageDirective(text) == nil, "should ignore: \(text)")
        }
        #expect(MagpieCleanupClient.detectExplicitLanguageDirective("输出为英文，明天开会") == .english)
        #expect(MagpieCleanupClient.detectExplicitLanguageDirective("明天开会，用英文输出。") == .english)
        #expect(MagpieCleanupClient.detectExplicitLanguageDirective("Meeting at 3pm. Output in English.") == .english)
        #expect(MagpieCleanupClient.detectExplicitLanguageDirective("Output in English: meeting at 3pm") == .english)
        #expect(MagpieCleanupClient.detectExplicitLanguageDirective("Hello world, 用中文输出。") == .chinese)
        #expect(MagpieCleanupClient.detectExplicitLanguageDirective("输出为中文：Please check logs") == .chinese)
    }

    private struct InstantRT: RealtimeDictationClient {
        func start() async throws {}
        func appendPCM(_ data: Data) async {}
        func commitSegment() async {}
        func finish() async -> RealtimeTranscriptResult {
            .usable(text: "接入 Larky 测试", completeness: .complete)
        }
        func abort() async {}
    }

    @Test("Esc during cleanup prevents shadow Decision calls, hotword writes, and cursor insertion")
    @MainActor
    func escapeCancelsShadowHotwordsAndInsertion() async {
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
        let proc = SpyPostProcessor()
        final class HotwordBox: @unchecked Sendable { var terms: [String] = [] }
        let box = HotwordBox()
        let coordinator = DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { QuillConfig(engineMode: .rtOnly, llmEnabled: true, activationMode: .toggle) },
            snapshotProvider: { snap },
            geometryProvider: { nil },
            engineRegistry: makeRealtimeRegistry { _ in InstantRT() },
            credentialSources: InMemorySpeechCredentialSources.withDefaultKey(),
            realtimeTransport: NoopCoreSpeechTransport(),
            postProcessor: proc
        )
        coordinator.onHotwordsExtracted = { box.terms = $0 }
        coordinator.handleShortcutEvent(.uiStartTap)
        backend.generation = coordinator.currentGeneration
        backend.snapshot = snap.withGeneration(backend.generation)
        coordinator.handleShortcutEvent(.uiStopTap)
        let finishTask = Task {
            await coordinator.finishActiveSession(tailPCM: nil, passesSpeechGate: true, pcmByteCount: 16_000)
        }
        for _ in 0..<50 where await proc.cleanupCalls == 0 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        coordinator.cancelActiveSession()
        await proc.releaseCleanup()
        #expect(await finishTask.value == .deniedNoWrite(.cancelled))
        try? await Task.sleep(nanoseconds: 20_000_000)
        #expect(await proc.hotwordCalls == 0)
        #expect(box.terms.isEmpty)
        #expect(coordinator.lastInsertedText == nil)
    }

    @Test("chunk alignment pairs sentences across multi-chunk outputs")
    func chunkAlignmentPairsSentences() {
        let c1 = TranscriptChunk(index: 0, text: "第一句。第二句。", precedingContext: nil)
        let c2 = TranscriptChunk(index: 1, text: "第三句。", precedingContext: nil)
        let paired = MagpieCleanupClient.alignChunkRTCandidates(
            rtText: "RT一。RT二。RT三。",
            batchText: "第一句。第二句。第三句。",
            chunks: [c1, c2]
        )
        #expect(paired == ["RT一。RT二。", "RT三。"])
        let mismatched = MagpieCleanupClient.alignChunkRTCandidates(
            rtText: "只有一句。",
            batchText: "第一句。第二句。",
            chunks: [c1, c2]
        )
        #expect(mismatched == [nil, nil])
    }

    private final class MainActorGenBackend: TextInsertionBackend, @unchecked Sendable {
        var pb = PasteboardSnapshot(
            byteCount: 4,
            text: nil,
            changeCount: 1,
            items: [[PasteboardEntry(typeIdentifier: "public.png", data: Data([1, 2, 3, 4]))]]
        )
        var restoredCount = 0
        func currentGeneration() -> UInt64 { MainActor.assumeIsolated { 1 } }
        func liveSnapshot() -> TargetIdentitySnapshot {
            TargetIdentitySnapshot(
                capturedGeneration: currentGeneration(),
                pid: 55,
                windowToken: "w",
                elementToken: "e",
                securityBlocked: false,
                accessibilityTrusted: true,
                postEventAccess: true,
                axObservation: .opaqueUnsupported
            )
        }
        func performAXReplace(text: String, originalUnits: [UInt16], range: CheckedRange) -> AXWriteOutcome {
            .notInserted
        }
        func waitForModifiersClear(timeoutMs: Int) -> Bool { true }
        func readPasteboard() -> PasteboardSnapshot { pb }
        func writeTransientPasteboard(
            text: String,
            sessionUUID: String,
            expectedOwnership: PasteboardOwnership?
        ) -> PasteboardWriteResult {
            pb = PasteboardSnapshot(byteCount: 0, text: nil, changeCount: 2, sessionUUID: nil, items: [])
            return .failedAfterClear(changeCount: 2)
        }
        @discardableResult
        func restorePasteboard(
            _ snapshot: PasteboardSnapshot,
            expectedOwnership: PasteboardOwnership?
        ) -> PasteboardRestoreResult {
            restoredCount += 1
            pb = snapshot
            return .restored
        }
        func beforePasteKeyDown() {}
        func postCommandDown() -> Bool { true }
        func postVKeyPress() -> Bool { true }
        func postCommandUp() {}
        func holdFallbackText(_ text: String, reason: String) {}
    }

    @Test("round 2 blockers: MainActor insertAsync, clear+fail clipboard restore, probe error code, and alignment")
    @MainActor
    func roundTwoBlockers() async {
        let backend = MainActorGenBackend()
        let savedItems = backend.pb.items
        let engine = TextInsertionEngine()
        let out = await engine.insertAsync(
            text: "Hi",
            captured: backend.liveSnapshot(),
            mode: .dictation,
            backend: backend
        )
        #expect(out == .heldHistoryOversizedClipboard)
        #expect(backend.restoredCount == 1 && backend.pb.items == savedItems)

        let hardChunk = TranscriptChunk(
            index: 0,
            text: "First. Second.",
            precedingContext: nil,
            leadingSeam: nil,
            trailingSeam: .hardSlice
        )
        let alignedHard = MagpieCleanupClient.alignChunkRTCandidates(
            rtText: "First. Second.",
            batchText: "First! Second.",
            chunks: [hardChunk]
        )
        #expect(alignedHard == [nil])
        let engSplit = MagpieCleanupClient.splitAlignmentSentences("Hello world. Next one! End?")
        #expect(engSplit == ["Hello world.", "Next one!", "End?"])
    }
}
