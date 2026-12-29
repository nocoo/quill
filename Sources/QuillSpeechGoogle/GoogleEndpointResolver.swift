import Foundation
import QuillCore

public struct GoogleResolvedEndpoints: Sendable, Equatable {
    public let gatewayOrigin: String
    public let normalizedOrigin: NormalizedTransportOrigin
    public let realtimeWebSocketURL: URL
    public let batchInteractionsURL: URL
    public let diagnosticHTTPURL: URL

    public init(
        gatewayOrigin: String,
        normalizedOrigin: NormalizedTransportOrigin,
        realtimeWebSocketURL: URL,
        batchInteractionsURL: URL,
        diagnosticHTTPURL: URL
    ) {
        self.gatewayOrigin = gatewayOrigin
        self.normalizedOrigin = normalizedOrigin
        self.realtimeWebSocketURL = realtimeWebSocketURL
        self.batchInteractionsURL = batchInteractionsURL
        self.diagnosticHTTPURL = diagnosticHTTPURL
    }
}

public enum GoogleEndpointResolver {
    public static let productionHost = "generativelanguage.googleapis.com"
    public static let productionBaseURL = "https://generativelanguage.googleapis.com/v1beta"
    public static let liveWSPath = "/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
    public static let batchPath = "/v1beta/interactions"
    public static let diagnosticPath = "/v1beta/models/gemini-transcribe-live-1"

    public static func resolve(
        _ rawBaseURL: String? = nil,
        allowLoopbackOverride: Bool = false
    ) throws -> GoogleResolvedEndpoints {
        let candidate = (rawBaseURL?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
            $0.isEmpty ? nil : $0
        } ?? productionBaseURL

        let validated = try EndpointSafetyValidator.validateBaseURL(candidate)
        let isProduction = validated.host == productionHost
            && validated.scheme == "https"
            && validated.port == nil
        let isAllowedLoopback = allowLoopbackOverride && EndpointSafetyValidator.isLoopbackHost(validated.host)
        guard isProduction || isAllowedLoopback else {
            throw EndpointValidationError.blockedHost(validated.host)
        }

        let wsURL = try buildDerivedURL(
            scheme: validated.wsScheme, endpoint: validated, path: liveWSPath, raw: candidate
        )
        let batchURL = try buildDerivedURL(
            scheme: validated.scheme, endpoint: validated, path: batchPath, raw: candidate
        )
        let diagURL = try buildDerivedURL(
            scheme: validated.scheme, endpoint: validated, path: diagnosticPath, raw: candidate
        )

        guard EndpointSafetyValidator.isSameTransportOrigin(wsURL, batchURL),
              EndpointSafetyValidator.isSameTransportOrigin(wsURL, diagURL) else {
            throw EndpointValidationError.invalidURL(candidate)
        }

        return GoogleResolvedEndpoints(
            gatewayOrigin: validated.origin,
            normalizedOrigin: validated.normalizedOrigin,
            realtimeWebSocketURL: wsURL,
            batchInteractionsURL: batchURL,
            diagnosticHTTPURL: diagURL
        )
    }

    private static func buildDerivedURL(
        scheme: String,
        endpoint: ValidatedBaseEndpoint,
        path: String,
        raw: String
    ) throws -> URL {
        let portSegment = endpoint.port.map { ":\($0)" } ?? ""
        guard let url = URL(string: "\(scheme)://\(endpoint.formattedHost)\(portSegment)\(path)") else {
            throw EndpointValidationError.invalidURL(raw)
        }
        return url
    }
}
