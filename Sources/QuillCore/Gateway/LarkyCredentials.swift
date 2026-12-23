import Foundation

public enum CredentialSource: String, Sendable, Equatable {
    case keychain
    case environment
    case envFile = "file"
    case magpieConfig = "magpie"
    case injected
    case unset
}

public struct ResolvedLarkyCredentials: Sendable, Equatable {
    public let baseURL: String
    public let apiKey: String?
    public let source: CredentialSource

    public init(baseURL: String, apiKey: String?, source: CredentialSource) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.source = source
    }

    public var maskedKey: String {
        LarkyEndpointResolver.maskAPIKey(apiKey)
    }
}

public protocol LarkyCredentialProviding: Sendable {
    func resolve(preferredBaseURL: String) -> ResolvedLarkyCredentials
    func saveKey(_ apiKey: String, forOrigin origin: String) throws
    func deleteKey(forOrigin origin: String) throws
}

public protocol GoogleDecisionCredentialProviding: Sendable {
    func resolveGoogleDecision() -> ResolvedLarkyCredentials
}

public enum MagpieProvidersParser {
    public static func extractGoogleDecision(from data: Data) -> (baseURL: String, apiKey: String)? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let providers = root["providers"] as? [[String: Any]] else {
            return nil
        }
        guard let google = providers.first(where: {
            ($0["id"] as? String)?.lowercased() == "google"
                || ($0["preset"] as? String)?.lowercased() == "google"
        }) else {
            return nil
        }
        guard let rawKey = google["key"] as? String else { return nil }
        let apiKey = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else { return nil }
        let candidates = [google["decide"] as? String, google["gemini"] as? String]
        let configuredURL = candidates.compactMap { raw -> String? in
            let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }.first ?? QuillConfig.defaultGoogleDecisionBaseURL
        guard (try? LarkyEndpointResolver.resolve(configuredURL)) != nil else { return nil }
        return (configuredURL, apiKey)
    }
}

public enum EnvFileParser {
    public static func parse(_ contents: String) -> [String: String] {
        var result: [String: String] = [:]
        for rawLine in contents.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let withoutExport = trimmed.hasPrefix("export ")
                ? String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespaces)
                : trimmed
            guard let eqIdx = withoutExport.firstIndex(of: "=") else { continue }
            let key = String(withoutExport[..<eqIdx]).trimmingCharacters(in: .whitespaces)
            var value = String(withoutExport[withoutExport.index(after: eqIdx)...])
                .trimmingCharacters(in: .whitespaces)
            if value.count >= 2 && ((value.hasPrefix("\"") && value.hasSuffix("\""))
                || (value.hasPrefix("'") && value.hasSuffix("'"))) {
                value = String(value.dropFirst().dropLast())
            }
            if !key.isEmpty {
                result[key] = value
            }
        }
        return result
    }
}
