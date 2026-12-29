import Foundation
import QuillCore

final class InMemorySpeechCredentialSources: SpeechCredentialSourceAccess, @unchecked Sendable {
    private let lock = NSLock()
    let isTestMode: Bool
    private var env: [String: String]
    private var files: [String: Data]
    var shouldThrow = false
    var savedWrites: [(path: String, data: Data)] = []
    var deletedPaths: [String] = []

    init(isTestMode: Bool = false, env: [String: String] = [:], files: [String: Data] = [:]) {
        self.isTestMode = isTestMode
        self.env = env
        self.files = files
    }

    static func withDefaultKey(_ key: String? = "stub_api_key_1234") -> InMemorySpeechCredentialSources {
        if let key {
            return InMemorySpeechCredentialSources(env: ["STUB_SPEECH_KEY": key])
        }
        return InMemorySpeechCredentialSources()
    }

    func setKey(_ key: String?) {
        lock.withLock {
            if let key {
                env["STUB_SPEECH_KEY"] = key
            } else {
                env.removeValue(forKey: "STUB_SPEECH_KEY")
            }
        }
    }

    func environmentValue(forKey key: String) -> String? {
        guard !isTestMode else { return nil }
        return lock.withLock { env[key] }
    }

    func readPrivateFileUTF8(at relativeConfigPath: String) -> String? {
        guard let data = readPrivateFileData(at: relativeConfigPath) else { return nil }
        return String(bytes: data, encoding: .utf8)
    }

    func readPrivateFileData(at relativeConfigPath: String) -> Data? {
        guard !isTestMode else { return nil }
        return lock.withLock { files[relativeConfigPath] }
    }

    func writePrivateFileAtomically(_ data: Data, at relativeConfigPath: String) throws {
        if lock.withLock({ shouldThrow }) { throw ConfigError.lockTimeout }
        lock.withLock {
            files[relativeConfigPath] = data
            savedWrites.append((relativeConfigPath, data))
        }
    }

    func removePrivateFileIfPresent(at relativeConfigPath: String) throws {
        if lock.withLock({ shouldThrow }) { throw ConfigError.lockTimeout }
        lock.withLock {
            files.removeValue(forKey: relativeConfigPath)
            deletedPaths.append(relativeConfigPath)
        }
    }
}

struct NoopCoreSpeechTransport: RealtimeWebSocketTransport, BatchHTTPTransport, Sendable {
    func connect(
        url: URL,
        headers: [String: String],
        timeoutSeconds: TimeInterval
    ) async throws -> any RealtimeWebSocketSession {
        throw TransportError.connectionClosed(code: nil, reason: "noop")
    }

    func diagnoseHTTP(
        url: URL,
        headers: [String: String],
        timeoutSeconds: TimeInterval
    ) async -> (statusCode: Int, body: Data)? {
        nil
    }

    func post(
        url: URL,
        headers: [String: String],
        body: Data,
        timeoutSeconds: TimeInterval
    ) async throws -> (statusCode: Int, body: Data) {
        throw TransportError.invalidResponse
    }
}

struct CoreStubBatchClient: BatchTranscriptionClient, Sendable {
    let result: RealtimeTranscriptResult
    func transcribe(wavData: Data) async -> RealtimeTranscriptResult { result }
}

struct CoreStubRealtimeClient: RealtimeDictationClient, Sendable {
    let result: RealtimeTranscriptResult
    let startError: Error?
    let waitError: Error?

    init(
        result: RealtimeTranscriptResult = .empty,
        startError: Error? = nil,
        waitError: Error? = nil
    ) {
        self.result = result
        self.startError = startError
        self.waitError = waitError
    }

    func start() async throws {
        if let startError { throw startError }
    }

    func waitUntilReady() async throws {
        if let waitError { throw waitError }
    }

    func appendPCM(_ data: Data) async {}
    func commitSegment() async {}
    func finish() async -> RealtimeTranscriptResult { result }
    func abort() async {}
}

final class CoreStubSpeechEngine: SpeechCredentialEditableEngine, @unchecked Sendable {
    let id: SpeechProviderID
    let descriptor: SpeechProviderDescriptor
    let envKeyName: String
    let fileRelativePath: String
    let realtimeFactory: (@Sendable (SpeechRealtimeClientContext) -> any RealtimeDictationClient)?
    let batchFactory: (@Sendable (SpeechBatchRequest) -> any BatchTranscriptionClient)?

    init(
        id: SpeechProviderID = .mai,
        shortName: String = "MAI",
        envKeyName: String = "STUB_SPEECH_KEY",
        fileRelativePath: String = "stub/key.env",
        realtimeFactory: (@Sendable (SpeechRealtimeClientContext) -> any RealtimeDictationClient)? = nil,
        batchFactory: (@Sendable (SpeechBatchRequest) -> any BatchTranscriptionClient)? = nil
    ) {
        self.id = id
        self.envKeyName = envKeyName
        self.fileRelativePath = fileRelativePath
        self.descriptor = SpeechProviderDescriptor(
            id: id,
            displayName: "\(shortName) Test Engine",
            shortName: shortName,
            realtimeModelName: "\(shortName)-RT",
            batchModelName: "\(shortName)-Batch",
            supportsRealtimeVocabulary: true,
            maxVocabularyTerms: 500,
            supportsCustomBaseURL: true,
            supportsInlineKeyManagement: true,
            credentialSourceHint: "Test stub"
        )
        self.realtimeFactory = realtimeFactory
        self.batchFactory = batchFactory
    }

    func validateBaseURL(_ rawBaseURL: String) throws -> String {
        try EndpointSafetyValidator.validateBaseURL(rawBaseURL).origin
    }

    func resolveCredentials(
        from sources: any SpeechCredentialSourceAccess,
        config: QuillConfig
    ) -> ResolvedSpeechCredentials {
        if let content = sources.readPrivateFileUTF8(at: fileRelativePath),
           let key = EnvFileParser.parse(content)["API_KEY"], !key.isEmpty {
            return ResolvedSpeechCredentials(provider: id, baseURL: config.larkyBaseURL, apiKey: key, source: .envFile)
        }
        if let key = sources.environmentValue(forKey: envKeyName), !key.isEmpty {
            return ResolvedSpeechCredentials(
                provider: id,
                baseURL: config.larkyBaseURL,
                apiKey: key,
                source: .environment
            )
        }
        return ResolvedSpeechCredentials(provider: id, baseURL: config.larkyBaseURL, apiKey: nil, source: .unset)
    }

    func saveAPIKey(_ apiKey: String, config: QuillConfig, using sources: any SpeechCredentialSourceAccess) throws {
        _ = try validateBaseURL(config.larkyBaseURL)
        try sources.writePrivateFileAtomically(Data("API_KEY=\(apiKey)\n".utf8), at: fileRelativePath)
    }

    func deleteAPIKey(config: QuillConfig, using sources: any SpeechCredentialSourceAccess) throws {
        _ = try validateBaseURL(config.larkyBaseURL)
        try sources.removePrivateFileIfPresent(at: fileRelativePath)
    }

    func warmSessionPolicy() -> WarmSessionPolicy {
        WarmSessionPolicy(idleTTLSeconds: 90, maxSessionAgeSeconds: 600, minRemainingLifetimeForBorrowSeconds: 120)
    }

    func warmSessionKey(for request: SpeechRealtimeRequest) -> SpeechWarmSessionKey {
        SpeechWarmSessionKey(
            provider: id,
            normalizedOrigin: request.baseURL,
            routeKey: "/stub",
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
        throw TransportError.connectionClosed(code: nil, reason: "stub")
    }

    func makeRealtimeClient(context: SpeechRealtimeClientContext) -> any RealtimeDictationClient {
        realtimeFactory?(context) ?? CoreStubRealtimeClient()
    }

    func makeBatchClient(
        request: SpeechBatchRequest,
        transport: any BatchHTTPTransport,
        diagnostics: (any SpeechDiagnosticsSink)?,
        sessionToken: UInt64?
    ) -> any BatchTranscriptionClient {
        batchFactory?(request) ?? CoreStubBatchClient(result: .empty)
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
            realtime: ProbeCheckResult(status: "ok", latencyMs: 50),
            exitCodeValue: CLIExitCode.ok.rawValue
        )
    }
}

func makeStubSpeechRegistry(
    realtimeFactory: (@Sendable (SpeechRealtimeClientContext) -> any RealtimeDictationClient)? = nil,
    batchFactory: (@Sendable (SpeechBatchRequest) -> any BatchTranscriptionClient)? = nil
) -> SpeechEngineRegistry {
    SpeechEngineRegistry.makeValidated([
        CoreStubSpeechEngine(
            id: .mai,
            shortName: "MAI",
            realtimeFactory: realtimeFactory,
            batchFactory: batchFactory
        )
    ])
}

func makeRealtimeRegistry(
    _ realtimeFactory: @escaping @Sendable (SpeechRealtimeClientContext) -> any RealtimeDictationClient
) -> SpeechEngineRegistry {
    makeStubSpeechRegistry(realtimeFactory: realtimeFactory, batchFactory: nil)
}

func makeBatchRegistry(
    _ batchFactory: @escaping @Sendable (SpeechBatchRequest) -> any BatchTranscriptionClient
) -> SpeechEngineRegistry {
    makeStubSpeechRegistry(realtimeFactory: nil, batchFactory: batchFactory)
}

func makeStubFailure(
    provider: SpeechProviderID = .mai,
    stage: SpeechStage = .finish,
    kind: SpeechFailureKind = .upstreamServerError,
    reason: SpeechDiagnosticReason = .serverError
) -> SpeechFailure {
    SpeechFailure(provider: provider, stage: stage, kind: kind, reason: reason)
}

final class ScriptedRealtimeSession: RealtimeWebSocketSession, @unchecked Sendable {
    private let lock = NSLock()
    var sent: [String] = []
    var closedNormal: Bool?
    var sendError: Error?
    private var incoming: [String]
    private var waiters: [CheckedContinuation<String, Error>] = []

    init(incoming: [String] = []) {
        self.incoming = incoming
    }

    func push(_ text: String) {
        let waiter: CheckedContinuation<String, Error>? = lock.withLock {
            if !waiters.isEmpty { return waiters.removeFirst() }
            incoming.append(text)
            return nil
        }
        waiter?.resume(returning: text)
    }

    func failAll(_ error: Error) {
        let list: [CheckedContinuation<String, Error>] = lock.withLock {
            let copy = waiters
            waiters.removeAll()
            return copy
        }
        for waiter in list { waiter.resume(throwing: error) }
    }

    func sendText(_ text: String) async throws {
        if let err = lock.withLock({ sendError }) { throw err }
        lock.withLock { sent.append(text) }
    }

    func receiveText() async throws -> String {
        try await withCheckedThrowingContinuation { cont in
            let next: Result<String, Error>? = lock.withLock {
                if !incoming.isEmpty { return .success(incoming.removeFirst()) }
                if closedNormal != nil {
                    return .failure(TransportError.connectionClosed(code: nil, reason: "closed"))
                }
                waiters.append(cont)
                return nil
            }
            if let next { cont.resume(with: next) }
        }
    }

    func close(normal: Bool) {
        lock.withLock { closedNormal = normal }
        failAll(TransportError.connectionClosed(code: nil, reason: "closed"))
    }
}
