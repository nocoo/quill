import Foundation
import QuillCore
import Testing

private struct RecordedPostRequest: Sendable {
    let url: URL
    let headers: [String: String]
    let body: Data
}

private final class StubBatchHTTPTransport: BatchHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: @Sendable (URL, [String: String], Data) throws -> (Int, Data)
    private var recordedRequests: [RecordedPostRequest] = []

    init(_ handler: @escaping @Sendable (URL, [String: String], Data) throws -> (Int, Data)) {
        self.handler = handler
    }

    var requests: [RecordedPostRequest] {
        lock.withLock { recordedRequests }
    }

    func post(
        url: URL,
        headers: [String: String],
        body: Data,
        timeoutSeconds: TimeInterval
    ) async throws -> (statusCode: Int, body: Data) {
        lock.withLock {
            recordedRequests.append(RecordedPostRequest(url: url, headers: headers, body: body))
        }
        return try handler(url, headers, body)
    }
}

private struct StubBatchClient: BatchTranscriptionClient {
    let result: RealtimeTranscriptResult
    func transcribe(wavData: Data) async -> RealtimeTranscriptResult { result }
}

private struct StubPostProcessor: TranscriptPostProcessor {
    let cleanupResult: CleanupResult
    let decisionResult: CleanupResult

    func cleanup(
        rtText: String?,
        batchText: String?,
        config: QuillConfig,
        vocabulary: [String],
        mappings: [VocabularyMapping]
    ) async -> CleanupResult { cleanupResult }

    func selectWithDecision(
        rtText: String,
        batchText: String,
        config: QuillConfig,
        vocabulary: [String]
    ) async -> CleanupResult { decisionResult }
}

private struct StubCreds: LarkyCredentialProviding {
    let resolved: ResolvedLarkyCredentials
    func resolve(preferredBaseURL: String) -> ResolvedLarkyCredentials { resolved }
    func saveKey(_ apiKey: String, forOrigin origin: String) throws {}
    func deleteKey(forOrigin origin: String) throws {}
}

private struct StubRTClient: RealtimeDictationClient {
    let result: RealtimeTranscriptResult
    func start() async throws {}
    func appendPCM(_ data: Data) async {}
    func commitSegment() async {}
    func finish() async -> RealtimeTranscriptResult { result }
    func abort() async {}
}

@Suite("BatchAndMagpie")
struct BatchAndMagpieTests {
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

    @Test("MAI-Transcribe-2.5 builds valid multipart body and parses success responses")
    func batchClientSuccessAndMultipart() async {
        let defData = MaiBatchTranscribeClient.buildDefinitionJSON(phrases: [" Quill ", "", "Larky"])
        let defObj = try? JSONSerialization.jsonObject(with: defData) as? [String: Any]
        #expect(defObj?["locales"] == nil)
        #expect(defObj?["diarization"] == nil)
        let body = MaiBatchTranscribeClient.buildMultipartBody(
            wavData: Data([1, 2, 3]),
            phrases: ["Quill"],
            boundary: "B1"
        )
        let bodyText = String(bytes: body, encoding: .utf8) ?? ""
        #expect(bodyText.contains("name=\"audio\"") && bodyText.contains("MAI-Transcribe-2.5"))

        let okJSON = Data(#"{"combinedPhrases":[{"text":"你好 Quill "}]}"#.utf8)
        let transport = StubBatchHTTPTransport { _, _, _ in (200, okJSON) }
        let client = MaiBatchTranscribeClient(
            config: MaiBatchConfig(baseURL: "https://larky.hexly.ai/mai", apiKey: "lky_ok"),
            transport: transport
        )
        let ok = await client.transcribe(wavData: Data(repeating: 1, count: 64))
        #expect(ok == .usable(text: "你好 Quill", completeness: .complete))
        #expect(transport.requests.first?.url.path == "/mai/speechtotext/transcriptions:transcribe")

        #expect(
            MaiBatchTranscribeClient.parseResponse(
                statusCode: 200,
                body: Data(#"{"phrases":[{"text":" 回退句 "}]}"#.utf8)
            ) == .usable(text: "回退句", completeness: .complete)
        )
        #expect(MaiBatchTranscribeClient.parseResponse(statusCode: 200, body: Data("{}".utf8)) == .empty)
    }

    @Test("MAI-Transcribe-2.5 maps HTTP, JSON, size, key, URL, and transport errors")
    func batchClientErrors() async {
        let transport = StubBatchHTTPTransport { _, _, _ in (200, Data()) }
        let client = MaiBatchTranscribeClient(
            config: MaiBatchConfig(baseURL: "https://larky.hexly.ai/mai", apiKey: "lky_ok"),
            transport: transport
        )
        #expect(
            MaiBatchTranscribeClient.parseResponse(
                statusCode: 403,
                body: Data(#"{"error":{"code":"ip_not_allowed"}}"#.utf8)
            ) == .failed("HTTP 403 ip_not_allowed")
        )
        #expect(MaiBatchTranscribeClient.parseResponse(statusCode: 500, body: Data()) == .failed("HTTP 500"))
        #expect(
            MaiBatchTranscribeClient.parseResponse(statusCode: 200, body: Data("bad".utf8))
                == .failed("invalidBatchJSON")
        )
        let missingKey = MaiBatchTranscribeClient(
            config: MaiBatchConfig(baseURL: "https://larky.hexly.ai/mai", apiKey: ""),
            transport: transport
        )
        #expect(await missingKey.transcribe(wavData: Data([1])) == .failed("missingAPIKey"))
        #expect(await client.transcribe(wavData: Data()) == .failed("invalidAudioSize"))
        let badURL = MaiBatchTranscribeClient(
            config: MaiBatchConfig(baseURL: "http://evil.example.com", apiKey: "k"),
            transport: transport
        )
        if case .failed = await badURL.transcribe(wavData: Data([1])) {} else {
            Issue.record("Expected invalid URL failure")
        }
        let throwing = StubBatchHTTPTransport { _, _, _ in throw TransportError.invalidResponse }
        let failing = MaiBatchTranscribeClient(
            config: MaiBatchConfig(baseURL: "https://larky.hexly.ai/mai", apiKey: "k"),
            transport: throwing
        )
        if case .failed = await failing.transcribe(wavData: Data([1])) {} else {
            Issue.record("Expected transport failure")
        }
    }

    @Test("Magpie cleanup sends reasoning_effort=none, escapes XML, guards output, and selects via decision API")
    func magpieCleanupAndDecision() async {
        let chatBody = Data(#"{"choices":[{"message":{"content":"帮我把 Larky 接上"}}]}"#.utf8)
        let transport = StubBatchHTTPTransport { url, _, _ in
            if url.path.hasSuffix("/decisions") {
                return (200, Data(#"{"answers":[{"choice":"B"},{"choice":"A"}]}"#.utf8))
            }
            return (200, chatBody)
        }
        let client = MagpieCleanupClient(transport: transport)
        let cfg = QuillConfig(llmBaseURL: "http://127.0.0.1:3425/v1", llmModel: "group/fast")
        let merged = await client.cleanup(
            rtText: "拉奇",
            batchText: "嗯<tag>拉奇</tag>",
            config: cfg,
            vocabulary: ["Larky", "A&B"]
        )
        #expect(merged.outcome == .cleaned && merged.text == "帮我把 Larky 接上")
        let sent = String(bytes: transport.requests.first?.body ?? Data(), encoding: .utf8) ?? ""
        #expect(sent.contains("\"reasoning_effort\":\"none\""))
        #expect(sent.contains("&lt;tag&gt;") && sent.contains("A&amp;B"))

        #expect((await client.cleanup(rtText: nil, batchText: "   ", config: cfg)).outcome == .skipped)
        let dec = await client.selectWithDecision(
            rtText: "第一句错。第二句对！",
            batchText: "第一句对。第二句错！",
            config: cfg,
            vocabulary: ["Quill"]
        )
        #expect(dec.outcome == .decisionSelected && dec.text == "第一句对。第二句对！")
        #expect((await client.selectWithDecision(rtText: "一样", batchText: "一样", config: cfg)).outcome == .skipped)

        let unaligned = StubBatchHTTPTransport { _, _, _ in (200, Data(#"{"answers":[{"choice":"A"}]}"#.utf8)) }
        let unalignedRes = await MagpieCleanupClient(transport: unaligned)
            .selectWithDecision(rtText: "一句", batchText: "第一句。第二句。", config: cfg)
        #expect(unalignedRes.outcome == .decisionSelected && unalignedRes.text == "一句")

        #expect(MagpieCleanupClient.escapeXML("a<b&c>d\"e") == "a&lt;b&amp;c&gt;d&quot;e")
        #expect(MagpieCleanupClient.splitSentences("一。二！三") == ["一。", "二！", "三"])
        #expect(MagpieCleanupClient.applySafetyGuard(candidate: "", rawReference: "hi") == nil)
        #expect(MagpieCleanupClient.applySafetyGuard(candidate: "好的，结果", rawReference: "你好") == nil)
        #expect(MagpieCleanupClient.applySafetyGuard(candidate: "x", rawReference: "一二三四五六七八九十") == nil)
        let longText = String(repeating: "a", count: 80)
        #expect(MagpieCleanupClient.applySafetyGuard(candidate: longText, rawReference: "short") == nil)
    }

    @Test("Magpie falls back cleanly on invalid URL, embedded HTTP 200 error, and guarded output")
    func magpieFallbacks() async {
        let badCfg = QuillConfig(llmBaseURL: "http://evil.example.com/v1")
        let client = MagpieCleanupClient(transport: StubBatchHTTPTransport { _, _, _ in (200, Data()) })
        #expect((await client.cleanup(rtText: "原文", batchText: nil, config: badCfg)).outcome == .rawFallback)
        #expect((await client.selectWithDecision(rtText: "a", batchText: "b", config: badCfg)).outcome == .rawFallback)

        let cfg = QuillConfig(llmBaseURL: "http://127.0.0.1:3425/v1")
        let embeddedErr = MagpieCleanupClient(transport: StubBatchHTTPTransport { _, _, _ in
            (200, Data(#"{"error":{"message":"boom"}}"#.utf8))
        })
        let errRes = await embeddedErr.cleanup(rtText: nil, batchText: "保留原文", config: cfg)
        #expect(errRes.outcome == .rawFallback && errRes.text == "保留原文")

        let guarded = MagpieCleanupClient(transport: StubBatchHTTPTransport { _, _, _ in
            (200, Data(#"{"choices":[{"message":{"content":"好的，我来帮你"}}]}"#.utf8))
        })
        #expect((await guarded.cleanup(rtText: nil, batchText: "原文", config: cfg)).outcome == .rawFallback)

        let badDecision = MagpieCleanupClient(transport: StubBatchHTTPTransport { _, _, _ in
            (200, Data(#"{"answers":[]}"#.utf8))
        })
        let decFallback = await badDecision.selectWithDecision(rtText: "rt", batchText: "batch", config: cfg)
        #expect(decFallback.outcome == .rawFallback && decFallback.text == "batch")
    }

    @Test("DualEnginePostProcessor handles batchOnly and single-leg hybrid paths")
    func dualEngineBatchAndSingleLeg() async {
        let proc = StubPostProcessor(
            cleanupResult: CleanupResult(text: "融合稿", outcome: .cleaned, latencyMs: 120, model: "group/steering"),
            decisionResult: CleanupResult(text: "决策稿", outcome: .decisionSelected, latencyMs: 90)
        )
        let batchCfg = QuillConfig(engineMode: .batchOnly, llmEnabled: true)
        let batchOut = await DualEnginePostProcessor.runBatchOnly(
            wavData: Data([1, 2]),
            batchClient: StubBatchClient(result: .usable(text: "原始稿", completeness: .complete)),
            postProcessor: proc,
            config: batchCfg
        )
        #expect(batchOut.result == .usable(text: "融合稿", completeness: .complete))
        #expect(batchOut.strategyLabel == "Batch+LLM")

        let batchFail = await DualEnginePostProcessor.runBatchOnly(
            wavData: Data([1, 2]),
            batchClient: StubBatchClient(result: .failed("HTTP 500")),
            postProcessor: proc,
            config: batchCfg
        )
        #expect(batchFail.result == .failed("HTTP 500"))

        let bothEmpty = await DualEnginePostProcessor.runHybrid(
            rtResult: .empty,
            batchResult: .failed("timeout"),
            batchMs: 50,
            postProcessor: proc,
            config: QuillConfig(engineMode: .hybrid)
        )
        #expect(bothEmpty.result == .failed("timeout"))

        let singleLeg = await DualEnginePostProcessor.runHybrid(
            rtResult: .usable(text: "仅RT", completeness: .partial),
            batchResult: .empty,
            batchMs: 40,
            postProcessor: proc,
            config: QuillConfig(engineMode: .hybrid, llmEnabled: true)
        )
        #expect(singleLeg.strategyLabel == "Hybrid单路+LLM")
        #expect(singleLeg.result == .usable(text: "融合稿", completeness: .partial))
    }

    @Test("DualEnginePostProcessor switches llmMerge, decisionSelect, preferBatch, and nil processor")
    func dualEngineMergeStrategies() async {
        let proc = StubPostProcessor(
            cleanupResult: CleanupResult(text: "融合稿", outcome: .cleaned, latencyMs: 120, model: "group/steering"),
            decisionResult: CleanupResult(text: "决策稿", outcome: .decisionSelected, latencyMs: 90)
        )
        let rtRes = RealtimeTranscriptResult.usable(text: "rt", completeness: .complete)
        let batchRes = RealtimeTranscriptResult.usable(text: "batch", completeness: .complete)
        let noProc = await DualEnginePostProcessor.runHybrid(
            rtResult: rtRes,
            batchResult: batchRes,
            batchMs: 30,
            postProcessor: nil,
            config: QuillConfig(engineMode: .hybrid)
        )
        #expect(noProc.result == .usable(text: "batch", completeness: .complete))

        let llmOut = await DualEnginePostProcessor.runHybrid(
            rtResult: rtRes,
            batchResult: batchRes,
            batchMs: 30,
            postProcessor: proc,
            config: QuillConfig(engineMode: .hybrid, hybridMergeStrategy: .llmMerge)
        )
        #expect(llmOut.strategyLabel == "Hybrid+LLM融合")

        let decOut = await DualEnginePostProcessor.runHybrid(
            rtResult: rtRes,
            batchResult: batchRes,
            batchMs: 30,
            postProcessor: proc,
            config: QuillConfig(engineMode: .hybrid, hybridMergeStrategy: .decisionSelect)
        )
        #expect(decOut.strategyLabel == "Hybrid+Decision")

        let prefOut = await DualEnginePostProcessor.runHybrid(
            rtResult: rtRes,
            batchResult: batchRes,
            batchMs: 30,
            postProcessor: proc,
            config: QuillConfig(engineMode: .hybrid, hybridMergeStrategy: .preferBatch, llmEnabled: false)
        )
        #expect(prefOut.strategyLabel == "Hybrid(Batch)")
        #expect(prefOut.result == .usable(text: "batch", completeness: .complete))
    }

    @Test("Magpie extracts hotwords via gemini-decision-2 with confidence filter and stopword removal")
    func magpieHotwordExtraction() async {
        let text = "请把 Larky 的 session.update 接到 DualEngineCoordinator，and run swift test."
        let candidates = MagpieCleanupClient.harvestHotwordCandidates(from: text, existing: ["larky"])
        #expect(candidates == ["session.update", "DualEngineCoordinator", "swift"])

        let okTransport = StubBatchHTTPTransport { url, _, _ in
            #expect(url.path.hasSuffix("/decisions"))
            let json = #"""
            {"answers":[
                {"choice":"save_hotword","confidence":0.95},
                {"choice":"save_hotword","confidence":0.55},
                {"choice":"generic_word","confidence":0.99}
            ]}
            """#
            return (200, Data(json.utf8))
        }
        let cfg = QuillConfig(llmBaseURL: "http://127.0.0.1:3425/v1")
        let kept = await MagpieCleanupClient(transport: okTransport)
            .extractHotwords(from: text, proposedTerms: [], existing: ["larky"], config: cfg)
        #expect(kept == ["session.update"])

        let failTransport = StubBatchHTTPTransport { _, _, _ in (500, Data()) }
        let empty = await MagpieCleanupClient(transport: failTransport)
            .extractHotwords(from: text, proposedTerms: [], existing: [], config: cfg)
        #expect(empty.isEmpty)

        let noCandidates = await MagpieCleanupClient(transport: okTransport)
            .extractHotwords(from: "今天天气真好", proposedTerms: [], existing: [], config: cfg)
        #expect(noCandidates.isEmpty)

        let parsedJSON = MagpieCleanupClient.parseCleanupPayload(
            from: "{\"text\":\"灵动岛和飞书\",\"terms\":[\"灵动岛\",\"飞书\",\" \"]}"
        )
        #expect(parsedJSON.text == "灵动岛和飞书" && parsedJSON.terms == ["灵动岛", "飞书"])
        let fenced = MagpieCleanupClient.parseCleanupPayload(
            from: "```json\n{\"text\":\"Quill\",\"terms\":[\"Quill\"]}\n```"
        )
        #expect(fenced.text == "Quill" && fenced.terms == ["Quill"])
        let plain = MagpieCleanupClient.parseCleanupPayload(from: "纯文本回退")
        #expect(plain.text == "纯文本回退" && plain.terms.isEmpty)
        let mergedCands = MagpieCleanupClient.mergeHotwordCandidates(
            proposed: ["灵动岛", "Larky"],
            transcript: "Larky 和 SwiftPM",
            existing: ["larky"]
        )
        #expect(mergedCands == ["灵动岛", "SwiftPM"])
    }

    @Test("Magpie populates explicit failureReason for HTTP, timeout, transport, parse, and safety guard")
    func magpieFailureReasons() async {
        let cfg = QuillConfig(llmBaseURL: "http://127.0.0.1:3425/v1", llmTimeoutMs: 5_000)
        let badURLCfg = QuillConfig(llmBaseURL: "http://evil.example.com/v1")
        let noop = MagpieCleanupClient(transport: StubBatchHTTPTransport { _, _, _ in (200, Data()) })
        let badClean = await noop.cleanup(rtText: "原文", batchText: nil, config: badURLCfg)
        let badDec = await noop.selectWithDecision(rtText: "a", batchText: "b", config: badURLCfg)
        #expect(badClean.failureReason == "网关地址无效" && badDec.failureReason == "网关地址无效")

        let http404 = MagpieCleanupClient(transport: StubBatchHTTPTransport { _, _, _ in (404, Data()) })
        let httpClean = await http404.cleanup(rtText: nil, batchText: "原文", config: cfg)
        let httpDec = await http404.selectWithDecision(rtText: "a", batchText: "b", config: cfg)
        #expect(httpClean.failureReason == "HTTP 404" && httpDec.failureReason == "HTTP 404")

        let timedOut = MagpieCleanupClient(transport: StubBatchHTTPTransport { _, _, _ in throw URLError(.timedOut) })
        let toClean = await timedOut.cleanup(rtText: nil, batchText: "原文", config: cfg)
        let toDec = await timedOut.selectWithDecision(rtText: "a", batchText: "b", config: cfg)
        #expect(toClean.failureReason == "超时 5000ms" && toDec.failureReason == "超时 5000ms")

        let connFail = MagpieCleanupClient(transport: StubBatchHTTPTransport { _, _, _ in
            throw TransportError.invalidResponse
        })
        #expect((await connFail.cleanup(rtText: nil, batchText: "原文", config: cfg)).failureReason == "连接失败")

        let badJSON = MagpieCleanupClient(transport: StubBatchHTTPTransport { _, _, _ in (200, Data("{}".utf8)) })
        #expect((await badJSON.cleanup(rtText: nil, batchText: "原文", config: cfg)).failureReason == "响应解析失败")
        #expect((await badJSON.selectWithDecision(rtText: "a", batchText: "b", config: cfg)).failureReason == "响应解析失败")

        let guarded = MagpieCleanupClient(transport: StubBatchHTTPTransport { _, _, _ in
            (200, Data(#"{"choices":[{"message":{"content":"好的，我来帮你"}}]}"#.utf8))
        })
        #expect((await guarded.cleanup(rtText: nil, batchText: "原文", config: cfg)).failureReason == "安全护栏拦截")

        let batchOut = await DualEnginePostProcessor.runBatchOnly(
            wavData: Data([1, 2]),
            batchClient: StubBatchClient(result: .usable(text: "原始句", completeness: .complete)),
            postProcessor: http404,
            config: QuillConfig(engineMode: .batchOnly, llmEnabled: true, llmBaseURL: "http://127.0.0.1:3425/v1")
        )
        #expect(batchOut.llmTrace?.failureReason == "HTTP 404")
    }
}
