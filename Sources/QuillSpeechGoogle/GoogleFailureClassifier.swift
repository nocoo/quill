import Foundation
import QuillCore

public enum GoogleFailureClassifier {
    public struct StructuredErrorInfo: Sendable, Equatable {
        public let grpcStatus: String?
        public let errorReason: String?

        public init(grpcStatus: String?, errorReason: String?) {
            self.grpcStatus = grpcStatus
            self.errorReason = errorReason
        }
    }

    public static func extractStructuredError(from body: Data) -> StructuredErrorInfo {
        guard let root = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            return StructuredErrorInfo(grpcStatus: nil, errorReason: nil)
        }
        let errObj = (root["error"] as? [String: Any]) ?? root
        let status = (errObj["status"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        var reason: String?
        if let details = errObj["details"] as? [[String: Any]] {
            for item in details {
                if let candidate = item["reason"] as? String, !candidate.isEmpty {
                    reason = candidate
                    break
                }
            }
        }
        if reason == nil, let code = errObj["code"] as? String, !code.isEmpty {
            reason = code
        }
        return StructuredErrorInfo(
            grpcStatus: status?.isEmpty == true ? nil : status,
            errorReason: reason
        )
    }

    public static func classifyWebSocketClose(code: Int?, stage: SpeechStage) -> SpeechFailure? {
        guard let code else { return nil }
        if code == 1007 {
            return SpeechFailure(
                provider: GoogleSpeechEngine.providerID,
                stage: stage,
                kind: .invalidCredentials,
                reason: .invalidKey,
                wsCloseCode: code
            )
        }
        if code == 1008 {
            return SpeechFailure(
                provider: GoogleSpeechEngine.providerID,
                stage: stage,
                kind: .connectionInterrupted,
                reason: .socketClosed,
                wsCloseCode: code
            )
        }
        if stage == .handshake {
            return nil
        }
        return SpeechFailure(
            provider: GoogleSpeechEngine.providerID,
            stage: stage,
            kind: .connectionInterrupted,
            reason: .socketClosed,
            wsCloseCode: code
        )
    }

    private static func makeFailure(
        stage: SpeechStage,
        kind: SpeechFailureKind,
        reason: SpeechDiagnosticReason,
        httpStatus: Int? = nil,
        diagnosticProbeStatus: Int? = nil
    ) -> SpeechFailure {
        SpeechFailure(
            provider: GoogleSpeechEngine.providerID,
            stage: stage,
            kind: kind,
            reason: reason,
            httpStatus: httpStatus,
            diagnosticProbeStatus: diagnosticProbeStatus
        )
    }

    public static func classifyHTTPStatus(
        _ statusCode: Int,
        grpcStatus: String? = nil,
        errorReason: String? = nil,
        stage: SpeechStage,
        diagnosticProbeStatus: Int? = nil
    ) -> SpeechFailure {
        let normalizedStatus = grpcStatus?.uppercased()
        let normalizedReason = errorReason?.uppercased()

        let isAuthDenied = statusCode == 401
            || (statusCode == 400 && normalizedReason == "API_KEY_INVALID")
            || (statusCode == 403 && (normalizedStatus == "PERMISSION_DENIED"
                || normalizedReason == "API_KEY_INVALID"
                || normalizedStatus == nil))
        if isAuthDenied {
            return makeFailure(
                stage: stage,
                kind: .invalidCredentials,
                reason: .invalidKey,
                httpStatus: statusCode,
                diagnosticProbeStatus: diagnosticProbeStatus
            )
        }
        if statusCode == 429 || normalizedStatus == "RESOURCE_EXHAUSTED" {
            let reason: SpeechDiagnosticReason = normalizedStatus == "RESOURCE_EXHAUSTED"
                ? .quotaExceeded : .rateLimited
            return makeFailure(
                stage: stage,
                kind: .quotaOrRateLimited,
                reason: reason,
                httpStatus: statusCode,
                diagnosticProbeStatus: diagnosticProbeStatus
            )
        }
        if (500...599).contains(statusCode)
            || normalizedStatus == "INTERNAL" || normalizedStatus == "UNAVAILABLE" {
            return makeFailure(
                stage: stage,
                kind: .upstreamServerError,
                reason: .serverError,
                httpStatus: statusCode,
                diagnosticProbeStatus: diagnosticProbeStatus
            )
        }
        let kind: SpeechFailureKind = (statusCode == 400 && stage == .batch) ? .invalidAudio : .invalidResponse
        return makeFailure(
            stage: stage,
            kind: kind,
            reason: .unexpectedStatus,
            httpStatus: statusCode,
            diagnosticProbeStatus: diagnosticProbeStatus
        )
    }

    public static func classifyError(_ error: Error, stage: SpeechStage) -> SpeechFailure {
        if let existing = error as? SpeechFailure { return existing }
        if error is EndpointValidationError {
            return SpeechFailure(
                provider: GoogleSpeechEngine.providerID,
                stage: stage,
                kind: .invalidEndpoint,
                reason: .badEndpoint
            )
        }
        if error is CancellationError {
            return SpeechFailure(
                provider: GoogleSpeechEngine.providerID,
                stage: stage,
                kind: .cancelled,
                reason: .cancelled
            )
        }
        if let transportError = error as? TransportError {
            return classifyTransportError(transportError, stage: stage)
        }
        if let urlError = error as? URLError {
            return classifyURLError(urlError, stage: stage)
        }
        return SpeechFailure(
            provider: GoogleSpeechEngine.providerID,
            stage: stage,
            kind: .unknown,
            reason: .unknown
        )
    }

    private static func classifyTransportError(_ error: TransportError, stage: SpeechStage) -> SpeechFailure {
        switch error {
        case .missingAPIKey:
            return makeFailure(stage: .credentials, kind: .missingCredentials, reason: .missingKey)
        case .handshakeTimeout:
            return makeFailure(stage: .handshake, kind: .handshakeTimeout, reason: .handshakeTimeout)
        case .networkTimeout:
            return makeFailure(stage: stage, kind: .requestTimeout, reason: .requestTimeout)
        case .networkUnreachable, .testModeBlocksExternalHost:
            return makeFailure(stage: stage, kind: .networkUnavailable, reason: .networkError)
        case .redirectBlocked(let statusCode):
            return makeFailure(stage: stage, kind: .invalidEndpoint, reason: .unexpectedStatus, httpStatus: statusCode)
        case .invalidResponse:
            return makeFailure(stage: stage, kind: .invalidResponse, reason: .unexpectedStatus)
        case .handshakeRejected(let statusCode, let errorCode, _):
            return classifyHTTPStatus(
                statusCode,
                grpcStatus: errorCode,
                errorReason: errorCode,
                stage: stage,
                diagnosticProbeStatus: statusCode
            )
        case .connectionClosed(let code, let reason):
            if reason == "cancelled" {
                return SpeechFailure(
                    provider: GoogleSpeechEngine.providerID,
                    stage: stage,
                    kind: .cancelled,
                    reason: .cancelled,
                    wsCloseCode: code
                )
            }
            return classifyWebSocketClose(code: code, stage: stage) ?? SpeechFailure(
                provider: GoogleSpeechEngine.providerID,
                stage: stage,
                kind: .connectionInterrupted,
                reason: .socketClosed,
                wsCloseCode: code
            )
        }
    }

    private static func classifyURLError(_ error: URLError, stage: SpeechStage) -> SpeechFailure {
        switch error.code {
        case .timedOut:
            return SpeechFailure(
                provider: GoogleSpeechEngine.providerID,
                stage: stage,
                kind: stage == .handshake ? .handshakeTimeout : .requestTimeout,
                reason: stage == .handshake ? .handshakeTimeout : .requestTimeout
            )
        case .cancelled:
            return SpeechFailure(
                provider: GoogleSpeechEngine.providerID,
                stage: stage,
                kind: .cancelled,
                reason: .cancelled
            )
        default:
            return SpeechFailure(
                provider: GoogleSpeechEngine.providerID,
                stage: stage,
                kind: .networkUnavailable,
                reason: .networkError
            )
        }
    }
}
