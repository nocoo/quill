import Foundation
import QuillCore
import QuillSpeechGoogle
import Testing

@Suite("GoogleEndpointAndEngine")
struct GoogleEndpointAndEngineTests {
    @Test("resolver pins production origin and allows loopback only with explicit override")
    func endpointPinningAndLoopbackOverride() throws {
        let prod = try GoogleEndpointResolver.resolve()
        #expect(prod.gatewayOrigin == "https://generativelanguage.googleapis.com")
        #expect(
            prod.realtimeWebSocketURL.absoluteString
                == "wss://generativelanguage.googleapis.com/ws/"
                + "google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
        )
        #expect(prod.batchInteractionsURL.absoluteString == "https://generativelanguage.googleapis.com/v1beta/interactions")
        #expect(
            prod.diagnosticHTTPURL.absoluteString
                == "https://generativelanguage.googleapis.com/v1beta/models/gemini-transcribe-live-1"
        )

        #expect(throws: EndpointValidationError.self) {
            try GoogleEndpointResolver.resolve("https://evil.example.com/v1beta", allowLoopbackOverride: false)
        }
        #expect(throws: EndpointValidationError.self) {
            try GoogleEndpointResolver.resolve("https://evil.example.com/v1beta", allowLoopbackOverride: true)
        }
        #expect(throws: EndpointValidationError.self) {
            try GoogleEndpointResolver.resolve("http://127.0.0.1:8080/v1beta", allowLoopbackOverride: false)
        }

        let local = try GoogleEndpointResolver.resolve("http://127.0.0.1:18080/v1beta", allowLoopbackOverride: true)
        #expect(local.gatewayOrigin == "http://127.0.0.1:18080")
        #expect(local.realtimeWebSocketURL.scheme == "ws" && local.realtimeWebSocketURL.port == 18080)
        #expect(local.batchInteractionsURL.absoluteString == "http://127.0.0.1:18080/v1beta/interactions")
        #expect(local.diagnosticHTTPURL.absoluteString == "http://127.0.0.1:18080/v1beta/models/gemini-transcribe-live-1")
    }

    @Test("credentials read magpie providers.json google key then GEMINI_API_KEY, never GOOGLE_DECISION_API_KEY")
    func readOnlyCredentialPrecedence() {
        let engine = GoogleSpeechEngine()
        let cfg = QuillConfig()

        let magpieJSON = Data("""
        {
          "providers": [
            {"id": "openai", "key": "sk-other"},
            {"id": "google", "key": "AIzaMagpieKey1234", "decide": "https://custom.decide.example/v1"}
          ]
        }
        """.utf8)
        let bothSources = GoogleMemoryCredentialSources(
            env: ["GEMINI_API_KEY": "AIzaEnvKey5678", "GOOGLE_DECISION_API_KEY": "AIzaDecisionKey9999"],
            files: ["magpie/providers.json": magpieJSON]
        )
        let fromMagpie = engine.resolveCredentials(from: bothSources, config: cfg)
        #expect(fromMagpie.source == .magpieConfig)
        #expect(fromMagpie.apiKey == "AIzaMagpieKey1234")
        #expect(fromMagpie.baseURL == GoogleEndpointResolver.productionBaseURL)

        let presetJSON = Data(#"{"providers":[{"id":"custom","preset":"google","key":"AIzaPresetKey"}]}"#.utf8)
        let fromPreset = engine.resolveCredentials(
            from: GoogleMemoryCredentialSources(files: ["magpie/providers.json": presetJSON]),
            config: cfg
        )
        #expect(fromPreset.source == .magpieConfig && fromPreset.apiKey == "AIzaPresetKey")

        let envOnly = GoogleMemoryCredentialSources(env: ["GEMINI_API_KEY": "AIzaEnvOnly"])
        let fromEnv = engine.resolveCredentials(from: envOnly, config: cfg)
        #expect(fromEnv.source == .environment && fromEnv.apiKey == "AIzaEnvOnly")

        let decisionOnly = GoogleMemoryCredentialSources(env: ["GOOGLE_DECISION_API_KEY": "AIzaDecisionOnly"])
        #expect(engine.resolveCredentials(from: decisionOnly, config: cfg).source == .unset)

        let testIsolated = GoogleMemoryCredentialSources(
            isTestMode: true,
            env: ["GEMINI_API_KEY": "AIzaLeak"],
            files: ["magpie/providers.json": magpieJSON]
        )
        #expect(engine.resolveCredentials(from: testIsolated, config: cfg).source == .unset)
    }

    @Test("engine exposes descriptor, warm policy, and vocabulary-aware warm session key")
    func descriptorPolicyAndWarmKey() throws {
        let engine = GoogleSpeechEngine()
        #expect(engine.id == SpeechProviderID(staticValidated: "google"))
        #expect(engine.descriptor.realtimeModelName == "gemini-transcribe-live-1")
        #expect(engine.descriptor.batchModelName == "gemini-transcribe-1")
        #expect(!engine.descriptor.supportsCustomBaseURL)
        #expect(!engine.descriptor.supportsInlineKeyManagement)
        #expect(engine.descriptor.maxVocabularyTerms == 1_000)

        let policy = engine.warmSessionPolicy()
        #expect(policy.idleTTLSeconds == 90.0)
        #expect(policy.maxSessionAgeSeconds == 600.0)
        #expect(policy.minRemainingLifetimeForBorrowSeconds == 340.0)
        #expect(policy.maxBorrowAgeSeconds == 260.0)
        #expect(policy.maxTurnsPerSocket == 12)

        let req1 = SpeechRealtimeRequest(
            baseURL: GoogleEndpointResolver.productionBaseURL,
            apiKey: "AIzaSecret1",
            languageHints: OutputLanguage.auto.speechLanguageHints,
            vocabulary: ["Quill", "quill", " Kubernetes "]
        )
        let req2 = SpeechRealtimeRequest(
            baseURL: GoogleEndpointResolver.productionBaseURL,
            apiKey: "AIzaSecret1",
            languageHints: OutputLanguage.chinese.speechLanguageHints,
            vocabulary: ["Quill", "Kubernetes"]
        )
        let req3 = SpeechRealtimeRequest(
            baseURL: GoogleEndpointResolver.productionBaseURL,
            apiKey: "AIzaSecret1",
            languageHints: OutputLanguage.english.speechLanguageHints,
            vocabulary: ["Quill", "Kubernetes"]
        )
        let key1 = engine.warmSessionKey(for: req1)
        let key2 = engine.warmSessionKey(for: req2)
        let key3 = engine.warmSessionKey(for: req3)
        #expect(OutputLanguage.auto.speechLanguageHints == ["cmn-Hans-CN", "en-US"])
        #expect(OutputLanguage.chinese.speechLanguageHints == ["cmn-Hans-CN", "en-US"])
        #expect(OutputLanguage.english.speechLanguageHints == ["en-US"])
        #expect(key1 == key2)
        #expect(key1 != key3)
        #expect(!key1.apiKeyFingerprint.contains("AIzaSecret1"))
        #expect(try engine.validateBaseURL("https://generativelanguage.googleapis.com") == GoogleEndpointResolver.productionBaseURL)
    }

    @Test("probeRealtime handles ok, invalid endpoint, missing key, WS 1007, and 429 quota")
    func probeRealtimeMatrix() async {
        let engine = GoogleSpeechEngine()
        let transport = GoogleScriptedTransport()
        let sink = InMemorySpeechDiagnosticsSink()
        func runProbe(_ url: String, _ key: String?, _ src: CredentialSource) async -> SpeechProbeReport {
            await engine.probeRealtime(
                credentials: ResolvedSpeechCredentials(provider: engine.id, baseURL: url, apiKey: key, source: src),
                transport: transport,
                diagnostics: sink,
                timeoutSeconds: 1.0
            )
        }

        let wsOK = GoogleScriptedSession(incoming: [#"{"setupComplete":{}}"#])
        transport.session = wsOK
        let ok = await runProbe(GoogleEndpointResolver.productionBaseURL, "AIzaValidKey1234", .magpieConfig)
        #expect(ok.isRealtimeOK && ok.exitCodeValue == CLIExitCode.ok.rawValue)
        #expect(ok.batch == .skipped && ok.fastLlm == .skipped)
        #expect(transport.lastConnectHeaders["x-goog-api-key"] == "AIzaValidKey1234")
        #expect(wsOK.sent.count == 1 && wsOK.sent[0].contains("VERBATIM"))

        let badURL = await runProbe("https://evil.example/v1beta", "AIzaKey", .environment)
        #expect(badURL.failureKind == .invalidEndpoint)
        #expect(badURL.exitCodeValue == CLIExitCode.configOrAuthError.rawValue)

        let noKey = await runProbe(GoogleEndpointResolver.productionBaseURL, nil, .unset)
        #expect(noKey.failureKind == .missingCredentials)
        #expect(noKey.exitCodeValue == CLIExitCode.configOrAuthError.rawValue)

        transport.connectError = TransportError.connectionClosed(code: 1007, reason: "API key not valid")
        let invalidKey = await runProbe(GoogleEndpointResolver.productionBaseURL, "AIzaBadKey", .magpieConfig)
        #expect(invalidKey.failureKind == .invalidCredentials)
        #expect(invalidKey.exitCodeValue == CLIExitCode.configOrAuthError.rawValue)

        transport.connectError = TransportError.handshakeRejected(
            statusCode: 429, errorCode: "RESOURCE_EXHAUSTED", message: nil
        )
        let quota = await runProbe(GoogleEndpointResolver.productionBaseURL, "AIzaKey", .environment)
        #expect(quota.failureKind == .quotaOrRateLimited)
        #expect(quota.exitCodeValue == CLIExitCode.upstreamOrNetworkError.rawValue)
    }
}
