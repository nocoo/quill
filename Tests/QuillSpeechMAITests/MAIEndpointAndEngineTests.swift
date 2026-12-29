import Foundation
import QuillCore
import QuillSpeechMAI
import Testing

@Suite("MAIEndpointAndEngine")
struct MAIEndpointAndEngineTests {
    @Test("normalizes root and /mai base URLs with intentional double /mai/mai WS path")
    func endpointNormalization() throws {
        let fromRoot = try MAIEndpointResolver.resolve("https://larky.hexly.ai")
        #expect(fromRoot.gatewayOrigin == "https://larky.hexly.ai")
        #expect(fromRoot.maiRoutePrefix == "/mai")
        #expect(fromRoot.realtimeWebSocketURL.absoluteString ==
            "wss://larky.hexly.ai/mai/mai/v1/realtime?intent=transcription")
        #expect(fromRoot.batchTranscribeURL.absoluteString ==
            "https://larky.hexly.ai/mai/speechtotext/transcriptions:transcribe?api-version=2025-10-15")

        let fromPrefixed = try MAIEndpointResolver.resolve("https://larky.hexly.ai/mai/")
        #expect(fromPrefixed == fromRoot)

        let fromLoopback = try MAIEndpointResolver.resolve("http://127.0.0.1:8080/custom")
        #expect(fromLoopback.maiRoutePrefix == "/custom")
        #expect(fromLoopback.realtimeWebSocketURL.absoluteString ==
            "ws://127.0.0.1:8080/custom/mai/v1/realtime?intent=transcription")
        #expect(try MAISpeechEngine().validateBaseURL("https://larky.hexly.ai/mai") == "https://larky.hexly.ai")
    }

    @Test("rejects insecure, credentialed, query, metadata, and link-local URLs")
    func ssrfValidation() {
        #expect(throws: EndpointValidationError.insecureScheme("http")) {
            _ = try MAIEndpointResolver.resolve("http://example.com/mai")
        }
        #expect(throws: EndpointValidationError.credentialsInURL) {
            _ = try MAIEndpointResolver.resolve("https://user:pass@larky.hexly.ai")
        }
        #expect(throws: EndpointValidationError.queryOrFragmentForbidden) {
            _ = try MAIEndpointResolver.resolve("https://larky.hexly.ai/mai?api-key=leak")
        }
        #expect(throws: EndpointValidationError.blockedHost("169.254.169.254")) {
            _ = try MAIEndpointResolver.resolve("https://169.254.169.254/mai")
        }
        #expect(throws: EndpointValidationError.blockedHost("metadata.google.internal")) {
            _ = try MAIEndpointResolver.resolve("https://metadata.google.internal/mai")
        }
    }

    @Test("MAIFailureClassifier maps HTTP, server, transport, URL, and cancellation errors cleanly")
    func failureClassifierMatrix() {
        let http = MAIFailureClassifier.classifyHTTPStatus
        let srv = MAIFailureClassifier.classifyServerErrorCode
        let err = MAIFailureClassifier.classifyError
        let tr = MAIFailureClassifier.classifyTransportError

        #expect(http(403, "ip_not_allowed", .handshake, nil).kind == .accessDeniedIP)
        #expect(http(403, "other", .handshake, nil).kind == .invalidCredentials)
        #expect(http(401, nil, .batch, nil).kind == .invalidCredentials)
        #expect(http(429, "quota_exceeded", .batch, nil).reason == .quotaExceeded)
        #expect(http(429, "rate_limit_exceeded", .batch, nil).reason == .rateLimited)
        #expect(http(503, nil, .batch, nil).kind == .upstreamServerError)
        #expect(http(408, nil, .batch, nil).kind == .requestTimeout)
        #expect(http(418, nil, .batch, nil).kind == .invalidResponse)

        #expect(srv("ip_not_allowed", .stream).kind == .accessDeniedIP)
        #expect(srv("invalid_api_key", .stream).kind == .invalidCredentials)
        #expect(srv("rate_limit_exceeded", .stream).kind == .quotaOrRateLimited)
        #expect(srv("insufficient_quota", .stream).kind == .quotaOrRateLimited)
        #expect(srv("drainTimeout", .finish).kind == .requestTimeout)
        #expect(srv("sendFailed", .stream).kind == .connectionInterrupted)
        #expect(srv("cancelled", .stream).kind == .cancelled)
        #expect(srv("other", .stream).kind == .upstreamServerError)

        #expect(err(URLError(.timedOut), .handshake, nil).kind == .handshakeTimeout)
        #expect(err(URLError(.timedOut), .batch, nil).kind == .requestTimeout)
        #expect(err(URLError(.cancelled), .batch, nil).kind == .cancelled)
        #expect(err(URLError(.notConnectedToInternet), .connect, nil).kind == .networkUnavailable)
        #expect(err(CancellationError(), .stream, nil).kind == .cancelled)
        #expect(tr(.redirectBlocked(statusCode: 302), .connect, nil).kind == .invalidEndpoint)
        #expect(tr(.invalidResponse, .connect, nil).kind == .invalidResponse)
        #expect(tr(.networkTimeout, .handshake, nil).kind == .handshakeTimeout)
        #expect(tr(.networkUnreachable, .connect, nil).kind == .networkUnavailable)
        #expect(tr(.connectionClosed(code: 1006, reason: "cancelled"), .stream, nil).kind == .cancelled)
    }

    @Test("MAISpeechEngine resolves, saves, deletes credentials, and isolates test mode")
    func engineCredentialsLifecycle() throws {
        let engine = MAISpeechEngine()
        let config = QuillConfig(larkyBaseURL: "https://larky.hexly.ai/mai")

        let isolated = MAIMemoryCredentialSources(
            isTestMode: true,
            env: ["LARKY_API_KEY": "lky_ignored"],
            files: [MAISpeechEngine.envRelativePath: Data("LARKY_API_KEY=lky_file\n".utf8)]
        )
        #expect(engine.resolveCredentials(from: isolated, config: config).source == .unset)
        #expect(throws: ConfigError.lockTimeout) {
            try engine.saveAPIKey("lky_secret", config: config, using: isolated)
        }
        #expect(throws: ConfigError.lockTimeout) {
            try engine.deleteAPIKey(config: config, using: isolated)
        }

        let envBody = "LARKY_BASE_URL=https://larky.hexly.ai\nLARKY_API_KEY=lky_File123456\n"
        let fromFile = MAIMemoryCredentialSources(files: [MAISpeechEngine.envRelativePath: Data(envBody.utf8)])
        let resolvedFile = engine.resolveCredentials(from: fromFile, config: config)
        #expect(resolvedFile.source == .envFile && resolvedFile.maskedKey == "lky_File****")

        let fromEnv = MAIMemoryCredentialSources(env: ["LARKY_API_KEY": "lky_Env1234567"])
        #expect(engine.resolveCredentials(from: fromEnv, config: config).source == .environment)

        let editable = MAIMemoryCredentialSources()
        try engine.saveAPIKey("lky_Saved123456", config: config, using: editable)
        #expect(engine.resolveCredentials(from: editable, config: config).maskedKey == "lky_Save****")
        try engine.deleteAPIKey(config: config, using: editable)
        #expect(engine.resolveCredentials(from: editable, config: config).source == .unset)
    }

    @Test("MAISpeechEngine probeRealtime reports invalid URL, missing key, 403, 500, and success")
    func probeRealtimeMatrix() async {
        let engine = MAISpeechEngine()
        let transport = MAIScriptedTransport()
        let sink = InMemorySpeechDiagnosticsSink()
        let badCreds = ResolvedSpeechCredentials(
            provider: .mai, baseURL: "http://evil.example.com", apiKey: "k", source: .envFile
        )
        let badURL = await engine.probeRealtime(
            credentials: badCreds, transport: transport, diagnostics: sink, timeoutSeconds: 0.5
        )
        #expect(badURL.exitCodeValue == CLIExitCode.configOrAuthError.rawValue)
        #expect(badURL.failureKind == .invalidEndpoint)
        #expect(badURL.batch == .skipped && badURL.fastLlm == .skipped)

        let missingCreds = ResolvedSpeechCredentials(
            provider: .mai, baseURL: "https://larky.hexly.ai/mai", apiKey: nil, source: .unset
        )
        let missing = await engine.probeRealtime(
            credentials: missingCreds, transport: transport, diagnostics: sink, timeoutSeconds: 0.5
        )
        #expect(missing.exitCodeValue == CLIExitCode.configOrAuthError.rawValue)
        #expect(missing.failureKind == .missingCredentials)

        let creds = ResolvedSpeechCredentials(
            provider: .mai, baseURL: "https://larky.hexly.ai/mai", apiKey: "lky_12345678", source: .envFile
        )
        transport.connectError = TransportError.connectionClosed(code: nil, reason: "rejected")
        transport.diagResponse = (403, Data(#"{"error":{"code":"ip_not_allowed","message":"no"}}"#.utf8))
        let blocked = await engine.probeRealtime(
            credentials: creds, transport: transport, diagnostics: sink, timeoutSeconds: 0.5
        )
        #expect(blocked.exitCodeValue == CLIExitCode.configOrAuthError.rawValue)
        #expect(blocked.realtime.errorCode == "ip_not_allowed" && blocked.failureKind == .accessDeniedIP)

        transport.diagResponse = (500, Data(#"{"error":{"message":"boom"}}"#.utf8))
        let serverErr = await engine.probeRealtime(
            credentials: creds, transport: transport, diagnostics: sink, timeoutSeconds: 0.5
        )
        #expect(serverErr.exitCodeValue == CLIExitCode.upstreamOrNetworkError.rawValue)
        #expect(serverErr.failureKind == .upstreamServerError)

        transport.connectError = nil
        transport.diagResponse = nil
        transport.session = MAIScriptedSession(incoming: [#"{"type":"session.updated"}"#])
        let ok = await engine.probeRealtime(
            credentials: creds, transport: transport, diagnostics: sink, timeoutSeconds: 0.5
        )
        #expect(ok.isRealtimeOK && ok.exitCodeValue == CLIExitCode.ok.rawValue)
        #expect(sink.recentEvents(limit: 20).contains { $0.kind == .probeSucceeded })
    }
}
