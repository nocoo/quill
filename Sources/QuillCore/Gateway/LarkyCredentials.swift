import Foundation

public enum CredentialSource: String, Sendable, Equatable {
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
    public static func findGoogleProvider(in data: Data) -> [String: Any]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let providers = root["providers"] as? [[String: Any]] else {
            return nil
        }
        return providers.first {
            ($0["id"] as? String)?.lowercased() == "google"
                || ($0["preset"] as? String)?.lowercased() == "google"
        }
    }

    public static func extractGoogleSpeechKey(from data: Data) -> String? {
        guard let google = findGoogleProvider(in: data),
              let rawKey = google["key"] as? String else {
            return nil
        }
        let apiKey = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return apiKey.isEmpty ? nil : apiKey
    }

    public static func extractGoogleDecision(from data: Data) -> (baseURL: String, apiKey: String)? {
        guard let google = findGoogleProvider(in: data),
              let rawKey = google["key"] as? String else {
            return nil
        }
        let apiKey = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else { return nil }
        let candidates = [google["decide"] as? String, google["gemini"] as? String]
        let configuredURL = candidates.compactMap { raw -> String? in
            let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }.first ?? QuillConfig.defaultGoogleDecisionBaseURL
        guard (try? EndpointSafetyValidator.validateBaseURL(configuredURL)) != nil else { return nil }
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

    public static func upsert(contents: String?, updates: [(key: String, value: String)]) -> String {
        let updateMap = Dictionary(uniqueKeysWithValues: updates)
        var remaining = updates.map(\.key)
        var lines: [String] = []
        if let contents, !contents.isEmpty {
            for rawLine in contents.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
                let line = String(rawLine)
                if let key = lineKey(line), let replacement = updateMap[key] {
                    if let idx = remaining.firstIndex(of: key) {
                        lines.append("\(key)=\(replacement)")
                        remaining.remove(at: idx)
                    }
                } else {
                    lines.append(line)
                }
            }
            while lines.last?.isEmpty == true { lines.removeLast() }
        }
        for key in remaining {
            if let value = updateMap[key] {
                lines.append("\(key)=\(value)")
            }
        }
        return lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
    }

    public static func removing(contents: String, keys: Set<String>) -> String {
        var lines: [String] = []
        for rawLine in contents.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(rawLine)
            if let key = lineKey(line), keys.contains(key) { continue }
            lines.append(line)
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
    }

    private static func lineKey(_ rawLine: String) -> String? {
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return nil }
        let body = trimmed.hasPrefix("export ")
            ? String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespaces)
            : trimmed
        guard let eqIdx = body.firstIndex(of: "=") else { return nil }
        let key = String(body[..<eqIdx]).trimmingCharacters(in: .whitespaces)
        return key.isEmpty ? nil : key
    }
}
