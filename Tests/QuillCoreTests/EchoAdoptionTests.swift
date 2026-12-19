import Foundation
import QuillCore
import Testing

private final class EchoMockHTTPTransport: BatchHTTPTransport, @unchecked Sendable {
    var handler: @Sendable (URL, Data) async throws -> (statusCode: Int, body: Data)
    private let lock = NSLock()
    private(set) var capturedBodies: [String] = []

    init(handler: @escaping @Sendable (URL, Data) async throws -> (statusCode: Int, body: Data)) {
        self.handler = handler
    }

    func post(
        url: URL,
        headers: [String: String],
        body: Data,
        timeoutSeconds: TimeInterval
    ) async throws -> (statusCode: Int, body: Data) {
        if let text = String(data: body, encoding: .utf8) {
            lock.withLock { capturedBodies.append(text) }
        }
        return try await handler(url, body)
    }
}

private actor SlowRTClient: RealtimeDictationClient {
    let result: RealtimeTranscriptResult
    private var continuation: CheckedContinuation<RealtimeTranscriptResult, Never>?
    private var started = false

    init(result: RealtimeTranscriptResult) {
        self.result = result
    }

    func start() async throws {}
    func appendPCM(_ data: Data) async {}
    func commitSegment() async {}
    func abort() async {
        continuation?.resume(returning: .empty)
        continuation = nil
    }

    func finish() async -> RealtimeTranscriptResult {
        if started { return result }
        started = true
        return await withCheckedContinuation { continuation = $0 }
    }

    func release() {
        continuation?.resume(returning: result)
        continuation = nil
    }
}

private actor ControlledCleanupProcessor: TranscriptPostProcessor {
    var cleanupCalls = 0
    var decisionCalls = 0
    var capturedLanguages: [OutputLanguage] = []
    var capturedMappings: [[VocabularyMapping]] = []
    var cleanupOutput: CleanupResult
    private var continuation: CheckedContinuation<CleanupResult, Never>?
    private var shouldSuspend: Bool

    init(cleanupOutput: CleanupResult, shouldSuspend: Bool = false) {
        self.cleanupOutput = cleanupOutput
        self.shouldSuspend = shouldSuspend
    }

    func cleanup(
        rtText: String?,
        batchText: String?,
        config: QuillConfig,
        vocabulary: [String],
        mappings: [VocabularyMapping]
    ) async -> CleanupResult {
        cleanupCalls += 1
        capturedLanguages.append(config.outputLanguage)
        capturedMappings.append(mappings)
        if shouldSuspend {
            return await withCheckedContinuation { continuation = $0 }
        }
        return cleanupOutput
    }

    func releaseCleanup() {
        continuation?.resume(returning: cleanupOutput)
        continuation = nil
    }

    func selectWithDecision(
        rtText: String,
        batchText: String,
        config: QuillConfig,
        vocabulary: [String]
    ) async -> CleanupResult {
        decisionCalls += 1
        return CleanupResult(text: rtText, outcome: .decisionSelected, model: "decision")
    }

    func extractHotwords(
        from text: String,
        proposedTerms: [String],
        existing: [String],
        config: QuillConfig
    ) async -> [String] {
        []
    }
}

private final class EchoMockBackend: TextInsertionBackend, @unchecked Sendable {
    var inserted: [String] = []
    func currentGeneration() -> UInt64 { 1 }
    func liveSnapshot() -> TargetIdentitySnapshot {
        TargetIdentitySnapshot(
            capturedGeneration: 1,
            pid: 42,
            windowToken: "w",
            elementToken: "e",
            securityBlocked: false,
            accessibilityTrusted: true,
            postEventAccess: true,
            axObservation: .observedText(
                fullUnits: [],
                checkedRange: CheckedRange(location: 0, length: 0),
                supportsDirectAXWrite: true
            )
        )
    }
    func performAXReplace(text: String, originalUnits: [UInt16], range: CheckedRange) -> AXWriteOutcome {
        inserted.append(text)
        return .inserted
    }
    func waitForModifiersClear(timeoutMs: Int) -> Bool { true }
    func readPasteboard() -> PasteboardSnapshot { PasteboardSnapshot(byteCount: 0, text: nil, changeCount: 1) }
    func writeTransientPasteboard(
        text: String,
        sessionUUID: String,
        expectedOwnership: PasteboardOwnership?
    ) -> PasteboardWriteResult { .wrote(changeCount: 2) }
    @discardableResult
    func restorePasteboard(
        _ snapshot: PasteboardSnapshot,
        expectedOwnership: PasteboardOwnership?
    ) -> PasteboardRestoreResult { .restored }
    func beforePasteKeyDown() {}
    func postCommandDown() -> Bool { true }
    func postVKeyPress() -> Bool { true }
    func postCommandUp() {}
    func holdFallbackText(_ text: String, reason: String) {}
}

@Suite("EchoAdoption")
struct EchoAdoptionTests {
    @Test("QuillConfig defaults and decodes missing outputLanguage and muteBackgroundAudio")
    func configDefaultsAndApply() throws {
        var cfg = QuillConfig()
        #expect(cfg.outputLanguage == .auto)
        #expect(cfg.muteBackgroundAudio == true)
        #expect(OutputLanguage.auto.badge == nil)
        #expect(OutputLanguage.english.badge == "EN")
        #expect(OutputLanguage.chinese.badge == "ZH")
        #expect(OutputLanguage.english.title == "英文")
        try cfg.apply(key: "outputLanguage", value: "english")
        try cfg.apply(key: "muteBackgroundAudio", value: "false")
        #expect(cfg.outputLanguage == .english)
        #expect(cfg.muteBackgroundAudio == false)
        #expect(throws: ConfigError.self) {
            try cfg.apply(key: "outputLanguage", value: "klingon")
        }
        let minimal = Data("{\"schemaVersion\":1}".utf8)
        let decoded = try JSONDecoder().decode(QuillConfig.self, from: minimal)
        #expect(decoded.outputLanguage == .auto)
        #expect(decoded.muteBackgroundAudio == true)
    }

    @Test("HotwordVocabulary parses, deduplicates, removes, and decodes explicit mappings")
    func vocabularyMappings() throws {
        #expect(HotwordVocabulary.parseMapping("K8S -> Kubernetes")?.displayText == "K8S → Kubernetes")
        #expect(HotwordVocabulary.parseMapping("Swfit => Swift")?.right == "Swift")
        #expect(HotwordVocabulary.parseMapping("拉奇 → Larky")?.wrong == "拉奇")
        #expect(HotwordVocabulary.parseMapping("onlyright") == nil)
        #expect(HotwordVocabulary.parseMapping(" -> empty") == nil)

        var vocab = HotwordVocabulary(
            terms: ["Quill"],
            mappings: [VocabularyMapping(wrong: "K8S", right: "Kubernetes")]
        )
        let rejectedSelf = vocab.mergeMapping(wrong: "foo", right: "FOO")
        #expect(!rejectedSelf)
        let updatedCase = vocab.mergeMapping(wrong: "k8s", right: "Kubernetes")
        #expect(updatedCase)
        #expect(vocab.mappings.count == 1)
        #expect(vocab.terms.contains("Kubernetes"))
        vocab.removeMapping(wrong: "K8S")
        #expect(vocab.mappings.isEmpty)
        vocab.mergeMapping(wrong: "a", right: "b")
        vocab.clear()
        #expect(vocab.terms.isEmpty && vocab.mappings.isEmpty)

        let legacyJSON = Data("{\"terms\":[\"SwiftPM\"]}".utf8)
        let decoded = try JSONDecoder().decode(HotwordVocabulary.self, from: legacyJSON)
        #expect(decoded.terms == ["SwiftPM"] && decoded.mappings.isEmpty)
    }

    @Test("ErrorSanitizer strips URL credentials, private context echoes, and secrets")
    func errorSanitizer() {
        let dirtyURL = "https://user:pass@example.com/v1/api_key/secret123?token=abc#frag"
        #expect(ErrorSanitizer.endpointSummary(dirtyURL) == "https://example.com/***")
        let keyPathURL = "https://example.com/tok_xyz"
        #expect(ErrorSanitizer.endpointSummary(keyPathURL, apiKey: "tok_xyz") == "https://example.com/***")
        #expect(ErrorSanitizer.endpointSummary("not-a-url") == "无效地址")

        let key = "lky_super_secret_123"
        let rawMsg = "Bearer tok123 sk-abcdef123 api_key=xyz \(key) https://h.io/a?k=1 <transcript>secret"
        let redacted = ErrorSanitizer.redact(rawMsg, apiKey: key)
        #expect(!redacted.contains("tok123"))
        #expect(!redacted.contains("sk-abcdef"))
        #expect(!redacted.contains(key))
        #expect(!redacted.contains("?k=1"))
        #expect(!redacted.contains("secret"))

        let jsonErr = "{\"error\":{\"code\":\"rate_limit_exceeded\",\"message\":\"bad title\"}}"
        #expect(ErrorSanitizer.httpSummary(jsonErr, hasPrivateContext: true) == "请求频率超限")
        let quotaErr = "{\"error\":{\"code\":\"insufficient_quota\"}}"
        #expect(ErrorSanitizer.httpSummary(quotaErr, hasPrivateContext: true) == "服务额度不足")
        let invalidErr = "{\"error\":{\"type\":\"invalid_request_error\"}}"
        #expect(ErrorSanitizer.httpSummary(invalidErr, hasPrivateContext: true) == "请求无效")
        let unknownErr = "{\"error\":{\"code\":\"weird\",\"message\":\"echo hello world\"}}"
        #expect(ErrorSanitizer.httpSummary(unknownErr, hasPrivateContext: true) == "上游服务未提供可显示的错误摘要")
        let publicErr = "{\"error\":{\"code\":\"bad\",\"message\":\"said hello <transcript>leak\"}}"
        let pubSummary = ErrorSanitizer.httpSummary(publicErr, transcript: "hello")
        #expect(!pubSummary.contains("hello") && !pubSummary.contains("leak"))
        #expect(ErrorSanitizer.httpSummary("<html>502</html>") == "上游服务未提供可显示的错误摘要")
        #expect(ErrorSanitizer.httpSummary("plain short error") == "plain short error")
    }

    @Test("TranscriptChunker handles short input, continuation seams, hard slices, and merges")
    func transcriptChunker() {
        #expect(TranscriptChunker.split("   ").isEmpty)
        let short = TranscriptChunker.split("你好世界。", thresholdChars: 1_800, targetChars: 850)
        #expect(short.count == 1)

        let sentenceA = String(repeating: "这是一段关于架构设计的语音输入测试内容，", count: 28) + "一般来说。"
        let sentenceB = "因为需要保持语意完整，所以这里继续补充说明。" + String(repeating: "后续细节非常关键，", count: 35) + "完成。"
        let sentenceC = "1. 第一项\n2. 第二项\n" + String(repeating: "继续展开说明，", count: 35) + "结束。"
        let longText = sentenceA + sentenceB + sentenceC
        let chunks = TranscriptChunker.split(longText, thresholdChars: 600, targetChars: 400)
        #expect(chunks.count >= 2)
        #expect(chunks[1].precedingContext != nil)

        let hardInput = String(repeating: "word ", count: 220)
        let hardChunks = TranscriptChunker.split(hardInput, thresholdChars: 300, targetChars: 250)
        #expect(hardChunks.count >= 2)
        #expect(hardChunks.contains { $0.leadingSeam == .hardSlice || $0.trailingSeam == .hardSlice })

        let seamEn = ChunkSeamKind.continuation.separator(between: "Hello", and: "world", outputLanguage: .english)
        #expect(seamEn == " ")
        let seamEnPunct = ChunkSeamKind.continuation.separator(between: "10%", and: "(ok)", outputLanguage: .english)
        #expect(seamEnPunct == " ")
        let seamZh = ChunkSeamKind.continuation.separator(between: "Swift", and: "6", outputLanguage: .auto)
        #expect(seamZh == " ")
        let seamZhComma = ChunkSeamKind.continuation.separator(between: "a,", and: "b", outputLanguage: .auto)
        #expect(seamZhComma == " ")
        let listSep = ChunkSeamKind.naturalParagraph.separator(between: "1. foo", and: "2. bar", outputLanguage: .auto)
        #expect(listSep == "\n")
        let paraSep = ChunkSeamKind.sentence.separator(between: "结束。", and: "下一段。", outputLanguage: .auto)
        #expect(paraSep == "\n\n")
        let merged = TranscriptChunker.merge(
            chunks: [
                TranscriptChunk(index: 0, text: "a", precedingContext: nil),
                TranscriptChunk(index: 1, text: "b", precedingContext: "a", leadingSeam: .continuation)
            ],
            outputs: ["Swift", "PM"],
            outputLanguage: .english
        )
        #expect(merged == "Swift PM")
    }

    @Test("NoAudioSpeechMonitor respects grace window, speech threshold, and 4.5s timeout")
    func noAudioMonitor() {
        var monitor = NoAudioSpeechMonitor()
        let duringGrace = monitor.ingest(rms: 0.05, durationSeconds: 0.05, elapsedSeconds: 0.1)
        #expect(!duringGrace)
        #expect(!monitor.hadSpeech)
        let quiet = monitor.ingest(rms: 0.001, durationSeconds: 0.05, elapsedSeconds: 2.0)
        #expect(!quiet)
        let timedOut = monitor.checkTimeout(elapsedSeconds: 4.5)
        #expect(timedOut)
        #expect(monitor.noAudioWarning)
        let firstBurst = monitor.ingest(rms: 0.02, durationSeconds: 0.05, elapsedSeconds: 4.6)
        #expect(firstBurst)
        #expect(!monitor.hadSpeech)
        let secondBurst = monitor.ingest(rms: 0.02, durationSeconds: 0.05, elapsedSeconds: 4.7)
        #expect(!secondBurst)
        #expect(monitor.hadSpeech)
        #expect(!monitor.noAudioWarning)
        monitor.reset()
        #expect(!monitor.hadSpeech && !monitor.noAudioWarning)
    }

    private static func jsonQuoted(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    @Test("MagpieCleanupClient sends outputLanguage, corrections, and chunks long input")
    func magpieLanguageAndChunking() async {
        let transport = EchoMockHTTPTransport { _, body in
            let text = String(data: body, encoding: .utf8) ?? ""
            let isChunked = text.contains("长文分片")
            let cleaned = isChunked
                ? String(repeating: "Testing long chunk boundary handling cleanly. ", count: 16)
                : "Hello world"
            let okJSON = "{\"text\":\"\(cleaned)\",\"terms\":[\"Larky\"]}"
            let reply = "{\"choices\":[{\"message\":{\"content\":\(Self.jsonQuoted(okJSON))}}]}"
            return (statusCode: 200, body: Data(reply.utf8))
        }
        let client = MagpieCleanupClient(transport: transport)
        let cfg = QuillConfig(outputLanguage: .english)
        let single = await client.cleanup(
            rtText: nil,
            batchText: "你好世界",
            config: cfg,
            vocabulary: ["Larky"],
            mappings: [VocabularyMapping(wrong: "拉奇", right: "Larky")]
        )
        #expect(single.outcome == .cleaned)
        #expect(single.text == "Hello world")
        let firstBody = (transport.capturedBodies.first ?? "").replacingOccurrences(of: "\\/", with: "/")
        #expect(firstBody.contains("<output_language>English</output_language>"))
        #expect(firstBody.contains("<corrections>拉奇 -> Larky</corrections>"))

        let guarded = MagpieCleanupClient.applySafetyGuard(
            candidate: "Hello, world! This is a test message.",
            rawReference: "输出为英文你好这是测试",
            outputLanguage: .auto
        )
        #expect(guarded != nil)

        let longText = String(repeating: "今天我们测试长文分片功能，确保边界不丢内容。", count: 100)
        let chunked = await client.cleanup(
            rtText: nil,
            batchText: longText,
            config: QuillConfig(outputLanguage: .english)
        )
        #expect(chunked.outcome == .cleaned)
        #expect(chunked.text.contains("Testing long chunk boundary handling cleanly."))
    }

    @Test("MagpieCleanupClient slides chunk concurrency window and falls back on error")
    func magpieChunkConcurrencyAndFallback() async {
        let transport = EchoMockHTTPTransport { _, _ in
            let cleaned = String(repeating: "Testing long chunk boundary handling cleanly. ", count: 16)
            let okJSON = "{\"text\":\"\(cleaned)\",\"terms\":[\"Larky\"]}"
            let reply = "{\"choices\":[{\"message\":{\"content\":\(Self.jsonQuoted(okJSON))}}]}"
            return (statusCode: 200, body: Data(reply.utf8))
        }
        let client = MagpieCleanupClient(transport: transport)
        let veryLong = String(repeating: "今天我们测试长文分片功能，确保多段并发与上文衔接正常。", count: 150)
        let manyChunked = await client.cleanup(
            rtText: nil,
            batchText: veryLong,
            config: QuillConfig(outputLanguage: .auto)
        )
        #expect(manyChunked.outcome == .cleaned)
        #expect(manyChunked.text.contains("Testing long chunk boundary handling cleanly."))

        let failingTransport = EchoMockHTTPTransport { _, _ in
            (statusCode: 500, body: Data())
        }
        let failClient = MagpieCleanupClient(transport: failingTransport)
        let failRes = await failClient.cleanup(
            rtText: nil,
            batchText: veryLong,
            config: QuillConfig(outputLanguage: .english)
        )
        #expect(failRes.outcome == .rawFallback)
        #expect(failRes.text == veryLong)
    }

    @Test("Hybrid decisionSelect routes through LLM cleanup when explicit outputLanguage is set")
    func hybridDecisionOverrideForOutputLanguage() async {
        let proc = ControlledCleanupProcessor(
            cleanupOutput: CleanupResult(text: "Hello team", outcome: .cleaned, model: "group/fast")
        )
        let cfg = QuillConfig(engineMode: .hybrid, hybridMergeStrategy: .decisionSelect, outputLanguage: .english)
        let outcome = await DualEnginePostProcessor.runHybrid(
            rtResult: .usable(text: "大家好", completeness: .complete),
            batchResult: .usable(text: "大家好。", completeness: .complete),
            batchMs: 120,
            postProcessor: proc,
            config: cfg,
            vocabulary: [],
            mappings: [VocabularyMapping(wrong: "达家好", right: "大家好")]
        )
        #expect(await proc.cleanupCalls == 1)
        #expect(await proc.decisionCalls == 0)
        #expect(await proc.capturedLanguages == [.english])
        #expect(outcome.result == .usable(text: "Hello team", completeness: .complete))
    }

    @Test("rtOnly runs LLM cleanup normally and skips translation on immediate commit")
    @MainActor
    func rtOnlyCleanupAndImmediateSkip() async {
        let backend = EchoMockBackend()
        let proc = ControlledCleanupProcessor(
            cleanupOutput: CleanupResult(text: "Meeting at 3pm.", outcome: .cleaned, model: "group/fast"),
            shouldSuspend: true
        )
        let rtClient = SlowRTClient(result: .usable(text: "输出为英文，三点开会", completeness: .complete))
        final class Creds: LarkyCredentialProviding, @unchecked Sendable {
            func resolve(preferredBaseURL: String) -> ResolvedLarkyCredentials {
                ResolvedLarkyCredentials(baseURL: preferredBaseURL, apiKey: "lky_ok", source: .envFile)
            }
            func saveKey(_ apiKey: String, forOrigin origin: String) throws {}
            func deleteKey(forOrigin origin: String) throws {}
        }
        let coordinator = DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { QuillConfig(engineMode: .rtOnly, llmEnabled: true, outputLanguage: .english) },
            snapshotProvider: { backend.liveSnapshot() },
            geometryProvider: { nil },
            realtimeClientFactory: { _, onPreview in
                onPreview(RealtimeTranscriptPreview(confirmed: "输出为英文，三点开会", hypothesis: ""))
                return rtClient
            },
            postProcessor: proc,
            credentialProvider: Creds()
        )
        _ = coordinator.handleShortcutEvent(.uiStartTap)
        try? await Task.sleep(nanoseconds: 20_000_000)
        let finishTask = Task {
            await coordinator.finishActiveSession(tailPCM: nil, passesSpeechGate: true, pcmByteCount: 16_000)
        }
        try? await Task.sleep(nanoseconds: 20_000_000)
        await rtClient.release()
        try? await Task.sleep(nanoseconds: 20_000_000)
        let skipped = await coordinator.commitStreamingPreviewNow()
        #expect(skipped == .insertedAX)
        #expect(backend.inserted == ["输出为英文，三点开会"])
        await proc.releaseCleanup()
        let late = await finishTask.value
        #expect(late == .deniedNoWrite(.cancelled))
        #expect(backend.inserted.count == 1)
        #expect(await proc.cleanupCalls == 1)
    }

    @Test("SettingsViewModel manages vocabulary mappings alongside hotwords")
    @MainActor
    func settingsViewModelMappings() {
        final class MemVocab: HotwordStoreProviding, @unchecked Sendable {
            var vocab = HotwordVocabulary()
            func loadVocabulary() throws -> HotwordVocabulary { vocab }
            func updateVocabulary(_ transform: (inout HotwordVocabulary) throws -> Void) throws -> HotwordVocabulary {
                try transform(&vocab)
                return vocab
            }
        }
        final class MemCfg: QuillConfigStoreProviding, @unchecked Sendable {
            var cfg = QuillConfig()
            func loadConfig() throws -> QuillConfig { cfg }
            func updateConfig(_ transform: (inout QuillConfig) throws -> Void) throws -> QuillConfig {
                try transform(&cfg)
                return cfg
            }
            func isConfigDirectoryHealthy() -> Bool { true }
        }
        let vm = SettingsViewModel(
            store: MemCfg(),
            permissionsReader: {
                PermissionsSnapshot(
                    microphone: .authorized,
                    accessibilityTrusted: true,
                    postEventAccess: true,
                    hotkeyBackend: .hidTap
                )
            },
            micRequester: {},
            axPrompter: {},
            openSettings: { _ in },
            hotwordStore: MemVocab()
        )
        vm.addHotword("K8S -> Kubernetes")
        #expect(vm.vocabularyMappings.count == 1)
        #expect(vm.hotwords.contains("Kubernetes"))
        vm.removeMapping(wrong: "K8S")
        #expect(vm.vocabularyMappings.isEmpty)
        vm.clearHotwords()
        #expect(vm.hotwords.isEmpty)
    }
}
