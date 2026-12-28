import Darwin
import Foundation
import QuillCore
import QuillPlatform
import Testing

@Suite("LarkyEndpointAndCreds")
struct LarkyEndpointAndCredsTests {
    @Test("normalizes root and /mai base URLs with intentional double /mai/mai WS path")
    func endpointNormalization() throws {
        let fromRoot = try LarkyEndpointResolver.resolve("https://larky.hexly.ai")
        #expect(fromRoot.gatewayOrigin == "https://larky.hexly.ai")
        #expect(fromRoot.maiRoutePrefix == "/mai")
        #expect(fromRoot.realtimeWebSocketURL.absoluteString ==
            "wss://larky.hexly.ai/mai/mai/v1/realtime?intent=transcription")
        #expect(fromRoot.batchTranscribeURL.absoluteString ==
            "https://larky.hexly.ai/mai/speechtotext/transcriptions:transcribe?api-version=2025-10-15")

        let fromPrefixed = try LarkyEndpointResolver.resolve("https://larky.hexly.ai/mai/")
        #expect(fromPrefixed == fromRoot)

        let fromLoopback = try LarkyEndpointResolver.resolve("http://127.0.0.1:8080/mai")
        #expect(fromLoopback.realtimeWebSocketURL.absoluteString ==
            "ws://127.0.0.1:8080/mai/mai/v1/realtime?intent=transcription")
    }

    @Test("rejects insecure, credentialed, query, metadata, and link-local URLs")
    func ssrfValidation() {
        #expect(throws: LarkyEndpointError.insecureScheme("http")) {
            _ = try LarkyEndpointResolver.resolve("http://example.com/mai")
        }
        #expect(throws: LarkyEndpointError.credentialsInURL) {
            _ = try LarkyEndpointResolver.resolve("https://user:pass@larky.hexly.ai")
        }
        #expect(throws: LarkyEndpointError.queryOrFragmentForbidden) {
            _ = try LarkyEndpointResolver.resolve("https://larky.hexly.ai/mai?api-key=leak")
        }
        #expect(throws: LarkyEndpointError.blockedHost("169.254.169.254")) {
            _ = try LarkyEndpointResolver.resolve("https://169.254.169.254/mai")
        }
        #expect(throws: LarkyEndpointError.blockedHost("metadata.google.internal")) {
            _ = try LarkyEndpointResolver.resolve("https://metadata.google.internal/mai")
        }
        #expect(LarkyEndpointResolver.maskAPIKey(nil) == "unset")
        #expect(LarkyEndpointResolver.maskAPIKey("ab") == "****")
        #expect(LarkyEndpointResolver.maskAPIKey("lky_NSGi12345678") == "lky_NSGi****")
    }

    @Test("EnvFileParser parses, upserts, and removes keys while preserving comments")
    func envFileParserRoundTrip() {
        let parsed = EnvFileParser.parse("""
        # comment
        export LARKY_BASE_URL="https://larky.hexly.ai"
        LARKY_API_KEY='lky_TestSecret1234'
        """)
        #expect(parsed["LARKY_BASE_URL"] == "https://larky.hexly.ai")
        #expect(parsed["LARKY_API_KEY"] == "lky_TestSecret1234")

        let upserted = EnvFileParser.upsert(
            contents: "# header\nexport LARKY_API_KEY=old\nEXTRA=1\n",
            updates: [("LARKY_BASE_URL", "https://larky.hexly.ai"), ("LARKY_API_KEY", "new_key")]
        )
        #expect(upserted.contains("# header") && upserted.contains("EXTRA=1"))
        #expect(upserted.contains("LARKY_API_KEY=new_key") && upserted.contains("LARKY_BASE_URL=https://larky.hexly.ai"))
        let removed = EnvFileParser.removing(contents: upserted, keys: ["LARKY_API_KEY"])
        #expect(!removed.contains("LARKY_API_KEY") && removed.contains("EXTRA=1"))
    }

    @Test("LarkyCredentialStore resolves, saves 0600 env file, deletes cleanly, and isolates test mode")
    func credentialStoreAndTestIsolation() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("quill-env-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let envFile = dir.appendingPathComponent("quill.env")
        try Data("LARKY_BASE_URL=https://larky.hexly.ai\nLARKY_API_KEY=lky_FileKey12345\n".utf8).write(to: envFile)

        let isolated = LarkyCredentialStore(
            isTestMode: true,
            environment: ["LARKY_API_KEY": "lky_ShouldBeIgnored"],
            envFileURL: envFile
        )
        #expect(isolated.resolve(preferredBaseURL: "https://larky.hexly.ai/mai").source == .unset)
        #expect(throws: CredentialStoreError.testModeBlocksCredentialWrite) {
            try isolated.saveKey("secret", forOrigin: "https://larky.hexly.ai")
        }
        #expect(throws: CredentialStoreError.testModeBlocksCredentialWrite) {
            try isolated.deleteKey(forOrigin: "https://larky.hexly.ai")
        }

        let prodStore = LarkyCredentialStore(isTestMode: false, environment: [:], envFileURL: envFile)
        let rFile = prodStore.resolve(preferredBaseURL: "https://larky.hexly.ai/mai")
        #expect(rFile.source == .envFile && rFile.maskedKey == "lky_File****")

        let missingEnvFile = dir.appendingPathComponent("missing.env")
        let prodFromEnv = LarkyCredentialStore(
            isTestMode: false,
            environment: ["LARKY_API_KEY": "lky_EnvKey123456"],
            envFileURL: missingEnvFile
        )
        #expect(prodFromEnv.resolve(preferredBaseURL: "https://larky.hexly.ai/mai").source == .environment)

        try prodStore.saveKey("lky_SavedKey99999", forOrigin: "https://larky.hexly.ai")
        let attrs = try FileManager.default.attributesOfItem(atPath: envFile.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let rSaved = prodStore.resolve(preferredBaseURL: "https://larky.hexly.ai/mai")
        #expect(rSaved.source == .envFile && rSaved.maskedKey == "lky_Save****")

        try prodStore.deleteKey(forOrigin: "https://larky.hexly.ai")
        #expect(prodStore.resolve(preferredBaseURL: "https://larky.hexly.ai/mai").source == .unset)

        let freshFile = dir.appendingPathComponent("sub/fresh.env")
        let freshStore = LarkyCredentialStore(isTestMode: false, environment: [:], envFileURL: freshFile)
        try freshStore.saveKey("lky_Fresh1234567", forOrigin: "https://larky.hexly.ai")
        try freshStore.deleteKey(forOrigin: "https://larky.hexly.ai")
        #expect(freshStore.resolve(preferredBaseURL: "https://larky.hexly.ai/mai").source == .unset)
    }

    @Test("Google Decision reads Magpie providers.json, falls back to env, isolates in test mode, and redacts AIza")
    func googleDecisionMagpieProvidersAndRedaction() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("quill-magpie-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let providersFile = dir.appendingPathComponent("providers.json")
        let providersJSON = #"""
        {"providers":[
            {"id":"openai","key":"sk-other"},
            {"id":"google","key":"AIzaSyMagpieKey1234567890123","decide":"https://generativelanguage.googleapis.com/v1beta"}
        ]}
        """#
        try Data(providersJSON.utf8).write(to: providersFile)

        let isolated = LarkyCredentialStore(
            isTestMode: true,
            environment: ["GEMINI_API_KEY": "AIzaSyIgnored12345678901234"],
            magpieProvidersURL: providersFile
        )
        #expect(isolated.resolveGoogleDecision().source == .unset)

        let fromMagpie = LarkyCredentialStore(
            isTestMode: false,
            environment: [:],
            magpieProvidersURL: providersFile
        )
        let resolved = fromMagpie.resolveGoogleDecision()
        #expect(resolved.source == .magpieConfig && resolved.maskedKey == "AIzaSyMa****")
        #expect(resolved.baseURL == "https://generativelanguage.googleapis.com/v1beta")

        let missingFile = dir.appendingPathComponent("missing.json")
        let fromEnv = LarkyCredentialStore(
            isTestMode: false,
            environment: ["GEMINI_API_KEY": "AIzaSyEnvKey12345678901234"],
            magpieProvidersURL: missingFile
        )
        #expect(fromEnv.resolveGoogleDecision().source == .environment)

        let unsetStore = LarkyCredentialStore(isTestMode: false, environment: [:], magpieProvidersURL: missingFile)
        #expect(unsetStore.resolveGoogleDecision().source == .unset)

        let presetFallback = #"""
        {"providers":[{"id":"custom","preset":"google","key":"AIzaSyPresetKey1234567890","gemini":"http://127.0.0.1:9000/v1beta"}]}
        """#
        let parsedPreset = MagpieProvidersParser.extractGoogleDecision(from: Data(presetFallback.utf8))
        #expect(parsedPreset?.baseURL == "http://127.0.0.1:9000/v1beta")
        #expect(MagpieProvidersParser.extractGoogleDecision(from: Data("{}".utf8)) == nil)
        let badURL = #"{"providers":[{"id":"google","key":"AIzaSyBadURLKey1234567890","decide":"http://evil.example.com"}]}"#
        #expect(MagpieProvidersParser.extractGoogleDecision(from: Data(badURL.utf8)) == nil)

        let redacted = ErrorSanitizer.redact("failed with key AIzaSyLeakSecretKey1234567890")
        #expect(!redacted.contains("AIzaSyLeak"))
    }

    @Test("ephemeral network adapter blocks external hosts and builds zero-cache config")
    func testModeBlocksExternalNetwork() async {
        let config = EphemeralNetworkAdapter.makeEphemeralConfiguration()
        #expect(config.urlCache == nil)
        #expect(config.httpCookieStorage == nil)
        #expect(config.urlCredentialStorage == nil)

        let errors: [TransportError] = [
            .testModeBlocksExternalHost("h"),
            .redirectBlocked(statusCode: 302),
            .invalidResponse,
            .connectionClosed(code: 1007, reason: "eof"),
            .networkTimeout,
            .networkUnreachable,
            .handshakeTimeout,
            .handshakeRejected(statusCode: 403, errorCode: "ip_not_allowed", message: "blocked"),
            .handshakeRejected(statusCode: 401, errorCode: "invalid_api_key", message: "bad"),
            .missingAPIKey
        ]
        for err in errors {
            #expect(!err.description.isEmpty)
        }

        let adapter = EphemeralNetworkAdapter(isTestMode: true)
        guard let url = URL(string: "wss://larky.hexly.ai/mai/mai/v1/realtime?intent=transcription") else {
            Issue.record("Invalid test URL")
            return
        }
        let req = EphemeralNetworkAdapter.makeRequest(url: url, headers: ["api-key": "test"], timeoutSeconds: 5)
        #expect(req.value(forHTTPHeaderField: "api-key") == "test")
        #expect(req.value(forHTTPHeaderField: "User-Agent")?.hasPrefix("Quill/") == true)
        await #expect(throws: TransportError.testModeBlocksExternalHost("larky.hexly.ai")) {
            _ = try await adapter.connect(url: url, headers: [:], timeoutSeconds: 1)
        }
        await #expect(throws: TransportError.testModeBlocksExternalHost("larky.hexly.ai")) {
            _ = try await adapter.post(url: url, headers: [:], body: Data(), timeoutSeconds: 1)
        }
        let diag = await adapter.diagnoseHTTP(url: url, headers: [:], timeoutSeconds: 1)
        #expect(diag == nil)
    }

    private static func startOneShotHTTP403Server() -> (fd: Int32, port: UInt16)? {
        let serverFD = socket(AF_INET, SOCK_STREAM, 0)
        guard serverFD >= 0 else { return nil }
        var reuse: Int32 = 1
        setsockopt(serverFD, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(serverFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(serverFD, 1) == 0 else {
            close(serverFD)
            return nil
        }
        var actual = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &actual) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(serverFD, $0, &len) }
        }
        let port = UInt16(bigEndian: actual.sin_port)
        DispatchQueue(label: "ai.hexly.quill.test.loopback").async {
            let clientFD = accept(serverFD, nil, nil)
            guard clientFD >= 0 else { return }
            defer { close(clientFD) }
            var reqBuf = [UInt8](repeating: 0, count: 1_024)
            _ = recv(clientFD, &reqBuf, reqBuf.count, 0)
            let body = "{\"error\":{\"code\":\"ip_not_allowed\",\"message\":\"denied\"}}"
            let resp = "HTTP/1.1 403 Forbidden\r\nContent-Type: application/json\r\n"
                + "Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            resp.withCString { ptr in _ = send(clientFD, ptr, strlen(ptr), 0) }
        }
        return (serverFD, port)
    }

    @Test("diagnoseHTTP hits local loopback server and builds WS task")
    func loopbackDiagnoseHTTP() async throws {
        guard let server = Self.startOneShotHTTP403Server() else {
            Issue.record("Failed to bind loopback server")
            return
        }
        defer { close(server.fd) }
        let adapter = EphemeralNetworkAdapter(isTestMode: true)
        guard let httpURL = URL(string: "http://127.0.0.1:\(server.port)/mai/mai/v1/realtime?intent=transcription"),
              let wsURL = URL(string: "ws://127.0.0.1:\(server.port)/mai/mai/v1/realtime?intent=transcription") else {
            Issue.record("Invalid loopback URL")
            return
        }
        let result = await adapter.diagnoseHTTP(url: httpURL, headers: ["api-key": "test"], timeoutSeconds: 3)
        #expect(result?.statusCode == 403)
        if let postServer = Self.startOneShotHTTP403Server() {
            defer { close(postServer.fd) }
            if let postURL = URL(string: "http://127.0.0.1:\(postServer.port)/v1/chat/completions") {
                let posted = try await adapter.post(
                    url: postURL,
                    headers: ["Content-Type": "application/json"],
                    body: Data("{}".utf8),
                    timeoutSeconds: 3
                )
                #expect(posted.statusCode == 403)
            }
        }
        let ws = try await adapter.connect(url: wsURL, headers: ["api-key": "test"], timeoutSeconds: 2)
        ws.close(normal: true)
    }
}
