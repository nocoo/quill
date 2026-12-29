import Foundation

public enum RealtimeCompleteness: String, Sendable, Equatable {
    case complete
    case partial
}

public enum RealtimeTranscriptResult: Sendable, Equatable {
    case usable(text: String, completeness: RealtimeCompleteness)
    case empty
    case failed(SpeechFailure)
}

public protocol RealtimeDictationClient: Sendable {
    func start() async throws
    func waitUntilReady() async throws
    func appendPCM(_ data: Data) async
    func commitSegment() async
    func noteUpstreamBufferOverflow() async
    func finish() async -> RealtimeTranscriptResult
    func abort() async
}

public extension RealtimeDictationClient {
    func waitUntilReady() async throws {}
    func noteUpstreamBufferOverflow() async {}
}

public protocol BatchTranscriptionClient: Sendable {
    func transcribe(wavData: Data) async -> RealtimeTranscriptResult
}

public enum WarmConnectionStatus: String, Sendable, Equatable {
    case cold
    case connecting
    case ready
    case reused
}

public struct RealtimeLatencyMetrics: Sendable, Equatable {
    public let connectMs: Int
    public let firstTextMs: Int?
    public let finishMs: Int
    public let reusedConnection: Bool
    public let batchMs: Int?
    public let llmMs: Int?
    public let strategyLabel: String?

    public init(
        connectMs: Int,
        firstTextMs: Int?,
        finishMs: Int,
        reusedConnection: Bool,
        batchMs: Int? = nil,
        llmMs: Int? = nil,
        strategyLabel: String? = nil
    ) {
        self.connectMs = connectMs
        self.firstTextMs = firstTextMs
        self.finishMs = finishMs
        self.reusedConnection = reusedConnection
        self.batchMs = batchMs
        self.llmMs = llmMs
        self.strategyLabel = strategyLabel
    }

    public var summaryText: String {
        if let strategyLabel {
            var parts = [strategyLabel]
            if let batchMs { parts.append("Batch \(batchMs)ms") }
            if let llmMs { parts.append("整理 \(llmMs)ms") }
            if finishMs > 0 { parts.append("总收尾 \(finishMs)ms") }
            return parts.joined(separator: " · ")
        }
        let mode = reusedConnection ? "复用" : "新建"
        let first = firstTextMs.map { "\($0)ms" } ?? "-"
        return "\(mode) · 建连 \(connectMs)ms · 首字 \(first) · 收尾 \(finishMs)ms"
    }
}

public struct ProbeCheckResult: Codable, Sendable, Equatable {
    public let status: String
    public let latencyMs: Int?
    public let errorCode: String?
    public let message: String?

    public init(status: String, latencyMs: Int? = nil, errorCode: String? = nil, message: String? = nil) {
        self.status = status
        self.latencyMs = latencyMs
        self.errorCode = errorCode
        self.message = message
    }

    public static let skipped = ProbeCheckResult(status: "skipped")
}
