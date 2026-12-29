import Darwin
import Foundation
import QuillCore
import QuillPlatform
import Testing

@Suite("PlatformCredentialsAndNetwork")
struct LarkyEndpointAndCredsTests {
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

    @Test("LocalSpeechCredentialSources reads/writes 0600 files, deletes cleanly, and isolates test mode")
    func credentialSourcesAndTestIsolation() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("quill-cred-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let isolated = LocalSpeechCredentialSources(
            isTestMode: true,
            environment: ["LARKY_API_KEY": "lky_ShouldBeIgnored"],
            configRootURL: dir
        )
        #expect(isolated.environmentValue(forKey: "LARKY_API_KEY") == nil)
        #expect(isolated.readPrivateFileUTF8(at: "larky/keys/quill.env") == nil)
        #expect(throws: CredentialStoreError.testModeBlocksCredentialWrite) {
            try isolated.writePrivateFileAtomically(Data("x".utf8), at: "larky/keys/quill.env")
        }
        #expect(throws: CredentialStoreError.testModeBlocksCredentialWrite) {
            try isolated.removePrivateFileIfPresent(at: "larky/keys/quill.env")
        }

        let prod = LocalSpeechCredentialSources(
            isTestMode: false,
            environment: ["LARKY_API_KEY": "lky_EnvKey123456"],
            configRootURL: dir
        )
        #expect(prod.environmentValue(forKey: "LARKY_API_KEY") == "lky_EnvKey123456")
        try prod.writePrivateFileAtomically(Data("LARKY_API_KEY=lky_Saved123\n".utf8), at: "larky/keys/quill.env")
        let writtenURL = dir.appendingPathComponent("larky/keys/quill.env")
        let attrs = try FileManager.default.attributesOfItem(atPath: writtenURL.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(prod.readPrivateFileUTF8(at: "larky/keys/quill.env")?.contains("lky_Saved123") == true)

        // Path traversal is refused cleanly.
        #expect(prod.readPrivateFileData(at: "../outside") == nil)
        #expect(throws: CredentialStoreError.writeFailed(EINVAL)) {
            try prod.writePrivateFileAtomically(Data("x".utf8), at: "/abs/path")
        }

        try prod.removePrivateFileIfPresent(at: "larky/keys/quill.env")
        #expect(prod.readPrivateFileUTF8(at: "larky/keys/quill.env") == nil)
    }

    @Test("Google Decision reads Magpie providers.json, falls back to env, isolates in test mode, and redacts AIza")
    func googleDecisionMagpieProvidersAndRedaction() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("quill-magpie-\(UUID().uuidString)")
        let magpieDir = dir.appendingPathComponent("magpie", isDirectory: true)
        try FileManager.default.createDirectory(at: magpieDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let providersFile = magpieDir.appendingPathComponent("providers.json")
        let providersJSON = #"""
        {"providers":[
            {"id":"openai","key":"sk-other"},
            {"id":"google","key":"AIzaSyMagpieKey1234567890123","decide":"https://generativelanguage.googleapis.com/v1beta"}
        ]}
        """#
        try Data(providersJSON.utf8).write(to: providersFile)

        let isolated = LocalSpeechCredentialSources(
            isTestMode: true,
            environment: ["GEMINI_API_KEY": "AIzaSyIgnored12345678901234"],
            configRootURL: dir
        )
        #expect(isolated.resolveGoogleDecision().source == .unset)

        let fromMagpie = LocalSpeechCredentialSources(isTestMode: false, environment: [:], configRootURL: dir)
        let resolved = fromMagpie.resolveGoogleDecision()
        #expect(resolved.source == .magpieConfig && resolved.maskedKey == "AIzaSyMa****")
        #expect(resolved.baseURL == "https://generativelanguage.googleapis.com/v1beta")

        let emptyDir = FileManager.default.temporaryDirectory.appendingPathComponent("quill-empty-\(UUID().uuidString)")
        let fromEnv = LocalSpeechCredentialSources(
            isTestMode: false,
            environment: ["GEMINI_API_KEY": "AIzaSyEnvKey12345678901234"],
            configRootURL: emptyDir
        )
        #expect(fromEnv.resolveGoogleDecision().source == .environment)

        let unsetStore = LocalSpeechCredentialSources(isTestMode: false, environment: [:], configRootURL: emptyDir)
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
        for err in errors { #expect(!err.description.isEmpty) }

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
