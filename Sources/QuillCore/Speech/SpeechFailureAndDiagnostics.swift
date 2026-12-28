import Foundation
import os

public enum SpeechStage: String, Codable, Sendable, Equatable {
    case credentials
    case connect
    case handshake
    case stream
    case finish
    case batch
    case probe
    case postProcess
}

public enum SpeechFailureKind: String, Codable, Sendable, Equatable, CaseIterable {
    case missingCredentials
    case invalidCredentials
    case accessDeniedIP
    case quotaOrRateLimited
    case invalidEndpoint
    case handshakeTimeout
    case requestTimeout
    case networkUnavailable
    case upstreamServerError
    case connectionInterrupted
    case invalidAudio
    case invalidResponse
    case unknownProvider
    case cancelled
    case unknown
}

public enum SpeechDiagnosticReason: String, Codable, Sendable, Equatable {
    case none
    case missingKey
    case invalidKey
    case ipNotAllowed
    case quotaExceeded
    case rateLimited
    case badEndpoint
    case handshakeTimeout
    case drainTimeout
    case requestTimeout
    case networkError
    case serverError
    case socketClosed
    case goAway
    case bufferOverflow
    case emptyAudio
    case oversizedAudio
    case invalidJSON
    case unexpectedStatus
    case nonTerminalState
    case protocolAmbiguity
    case unregisteredProvider
    case cancelled
    case unknown
}

public enum DiagnosticSeverity: String, Codable, Sendable, Equatable {
    case info
    case warning
    case error
}

public enum SpeechDiagnosticEventKind: String, Codable, Sendable, Equatable {
    case sessionStarted
    case warmPoolHit
    case warmPoolMiss
    case warmPoolPrewarmed
    case warmPoolEvicted
    case connectStarted
    case handshakeSucceeded
    case handshakeFailed
    case streamBufferOverflow
    case finishSucceeded
    case finishPartial
    case finishEmpty
    case finishFailed
    case batchStarted
    case batchSucceeded
    case batchEmpty
    case batchFailed
    case probeSucceeded
    case probeFailed
    case goAwayReceived
    case turnCancelled
}

public struct SpeechFailure: Error, Codable, Sendable, Equatable {
    public let provider: SpeechProviderID
    public let stage: SpeechStage
    public let kind: SpeechFailureKind
    public let reason: SpeechDiagnosticReason
    public let httpStatus: Int?
    public let wsCloseCode: Int?
    public let diagnosticProbeStatus: Int?

    public init(
        provider: SpeechProviderID,
        stage: SpeechStage,
        kind: SpeechFailureKind,
        reason: SpeechDiagnosticReason = .unknown,
        httpStatus: Int? = nil,
        wsCloseCode: Int? = nil,
        diagnosticProbeStatus: Int? = nil
    ) {
        self.provider = provider
        self.stage = stage
        self.kind = kind
        self.reason = reason
        self.httpStatus = httpStatus
        self.wsCloseCode = wsCloseCode
        self.diagnosticProbeStatus = diagnosticProbeStatus
    }
}

public struct SpeechDiagnosticEvent: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let timestamp: Date
    public let sessionToken: UInt64?
    public let provider: SpeechProviderID
    public let stage: SpeechStage
    public let severity: DiagnosticSeverity
    public let kind: SpeechDiagnosticEventKind
    public let reason: SpeechDiagnosticReason
    public let latencyMs: Int?
    public let httpStatus: Int?
    public let wsCloseCode: Int?
    public let failureKind: SpeechFailureKind?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        sessionToken: UInt64? = nil,
        provider: SpeechProviderID,
        stage: SpeechStage,
        severity: DiagnosticSeverity,
        kind: SpeechDiagnosticEventKind,
        reason: SpeechDiagnosticReason = .none,
        latencyMs: Int? = nil,
        httpStatus: Int? = nil,
        wsCloseCode: Int? = nil,
        failureKind: SpeechFailureKind? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.sessionToken = sessionToken
        self.provider = provider
        self.stage = stage
        self.severity = severity
        self.kind = kind
        self.reason = reason
        self.latencyMs = latencyMs
        self.httpStatus = httpStatus
        self.wsCloseCode = wsCloseCode
        self.failureKind = failureKind
    }
}

public struct SpeechDiagnosticsSnapshot: Codable, Sendable, Equatable {
    public let events: [SpeechDiagnosticEvent]
    public let droppedWriteCount: Int

    public init(events: [SpeechDiagnosticEvent], droppedWriteCount: Int = 0) {
        self.events = events
        self.droppedWriteCount = droppedWriteCount
    }
}

public protocol SpeechDiagnosticsSink: Sendable {
    func record(_ event: SpeechDiagnosticEvent)
    func recentEvents(limit: Int) -> [SpeechDiagnosticEvent]
    func droppedWriteCount() -> Int
}

public extension SpeechDiagnosticsSink {
    func recordFailure(
        _ failure: SpeechFailure,
        kind: SpeechDiagnosticEventKind,
        sessionToken: UInt64? = nil,
        latencyMs: Int? = nil
    ) {
        let severity: DiagnosticSeverity = failure.kind == .cancelled ? .info : .error
        record(SpeechDiagnosticEvent(
            sessionToken: sessionToken,
            provider: failure.provider,
            stage: failure.stage,
            severity: severity,
            kind: kind,
            reason: failure.reason,
            latencyMs: latencyMs,
            httpStatus: failure.httpStatus ?? failure.diagnosticProbeStatus,
            wsCloseCode: failure.wsCloseCode,
            failureKind: failure.kind
        ))
    }

    func snapshot(limit: Int) -> SpeechDiagnosticsSnapshot {
        SpeechDiagnosticsSnapshot(events: recentEvents(limit: limit), droppedWriteCount: droppedWriteCount())
    }
}

public final class InMemorySpeechDiagnosticsSink: SpeechDiagnosticsSink, Sendable {
    public static let defaultCapacity = 100

    private struct State {
        var ring: [SpeechDiagnosticEvent] = []
    }

    private let capacity: Int
    private let state = OSAllocatedUnfairLock(initialState: State())

    public init(capacity: Int = InMemorySpeechDiagnosticsSink.defaultCapacity) {
        self.capacity = max(1, capacity)
    }

    public func record(_ event: SpeechDiagnosticEvent) {
        state.withLock { box in
            box.ring.append(event)
            if box.ring.count > capacity {
                box.ring.removeFirst(box.ring.count - capacity)
            }
        }
    }

    public func recentEvents(limit: Int) -> [SpeechDiagnosticEvent] {
        guard limit > 0 else { return [] }
        return state.withLock { box in
            Array(box.ring.suffix(limit))
        }
    }

    public func droppedWriteCount() -> Int { 0 }
}
