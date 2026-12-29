import Foundation
import QuillCore
import QuillSpeechMAI
import Testing

@Suite("MAIErrorAndEdgeCases")
struct MAIErrorAndEdgeTests {
    @Test("connecting server error wakes waitUntilReady and closes client")
    func connectingServerErrorFailsHandshake() async throws {
        let transport = MAIScriptedTransport()
        let ws = MAIScriptedSession()
        transport.session = ws
        let sink = InMemorySpeechDiagnosticsSink()
        let client = MAISpeechEngine().makeRealtimeClient(context: SpeechRealtimeClientContext(
            request: SpeechRealtimeRequest(baseURL: "https://larky.hexly.ai/mai", apiKey: "lky_k"),
            transport: transport,
            diagnostics: sink
        ))
        try await client.start()
        let waitTask = Task { try await client.waitUntilReady() }
        try? await Task.sleep(for: .milliseconds(15))
        ws.push(#"{"type":"error","error":{"code":"rate_limit_exceeded","message":"429"}}"#)
        do {
            try await waitTask.value
            Issue.record("expected handshake failure")
        } catch let failure as SpeechFailure {
            #expect(failure.kind == .quotaOrRateLimited)
        }
        let finished = await client.finish()
        if case .failed(let failure) = finished {
            #expect(failure.kind == .quotaOrRateLimited)
        } else {
            Issue.record("expected failed result, got \(finished)")
        }
        #expect(sink.recentEvents(limit: 10).contains { $0.kind == .handshakeFailed })
    }

    @Test("connecting transport failure classifies via same-origin HTTP diagnostic probe")
    func connectingTransportFailureUsesDiagnosticProbe() async throws {
        let transport = MAIScriptedTransport()
        let ws = MAIScriptedSession()
        transport.session = ws
        transport.diagResponse = (429, Data(#"{"error":{"code":"quota_exceeded"}}"#.utf8))
        let client = MAISpeechEngine().makeRealtimeClient(context: SpeechRealtimeClientContext(
            request: SpeechRealtimeRequest(baseURL: "https://larky.hexly.ai/mai", apiKey: "lky_k"),
            transport: transport
        ))
        try await client.start()
        let waitTask = Task { try await client.waitUntilReady() }
        try? await Task.sleep(for: .milliseconds(15))
        ws.failAll(TransportError.connectionClosed(code: 1006, reason: "closed"))
        do {
            try await waitTask.value
            Issue.record("expected diagnostic 429 failure")
        } catch let failure as SpeechFailure {
            #expect(failure.kind == .quotaOrRateLimited)
            #expect(failure.httpStatus == 429)
        }
    }

    @Test("streaming transport disconnect salvages partial text and emits finishPartial")
    func streamingDisconnectSalvagesPartialText() async throws {
        let transport = MAIScriptedTransport()
        let ws = MAIScriptedSession(incoming: [#"{"type":"session.updated"}"#])
        transport.session = ws
        let sink = InMemorySpeechDiagnosticsSink()
        let client = MAISpeechEngine().makeRealtimeClient(context: SpeechRealtimeClientContext(
            request: SpeechRealtimeRequest(baseURL: "https://larky.hexly.ai/mai", apiKey: "lky_k", drainMaxMs: 120),
            transport: transport,
            diagnostics: sink
        ))
        try await client.start()
        try await client.waitUntilReady()
        await client.appendPCM(Data(repeating: 1, count: 640))
        await client.commitSegment()
        ws.push(#"{"type":"input_audio_buffer.committed","event_id":"s1","item_id":"i1"}"#)
        ws.push(#"{"type":"conversation.item.input_audio_transcription.delta","item_id":"i1","delta":"前半段"}"#)
        try? await Task.sleep(for: .milliseconds(20))
        ws.sendError = TransportError.connectionClosed(code: 1006, reason: "drop")
        ws.failAll(TransportError.connectionClosed(code: 1006, reason: "drop"))
        let res = await client.finish()
        #expect(res == .usable(text: "前半段", completeness: .partial))
        #expect(sink.recentEvents(limit: 10).contains { $0.kind == .finishPartial })
    }

    @Test("upstream buffer overflow marks result partial and blocks socket return")
    func upstreamBufferOverflowMarksPartial() async throws {
        let transport = MAIScriptedTransport()
        let ws = MAIScriptedSession(incoming: [#"{"type":"session.updated"}"#])
        transport.session = ws
        let sink = InMemorySpeechDiagnosticsSink()
        let client = MAISpeechEngine().makeRealtimeClient(context: SpeechRealtimeClientContext(
            request: SpeechRealtimeRequest(baseURL: "https://larky.hexly.ai/mai", apiKey: "lky_k", drainMaxMs: 150),
            transport: transport,
            diagnostics: sink
        ))
        try await client.start()
        try await client.waitUntilReady()
        await client.appendPCM(Data(repeating: 1, count: 640))
        await client.noteUpstreamBufferOverflow()
        let finishTask = Task { await client.finish() }
        try? await Task.sleep(for: .milliseconds(25))
        ws.push(#"{"type":"input_audio_buffer.committed","event_id":"s1","item_id":"i1"}"#)
        let done = "{\"type\":\"conversation.item.input_audio_transcription.completed\","
            + "\"item_id\":\"i1\",\"transcript\":\"部分文本\"}"
        ws.push(done)
        #expect(await finishTask.value == .usable(text: "部分文本", completeness: .partial))
        #expect(sink.recentEvents(limit: 10).contains { $0.reason == .bufferOverflow })
    }

    @Test("item-level server error and post-abort finish report typed failures")
    func itemErrorAndPostAbortFinish() async throws {
        let transport = MAIScriptedTransport()
        let ws = MAIScriptedSession(incoming: [#"{"type":"session.updated"}"#])
        transport.session = ws
        let client = MAISpeechEngine().makeRealtimeClient(context: SpeechRealtimeClientContext(
            request: SpeechRealtimeRequest(baseURL: "https://larky.hexly.ai/mai", apiKey: "lky_k", drainMaxMs: 120),
            transport: transport
        ))
        try await client.start()
        try await client.waitUntilReady()
        await client.appendPCM(Data(repeating: 1, count: 640))
        let finishTask = Task { await client.finish() }
        try? await Task.sleep(for: .milliseconds(20))
        ws.push(#"{"type":"input_audio_buffer.committed","event_id":"s1","item_id":"i1"}"#)
        ws.push(#"{"type":"error","item_id":"i1","error":{"code":"server_error"}}"#)
        let res = await finishTask.value
        if case .failed(let failure) = res {
            #expect(failure.kind == .upstreamServerError)
        } else {
            Issue.record("expected failed result, got \(res)")
        }

        let client2 = MAISpeechEngine().makeRealtimeClient(context: SpeechRealtimeClientContext(
            request: SpeechRealtimeRequest(baseURL: "https://larky.hexly.ai/mai", apiKey: "lky_k"),
            transport: transport
        ))
        await client2.abort()
        if case .failed(let cancelled) = await client2.finish() {
            #expect(cancelled.kind == .cancelled)
        } else {
            Issue.record("expected cancelled failure after abort")
        }
    }

    @Test("MAISpeechEngine probe handles invalid URL, missing key, 403 IP deny, and 429 quota")
    func probeFailureMatrix() async {
        let engine = MAISpeechEngine()
        let transport = MAIScriptedTransport()
        func runProbe(_ url: String, _ key: String?, _ source: CredentialSource) async -> SpeechProbeReport {
            await engine.probeRealtime(
                credentials: ResolvedSpeechCredentials(provider: .mai, baseURL: url, apiKey: key, source: source),
                transport: transport,
                diagnostics: nil,
                timeoutSeconds: 1.0
            )
        }

        let badURL = await runProbe("http://evil.example/mai", "lky_k", .environment)
        #expect(badURL.failureKind == .invalidEndpoint && badURL.exitCodeValue == 2)

        let noKey = await runProbe("https://larky.hexly.ai/mai", nil, .unset)
        #expect(noKey.failureKind == .missingCredentials && noKey.exitCodeValue == 2)

        transport.connectError = TransportError.handshakeRejected(
            statusCode: 403, errorCode: "ip_not_allowed", message: nil
        )
        let ipDenied = await runProbe("https://larky.hexly.ai/mai", "lky_k", .envFile)
        #expect(
            ipDenied.failureKind == .accessDeniedIP
                && ipDenied.exitCodeValue == CLIExitCode.configOrAuthError.rawValue
        )

        transport.connectError = TransportError.handshakeRejected(
            statusCode: 429, errorCode: "quota_exceeded", message: nil
        )
        let quota = await runProbe("https://larky.hexly.ai/mai", "lky_k", .envFile)
        #expect(
            quota.failureKind == .quotaOrRateLimited
                && quota.exitCodeValue == CLIExitCode.upstreamOrNetworkError.rawValue
        )
    }

    @Test("MAISpeechEngine credentials resolve file/env/test-mode and support save/delete")
    func credentialsSaveDeleteAndResolve() throws {
        let engine = MAISpeechEngine()
        let cfg = QuillConfig()
        let sources = MAIMemoryCredentialSources()
        #expect(engine.resolveCredentials(from: sources, config: cfg).source == .unset)

        try engine.saveAPIKey("lky_saved_1234", config: cfg, using: sources)
        let fromFile = engine.resolveCredentials(from: sources, config: cfg)
        #expect(fromFile.source == .envFile && fromFile.apiKey == "lky_saved_1234")

        try engine.deleteAPIKey(config: cfg, using: sources)
        #expect(engine.resolveCredentials(from: sources, config: cfg).source == .unset)

        let envOnly = MAIMemoryCredentialSources(env: ["LARKY_API_KEY": "lky_env_9999"])
        let fromEnv = engine.resolveCredentials(from: envOnly, config: cfg)
        #expect(fromEnv.source == .environment && fromEnv.apiKey == "lky_env_9999")

        let isolated = MAIMemoryCredentialSources(isTestMode: true, env: ["LARKY_API_KEY": "lky_leak"])
        #expect(engine.resolveCredentials(from: isolated, config: cfg).source == .unset)
    }
}
