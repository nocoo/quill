import Foundation
import QuillCore
import QuillPlatform
import Testing

private struct MockSpeechEngine: SpeechProviderEngine {
    let id: SpeechProviderID
    let descriptor: SpeechProviderDescriptor

    init(id: SpeechProviderID, name: String) {
        self.id = id
        self.descriptor = SpeechProviderDescriptor(
            id: id,
            displayName: name,
            shortName: name,
            realtimeModelName: "\(name)-RT",
            batchModelName: "\(name)-Batch",
            supportsRealtimeVocabulary: true,
            maxVocabularyTerms: 1_000,
            supportsCustomBaseURL: false,
            supportsInlineKeyManagement: false,
            credentialSourceHint: "mock"
        )
    }

    func validateBaseURL(_ rawBaseURL: String) throws -> String {
        try EndpointSafetyValidator.validateBaseURL(rawBaseURL).origin
    }

    func resolveCredentials(
        from sources: any SpeechCredentialSourceAccess,
        config: QuillConfig
    ) -> ResolvedSpeechCredentials {
        ResolvedSpeechCredentials(provider: id, baseURL: config.larkyBaseURL, apiKey: nil, source: .unset)
    }

    func warmSessionPolicy() -> WarmSessionPolicy { WarmSessionPolicy() }

    func warmSessionKey(for request: SpeechRealtimeRequest) -> SpeechWarmSessionKey {
        SpeechWarmSessionKey(
            provider: id,
            normalizedOrigin: request.baseURL,
            routeKey: "/rt",
            apiKeyFingerprint: EndpointSafetyValidator.sha256Hex(request.apiKey),
            language: request.language,
            vocabularyFingerprint: SpeechVocabularyNormalizer.fingerprint(of: request.vocabulary)
        )
    }

    func openWarmSession(
        request: SpeechRealtimeRequest,
        transport: any RealtimeWebSocketTransport,
        clock: any SpeechMonotonicClock,
        diagnostics: (any SpeechDiagnosticsSink)?
    ) async throws -> SpeechReusableSession {
        let url = URL(string: "wss://mock.example.com/rt") ?? URL(fileURLWithPath: "/")
        let ws = try await transport.connect(url: url, headers: [:], timeoutSeconds: 1.0)
        return SpeechReusableSession(
            key: warmSessionKey(for: request),
            policy: warmSessionPolicy(),
            session: ws,
            hooks: SpeechReusableSessionHooks { $0.contains("ready") ? .ready : .ignore },
            clock: clock,
            alreadyReady: true
        )
    }

    func makeRealtimeClient(context: SpeechRealtimeClientContext) -> any RealtimeDictationClient {
        MaiRealtimeStreamClient(
            config: MaiRealtimeConfig(baseURL: context.request.baseURL, apiKey: context.request.apiKey),
            transport: context.transport
        )
    }

    func makeBatchClient(
        request: SpeechBatchRequest,
        transport: any BatchHTTPTransport,
        diagnostics: (any SpeechDiagnosticsSink)?,
        sessionToken: UInt64?
    ) -> any BatchTranscriptionClient {
        MaiBatchTranscribeClient(
            config: MaiBatchConfig(baseURL: request.baseURL, apiKey: request.apiKey),
            transport: transport
        )
    }

    func probeRealtime(
        credentials: ResolvedSpeechCredentials,
        transport: any RealtimeWebSocketTransport,
        diagnostics: (any SpeechDiagnosticsSink)?,
        timeoutSeconds: TimeInterval
    ) async -> SpeechProbeReport {
        SpeechProbeReport(
            provider: id,
            gatewayOrigin: credentials.baseURL,
            keySource: credentials.source.rawValue,
            maskedKey: credentials.maskedKey,
            realtime: ProbeCheckResult(status: "ok", latencyMs: 10),
            exitCodeValue: CLIExitCode.ok.rawValue
        )
    }
}

@Suite("SpeechFoundation")
struct SpeechFoundationTests {
    @Test("SpeechProviderID validates syntax, round-trips JSON, and rejects malformed values")
    func providerIDValidationAndCodable() throws {
        #expect(SpeechProviderID.mai.rawValue == "mai")
        #expect(SpeechProviderID.defaultID == .mai)
        #expect(SpeechProviderID(rawValue: "  Google_1-beta ")?.rawValue == "google_1-beta")
        #expect(SpeechProviderID(rawValue: "") == nil)
        #expect(SpeechProviderID(rawValue: "-leading-dash") == nil)
        #expect(SpeechProviderID(rawValue: "bad/slash") == nil)
        #expect(SpeechProviderID(rawValue: String(repeating: "a", count: 33)) == nil)

        let google = SpeechProviderID(staticValidated: "google")
        #expect(google.description == "google")
        let encoded = try JSONEncoder().encode(google)
        let decoded = try JSONDecoder().decode(SpeechProviderID.self, from: encoded)
        #expect(decoded == google)

        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(SpeechProviderID.self, from: Data("\"bad/id\"".utf8))
        }
    }

    @Test("SpeechVocabularyNormalizer deduplicates, preserves casing, caps terms, and hashes deterministically")
    func vocabularyNormalizationAndFingerprint() {
        let terms = ["  Quill ", "quill", "", "   ", "Kubernetes", "BigQuery", "KUBERNETES", "Swift"]
        let normalized = SpeechVocabularyNormalizer.normalize(terms: terms, providerLimit: 3)
        #expect(normalized == ["Quill", "Kubernetes", "BigQuery"])
        #expect(SpeechVocabularyNormalizer.normalize(terms: terms, providerLimit: 0).isEmpty)
        #expect(SpeechVocabularyNormalizer.fingerprint(of: []).isEmpty)
        let fp1 = SpeechVocabularyNormalizer.fingerprint(of: normalized)
        let fp2 = SpeechVocabularyNormalizer.fingerprint(of: ["Quill", "Kubernetes", "BigQuery"])
        let fp3 = SpeechVocabularyNormalizer.fingerprint(of: ["BigQuery", "Quill", "Kubernetes"])
        #expect(fp1 == fp2 && fp1 != fp3 && fp1.count == 64)
    }

    @Test("EndpointSafetyValidator enforces SSRF rules and normalized cross-scheme origins")
    func endpointSafetyAndOriginNormalization() throws {
        let validated = try EndpointSafetyValidator.validateBaseURL("https://generativelanguage.googleapis.com/v1beta/")
        #expect(validated.scheme == "https" && validated.wsScheme == "wss")
        #expect(validated.origin == "https://generativelanguage.googleapis.com")
        #expect(validated.trimmedPath == "v1beta")
        #expect(validated.normalizedOrigin.originString == "https://generativelanguage.googleapis.com")

        let loopback = try EndpointSafetyValidator.validateBaseURL("http://127.0.0.1:8443/v1beta")
        #expect(loopback.wsScheme == "ws" && loopback.port == 8443)
        #expect(loopback.normalizedOrigin.originString == "http://127.0.0.1:8443")

        let ipv6Loopback = try EndpointSafetyValidator.validateBaseURL("http://[::1]:9000")
        #expect(ipv6Loopback.formattedHost == "[::1]")
        #expect(ipv6Loopback.normalizedOrigin.originString == "http://[::1]:9000")

        #expect(throws: EndpointValidationError.invalidURL("not a url")) {
            _ = try EndpointSafetyValidator.validateBaseURL("not a url")
        }
        #expect(throws: EndpointValidationError.insecureScheme("http")) {
            _ = try EndpointSafetyValidator.validateBaseURL("http://example.com")
        }
        #expect(throws: EndpointValidationError.credentialsInURL) {
            _ = try EndpointSafetyValidator.validateBaseURL("https://u:p@example.com")
        }
        #expect(throws: EndpointValidationError.queryOrFragmentForbidden) {
            _ = try EndpointSafetyValidator.validateBaseURL("https://example.com?key=1")
        }
        #expect(throws: EndpointValidationError.blockedHost("0.0.0.0")) {
            _ = try EndpointSafetyValidator.validateBaseURL("https://0.0.0.0")
        }
        #expect(throws: EndpointValidationError.blockedHost("metadata.google.internal")) {
            _ = try EndpointSafetyValidator.validateBaseURL("https://metadata.google.internal")
        }
        #expect(throws: EndpointValidationError.blockedHost("169.254.169.254")) {
            _ = try EndpointSafetyValidator.validateBaseURL("https://169.254.169.254")
        }
        let errs: [EndpointValidationError] = [
            .invalidURL("x"), .insecureScheme("ftp"), .credentialsInURL,
            .queryOrFragmentForbidden, .blockedHost("0.0.0.0")
        ]
        #expect(errs.allSatisfy { !$0.description.isEmpty })
    }

    @Test("EndpointSafetyValidator compares cross-scheme origins and masks API keys")
    func originComparisonAndMasking() {
        if let wss = URL(string: "wss://generativelanguage.googleapis.com:443/ws/path"),
           let https = URL(string: "https://generativelanguage.googleapis.com/v1beta/models"),
           let otherPort = URL(string: "https://generativelanguage.googleapis.com:8443/v1beta"),
           let ftp = URL(string: "ftp://example.com") {
            #expect(EndpointSafetyValidator.isSameTransportOrigin(wss, https))
            #expect(!EndpointSafetyValidator.isSameTransportOrigin(wss, otherPort))
            #expect(!EndpointSafetyValidator.isSameTransportOrigin(wss, ftp))
        }
        if let ws = URL(string: "ws://127.0.0.1:8080/ws"),
           let http = URL(string: "http://127.0.0.1:8080/http") {
            #expect(EndpointSafetyValidator.isSameTransportOrigin(ws, http))
        }
        #expect(EndpointSafetyValidator.maskAPIKey(nil) == "unset")
        #expect(EndpointSafetyValidator.maskAPIKey("abc") == "****")
        #expect(EndpointSafetyValidator.maskAPIKey("AQ.Ab8R1234567890") == "AQ.Ab8R1****")
    }

    @Test("ErrorSanitizer redacts lky_ and AQ. credentials in messages and embedded URLs")
    func errorSanitizerRedactsNewPrefixes() {
        let msg = "failed lky_SecretToken9999 and AQ.Ab8RSuperSecretKey1234567890"
        let cleaned = ErrorSanitizer.redact(msg)
        #expect(!cleaned.contains("lky_Secret"))
        #expect(!cleaned.contains("AQ.Ab8R"))

        let urlMsg = ErrorSanitizer.endpointSummary("https://example.com/AQ.Ab8RSuperSecretKey1234567890/ws")
        #expect(!urlMsg.contains("AQ.Ab8R"))
    }

    @Test("SpeechEngineRegistry enforces uniqueness, ordering, and alternate lookup")
    func engineRegistryContracts() throws {
        let mai = MockSpeechEngine(id: .mai, name: "MAI")
        let google = MockSpeechEngine(id: SpeechProviderID(staticValidated: "google"), name: "Gemini")
        let registry = SpeechEngineRegistry.makeValidated([mai, google])
        #expect(registry.registeredIDs == [.mai, SpeechProviderID(staticValidated: "google")])
        #expect(registry.allDescriptors.map(\.shortName) == ["MAI", "Gemini"])
        #expect(registry.engine(for: .mai)?.id == .mai)
        #expect(registry.descriptor(for: SpeechProviderID(staticValidated: "google"))?.shortName == "Gemini")
        #expect(registry.alternateEngines(excluding: .mai).map(\.id) == [SpeechProviderID(staticValidated: "google")])

        #expect(throws: SpeechEngineRegistryError.duplicateProviderID(.mai)) {
            _ = try SpeechEngineRegistry(engines: [mai, mai])
        }

        let creds = ResolvedSpeechCredentials(provider: .mai, baseURL: "https://x.test", apiKey: "k123456", source: .envFile)
        #expect(creds.isConfigured && creds.maskedKey == "k12****")
        let snap = SpeechSessionSnapshot(
            providerID: .mai,
            descriptor: mai.descriptor,
            engineMode: .hybrid,
            hybridMergeStrategy: .llmMerge,
            credentials: creds,
            effectiveVocabulary: ["Quill"],
            vocabularyMappings: [],
            config: QuillConfig()
        )
        #expect(snap.providerID == .mai)
        let probe = SpeechProbeReport(
            provider: .mai,
            gatewayOrigin: "https://x.test",
            keySource: "file",
            maskedKey: "k12****",
            realtime: ProbeCheckResult(status: "ok", latencyMs: 40),
            exitCodeValue: 0
        )
        #expect(probe.isRealtimeOK && probe.batch == .skipped && probe.fastLlm == .skipped)
    }

    @Test("SpeechErrorPresenter covers all 15 failure kinds with actionable jargon-free guidance")
    func errorPresenterFullMatrix() {
        let googleID = SpeechProviderID(staticValidated: "google")
        let ctxWithAlt = SpeechErrorPresentationContext(
            providerName: "MAI",
            alternateProviderID: googleID,
            alternateProviderName: "Google",
            alternateConfigured: true
        )
        let ctxNoAlt = SpeechErrorPresentationContext(providerName: "Google", alternateConfigured: false)

        for kind in SpeechFailureKind.allCases {
            let failure = SpeechFailure(provider: .mai, stage: .handshake, kind: kind)
            let alert = SpeechErrorPresenter.present(failure: failure, context: ctxWithAlt)
            #expect(!alert.detailGuidance.isEmpty)
            if kind == .cancelled {
                #expect(alert.islandMessage == nil)
            } else {
                #expect(alert.islandMessage != nil)
                #expect(!(alert.islandMessage?.contains("ip_not_allowed") ?? false))
                #expect(!(alert.islandMessage?.contains("NSURLError") ?? false))
            }
        }

        let quotaWithAlt = SpeechErrorPresenter.present(
            failure: SpeechFailure(provider: .mai, stage: .stream, kind: .quotaOrRateLimited, httpStatus: 429),
            context: ctxWithAlt
        )
        let quotaNoAlt = SpeechErrorPresenter.present(
            failure: SpeechFailure(provider: googleID, stage: .batch, kind: .quotaOrRateLimited, httpStatus: 429),
            context: ctxNoAlt
        )
        #expect(quotaWithAlt.suggestedAction == .switchProvider(googleID))
        #expect(quotaWithAlt.islandMessage?.contains("Google") == true)
        #expect(quotaNoAlt.suggestedAction == .retry && quotaNoAlt.islandMessage?.contains("MAI") == false)

        let googleMissing = SpeechErrorPresenter.present(
            failure: SpeechFailure(provider: googleID, stage: .credentials, kind: .missingCredentials),
            context: ctxNoAlt
        )
        let googleInvalid = SpeechErrorPresenter.present(
            failure: SpeechFailure(provider: googleID, stage: .handshake, kind: .invalidCredentials, wsCloseCode: 1007),
            context: ctxNoAlt
        )
        #expect(googleMissing.islandMessage?.contains("Magpie") == true)
        #expect(googleInvalid.detailGuidance.contains("Magpie"))

        let picked = SpeechErrorPresenter.highestPriorityFailure(in: [
            SpeechFailure(provider: .mai, stage: .finish, kind: .cancelled),
            SpeechFailure(provider: .mai, stage: .batch, kind: .networkUnavailable),
            SpeechFailure(provider: .mai, stage: .handshake, kind: .quotaOrRateLimited)
        ])
        #expect(picked?.kind == .quotaOrRateLimited)
        #expect(SpeechErrorPresenter.highestPriorityFailure(
            in: [SpeechFailure(provider: .mai, stage: .finish, kind: .cancelled)]
        ) == nil)
    }

    @Test("MagpieProvidersParser.extractGoogleSpeechKey isolates key without trusting decide URL")
    func googleSpeechKeyParser() {
        let json = #"{"providers":[{"id":"google","key":"  AQ.Ab8RTestKey9999  ","decide":"http://evil.local"}]}"#
        #expect(MagpieProvidersParser.extractGoogleSpeechKey(from: Data(json.utf8)) == "AQ.Ab8RTestKey9999")
        let emptyKey = #"{"providers":[{"id":"google","key":"   "}]}"#
        #expect(MagpieProvidersParser.extractGoogleSpeechKey(from: Data(emptyKey.utf8)) == nil)
        #expect(MagpieProvidersParser.extractGoogleSpeechKey(from: Data("{}".utf8)) == nil)
    }

    @Test("LocalSpeechCredentialSources isolates test mode and writes 0600 private files")
    func localCredentialSources() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("quill-credsrc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let isolated = LocalSpeechCredentialSources(
            isTestMode: true,
            environment: ["GEMINI_API_KEY": "AQ.Ab8RShouldIgnore"],
            configRootURL: dir
        )
        #expect(isolated.environmentValue(forKey: "GEMINI_API_KEY") == nil)
        #expect(isolated.readPrivateFileUTF8(at: "magpie/providers.json") == nil)
        #expect(throws: CredentialStoreError.testModeBlocksCredentialWrite) {
            try isolated.writePrivateFileAtomically(Data("x".utf8), at: "larky/keys/quill.env")
        }
        #expect(throws: CredentialStoreError.testModeBlocksCredentialWrite) {
            try isolated.removePrivateFileIfPresent(at: "larky/keys/quill.env")
        }

        let live = LocalSpeechCredentialSources(
            isTestMode: false,
            environment: ["GEMINI_API_KEY": "  AQ.Ab8RLiveKey  "],
            configRootURL: dir
        )
        #expect(live.environmentValue(forKey: "GEMINI_API_KEY") == "AQ.Ab8RLiveKey")
        try live.writePrivateFileAtomically(Data("LARKY_API_KEY=lky_123\n".utf8), at: "larky/keys/quill.env")
        #expect(live.readPrivateFileUTF8(at: "larky/keys/quill.env") == "LARKY_API_KEY=lky_123\n")
        let filePath = dir.appendingPathComponent("larky/keys/quill.env").path
        let attrs = try FileManager.default.attributesOfItem(atPath: filePath)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        try live.removePrivateFileIfPresent(at: "larky/keys/quill.env")
        #expect(live.readPrivateFileData(at: "larky/keys/quill.env") == nil)
        #expect(live.readPrivateFileData(at: "../escape") == nil)
        #expect(live.readPrivateFileData(at: "/etc/passwd") == nil)
    }

    @Test("SpeechDiagnosticLogger isolates test mode and rotates 0600 JSONL cleanly")
    func diagnosticLoggerRotationAndZeroLeak() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("quill-diag-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let testPaths = QuillPaths(configDirectory: dir.appendingPathComponent("testmode"), isTestMode: true)
        let testLogger = SpeechDiagnosticLogger(paths: testPaths)
        let quotaErr = SpeechFailure(
            provider: .mai, stage: .handshake, kind: .quotaOrRateLimited, reason: .rateLimited, httpStatus: 429
        )
        testLogger.recordFailure(quotaErr, kind: .handshakeFailed, sessionToken: 1, latencyMs: 120)
        testLogger.flushForTesting()
        #expect(testLogger.recentEvents(limit: 10).count == 1)
        #expect(!FileManager.default.fileExists(atPath: testPaths.speechLogFile.path))
        #expect(testLogger.readPersistedTail(limit: 10).events.isEmpty)

        let diskPaths = QuillPaths(configDirectory: dir.appendingPathComponent("disk"), isTestMode: false)
        let diskLogger = SpeechDiagnosticLogger(
            paths: diskPaths, enableDiskLogging: true, ringCapacity: 5, queueCapacity: 4, maxFileBytes: 450
        )
        for idx in 0..<10 {
            diskLogger.record(SpeechDiagnosticEvent(
                sessionToken: UInt64(idx),
                provider: .mai,
                stage: .finish,
                severity: idx % 2 == 0 ? .info : .error,
                kind: idx % 2 == 0 ? .finishSucceeded : .finishFailed,
                reason: idx % 2 == 0 ? .none : .drainTimeout,
                latencyMs: 100 + idx
            ))
        }
        diskLogger.flushForTesting()
        #expect(diskLogger.recentEvents(limit: 10).count == 5)
        #expect(FileManager.default.fileExists(atPath: diskPaths.speechLogFile.path))
        #expect(FileManager.default.fileExists(atPath: diskPaths.speechLogArchiveFile.path))
        let handle = try FileHandle(forWritingTo: diskPaths.speechLogFile)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"truncated\":".utf8))
        try handle.close()
        #expect(!diskLogger.readPersistedTail(limit: 20).events.isEmpty)
        let rawCurrent = (try? String(contentsOf: diskPaths.speechLogFile, encoding: .utf8)) ?? ""
        let rawArchive = (try? String(contentsOf: diskPaths.speechLogArchiveFile, encoding: .utf8)) ?? ""
        let combined = rawCurrent + rawArchive
        for forbidden in ["AQ.", "lky_", "AIza", "transcript", "audio/wav", "selected_text"] {
            #expect(!combined.contains(forbidden))
        }
    }

    @Test("InMemorySpeechDiagnosticsSink bounds ring capacity cleanly")
    func inMemoryDiagnosticsRing() {
        let memSink = InMemorySpeechDiagnosticsSink(capacity: 2)
        memSink.record(SpeechDiagnosticEvent(provider: .mai, stage: .connect, severity: .info, kind: .connectStarted))
        memSink.record(
            SpeechDiagnosticEvent(provider: .mai, stage: .handshake, severity: .info, kind: .handshakeSucceeded)
        )
        memSink.record(SpeechDiagnosticEvent(provider: .mai, stage: .finish, severity: .warning, kind: .finishPartial))
        #expect(memSink.snapshot(limit: 5).events.count == 2)
        #expect(memSink.recentEvents(limit: 0).isEmpty)
    }

    @Test("EphemeralNetworkAdapter.mapTransportError maps timeout, offline, and passthrough errors")
    func mapTransportErrors() {
        #expect(EphemeralNetworkAdapter.mapTransportError(URLError(.timedOut)) == .networkTimeout)
        #expect(EphemeralNetworkAdapter.mapTransportError(URLError(.notConnectedToInternet)) == .networkUnreachable)
        #expect(EphemeralNetworkAdapter.mapTransportError(URLError(.dnsLookupFailed)) == .networkUnreachable)
        #expect(EphemeralNetworkAdapter.mapTransportError(TransportError.handshakeTimeout) == .handshakeTimeout)
        let other = EphemeralNetworkAdapter.mapTransportError(URLError(.cancelled))
        if case .connectionClosed = other { } else { Issue.record("Expected connectionClosed") }
    }
}
