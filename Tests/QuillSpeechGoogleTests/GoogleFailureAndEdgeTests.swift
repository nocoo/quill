import Foundation
import QuillCore
import QuillSpeechGoogle
import Testing

@Suite("GoogleFailureAndEdgeCases")
struct GoogleFailureAndEdgeTests {
    @Test("GoogleFailureClassifier maps all TransportError, URLError, WS close, and fallback errors")
    func classifierMatrix() {
        let authClose = GoogleFailureClassifier.classifyWebSocketClose(code: 1007, stage: .handshake)
        let policyClose = GoogleFailureClassifier.classifyWebSocketClose(code: 1008, stage: .handshake)
        let streamClose = GoogleFailureClassifier.classifyWebSocketClose(code: 1006, stage: .stream)
        #expect(authClose?.kind == .invalidCredentials && policyClose?.kind == .connectionInterrupted)
        #expect(GoogleFailureClassifier.classifyWebSocketClose(code: 1006, stage: .handshake) == nil)
        #expect(streamClose?.kind == .connectionInterrupted)

        struct CaseItem {
            let err: Error
            let stage: SpeechStage
            let expected: SpeechFailureKind
        }
        let cases: [CaseItem] = [
            CaseItem(err: EndpointValidationError.blockedHost("evil.com"), stage: .connect, expected: .invalidEndpoint),
            CaseItem(err: CancellationError(), stage: .stream, expected: .cancelled),
            CaseItem(err: TransportError.missingAPIKey, stage: .connect, expected: .missingCredentials),
            CaseItem(err: TransportError.handshakeTimeout, stage: .handshake, expected: .handshakeTimeout),
            CaseItem(err: TransportError.networkTimeout, stage: .batch, expected: .requestTimeout),
            CaseItem(err: TransportError.networkUnreachable, stage: .batch, expected: .networkUnavailable),
            CaseItem(err: TransportError.redirectBlocked(statusCode: 302), stage: .batch, expected: .invalidEndpoint),
            CaseItem(err: TransportError.invalidResponse, stage: .batch, expected: .invalidResponse),
            CaseItem(
                err: TransportError.connectionClosed(code: 1000, reason: "cancelled"),
                stage: .stream,
                expected: .cancelled
            ),
            CaseItem(
                err: TransportError.connectionClosed(code: 1008, reason: "policy"),
                stage: .stream,
                expected: .connectionInterrupted
            ),
            CaseItem(
                err: TransportError.connectionClosed(code: nil, reason: "eof"),
                stage: .stream,
                expected: .connectionInterrupted
            ),
            CaseItem(err: URLError(.timedOut), stage: .handshake, expected: .handshakeTimeout),
            CaseItem(err: URLError(.timedOut), stage: .batch, expected: .requestTimeout),
            CaseItem(err: URLError(.cancelled), stage: .batch, expected: .cancelled),
            CaseItem(err: URLError(.notConnectedToInternet), stage: .batch, expected: .networkUnavailable),
            CaseItem(err: NSError(domain: "test", code: 99), stage: .stream, expected: .unknown)
        ]
        for item in cases {
            #expect(GoogleFailureClassifier.classifyError(item.err, stage: item.stage).kind == item.expected)
        }
    }

    @Test("live client handles connecting error, idle goAway, and abort cleanly")
    func connectingErrorIdleGoAwayAndAbort() async throws {
        let timing = GoogleRealtimeTiming(postActivityEndGraceMs: 25, silenceConfirmGraceMs: 20)
        let engine = GoogleSpeechEngine(timing: timing)
        let transport = GoogleScriptedTransport()
        let req = SpeechRealtimeRequest(
            baseURL: GoogleEndpointResolver.productionBaseURL,
            apiKey: "AIzaEdgeKey1234",
            handshakeTimeoutSeconds: 0.2,
            drainMaxMs: 120
        )

        transport.session = GoogleScriptedSession(incoming: [#"{"error":{"status":"RESOURCE_EXHAUSTED"}}"#])
        let c1 = engine.makeRealtimeClient(context: SpeechRealtimeClientContext(request: req, transport: transport))
        try await c1.start()
        do {
            try await c1.waitUntilReady()
            Issue.record("expected RESOURCE_EXHAUSTED failure")
        } catch let failure as SpeechFailure {
            #expect(failure.kind == .quotaOrRateLimited)
        }
        if case .failed(let finishFail) = await c1.finish() {
            #expect(finishFail.kind == .quotaOrRateLimited)
        } else {
            Issue.record("expected failed finish after handshake error")
        }

        let wsIdle = GoogleScriptedSession(incoming: [#"{"setupComplete":{}}"#])
        transport.session = wsIdle
        let c2 = engine.makeRealtimeClient(context: SpeechRealtimeClientContext(request: req, transport: transport))
        try await c2.start()
        try await c2.waitUntilReady()
        wsIdle.push(#"{"goAway":{"timeLeft":"1s"}}"#)
        try? await Task.sleep(for: .milliseconds(15))
        if case .failed(let goAwayFail) = await c2.finish() {
            #expect(goAwayFail.kind == .connectionInterrupted && goAwayFail.reason == .goAway)
        } else {
            Issue.record("expected goAway failure when idle socket closes")
        }

        let c3 = engine.makeRealtimeClient(context: SpeechRealtimeClientContext(request: req, transport: transport))
        await c3.abort()
        if case .failed(let cancelFail) = await c3.finish() {
            #expect(cancelFail.kind == .cancelled)
        } else {
            Issue.record("expected cancelled after abort")
        }
    }

    @Test("openWarmSession maps goAway, invalidKey, quotaExceeded, and timeout handshake failures")
    func warmHandshakeFailures() async {
        let engine = GoogleSpeechEngine()
        let transport = GoogleScriptedTransport()
        let req = SpeechRealtimeRequest(
            baseURL: GoogleEndpointResolver.productionBaseURL,
            apiKey: "AIzaEdgeKey1234",
            handshakeTimeoutSeconds: 0.08,
            drainMaxMs: 120
        )
        let frames: [(String?, SpeechFailureKind)] = [
            (#"{"goAway":{"timeLeft":"1s"}}"#, .connectionInterrupted),
            (#"{"error":{"details":[{"reason":"API_KEY_INVALID"}]}}"#, .invalidCredentials),
            (#"{"error":{"status":"RESOURCE_EXHAUSTED"}}"#, .quotaOrRateLimited),
            (nil, .handshakeTimeout)
        ]
        for (frame, expectedKind) in frames {
            transport.session = GoogleScriptedSession(incoming: frame.map { [$0] } ?? [])
            do {
                _ = try await engine.openWarmSession(
                    request: req,
                    transport: transport,
                    clock: SystemMonotonicClock(),
                    diagnostics: nil
                )
                Issue.record("expected warm handshake failure for \(String(describing: frame))")
            } catch let failure as SpeechFailure {
                #expect(failure.kind == expectedKind)
            } catch {
                Issue.record("unexpected error \(error)")
            }
        }
    }

    @Test("live client validates empty key, invalid endpoint, 640KB overflow, and send failure")
    func validationOverflowAndSendFailure() async throws {
        let timing = GoogleRealtimeTiming(postActivityEndGraceMs: 25, silenceConfirmGraceMs: 20)
        let engine = GoogleSpeechEngine(timing: timing)
        let transport = GoogleScriptedTransport()

        let emptyKey = engine.makeRealtimeClient(context: SpeechRealtimeClientContext(
            request: SpeechRealtimeRequest(baseURL: GoogleEndpointResolver.productionBaseURL, apiKey: ""),
            transport: transport
        ))
        do {
            try await emptyKey.start()
            Issue.record("expected missingCredentials")
        } catch let failure as SpeechFailure {
            #expect(failure.kind == .missingCredentials)
        }

        let badURL = engine.makeRealtimeClient(context: SpeechRealtimeClientContext(
            request: SpeechRealtimeRequest(baseURL: "https://evil.example/v1beta", apiKey: "AIzaKey"),
            transport: transport
        ))
        do {
            try await badURL.start()
            Issue.record("expected invalidEndpoint")
        } catch let failure as SpeechFailure {
            #expect(failure.kind == .invalidEndpoint)
        }

        let wsOverflow = GoogleScriptedSession()
        transport.session = wsOverflow
        let overflowClient = engine.makeRealtimeClient(context: SpeechRealtimeClientContext(
            request: SpeechRealtimeRequest(
                baseURL: GoogleEndpointResolver.productionBaseURL,
                apiKey: "AIzaKey",
                drainMaxMs: 120
            ),
            transport: transport
        ))
        try await overflowClient.start()
        await overflowClient.appendPCM(Data(repeating: 1, count: 400_000))
        await overflowClient.appendPCM(Data(repeating: 2, count: 300_000))
        wsOverflow.sendError = TransportError.connectionClosed(code: 1006, reason: "send_drop")
        wsOverflow.push(#"{"setupComplete":{}}"#)
        try await overflowClient.waitUntilReady()
        if case .failed(let failure) = await overflowClient.finish() {
            #expect(failure.kind == .connectionInterrupted)
        } else {
            Issue.record("expected connectionInterrupted on send drop")
        }
    }
}
