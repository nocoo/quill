import CryptoKit
import Foundation

public enum EndpointValidationError: Error, Sendable, Equatable, CustomStringConvertible {
    case invalidURL(String)
    case insecureScheme(String)
    case credentialsInURL
    case queryOrFragmentForbidden
    case blockedHost(String)

    public var description: String {
        switch self {
        case .invalidURL(let raw):
            return "Invalid endpoint URL: \(raw)"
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

public struct NormalizedTransportOrigin: Sendable, Equatable, Hashable {
    public let scheme: String
    public let host: String
    public let port: Int

    public init(scheme: String, host: String, port: Int) {
        self.scheme = scheme
        self.host = host
        self.port = port
    }

    public var originString: String {
        let formattedHost = host.contains(":") ? "[\(host)]" : host
        let isDefaultPort = (scheme == "https" && port == 443) || (scheme == "http" && port == 80)
        return isDefaultPort ? "\(scheme)://\(formattedHost)" : "\(scheme)://\(formattedHost):\(port)"
    }
}

public struct ValidatedBaseEndpoint: Sendable, Equatable {
    public let scheme: String
    public let wsScheme: String
    public let host: String
    public let formattedHost: String
    public let port: Int?
    public let origin: String
    public let normalizedOrigin: NormalizedTransportOrigin
    public let trimmedPath: String

    public init(
        scheme: String,
        wsScheme: String,
        host: String,
        formattedHost: String,
        port: Int?,
        origin: String,
        normalizedOrigin: NormalizedTransportOrigin,
        trimmedPath: String
    ) {
        self.scheme = scheme
        self.wsScheme = wsScheme
        self.host = host
        self.formattedHost = formattedHost
        self.port = port
        self.origin = origin
        self.normalizedOrigin = normalizedOrigin
        self.trimmedPath = trimmedPath
    }
}

public enum EndpointSafetyValidator {
    public static func validateBaseURL(_ rawBaseURL: String) throws -> ValidatedBaseEndpoint {
        let trimmed = rawBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              let rawHost = components.host?.lowercased() else {
            throw EndpointValidationError.invalidURL(rawBaseURL)
        }
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !host.isEmpty else {
            throw EndpointValidationError.invalidURL(rawBaseURL)
        }
        if components.user != nil || components.password != nil {
            throw EndpointValidationError.credentialsInURL
        }
        if components.query != nil || components.fragment != nil {
            throw EndpointValidationError.queryOrFragmentForbidden
        }
        let isLoopback = isLoopbackHost(host)
        guard scheme == "https" || (scheme == "http" && isLoopback) else {
            throw EndpointValidationError.insecureScheme(scheme)
        }
        if isBlockedHost(host) {
            throw EndpointValidationError.blockedHost(host)
        }
        let portSuffix = components.port.map { ":\($0)" } ?? ""
        let formattedHost = host.contains(":") ? "[\(host)]" : host
        let origin = "\(scheme)://\(formattedHost)\(portSuffix)"
        let effectivePort = components.port ?? (scheme == "https" ? 443 : 80)
        let normalized = NormalizedTransportOrigin(scheme: scheme, host: host, port: effectivePort)
        let wsScheme = scheme == "https" ? "wss" : "ws"
        let trimmedPath = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return ValidatedBaseEndpoint(
            scheme: scheme,
            wsScheme: wsScheme,
            host: host,
            formattedHost: formattedHost,
            port: components.port,
            origin: origin,
            normalizedOrigin: normalized,
            trimmedPath: trimmedPath
        )
    }

    public static func normalizedTransportOrigin(_ url: URL) -> NormalizedTransportOrigin? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let rawScheme = components.scheme?.lowercased(),
              let rawHost = components.host?.lowercased() else {
            return nil
        }
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !host.isEmpty else { return nil }
        let mappedScheme: String
        switch rawScheme {
        case "https", "wss":
            mappedScheme = "https"
        case "http", "ws":
            mappedScheme = "http"
        default:
            return nil
        }
        let effectivePort = components.port ?? (mappedScheme == "https" ? 443 : 80)
        return NormalizedTransportOrigin(scheme: mappedScheme, host: host, port: effectivePort)
    }

    public static func isSameTransportOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        guard let left = normalizedTransportOrigin(lhs),
              let right = normalizedTransportOrigin(rhs) else {
            return false
        }
        return left == right
    }

    public static func maskAPIKey(_ rawKey: String?) -> String {
        guard let rawKey, !rawKey.isEmpty else { return "unset" }
        let prefixCount = min(8, max(0, rawKey.count - 4))
        if prefixCount == 0 {
            return "****"
        }
        return "\(rawKey.prefix(prefixCount))****"
    }

    public static func sha256Hex(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func isLoopbackHost(_ rawHost: String) -> Bool {
        let host = rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return host == "127.0.0.1" || host == "localhost" || host == "::1"
    }

    public static func isBlockedHost(_ rawHost: String) -> Bool {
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
