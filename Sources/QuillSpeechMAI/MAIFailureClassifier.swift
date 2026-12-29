import Foundation
import QuillCore

public enum MAIFailureClassifier {
    public static func classifyError(
        _ error: Error,
        stage: SpeechStage,
        diagnosticProbeStatus: Int? = nil
    ) -> SpeechFailure {
        if let existing = error as? SpeechFailure { return existing }
        if error is EndpointValidationError {
            return failure(stage, .invalidEndpoint, .badEndpoint, probe: diagnosticProbeStatus)
        }
        if let transportError = error as? TransportError {
            return classifyTransportError(transportError, stage: stage, diagnosticProbeStatus: diagnosticProbeStatus)
        }
        if let urlError = error as? URLError {
            return classifyURLError(urlError, stage: stage, diagnosticProbeStatus: diagnosticProbeStatus)
        }
        if error is CancellationError {
            return failure(stage, .cancelled, .cancelled)
        }
        return failure(stage, .unknown, .unknown, probe: diagnosticProbeStatus)
    }

    private static func classifyURLError(
        _ urlError: URLError,
        stage: SpeechStage,
        diagnosticProbeStatus: Int?
    ) -> SpeechFailure {
        if urlError.code == .timedOut {
            let kind: SpeechFailureKind = stage == .handshake ? .handshakeTimeout : .requestTimeout
            let reason: SpeechDiagnosticReason = stage == .handshake ? .handshakeTimeout : .requestTimeout
            return failure(stage, kind, reason, probe: diagnosticProbeStatus)
        }
        if urlError.code == .cancelled {
            return failure(stage, .cancelled, .cancelled, probe: diagnosticProbeStatus)
        }
        return failure(stage, .networkUnavailable, .networkError, probe: diagnosticProbeStatus)
    }

    public static func classifyTransportError(
        _ error: TransportError,
        stage: SpeechStage,
        diagnosticProbeStatus: Int? = nil
    ) -> SpeechFailure {
        switch error {
        case .missingAPIKey:
            return failure(stage, .missingCredentials, .missingKey, probe: diagnosticProbeStatus)
        case .handshakeTimeout:
            return failure(stage, .handshakeTimeout, .handshakeTimeout, probe: diagnosticProbeStatus)
        case .networkTimeout:
            let kind: SpeechFailureKind = stage == .handshake ? .handshakeTimeout : .requestTimeout
            let reason: SpeechDiagnosticReason = stage == .handshake ? .handshakeTimeout : .requestTimeout
            return failure(stage, kind, reason, probe: diagnosticProbeStatus)
        case .networkUnreachable, .testModeBlocksExternalHost:
            return failure(stage, .networkUnavailable, .networkError, probe: diagnosticProbeStatus)
        case .redirectBlocked(let statusCode):
            return failure(stage, .invalidEndpoint, .unexpectedStatus, http: statusCode, probe: diagnosticProbeStatus)
        case .invalidResponse:
            return failure(stage, .invalidResponse, .unexpectedStatus, probe: diagnosticProbeStatus)
        case .handshakeRejected(let statusCode, let code, _):
            return classifyHTTPStatus(
                statusCode,
                errorCode: code,
                stage: stage,
                diagnosticProbeStatus: diagnosticProbeStatus ?? statusCode
            )
        case .connectionClosed(let closeCode, let reason):
            if reason == "cancelled" {
                return failure(stage, .cancelled, .cancelled, ws: closeCode, probe: diagnosticProbeStatus)
            }
            return failure(stage, .connectionInterrupted, .socketClosed, ws: closeCode, probe: diagnosticProbeStatus)
        }
    }

    public static func classifyHTTPStatus(
        _ statusCode: Int,
        errorCode: String?,
        stage: SpeechStage,
        diagnosticProbeStatus: Int? = nil
    ) -> SpeechFailure {
        let code = errorCode?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if statusCode == 403 && code == "ip_not_allowed" {
            return failure(stage, .accessDeniedIP, .ipNotAllowed, http: statusCode, probe: diagnosticProbeStatus)
        }
        if statusCode == 401 || code == "invalid_api_key" || code == "unauthorized" {
            return failure(stage, .invalidCredentials, .invalidKey, http: statusCode, probe: diagnosticProbeStatus)
        }
        if statusCode == 403 {
            return failure(stage, .invalidCredentials, .invalidKey, http: statusCode, probe: diagnosticProbeStatus)
        }
        if statusCode == 429 || code == "rate_limit_exceeded"
            || code == "insufficient_quota" || code == "quota_exceeded" {
            let reason: SpeechDiagnosticReason = code.contains("quota") ? .quotaExceeded : .rateLimited
            return failure(stage, .quotaOrRateLimited, reason, http: statusCode, probe: diagnosticProbeStatus)
        }
        if (500...599).contains(statusCode) {
            return failure(stage, .upstreamServerError, .serverError, http: statusCode, probe: diagnosticProbeStatus)
        }
        if statusCode == 408 {
            return failure(stage, .requestTimeout, .requestTimeout, http: statusCode, probe: diagnosticProbeStatus)
        }
        return failure(stage, .invalidResponse, .unexpectedStatus, http: statusCode, probe: diagnosticProbeStatus)
    }

    public static func classifyServerErrorCode(
        _ rawCode: String?,
        stage: SpeechStage
    ) -> SpeechFailure {
        let code = rawCode?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        switch code {
        case "ip_not_allowed":
            return failure(stage, .accessDeniedIP, .ipNotAllowed)
        case "invalid_api_key", "unauthorized", "authentication_error":
            return failure(stage, .invalidCredentials, .invalidKey)
        case "rate_limit_exceeded":
            return failure(stage, .quotaOrRateLimited, .rateLimited)
        case "insufficient_quota", "quota_exceeded":
            return failure(stage, .quotaOrRateLimited, .quotaExceeded)
        case "draintimeout", "drain_timeout":
            return failure(stage, .finish, .requestTimeout, .drainTimeout)
        case "sendfailed", "send_failed":
            return failure(stage, stage, .connectionInterrupted, .socketClosed)
        case "cancelled":
            return failure(stage, stage, .cancelled, .cancelled)
        default:
            return failure(stage, stage, .upstreamServerError, .serverError)
        }
    }

    private static func failure(
        _ stage: SpeechStage,
        _ kind: SpeechFailureKind,
        _ reason: SpeechDiagnosticReason,
        http: Int? = nil,
        ws: Int? = nil,
        probe: Int? = nil
    ) -> SpeechFailure {
        SpeechFailure(
            provider: MAISpeechEngine.providerID,
            stage: stage,
            kind: kind,
            reason: reason,
            httpStatus: http,
            wsCloseCode: ws,
            diagnosticProbeStatus: probe
        )
    }

    private static func failure(
        _ stage: SpeechStage,
        _ overrideStage: SpeechStage,
        _ kind: SpeechFailureKind,
        _ reason: SpeechDiagnosticReason
    ) -> SpeechFailure {
        SpeechFailure(
            provider: MAISpeechEngine.providerID,
            stage: overrideStage,
            kind: kind,
            reason: reason
        )
    }
}
