import Foundation
import QuillCore

public struct MAIResolvedEndpoints: Sendable, Equatable {
    public let gatewayOrigin: String
    public let maiRoutePrefix: String
    public let realtimeWebSocketURL: URL
    public let batchTranscribeURL: URL
    public let diagnosticHTTPURL: URL

    public init(
        gatewayOrigin: String,
        maiRoutePrefix: String,
        realtimeWebSocketURL: URL,
        batchTranscribeURL: URL,
        diagnosticHTTPURL: URL
    ) {
        self.gatewayOrigin = gatewayOrigin
        self.maiRoutePrefix = maiRoutePrefix
        self.realtimeWebSocketURL = realtimeWebSocketURL
        self.batchTranscribeURL = batchTranscribeURL
        self.diagnosticHTTPURL = diagnosticHTTPURL
    }
}

public enum MAIEndpointResolver {
    public static let defaultRoutePrefix = "/mai"

    public static func resolve(_ rawBaseURL: String) throws -> MAIResolvedEndpoints {
        let base = try EndpointSafetyValidator.validateBaseURL(rawBaseURL)
        let routePrefix = base.trimmedPath.isEmpty ? defaultRoutePrefix : "/\(base.trimmedPath)"
        let portSuffix = base.port.map { ":\($0)" } ?? ""

        // Double /mai/mai path is intentional: first /mai is Larky's route prefix (stripPrefix: true),
        // second /mai/v1/realtime is Azure AI Foundry's native realtime endpoint.
        let wsString = "\(base.wsScheme)://\(base.formattedHost)\(portSuffix)\(routePrefix)"
            + "/mai/v1/realtime?intent=transcription"
        let batchString = "\(base.origin)\(routePrefix)/speechtotext/transcriptions:transcribe?api-version=2025-10-15"
        let diagString = "\(base.origin)\(routePrefix)/mai/v1/realtime?intent=transcription"

        guard let wsURL = URL(string: wsString),
              let batchURL = URL(string: batchString),
              let diagURL = URL(string: diagString),
              EndpointSafetyValidator.isSameTransportOrigin(wsURL, diagURL),
              EndpointSafetyValidator.isSameTransportOrigin(wsURL, batchURL) else {
            throw EndpointValidationError.invalidURL(rawBaseURL)
        }
        return MAIResolvedEndpoints(
            gatewayOrigin: base.origin,
            maiRoutePrefix: routePrefix,
            realtimeWebSocketURL: wsURL,
            batchTranscribeURL: batchURL,
            diagnosticHTTPURL: diagURL
        )
    }
}
