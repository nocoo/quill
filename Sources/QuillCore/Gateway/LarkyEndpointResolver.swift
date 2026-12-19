import Foundation

public enum LarkyEndpointError: Error, Sendable, Equatable, CustomStringConvertible {
    case invalidURL(String)
    case insecureScheme(String)
    case credentialsInURL
    case queryOrFragmentForbidden
    case blockedHost(String)

    public var description: String {
        switch self {
        case .invalidURL(let raw):
            return "Invalid Larky URL: \(raw)"
        case .insecureScheme(let scheme):
            return "Insecure scheme '\(scheme)' is forbidden (use https:// or loopback http://)"
        case .credentialsInURL:
            return "URL must not contain embedded username or password"
        case .queryOrFragmentForbidden:
            return "Base URL must not contain query parameters or fragments"
        case .blockedHost(let host):
            return "Blocked link-local or metadata host: \(host)"
        }
    }
}

public struct LarkyResolvedEndpoints: Sendable, Equatable {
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

public enum LarkyEndpointResolver {
    public static let defaultRoutePrefix = "/mai"

    public static func resolve(_ rawBaseURL: String) throws -> LarkyResolvedEndpoints {
        let trimmed = rawBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              !host.isEmpty else {
            throw LarkyEndpointError.invalidURL(rawBaseURL)
        }
        if components.user != nil || components.password != nil {
            throw LarkyEndpointError.credentialsInURL
        }
        if components.query != nil || components.fragment != nil {
            throw LarkyEndpointError.queryOrFragmentForbidden
        }
        let isLoopback = isLoopbackHost(host)
        guard scheme == "https" || (scheme == "http" && isLoopback) else {
            throw LarkyEndpointError.insecureScheme(scheme)
        }
        if isBlockedHost(host) {
            throw LarkyEndpointError.blockedHost(host)
        }

        let portSuffix = components.port.map { ":\($0)" } ?? ""
        let formattedHost = host.contains(":") ? "[\(host)]" : host
        let origin = "\(scheme)://\(formattedHost)\(portSuffix)"

        let rawPath = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let routePrefix = rawPath.isEmpty ? defaultRoutePrefix : "/\(rawPath)"
        let wsScheme = scheme == "https" ? "wss" : "ws"

        // Double /mai/mai path is intentional: first /mai is Larky's route prefix (stripPrefix: true),
        // second /mai/v1/realtime is Azure AI Foundry's native realtime endpoint.
        let wsString = "\(wsScheme)://\(formattedHost)\(portSuffix)\(routePrefix)/mai/v1/realtime?intent=transcription"
        let batchString = "\(origin)\(routePrefix)/speechtotext/transcriptions:transcribe?api-version=2025-10-15"
        let diagString = "\(origin)\(routePrefix)/mai/v1/realtime?intent=transcription"

        guard let wsURL = URL(string: wsString),
              let batchURL = URL(string: batchString),
              let diagURL = URL(string: diagString) else {
            throw LarkyEndpointError.invalidURL(rawBaseURL)
        }
        return LarkyResolvedEndpoints(
            gatewayOrigin: origin,
            maiRoutePrefix: routePrefix,
            realtimeWebSocketURL: wsURL,
            batchTranscribeURL: batchURL,
            diagnosticHTTPURL: diagURL
        )
    }

    public static func maskAPIKey(_ rawKey: String?) -> String {
        guard let rawKey, !rawKey.isEmpty else { return "unset" }
        let prefixCount = min(8, max(0, rawKey.count - 4))
        if prefixCount == 0 {
            return "****"
        }
        return "\(rawKey.prefix(prefixCount))****"
    }

    public static func isLoopbackHost(_ rawHost: String) -> Bool {
        let host = rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return host == "127.0.0.1" || host == "localhost" || host == "::1"
    }

    private static func isBlockedHost(_ rawHost: String) -> Bool {
        let host = rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "0.0.0.0" || host == "metadata.google.internal" || host == "fd00:ec2::254" {
            return true
        }
        if host.hasPrefix("169.254.") || host.hasPrefix("fe80:") || host.hasPrefix("::ffff:169.254.") {
            return true
        }
        return false
    }
}
