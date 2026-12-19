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
        #expect(MagpieCleanupClient.detectExplicitLanguageDirective("我觉得英文文档不错") == nil)
        #expect(MagpieCleanupClient.detectExplicitLanguageDirective("翻译成英文，你好") == .english)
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

    private struct Creds: LarkyCredentialProviding {
        func resolve(preferredBaseURL: String) -> ResolvedLarkyCredentials {
            ResolvedLarkyCredentials(baseURL: preferredBaseURL, apiKey: "lky_ok", source: .envFile)
        }
        func saveKey(_ apiKey: String, forOrigin origin: String) throws {}
        func deleteKey(forOrigin origin: String) throws {}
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
            realtimeClientFactory: { _, _ in InstantRT() },
            postProcessor: proc,
            credentialProvider: Creds()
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

    @Test("send failure settles commit failed and poisons warm pool while chunk alignment pairs sentences")
    func sendFailureAndChunkAlignment() async throws {
        let failingWS = ScriptedRealtimeSession(incoming: ["{\"type\":\"session.updated\"}"])
        let transport = ScriptedRealtimeTransport()
        transport.session = failingWS
        let cfg = MaiRealtimeConfig(baseURL: "https://larky.hexly.ai/mai", apiKey: "lky_fail", drainMaxMs: 200)
        let pool = LarkyWarmConnectionPool(transport: transport, isTestMode: false, idleTTLSeconds: 5.0)
        await pool.prewarm(config: cfg)
        try? await Task.sleep(nanoseconds: 30_000_000)

        let client = MaiRealtimeStreamClient(config: cfg, transport: transport, warmPool: pool)
        try await client.start()
        failingWS.sendError = TransportError.connectionClosed("broken")
        await client.appendPCM(Data(repeating: 7, count: 640))
        let res = await client.finish()
        if case .failed = res { #expect(Bool(true)) } else {
            Issue.record("Expected failed result after send error, got \(res)")
        }
        #expect(!(await pool.hasReadySlot))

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

        var ledger = RealtimeCommitLedger()
        ledger.recordAppended(byteCount: 640)
        let ticket = ledger.registerCommit()
        ledger.markCommitSendFailed(ticketID: ticket.id, code: "sendFailed")
        #expect(ledger.isDrainSettled && !ledger.isCompleteSuccess)
    }
}
