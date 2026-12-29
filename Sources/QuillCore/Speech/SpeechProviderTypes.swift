import CryptoKit
import Foundation

public struct SpeechProviderID: RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible {
    public static let mai = SpeechProviderID(staticValidated: "mai")
    public static let defaultID = SpeechProviderID.mai

    public let rawValue: String

    public var description: String { rawValue }

    public init?(rawValue: String) {
        let normalized = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard Self.isValid(normalized) else { return nil }
        self.rawValue = normalized
    }

    public init(staticValidated literal: StaticString) {
        let normalized = "\(literal)".trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        precondition(Self.isValid(normalized), "Invalid static SpeechProviderID literal")
        self.rawValue = normalized
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let parsed = SpeechProviderID(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid SpeechProviderID: \(raw)"
            )
        }
        self = parsed
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public static func isValid(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard !bytes.isEmpty, bytes.count <= 32 else { return false }
        guard isLowerAlnum(bytes[0]) else { return false }
        return bytes.allSatisfy { isLowerAlnum($0) || $0 == 0x2D || $0 == 0x5F }
    }

    private static func isLowerAlnum(_ byte: UInt8) -> Bool {
        (byte >= 0x61 && byte <= 0x7A) || (byte >= 0x30 && byte <= 0x39)
    }
}

public struct SpeechProviderDescriptor: Sendable, Equatable {
    public let id: SpeechProviderID
    public let displayName: String
    public let shortName: String
    public let realtimeModelName: String
    public let batchModelName: String
    public let supportsRealtimeVocabulary: Bool
    public let maxVocabularyTerms: Int
    public let supportsCustomBaseURL: Bool
    public let supportsInlineKeyManagement: Bool
    public let credentialSourceHint: String

    public init(
        id: SpeechProviderID,
        displayName: String,
        shortName: String,
        realtimeModelName: String,
        batchModelName: String,
        supportsRealtimeVocabulary: Bool,
        maxVocabularyTerms: Int,
        supportsCustomBaseURL: Bool,
        supportsInlineKeyManagement: Bool,
        credentialSourceHint: String
    ) {
        self.id = id
        self.displayName = displayName
        self.shortName = shortName
        self.realtimeModelName = realtimeModelName
        self.batchModelName = batchModelName
        self.supportsRealtimeVocabulary = supportsRealtimeVocabulary
        self.maxVocabularyTerms = maxVocabularyTerms
        self.supportsCustomBaseURL = supportsCustomBaseURL
        self.supportsInlineKeyManagement = supportsInlineKeyManagement
        self.credentialSourceHint = credentialSourceHint
    }
}

public struct ResolvedSpeechCredentials: Sendable, Equatable {
    public let provider: SpeechProviderID
    public let baseURL: String
    public let apiKey: String?
    public let source: CredentialSource

    public init(
        provider: SpeechProviderID,
        baseURL: String,
        apiKey: String?,
        source: CredentialSource
    ) {
        self.provider = provider
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.source = source
    }

    public var isConfigured: Bool {
        apiKey.map { !$0.isEmpty } ?? false
    }

    public var maskedKey: String {
        EndpointSafetyValidator.maskAPIKey(apiKey)
    }
}

public struct SpeechRealtimeRequest: Sendable, Equatable {
    public let baseURL: String
    public let apiKey: String
    public let language: String?
    public let languageHints: [String]
    public let vocabulary: [String]
    public let handshakeTimeoutSeconds: TimeInterval
    public let drainMaxMs: Int

    public init(
        baseURL: String,
        apiKey: String,
        language: String? = nil,
        languageHints: [String] = [],
        vocabulary: [String] = [],
        handshakeTimeoutSeconds: TimeInterval = 6.0,
        drainMaxMs: Int = 3_500
    ) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.language = language
        self.languageHints = languageHints
        self.vocabulary = vocabulary
        self.handshakeTimeoutSeconds = handshakeTimeoutSeconds
        self.drainMaxMs = drainMaxMs
    }
}

public struct SpeechBatchRequest: Sendable, Equatable {
    public let baseURL: String
    public let apiKey: String
    public let language: String?
    public let languageHints: [String]
    public let vocabulary: [String]
    public let timeoutSeconds: TimeInterval

    public init(
        baseURL: String,
        apiKey: String,
        language: String? = nil,
        languageHints: [String] = [],
        vocabulary: [String] = [],
        timeoutSeconds: TimeInterval = 10.0
    ) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.language = language
        self.languageHints = languageHints
        self.vocabulary = vocabulary
        self.timeoutSeconds = timeoutSeconds
    }
}

public struct SpeechRealtimeClientContext: Sendable {
    public let request: SpeechRealtimeRequest
    public let transport: any RealtimeWebSocketTransport
    public let warmPool: SpeechWarmConnectionPool?
    public let diagnostics: (any SpeechDiagnosticsSink)?
    public let sessionToken: UInt64?
    public let onPreview: @Sendable (RealtimeTranscriptPreview) -> Void
    public let onMetrics: (@Sendable (RealtimeLatencyMetrics) -> Void)?

    public init(
        request: SpeechRealtimeRequest,
        transport: any RealtimeWebSocketTransport,
        warmPool: SpeechWarmConnectionPool? = nil,
        diagnostics: (any SpeechDiagnosticsSink)? = nil,
        sessionToken: UInt64? = nil,
        onPreview: @escaping @Sendable (RealtimeTranscriptPreview) -> Void = { _ in },
        onMetrics: (@Sendable (RealtimeLatencyMetrics) -> Void)? = nil
    ) {
        self.request = request
        self.transport = transport
        self.warmPool = warmPool
        self.diagnostics = diagnostics
        self.sessionToken = sessionToken
        self.onPreview = onPreview
        self.onMetrics = onMetrics
    }
}

public struct SpeechSessionSnapshot: Sendable, Equatable {
    public let providerID: SpeechProviderID
    public let descriptor: SpeechProviderDescriptor
    public let engineMode: EngineMode
    public let hybridMergeStrategy: HybridMergeStrategy
    public let credentials: ResolvedSpeechCredentials
    public let effectiveVocabulary: [String]
    public let vocabularyMappings: [VocabularyMapping]
    public let config: QuillConfig

    public init(
        providerID: SpeechProviderID,
        descriptor: SpeechProviderDescriptor,
        engineMode: EngineMode,
        hybridMergeStrategy: HybridMergeStrategy,
        credentials: ResolvedSpeechCredentials,
        effectiveVocabulary: [String],
        vocabularyMappings: [VocabularyMapping],
        config: QuillConfig
    ) {
        self.providerID = providerID
        self.descriptor = descriptor
        self.engineMode = engineMode
        self.hybridMergeStrategy = hybridMergeStrategy
        self.credentials = credentials
        self.effectiveVocabulary = effectiveVocabulary
        self.vocabularyMappings = vocabularyMappings
        self.config = config
    }
}

public enum SpeechVocabularyNormalizer {
    public static let appMaxTerms = HotwordVocabulary.maxTerms

    public static func normalize(terms: [String], providerLimit: Int) -> [String] {
        let cap = max(0, min(appMaxTerms, providerLimit))
        guard cap > 0 else { return [] }
        var seen = Set<String>()
        var result: [String] = []
        result.reserveCapacity(min(terms.count, cap))
        for raw in terms {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(trimmed)
                if result.count >= cap { break }
            }
        }
        return result
    }

    public static func fingerprint(of normalizedTerms: [String]) -> String {
        guard !normalizedTerms.isEmpty else { return "" }
        let payload = normalizedTerms.joined(separator: "\u{1F}")
        return EndpointSafetyValidator.sha256Hex(payload)
    }
}
