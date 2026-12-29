import Foundation
import QuillCore
import QuillSpeechGoogle
import Testing

@Suite("GoogleRealtimeClient")
struct GoogleRealtimeClientTests {
    private static let fastTiming = GoogleRealtimeTiming(
        postActivityEndGraceMs: 35,
        interimFinalizationGraceMs: 60,
        silenceConfirmGraceMs: 25
    )

    private static func makeEngine() -> GoogleSpeechEngine {
        GoogleSpeechEngine(timing: fastTiming)
    }

    private static func makeRequest(
        vocab: [String] = ["Quill", "Kubernetes"],
        drainMaxMs: Int = 250
    ) -> SpeechRealtimeRequest {
        SpeechRealtimeRequest(
            baseURL: GoogleEndpointResolver.productionBaseURL,
            apiKey: "AIzaLiveTestKey1234",
            vocabulary: vocab,
            handshakeTimeoutSeconds: 1.0,
            drainMaxMs: drainMaxMs
        )
    }

    @Test("setup JSON locks VERBATIM, manual VAD, normalized vocabulary, and lazy activityStart serialization")
    func setupAndOutboundSerialization() async throws {
        let setupRaw = GoogleRealtimeProtocol.setupJSON(vocabulary: ["Quill", "quill", ""], language: "zh-CN")
        let setupObj = try #require(
            try JSONSerialization.jsonObject(with: Data(setupRaw.utf8)) as? [String: Any]
        )
        let setup = try #require(setupObj["setup"] as? [String: Any])
        #expect((setup["model"] as? String) == "models/gemini-transcribe-live-1")
        let rtInput = try #require(setup["realtimeInputConfig"] as? [String: Any])
        let autoVAD = try #require(rtInput["automaticActivityDetection"] as? [String: Any])
        #expect((autoVAD["disabled"] as? Bool) == true)
        let transcription = try #require(setup["inputAudioTranscription"] as? [String: Any])
        #expect((transcription["mode"] as? String) == "VERBATIM")
        #expect((transcription["customVocabulary"] as? [String]) == ["Quill"])
        #expect((transcription["languageCodes"] as? [String]) == ["zh-CN"])

        let emptyVocabSetup = GoogleRealtimeProtocol.setupJSON(vocabulary: [], language: nil)
        #expect(!emptyVocabSetup.contains("customVocabulary"))
        #expect(!emptyVocabSetup.contains("languageCodes"))

        let transport = GoogleScriptedTransport()
        let ws = GoogleScriptedSession()
        transport.session = ws
        let box = GoogleMetricsBox()
        let client = Self.makeEngine().makeRealtimeClient(context: SpeechRealtimeClientContext(
            request: Self.makeRequest(),
            transport: transport,
            onPreview: { box.appendPreview($0) },
            onMetrics: { box.appendMetric($0) }
        ))

        try await client.start()
        await client.appendPCM(Data([1, 2, 3, 4]))
        await client.commitSegment()
        ws.push(#"{"setupComplete":{}}"#)
        try await client.waitUntilReady()

        let finishTask = Task { await client.finish() }
        try? await Task.sleep(for: .milliseconds(15))
        ws.push(#"{"serverContent":{"interimInputTranscription":{"text":"你好"}}}"#)
        ws.push(#"{"voiceActivity":{"type":"ACTIVITY_END"}}"#)
        ws.push(#"{"serverContent":{"inputTranscription":{"text":"你好世界"},"generationComplete":true}}"#)
        let result = await finishTask.value

        #expect(result == .usable(text: "你好世界", completeness: .complete))
        #expect(ws.sent.count == 4)
        #expect(ws.sent[0].contains(#""setup""#))
        #expect(ws.sent[1] == GoogleRealtimeProtocol.activityStartJSON())
        #expect(ws.sent[2].contains("audio/pcm;rate=16000"))
        #expect(ws.sent[3] == GoogleRealtimeProtocol.activityEndJSON())
        #expect(box.allPreviews().contains { $0.hypothesis == "你好" })
        #expect(box.allPreviews().last == RealtimeTranscriptPreview(confirmed: "你好世界", hypothesis: ""))
        #expect(box.allMetrics().count == 1)
    }

    @Test("zero-audio finish skips activityStart/activityEnd and parks cleanly in warm pool")
    func zeroAudioFinishStaysParkable() async throws {
        let engine = Self.makeEngine()
        let transport = GoogleScriptedTransport()
        let ws = GoogleScriptedSession(incoming: [#"{"setupComplete":{}}"#])
        transport.session = ws
        let pool = SpeechWarmConnectionPool(transport: transport, isTestMode: false)
        let req = Self.makeRequest()
        await pool.prewarm(engine: engine, request: req)
        for _ in 0..<40 where await !pool.hasReadySlot {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(await pool.hasReadySlot)

        let client = engine.makeRealtimeClient(context: SpeechRealtimeClientContext(
            request: req,
            transport: transport,
            warmPool: pool
        ))
        try await client.start()
        let res = await client.finish()
        #expect(res == .empty)
        #expect(ws.sent.count == 1)
        #expect(await pool.hasReadySlot)
    }

    @Test("truth table: missing generationComplete sets protocolAmbiguous, returns partial, and closes")
    func truthTableMissingGenCompleteClosesAsPartial() async throws {
        let engine = Self.makeEngine()
        let transport = GoogleScriptedTransport()
        let ws = GoogleScriptedSession(incoming: [#"{"setupComplete":{}}"#])
        transport.session = ws
        let pool = SpeechWarmConnectionPool(transport: transport, isTestMode: false)
        let sink = InMemorySpeechDiagnosticsSink()
        let req = Self.makeRequest()
        await pool.prewarm(engine: engine, request: req)
        for _ in 0..<40 where await !pool.hasReadySlot { try? await Task.sleep(for: .milliseconds(5)) }

        let client = engine.makeRealtimeClient(context: SpeechRealtimeClientContext(
            request: req, transport: transport, warmPool: pool, diagnostics: sink
        ))
        try await client.start()
        await client.appendPCM(Data(repeating: 7, count: 640))
        let finishTask = Task { await client.finish() }
        try? await Task.sleep(for: .milliseconds(10))
        ws.push(#"{"voiceActivity":{"type":"ACTIVITY_END"},"serverContent":{"inputTranscription":{"text":"只给终稿"}}}"#)

        let res = await finishTask.value
        #expect(res == .usable(text: "只给终稿", completeness: .partial))
        #expect(await !pool.hasReadySlot)
        #expect(sink.recentEvents(limit: 10).contains { $0.reason == .protocolAmbiguity })
    }

    @Test("truth table: interim without final salvages cleaned partial; whitespace interim fails; silence closes")
    func truthTableInterimOnlyAndSilenceIsolation() async throws {
        let engine = Self.makeEngine()
        let transport = GoogleScriptedTransport()
        let sink = InMemorySpeechDiagnosticsSink()
        let ws1 = GoogleScriptedSession(incoming: [#"{"setupComplete":{}}"#])
        transport.session = ws1
        let c1 = engine.makeRealtimeClient(context: SpeechRealtimeClientContext(
            request: Self.makeRequest(), transport: transport, diagnostics: sink
        ))
        try await c1.start()
        try await c1.waitUntilReady()
        await c1.appendPCM(Data(repeating: 1, count: 640))
        let f1 = Task { await c1.finish() }
        try? await Task.sleep(for: .milliseconds(10))
        ws1.push(#"{"serverContent":{"interimInputTranscription":{"text":"半句 草稿"}}}"#)
        ws1.push(#"{"voiceActivity":{"type":"ACTIVITY_END"}}"#)
        #expect(await f1.value == .usable(text: "半句草稿", completeness: .partial))
        #expect(sink.recentEvents(limit: 10).contains { $0.kind == .finishPartial && $0.reason == .drainTimeout })

        let wsEmpty = GoogleScriptedSession(incoming: [#"{"setupComplete":{}}"#])
        transport.session = wsEmpty
        let cEmpty = engine.makeRealtimeClient(context: SpeechRealtimeClientContext(
            request: Self.makeRequest(), transport: transport
        ))
        try await cEmpty.start()
        try await cEmpty.waitUntilReady()
        await cEmpty.appendPCM(Data(repeating: 1, count: 640))
        let fEmpty = Task { await cEmpty.finish() }
        try? await Task.sleep(for: .milliseconds(10))
        wsEmpty.push(#"{"serverContent":{"interimInputTranscription":{"text":"   "}}}"#)
        wsEmpty.push(#"{"voiceActivity":{"type":"ACTIVITY_END"}}"#)
        if case .failed(let failure) = await fEmpty.value {
            #expect(failure.kind == .requestTimeout && failure.reason == .drainTimeout)
        } else {
            Issue.record("expected requestTimeout when only whitespace interim arrived")
        }

        let pool = SpeechWarmConnectionPool(transport: transport, isTestMode: false)
        let ws2 = GoogleScriptedSession(incoming: [#"{"setupComplete":{}}"#])
        transport.session = ws2
        let req = Self.makeRequest()
        await pool.prewarm(engine: engine, request: req)
        for _ in 0..<40 where await !pool.hasReadySlot { try? await Task.sleep(for: .milliseconds(5)) }

        let c2 = engine.makeRealtimeClient(context: SpeechRealtimeClientContext(
            request: req, transport: transport, warmPool: pool
        ))
        try await c2.start()
        await c2.appendPCM(Data(repeating: 0, count: 640))
        let f2 = Task { await c2.finish() }
        try? await Task.sleep(for: .milliseconds(10))
        ws2.push(#"{"voiceActivity":{"type":"ACTIVITY_END"}}"#)
        #expect(await f2.value == .empty)
        #expect(await !pool.hasReadySlot)
    }

    @Test("truth table: silence with generationComplete stays parkable; multi-turn warm reuse works")
    func silenceWithGenCompleteAndMultiTurnReuse() async throws {
        let engine = Self.makeEngine()
        let transport = GoogleScriptedTransport()
        let ws = GoogleScriptedSession(incoming: [#"{"setupComplete":{}}"#])
        transport.session = ws
        let pool = SpeechWarmConnectionPool(transport: transport, isTestMode: false)
        let req = Self.makeRequest()
        await pool.prewarm(engine: engine, request: req)
        for _ in 0..<40 where await !pool.hasReadySlot { try? await Task.sleep(for: .milliseconds(5)) }

        let c1 = engine.makeRealtimeClient(context: SpeechRealtimeClientContext(
            request: req, transport: transport, warmPool: pool
        ))
        try await c1.start()
        await c1.appendPCM(Data(repeating: 0, count: 640))
        let f1 = Task { await c1.finish() }
        try? await Task.sleep(for: .milliseconds(10))
        ws.push(#"{"voiceActivity":{"type":"ACTIVITY_END"},"serverContent":{"generationComplete":true}}"#)
        #expect(await f1.value == .empty)
        #expect(await pool.hasReadySlot)

        let c2 = engine.makeRealtimeClient(context: SpeechRealtimeClientContext(
            request: req, transport: transport, warmPool: pool
        ))
        try await c2.start()
        await c2.appendPCM(Data(repeating: 2, count: 640))
        let f2 = Task { await c2.finish() }
        try? await Task.sleep(for: .milliseconds(10))
        ws.push(#"{"serverContent":{"inputTranscription":{"text":"Hello"}}}"#)
        ws.push(#"{"serverContent":{"inputTranscription":{"text":"World"},"generationComplete":true}}"#)
        ws.push(#"{"voiceActivity":{"type":"ACTIVITY_END"}}"#)
        #expect(await f2.value == .usable(text: "Hello World", completeness: .complete))
        #expect(await pool.hasReadySlot)
        #expect(ws.sent.filter { $0.contains(#""setup""#) }.count == 1)
    }

    @Test("goAway during active turn finishes cleanly without parking; buffer overflow forces partial and close")
    func goAwayAndOverflowBehavior() async throws {
        let engine = Self.makeEngine()
        let transport = GoogleScriptedTransport()
        let ws = GoogleScriptedSession(incoming: [#"{"setupComplete":{}}"#])
        transport.session = ws
        let pool = SpeechWarmConnectionPool(transport: transport, isTestMode: false)
        let sink = InMemorySpeechDiagnosticsSink()
        let req = Self.makeRequest()
        await pool.prewarm(engine: engine, request: req)
        for _ in 0..<40 where await !pool.hasReadySlot { try? await Task.sleep(for: .milliseconds(5)) }

        let c1 = engine.makeRealtimeClient(context: SpeechRealtimeClientContext(
            request: req, transport: transport, warmPool: pool, diagnostics: sink
        ))
        try await c1.start()
        await c1.appendPCM(Data(repeating: 3, count: 640))
        ws.push(#"{"goAway":{"timeLeft":"10s"}}"#)
        let f1 = Task { await c1.finish() }
        try? await Task.sleep(for: .milliseconds(15))
        ws.push(#"{"voiceActivity":{"type":"ACTIVITY_END"}}"#)
        ws.push(#"{"serverContent":{"inputTranscription":{"text":"最后一句"},"generationComplete":true}}"#)
        #expect(await f1.value == .usable(text: "最后一句", completeness: .complete))
        #expect(await !pool.hasReadySlot)
        #expect(sink.recentEvents(limit: 10).contains { $0.kind == .goAwayReceived })

        let ws2 = GoogleScriptedSession(incoming: [#"{"setupComplete":{}}"#])
        transport.session = ws2
        await pool.prewarm(engine: engine, request: req)
        for _ in 0..<40 where await !pool.hasReadySlot { try? await Task.sleep(for: .milliseconds(5)) }

        let c2 = engine.makeRealtimeClient(context: SpeechRealtimeClientContext(
            request: req, transport: transport, warmPool: pool, diagnostics: sink
        ))
        try await c2.start()
        await c2.appendPCM(Data(repeating: 4, count: 640))
        await c2.noteUpstreamBufferOverflow()
        let f2 = Task { await c2.finish() }
        try? await Task.sleep(for: .milliseconds(15))
        ws2.push(#"{"voiceActivity":{"type":"ACTIVITY_END"}}"#)
        ws2.push(#"{"serverContent":{"inputTranscription":{"text":"有丢包"},"generationComplete":true}}"#)
        #expect(await f2.value == .usable(text: "有丢包", completeness: .partial))
        #expect(await !pool.hasReadySlot)
    }

    @Test("handshake failure uses same-origin HTTP diagnostic probe; drain timeout salvages finalized text only")
    func handshakeProbeAndDrainTimeout() async throws {
        let engine = Self.makeEngine()
        let transport = GoogleScriptedTransport()
        let wsBad = GoogleScriptedSession()
        transport.session = wsBad
        transport.diagResponse = (429, Data(#"{"error":{"status":"RESOURCE_EXHAUSTED"}}"#.utf8))
        let c1 = engine.makeRealtimeClient(context: SpeechRealtimeClientContext(
            request: Self.makeRequest(), transport: transport
        ))
        try await c1.start()
        let waitTask = Task { try await c1.waitUntilReady() }
        try? await Task.sleep(for: .milliseconds(15))
        wsBad.failAll(TransportError.connectionClosed(code: 1006, reason: "drop"))
        do {
            try await waitTask.value
            Issue.record("expected 429 handshake diagnostic failure")
        } catch let failure as SpeechFailure {
            #expect(failure.kind == .quotaOrRateLimited && failure.diagnosticProbeStatus == 429)
        }

        let wsSlow = GoogleScriptedSession(incoming: [#"{"setupComplete":{}}"#])
        transport.session = wsSlow
        transport.diagResponse = nil
        let c2 = engine.makeRealtimeClient(context: SpeechRealtimeClientContext(
            request: Self.makeRequest(drainMaxMs: 60), transport: transport
        ))
        try await c2.start()
        try await c2.waitUntilReady()
        await c2.appendPCM(Data(repeating: 5, count: 640))
        wsSlow.push(#"{"serverContent":{"inputTranscription":{"text":"保底文本"}}}"#)
        try? await Task.sleep(for: .milliseconds(10))
        let res = await c2.finish()
        #expect(res == .usable(text: "保底文本", completeness: .partial))
    }

    @Test("parked goAway and unexpected parked serverContent evict warm slot immediately")
    func parkedEvictionHooks() async throws {
        let engine = Self.makeEngine()
        let transport = GoogleScriptedTransport()
        let ws1 = GoogleScriptedSession(incoming: [#"{"setupComplete":{}}"#])
        transport.session = ws1
        let pool = SpeechWarmConnectionPool(transport: transport, isTestMode: false)
        let req = Self.makeRequest()
        await pool.prewarm(engine: engine, request: req)
        for _ in 0..<40 where await !pool.hasReadySlot { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(await pool.hasReadySlot)

        ws1.push(#"{"goAway":{"timeLeft":"5s"}}"#)
        for _ in 0..<40 where await pool.hasReadySlot { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(await !pool.hasReadySlot)

        let ws2 = GoogleScriptedSession(incoming: [#"{"setupComplete":{}}"#])
        transport.session = ws2
        await pool.prewarm(engine: engine, request: req)
        for _ in 0..<40 where await !pool.hasReadySlot { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(await pool.hasReadySlot)

        ws2.push(#"{"serverContent":{"inputTranscription":{"text":"late orphan"}}}"#)
        for _ in 0..<40 where await pool.hasReadySlot { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(await !pool.hasReadySlot)
    }
}
