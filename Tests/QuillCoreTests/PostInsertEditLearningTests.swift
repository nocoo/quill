import Foundation
import QuillCore
import Testing

private struct CapturedPostEditCall: Sendable {
    let url: URL
    let headers: [String: String]
    let body: Data
}

private final class PostEditRoutingTransport: BatchHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [CapturedPostEditCall] = []
    private let handler: @Sendable (URL, [String: String], Data) throws -> (Int, Data)

    init(_ handler: @escaping @Sendable (URL, [String: String], Data) throws -> (Int, Data)) {
        self.handler = handler
    }

    var calls: [CapturedPostEditCall] { lock.withLock { recorded } }

    func post(
        url: URL,
        headers: [String: String],
        body: Data,
        timeoutSeconds: TimeInterval
    ) async throws -> (statusCode: Int, body: Data) {
        lock.withLock { recorded.append(CapturedPostEditCall(url: url, headers: headers, body: body)) }
        return try handler(url, headers, body)
    }
}

private struct FakeGoogleCreds: GoogleDecisionCredentialProviding {
    let baseURL: String
    let apiKey: String?
    let source: CredentialSource

    init(
        baseURL: String = "http://127.0.0.1:8899/v1beta",
        apiKey: String? = nil,
        source: CredentialSource = .magpieConfig
    ) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.source = apiKey == nil ? .unset : source
    }

    func resolveGoogleDecision() -> ResolvedDecisionCredentials {
        ResolvedDecisionCredentials(baseURL: baseURL, apiKey: apiKey, source: source)
    }
}

private final class PostEditSpyProcessor: TranscriptPostProcessor, @unchecked Sendable {
    private let lock = NSLock()
    private let cleanupRes: CleanupResult
    private let proposalRes: PostEditProposalResult?
    private let decisionRes: PostEditDecisionOutcome
    private var capturedProposal: PostEditProposalRequest?
    private var capturedDecision: PostEditDecisionRequest?

    init(
        cleanupResult: CleanupResult,
        proposalResult: PostEditProposalResult?,
        decisionResult: PostEditDecisionOutcome
    ) {
        self.cleanupRes = cleanupResult
        self.proposalRes = proposalResult
        self.decisionRes = decisionResult
    }

    var lastProposal: PostEditProposalRequest? { lock.withLock { capturedProposal } }
    var lastDecision: PostEditDecisionRequest? { lock.withLock { capturedDecision } }

    func cleanup(
        rtText: String?,
        batchText: String?,
        config: QuillConfig,
        vocabulary: [String],
        mappings: [VocabularyMapping]
    ) async -> CleanupResult { cleanupRes }

    func selectWithDecision(
        rtText: String,
        batchText: String,
        config: QuillConfig,
        vocabulary: [String]
    ) async -> CleanupResult { CleanupResult(text: "", outcome: .skipped) }

    func proposePostEditCandidates(
        _ request: PostEditProposalRequest,
        config: QuillConfig
    ) async -> PostEditProposalResult? {
        lock.withLock { capturedProposal = request }
        return proposalRes
    }

    func evaluatePostEdit(
        _ request: PostEditDecisionRequest,
        config: QuillConfig
    ) async -> PostEditDecisionOutcome {
        lock.withLock { capturedDecision = request }
        return decisionRes
    }
}

@Suite("PostInsertEditLearning")
struct PostInsertEditLearningTests {
    static func makeWAV(_ pcmBytes: Int = 1_600) -> Data {
        Data(repeating: 0x01, count: 44 + pcmBytes)
    }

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
        let cjk = PostInsertEditDiff.evaluate(original: "帮我把拉奇接上", edited: "帮我把Larky接上")
        #expect(cjk == .edited(finalText: "帮我把Larky接上", correction: VocabularyMapping(wrong: "拉奇", right: "Larky")))
        let rewritten = PostInsertEditDiff.evaluate(
            original: "今天开会讨论需求",
            edited: "明天下午三点半在会议室讨论新的架构方案和排期细节"
        )
        #expect(rewritten == .edited(finalText: "明天下午三点半在会议室讨论新的架构方案和排期细节", correction: nil))
        let multi = PostInsertEditDiff.evaluate(original: "第一句错，第二句也错", edited: "第一句对，第二句也对")
        #expect(multi == .edited(finalText: "第一句对，第二句也对", correction: nil))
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

    @Test("MagpieCleanupClient proposes sanitized whole-word terms and mappings from 4-stage edits")
    func postEditProposalSanitization() async {
        let content = """
        ```json
        {"terms":["小米遥控器","幻觉词","Existing"],\
        "mappings":[{"wrong":"小灭火器","right":"小米遥控器"},\
        {"wrong":"不存在","right":"小米遥控器"},{"wrong":"a。b","right":"c"}]}
        ```
        """
        let chatJSON = try? JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": content]]]])
        let transport = PostEditRoutingTransport { _, _, _ in (200, chatJSON ?? Data()) }
        let client = MagpieCleanupClient(transport: transport)
        let cfg = QuillConfig(llmEnabled: true, llmBaseURL: "http://127.0.0.1:3425/v1", llmModel: "group/fast")
        let req = PostEditProposalRequest(
            rtText: "这个小灭火器好用",
            batchText: "这个小灭火器很好用",
            insertedText: "这个小灭火器很好用",
            editedText: "这个小米遥控器很好用",
            existingVocabulary: ["existing"]
        )
        let proposed = await client.proposePostEditCandidates(req, config: cfg)
        #expect(proposed?.terms == ["小米遥控器"])
        #expect(proposed?.mappings == [VocabularyMapping(wrong: "小灭火器", right: "小米遥控器")])
        let sentBody = String(bytes: transport.calls.first?.body ?? Data(), encoding: .utf8) ?? ""
        #expect(sentBody.contains("reasoning_effort") && sentBody.contains("user_final"))

        let failedClient = MagpieCleanupClient(transport: PostEditRoutingTransport { _, _, _ in (500, Data()) })
        #expect(await failedClient.proposePostEditCandidates(req, config: cfg) == nil)
        #expect(await client.proposePostEditCandidates(req, config: QuillConfig(llmEnabled: false)) == nil)
    }

    @Test("MagpieCleanupClient runs Layout C 3-way buckets on Magpie with 4-stage trace and confidence gates")
    func magpieLayoutCPostEditDecision() async {
        let json = #"""
        {"answers":[
            {"choice":"save_hotword","confidence":0.95},
            {"choice":"generic_word","confidence":0.99},
            {"choice":"asr_misrecognition","confidence":0.91},
            {"choice":"meaning_change","confidence":0.94}
        ]}
        """#
        let transport = PostEditRoutingTransport { _, _, _ in (200, Data(json.utf8)) }
        let client = MagpieCleanupClient(transport: transport)
        let cfg = QuillConfig(llmEnabled: true, llmBaseURL: "http://127.0.0.1:3425/v1", decisionRoute: .magpieProxy)
        let fix = VocabularyMapping(wrong: "TypeBliss", right: "Typeless")
        let change = VocabularyMapping(wrong: "十点", right: "四点")
        let outcome = await client.evaluatePostEdit(
            PostEditDecisionRequest(
                rtText: "明天十点用 TypeBliss",
                batchText: "明天十点用 TypeBliss",
                originalText: "明天十点用 TypeBliss",
                editedText: "明天四点用 Typeless",
                candidates: ["Typeless", "timeout"],
                corrections: [fix, change]
            ),
            config: cfg
        )
        #expect(transport.calls.count == 1 && outcome.backend == .magpie)
        #expect(outcome.keptTerms == ["Typeless"] && outcome.approvedCorrections == [fix])
        #expect(outcome.approvedCorrection == fix)
        let payload = String(bytes: transport.calls[0].body, encoding: .utf8) ?? ""
        #expect(payload.contains("Streaming ASR") && payload.contains("save_hotword"))

        let lowConf = PostEditRoutingTransport { _, _, _ in
            (200, Data(#"{"answers":[{"choice":"asr_misrecognition","confidence":0.50}]}"#.utf8))
        }
        let rejected = await MagpieCleanupClient(transport: lowConf).evaluatePostEdit(
            PostEditDecisionRequest(originalText: "a", editedText: "b", candidates: [], corrections: [fix]),
            config: cfg
        )
        #expect(rejected.approvedCorrections.isEmpty && rejected.keptTerms.isEmpty)
        let disabled = await client.evaluatePostEdit(
            PostEditDecisionRequest(originalText: "a", editedText: "b", candidates: ["B"]),
            config: QuillConfig(llmEnabled: false)
        )
        #expect(disabled == PostEditDecisionOutcome())
    }
}

@Suite("GoogleMultimodalDecision")
struct GoogleMultimodalDecisionTests {
    @Test("MagpieCleanupClient routes audio to Google native /v1beta/decisions and falls back to Magpie")
    func googleNativeMultimodalDecisionAndFallback() async throws {
        let googleJSON = #"""
        {"answers":{
            "term_0":{"type":"choice","choice":"save_hotword","confidence":0.93},
            "edit_0":{"type":"choice","choice":"asr_misrecognition","confidence":0.95}
        }}
        """#
        let creds = FakeGoogleCreds(apiKey: "AIzaSyDirectTestKey123456789")
        let transport = PostEditRoutingTransport { _, _, _ in (200, Data(googleJSON.utf8)) }
        let client = MagpieCleanupClient(transport: transport, googleDecisionCredentials: creds)
        let cfg = QuillConfig(llmEnabled: true, llmBaseURL: "http://127.0.0.1:3425/v1", decisionRoute: .googleNative)
        let fix = VocabularyMapping(wrong: "小灭火器", right: "小米遥控器")
        let req = PostEditDecisionRequest(
            rtText: "小灭火器",
            batchText: "小灭火器",
            originalText: "小灭火器",
            editedText: "小米遥控器",
            candidates: ["小米遥控器"],
            corrections: [fix],
            audioData: PostInsertEditLearningTests.makeWAV()
        )
        let audioOutcome = await client.evaluatePostEdit(req, config: cfg)
        #expect(audioOutcome.backend == .googleAudio && audioOutcome.keptTerms == ["小米遥控器"])
        #expect(audioOutcome.approvedCorrections == [fix])
        let call = try #require(transport.calls.first)
        #expect(call.url.absoluteString == "http://127.0.0.1:8899/v1beta/decisions")
        #expect(call.headers["x-goog-api-key"] == "AIzaSyDirectTestKey123456789")
        let sent = String(bytes: call.body, encoding: .utf8) ?? ""
        #expect(sent.contains("\"mime_type\":\"audio/wav\"") && sent.contains("\"gemini-decision-2\""))

        let textOnly = await client.evaluatePostEdit(
            PostEditDecisionRequest(originalText: "a", editedText: "b", candidates: ["小米遥控器"], corrections: [fix]),
            config: cfg
        )
        #expect(textOnly.backend == .googleText)
    }

    @Test("MagpieCleanupClient falls back to Magpie when Google native errors or route is magpieProxy")
    func googleNativeFallbackAndProxyRoute() async {
        let creds = FakeGoogleCreds(apiKey: "AIzaSyDirectTestKey123456789")
        let magpieJSON = #"""
        {"answers":[
            {"choice":"save_hotword","confidence":0.88},
            {"choice":"asr_misrecognition","confidence":0.90}
        ]}
        """#
        let fallbackTransport = PostEditRoutingTransport { url, _, _ in
            url.port == 8_899 ? (503, Data()) : (200, Data(magpieJSON.utf8))
        }
        let client = MagpieCleanupClient(transport: fallbackTransport, googleDecisionCredentials: creds)
        let fix = VocabularyMapping(wrong: "小灭火器", right: "小米遥控器")
        let req = PostEditDecisionRequest(
            originalText: "小灭火器",
            editedText: "小米遥控器",
            candidates: ["小米遥控器"],
            corrections: [fix],
            audioData: PostInsertEditLearningTests.makeWAV()
        )
        let cfg = QuillConfig(llmEnabled: true, llmBaseURL: "http://127.0.0.1:3425/v1", decisionRoute: .googleNative)
        let out = await client.evaluatePostEdit(req, config: cfg)
        #expect(fallbackTransport.calls.count == 2 && out.backend == .magpie && out.approvedCorrections == [fix])

        let proxyCfg = QuillConfig(llmEnabled: true, llmBaseURL: "http://127.0.0.1:3425/v1", decisionRoute: .magpieProxy)
        let proxyOut = await client.evaluatePostEdit(req, config: proxyCfg)
        #expect(fallbackTransport.calls.count == 3 && proxyOut.backend == .magpie)
    }

    @MainActor
    private static func makeBatchCoordinator(
        text: String,
        processor: any TranscriptPostProcessor
    ) -> (DictationSessionCoordinator, FakeInsertionBackend) {
        let snap = HistoryTestFixtures.makeSnapshot()
        let backend = FakeInsertionBackend(snapshot: snap)
        let coord = DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { QuillConfig(engineMode: .batchOnly, llmEnabled: true, activationMode: .toggle) },
            snapshotProvider: { snap },
            geometryProvider: { nil },
            engineRegistry: makeBatchRegistry { _ in
                HistoryBatchStub(result: .usable(text: text, completeness: .complete))
            },
            credentialSources: InMemorySpeechCredentialSources.withDefaultKey(),
            batchTransport: NoopCoreSpeechTransport(),
            postProcessor: processor
        )
        return (coord, backend)
    }

    @MainActor
    private static func runBatchTurn(
        _ coord: DictationSessionCoordinator,
        backend: FakeInsertionBackend,
        wav: Data
    ) async -> InsertionOutcome {
        _ = coord.handleShortcutEvent(.uiStartTap)
        backend.generation = coord.currentGeneration
        backend.snapshot = HistoryTestFixtures.makeSnapshot(generation: coord.currentGeneration)
        _ = coord.handleShortcutEvent(.uiStopTap)
        return await coord.finishActiveSession(wavData: wav, pcmByteCount: 8_000)
    }

    @Test("DictationSessionCoordinator runs fast proposal on edit and forwards 4-stage trace plus WAV")
    @MainActor
    func coordinatorDelayedDecisionProposalAndAudio() async {
        let mapping = VocabularyMapping(wrong: "小灭火器", right: "小米遥控器")
        let proc = PostEditSpyProcessor(
            cleanupResult: CleanupResult(
                text: "这个小灭火器好用",
                outcome: .cleaned,
                latencyMs: 50,
                model: "group/fast",
                candidateTerms: ["小灭火器"]
            ),
            proposalResult: PostEditProposalResult(terms: ["小米遥控器"], mappings: [mapping]),
            decisionResult: PostEditDecisionOutcome(
                keptTerms: ["小米遥控器"],
                approvedCorrections: [mapping],
                backend: .googleAudio
            )
        )
        let (coord, backend) = Self.makeBatchCoordinator(text: "这个小灭火器好用", processor: proc)
        var pending: (@MainActor (PostInsertObservationResult) -> Void)?
        var flushCalls = 0
        var extracted: [String] = []
        var learned: [VocabularyMapping] = []
        var summary = ""
        coord.postInsertHooks = PostInsertObservationHooks(
            observe: { _, cb in pending = cb },
            flush: { flushCalls += 1 }
        )
        coord.onHotwordsExtracted = { extracted = $0 }
        coord.onVocabularyCorrectionLearned = { learned.append($0) }
        coord.onHistoryDecisionUpdated = { _, _, _, text in summary = text }

        let wav = PostInsertEditLearningTests.makeWAV()
        let outcome = await Self.runBatchTurn(coord, backend: backend, wav: wav)
        #expect(outcome == .pastedHID && pending != nil && extracted.isEmpty && summary == "观察编辑中…")

        pending?(.edited(finalText: "这个小米遥控器好用", correction: VocabularyMapping(wrong: "灭火", right: "米遥控")))
        for _ in 0..<40 where learned.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(learned == [mapping] && extracted == ["小米遥控器"])
        #expect(summary.contains("音频裁决") && summary.contains("小灭火器 → 小米遥控器"))
        #expect(proc.lastProposal?.batchText == "这个小灭火器好用" && proc.lastDecision?.audioData == wav)
        _ = coord.handleShortcutEvent(.uiStartTap)
        #expect(flushCalls >= 2)
        coord.cancelActiveSession()
    }

    @Test("DictationSessionCoordinator handles proposal fallback and abandoned edits")
    @MainActor
    func coordinatorFallbackAndAbandoned() async {
        let fallback = VocabularyMapping(wrong: "TypeBliss", right: "Typeless")
        let proc = PostEditSpyProcessor(
            cleanupResult: CleanupResult(text: "我用 TypeBliss", outcome: .cleaned, latencyMs: 20),
            proposalResult: nil,
            decisionResult: PostEditDecisionOutcome(
                keptTerms: ["Typeless"],
                approvedCorrections: [fallback],
                backend: .googleText
            )
        )
        let (coord, backend) = Self.makeBatchCoordinator(text: "我用 TypeBliss", processor: proc)
        var learned: VocabularyMapping?
        var summary = ""
        coord.postInsertHooks = PostInsertObservationHooks(
            observe: { _, cb in cb(.edited(finalText: "我用 Typeless", correction: fallback)) },
            flush: {}
        )
        coord.onVocabularyCorrectionLearned = { learned = $0 }
        coord.onHistoryDecisionUpdated = { _, _, _, text in summary = text }
        _ = await Self.runBatchTurn(coord, backend: backend, wav: PostInsertEditLearningTests.makeWAV())
        for _ in 0..<40 where learned == nil { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(learned == fallback && summary.contains("Google 裁决"))

        coord.postInsertHooks = PostInsertObservationHooks(observe: { _, cb in cb(.abandoned) }, flush: {})
        _ = await Self.runBatchTurn(coord, backend: backend, wav: PostInsertEditLearningTests.makeWAV())
        try? await Task.sleep(for: .milliseconds(25))
        #expect(summary.contains("已删除"))
    }

    @Test("SettingsViewModel resolves read-only Magpie Google Decision credential status")
    @MainActor
    func settingsViewModelGoogleDecisionStatus() {
        let perms = PermissionsSnapshot(
            microphone: .authorized,
            accessibilityTrusted: true,
            postEventAccess: true,
            hotkeyBackend: .hidTap
        )
        let vm = SettingsViewModel(
            store: InMemoryHistoryStore(),
            permissionsReader: { perms },
            micRequester: {},
            axPrompter: {},
            openSettings: { _ in },
            googleDecisionCredentialProvider: FakeGoogleCreds(apiKey: "AIzaSyMagpieKey1234567890")
        )
        #expect(vm.isGoogleDecisionKeyConfigured && vm.googleDecisionKeyStatus.contains("magpie"))
        let unsetVM = SettingsViewModel(
            store: InMemoryHistoryStore(),
            permissionsReader: { perms },
            micRequester: {},
            axPrompter: {},
            openSettings: { _ in }
        )
        #expect(!unsetVM.isGoogleDecisionKeyConfigured && unsetVM.googleDecisionKeyStatus == "未配置")
    }
}
