import Foundation
import QuillCore
import Testing

private final class PostEditCaptureTransport: BatchHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    var callCount = 0
    var responseBody: Data
    var statusCode = 200
    init(responseBody: Data) { self.responseBody = responseBody }
    func post(
        url: URL,
        headers: [String: String],
        body: Data,
        timeoutSeconds: TimeInterval
    ) async throws -> (statusCode: Int, body: Data) {
        lock.withLock { callCount += 1 }
        return (statusCode, responseBody)
    }
}

@Suite("PostInsertEditLearning")
struct PostInsertEditLearningTests {
    @Test("PostInsertAnchor captures prefix/suffix, disambiguates by cursor, and handles edits, clears, and loss")
    func anchorCaptureAndExtraction() throws {
        let single = try #require(PostInsertAnchor.capture(insertedText: "hello world", fieldText: "hello world"))
        #expect(single.prefixAnchor.isEmpty && single.suffixAnchor.isEmpty)
        #expect(single.extractCurrentSpan(from: "hello Quill") == .span("hello Quill"))
        #expect(single.extractCurrentSpan(from: "   \n") == .cleared)

        let doc = "前文测试。我用 TypeBliss 听写。后文结束。"
        let mid = try #require(PostInsertAnchor.capture(insertedText: "我用 TypeBliss 听写。", fieldText: doc))
        #expect(mid.prefixAnchor == "前文测试。" && mid.suffixAnchor == "后文结束。")
        #expect(mid.extractCurrentSpan(from: "前文测试。我用 Typeless 听写。后文结束。") == .span("我用 Typeless 听写。"))
        #expect(mid.extractCurrentSpan(from: "完全重写的内容") == .lost)

        let dup = "A foo B | C foo D"
        let nearSecond = try #require(
            PostInsertAnchor.capture(insertedText: "foo", fieldText: dup, cursorEndUTF16: 15)
        )
        #expect(nearSecond.prefixAnchor.hasSuffix("C ") && nearSecond.suffixAnchor.hasPrefix(" D"))
        #expect(PostInsertAnchor.capture(insertedText: "missing", fieldText: dup) == nil)
        #expect(PostInsertAnchor.capture(insertedText: "", fieldText: dup) == nil)
    }

    @Test("PostInsertEditDiff extracts clean English and Chinese replacements and filters noise or rewrites")
    func editDiffHeuristics() {
        #expect(PostInsertEditDiff.evaluate(original: "你好 Quill", edited: "你好 Quill") == .unchanged)
        #expect(PostInsertEditDiff.evaluate(original: "你好 Quill", edited: "你好，Quill。") == .unchanged)
        #expect(PostInsertEditDiff.evaluate(original: "你好 Quill", edited: "  ") == .abandoned)

        let ascii = PostInsertEditDiff.evaluate(original: "我用 TypeBliss 听写", edited: "我用 Typeless 听写")
        #expect(
            ascii == .edited(
                finalText: "我用 Typeless 听写",
                correction: VocabularyMapping(wrong: "TypeBliss", right: "Typeless")
            )
        )

        let cjkToAscii = PostInsertEditDiff.evaluate(original: "帮我把拉奇接上", edited: "帮我把Larky接上")
        #expect(
            cjkToAscii == .edited(
                finalText: "帮我把Larky接上",
                correction: VocabularyMapping(wrong: "拉奇", right: "Larky")
            )
        )

        let rewritten = PostInsertEditDiff.evaluate(
            original: "今天开会讨论需求",
            edited: "明天下午三点半在会议室讨论新的架构方案和排期细节"
        )
        #expect(rewritten == .edited(finalText: "明天下午三点半在会议室讨论新的架构方案和排期细节", correction: nil))

        let multiClause = PostInsertEditDiff.evaluate(
            original: "第一句错，第二句也错",
            edited: "第一句对，第二句也对"
        )
        #expect(multiClause == .edited(finalText: "第一句对，第二句也对", correction: nil))
    }

    @Test("HotwordVocabulary.applyLearnedCorrection removes wrong term and stores mapping plus right term")
    func vocabularyLearnedCorrectionCleanup() {
        var vocab = HotwordVocabulary(terms: ["TypeBliss", "Quill"])
        let applied = vocab.applyLearnedCorrection(VocabularyMapping(wrong: "TypeBliss", right: "Typeless"))
        let rejected = vocab.applyLearnedCorrection(VocabularyMapping(wrong: "same", right: "SAME"))
        #expect(applied && !rejected)
        #expect(!vocab.terms.contains("TypeBliss") && vocab.terms.contains("Typeless"))
        #expect(vocab.mappings == [VocabularyMapping(wrong: "TypeBliss", right: "Typeless")])
    }

    @Test("MagpieCleanupClient evaluates hotwords and user edit correction in a single /decisions call")
    func magpieSingleCallPostEditDecision() async {
        let json = #"""
        {"answers":[
            {"choice":"keep","confidence":0.95},
            {"choice":"keep","confidence":0.91}
        ]}
        """#
        let transport = PostEditCaptureTransport(responseBody: Data(json.utf8))
        let client = MagpieCleanupClient(transport: transport)
        let cfg = QuillConfig(llmEnabled: true, llmBaseURL: "http://127.0.0.1:3425/v1")
        let correction = VocabularyMapping(wrong: "TypeBliss", right: "Typeless")
        let outcome = await client.evaluatePostEdit(
            PostEditDecisionRequest(
                originalText: "我用 TypeBliss 听写",
                editedText: "我用 Typeless 听写",
                candidates: ["Typeless"],
                correction: correction
            ),
            config: cfg
        )
        #expect(transport.callCount == 1)
        #expect(outcome.keptTerms == ["Typeless"] && outcome.approvedCorrection == correction)

        let lowConf = PostEditCaptureTransport(
            responseBody: Data(#"{"answers":[{"choice":"keep","confidence":0.50}]}"#.utf8)
        )
        let rejected = await MagpieCleanupClient(transport: lowConf).evaluatePostEdit(
            PostEditDecisionRequest(
                originalText: "小灭火器",
                editedText: "小米遥控器",
                candidates: [],
                correction: VocabularyMapping(wrong: "小灭火器", right: "小米遥控器")
            ),
            config: cfg
        )
        #expect(rejected.approvedCorrection == nil && rejected.keptTerms.isEmpty)

        let disabled = await client.evaluatePostEdit(
            PostEditDecisionRequest(originalText: "a", editedText: "b", candidates: ["B"], correction: nil),
            config: QuillConfig(llmEnabled: false)
        )
        #expect(disabled == PostEditDecisionOutcome())
    }

    @Test("DictationSessionCoordinator delays Decision until post-insert edit settles, learns correction, and flushes")
    @MainActor
    func coordinatorDelayedDecisionAndFlush() async {
        let snap = HistoryTestFixtures.makeSnapshot()
        let backend = FakeInsertionBackend(snapshot: snap)
        let proc = HistoryProcStub(
            cleanupResult: CleanupResult(
                text: "我用 TypeBliss 听写",
                outcome: .cleaned,
                latencyMs: 50,
                model: "group/fast",
                candidateTerms: ["TypeBliss"]
            ),
            decisionResult: CleanupResult(text: "", outcome: .skipped, latencyMs: 0),
            hotwords: ["Typeless"]
        )
        let coord = DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { QuillConfig(engineMode: .batchOnly, llmEnabled: true, activationMode: .toggle) },
            snapshotProvider: { snap },
            geometryProvider: { nil },
            batchClientFactory: { _ in
                HistoryBatchStub(result: .usable(text: "我用 TypeBliss 听写", completeness: .complete))
            },
            postProcessor: proc,
            credentialProvider: HistoryCredsStub()
        )
        var pending: (@MainActor (PostInsertObservationResult) -> Void)?
        var flushCalls = 0
        var extracted: [String] = []
        var learned: VocabularyMapping?
        var summary = ""
        coord.postInsertHooks = PostInsertObservationHooks(
            observe: { _, cb in pending = cb },
            flush: { flushCalls += 1 }
        )
        coord.onHotwordsExtracted = { extracted = $0 }
        coord.onVocabularyCorrectionLearned = { learned = $0 }
        coord.onHistoryDecisionUpdated = { _, _, _, text in summary = text }

        _ = coord.handleShortcutEvent(.uiStartTap)
        backend.generation = coord.currentGeneration
        backend.snapshot = HistoryTestFixtures.makeSnapshot(generation: coord.currentGeneration)
        _ = coord.handleShortcutEvent(.uiStopTap)
        let outcome = await coord.finishActiveSession(wavData: Data([1, 2]), pcmByteCount: 8_000)
        #expect(outcome == .pastedHID && pending != nil && extracted.isEmpty && summary == "观察编辑中…")

        let mapping = VocabularyMapping(wrong: "TypeBliss", right: "Typeless")
        pending?(.edited(finalText: "我用 Typeless 听写", correction: mapping))
        for _ in 0..<40 where learned == nil { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(learned == mapping && extracted == ["Typeless"] && summary.contains("TypeBliss → Typeless"))

        _ = coord.handleShortcutEvent(.uiStartTap)
        #expect(flushCalls >= 2)
        coord.cancelActiveSession()
    }

    @Test("DictationSessionCoordinator skips Decision when observed text is abandoned")
    @MainActor
    func coordinatorSkipsDecisionOnAbandonedEdit() async {
        let snap = HistoryTestFixtures.makeSnapshot()
        let backend = FakeInsertionBackend(snapshot: snap)
        let proc = HistoryProcStub(
            cleanupResult: CleanupResult(text: "测试 TypeBliss", outcome: .cleaned, latencyMs: 20),
            decisionResult: CleanupResult(text: "", outcome: .skipped, latencyMs: 0),
            hotwords: ["TypeBliss"]
        )
        let coord = DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { QuillConfig(engineMode: .batchOnly, llmEnabled: true, activationMode: .toggle) },
            snapshotProvider: { snap },
            geometryProvider: { nil },
            batchClientFactory: { _ in
                HistoryBatchStub(result: .usable(text: "测试 TypeBliss", completeness: .complete))
            },
            postProcessor: proc,
            credentialProvider: HistoryCredsStub()
        )
        var hotwordCalled = false
        var latestSummary = ""
        coord.postInsertHooks = PostInsertObservationHooks(
            observe: { _, completion in completion(.abandoned) },
            flush: {}
        )
        coord.onHotwordsExtracted = { _ in hotwordCalled = true }
        coord.onHistoryDecisionUpdated = { _, _, _, summary in latestSummary = summary }

        _ = coord.handleShortcutEvent(.uiStartTap)
        backend.generation = coord.currentGeneration
        backend.snapshot = HistoryTestFixtures.makeSnapshot(generation: coord.currentGeneration)
        _ = coord.handleShortcutEvent(.uiStopTap)
        _ = await coord.finishActiveSession(wavData: Data([1, 2]), pcmByteCount: 8_000)
        try? await Task.sleep(for: .milliseconds(25))
        #expect(!hotwordCalled && latestSummary.contains("已删除"))
    }
}
