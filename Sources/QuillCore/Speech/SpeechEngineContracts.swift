import Foundation

public protocol SpeechCredentialSourceAccess: Sendable {
    var isTestMode: Bool { get }
    func environmentValue(forKey key: String) -> String?
    func readPrivateFileUTF8(at relativeConfigPath: String) -> String?
    func readPrivateFileData(at relativeConfigPath: String) -> Data?
    func writePrivateFileAtomically(_ data: Data, at relativeConfigPath: String) throws
    func removePrivateFileIfPresent(at relativeConfigPath: String) throws
}

public struct SpeechProbeReport: Codable, Sendable, Equatable {
    public let provider: SpeechProviderID
    public let gatewayOrigin: String
    public let keySource: String
    public let maskedKey: String
    public let realtime: ProbeCheckResult
    public let batch: ProbeCheckResult
    public let fastLlm: ProbeCheckResult
    public let failureKind: SpeechFailureKind?
    public let userGuidance: String?
    public let exitCodeValue: Int32

    public init(
        provider: SpeechProviderID,
        gatewayOrigin: String,
        keySource: String,
        maskedKey: String,
        realtime: ProbeCheckResult,
        batch: ProbeCheckResult = .skipped,
        fastLlm: ProbeCheckResult = .skipped,
        failureKind: SpeechFailureKind? = nil,
        userGuidance: String? = nil,
        exitCodeValue: Int32
    ) {
        self.provider = provider
        self.gatewayOrigin = gatewayOrigin
        self.keySource = keySource
        self.maskedKey = maskedKey
        self.realtime = realtime
        self.batch = batch
        self.fastLlm = fastLlm
        self.failureKind = failureKind
        self.userGuidance = userGuidance
        self.exitCodeValue = exitCodeValue
    }

    public var isRealtimeOK: Bool {
        realtime.status == "ok"
    }
}

public protocol SpeechProviderEngine: Sendable {
    var id: SpeechProviderID { get }
    var descriptor: SpeechProviderDescriptor { get }

    func validateBaseURL(_ rawBaseURL: String) throws -> String
    func resolveCredentials(
        from sources: any SpeechCredentialSourceAccess,
        config: QuillConfig
    ) -> ResolvedSpeechCredentials

    func warmSessionPolicy() -> WarmSessionPolicy
    func warmSessionKey(for request: SpeechRealtimeRequest) -> SpeechWarmSessionKey
    func openWarmSession(
        request: SpeechRealtimeRequest,
        transport: any RealtimeWebSocketTransport,
        clock: any SpeechMonotonicClock,
        diagnostics: (any SpeechDiagnosticsSink)?
    ) async throws -> SpeechReusableSession

    func makeRealtimeClient(context: SpeechRealtimeClientContext) -> any RealtimeDictationClient
    func makeBatchClient(
        request: SpeechBatchRequest,
        transport: any BatchHTTPTransport,
        diagnostics: (any SpeechDiagnosticsSink)?,
        sessionToken: UInt64?
    ) -> any BatchTranscriptionClient

    func probeRealtime(
        credentials: ResolvedSpeechCredentials,
        transport: any RealtimeWebSocketTransport,
        diagnostics: (any SpeechDiagnosticsSink)?,
        timeoutSeconds: TimeInterval
    ) async -> SpeechProbeReport
}

public protocol SpeechCredentialEditableEngine: SpeechProviderEngine {
    func saveAPIKey(_ apiKey: String, config: QuillConfig, using sources: any SpeechCredentialSourceAccess) throws
    func deleteAPIKey(config: QuillConfig, using sources: any SpeechCredentialSourceAccess) throws
}

public enum SpeechEngineRegistryError: Error, Sendable, Equatable {
    case duplicateProviderID(SpeechProviderID)
}

public struct SpeechEngineRegistry: Sendable {
    private let orderedIDs: [SpeechProviderID]
    private let enginesByID: [SpeechProviderID: any SpeechProviderEngine]

    public init(engines: [any SpeechProviderEngine]) throws {
        var order: [SpeechProviderID] = []
        var map: [SpeechProviderID: any SpeechProviderEngine] = [:]
        order.reserveCapacity(engines.count)
        for engine in engines {
            guard map[engine.id] == nil else {
                throw SpeechEngineRegistryError.duplicateProviderID(engine.id)
            }
            order.append(engine.id)
            map[engine.id] = engine
        }
        self.orderedIDs = order
        self.enginesByID = map
    }

    public static func makeValidated(_ engines: [any SpeechProviderEngine]) -> SpeechEngineRegistry {
        do {
            return try SpeechEngineRegistry(engines: engines)
        } catch {
            preconditionFailure("Duplicate SpeechProviderEngine registration: \(error)")
        }
    }

    public var registeredIDs: [SpeechProviderID] { orderedIDs }

    public var allEngines: [any SpeechProviderEngine] {
        orderedIDs.compactMap { enginesByID[$0] }
    }

    public var allDescriptors: [SpeechProviderDescriptor] {
        allEngines.map(\.descriptor)
    }

    public func engine(for id: SpeechProviderID) -> (any SpeechProviderEngine)? {
        enginesByID[id]
    }

    public func descriptor(for id: SpeechProviderID) -> SpeechProviderDescriptor? {
        enginesByID[id]?.descriptor
    }

    public func alternateEngines(excluding id: SpeechProviderID) -> [any SpeechProviderEngine] {
        allEngines.filter { $0.id != id }
    }
}
