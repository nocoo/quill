import Foundation

public enum CredentialSource: String, Sendable, Equatable {
    case keychain
    case environment
    case envFile = "file"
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
