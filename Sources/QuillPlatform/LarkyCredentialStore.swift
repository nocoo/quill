import Darwin
import Foundation
import QuillCore

public enum CredentialStoreError: Error, Sendable, Equatable {
    case testModeBlocksCredentialWrite
    case writeFailed(Int32)
}

public final class LarkyCredentialStore: LarkyCredentialProviding, GoogleDecisionCredentialProviding,
    @unchecked Sendable {
    public static let defaultEnvFileURL = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent(".config/larky/keys/quill.env")
    public static let defaultMagpieProvidersURL = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent(".config/magpie/providers.json")

    private let isTestMode: Bool
    private let environment: [String: String]
    private let envFileURL: URL
    private let magpieProvidersURL: URL

    public init(
        isTestMode: Bool,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        envFileURL: URL = LarkyCredentialStore.defaultEnvFileURL,
        magpieProvidersURL: URL = LarkyCredentialStore.defaultMagpieProvidersURL
    ) {
        self.isTestMode = isTestMode
        self.environment = environment
        self.envFileURL = envFileURL
        self.magpieProvidersURL = magpieProvidersURL
    }

    public func resolve(preferredBaseURL: String) -> ResolvedLarkyCredentials {
        // Test isolation strictly forbids reading host env or ~/.config/larky/keys/quill.env.
        guard !isTestMode else {
            return ResolvedLarkyCredentials(baseURL: preferredBaseURL, apiKey: nil, source: .unset)
        }
        if let parsed = loadEnvFile(), let fileKey = parsed["LARKY_API_KEY"], !fileKey.isEmpty {
            let fileURL = parsed["LARKY_MAI_BASE_URL"] ?? parsed["LARKY_BASE_URL"] ?? preferredBaseURL
            return ResolvedLarkyCredentials(baseURL: fileURL, apiKey: fileKey, source: .envFile)
        }
        if let envKey = environment["LARKY_API_KEY"], !envKey.isEmpty {
            let envURL = environment["LARKY_MAI_BASE_URL"] ?? environment["LARKY_BASE_URL"] ?? preferredBaseURL
            let origin = (try? LarkyEndpointResolver.resolve(preferredBaseURL).gatewayOrigin) ?? preferredBaseURL
            let envOrigin = (try? LarkyEndpointResolver.resolve(envURL).gatewayOrigin)
            if envOrigin == origin || envURL == preferredBaseURL || environment["LARKY_MAI_BASE_URL"] == nil {
                return ResolvedLarkyCredentials(baseURL: envURL, apiKey: envKey, source: .environment)
            }
        }
        return ResolvedLarkyCredentials(baseURL: preferredBaseURL, apiKey: nil, source: .unset)
    }

    public func saveKey(_ apiKey: String, forOrigin origin: String) throws {
        guard !isTestMode else {
            throw CredentialStoreError.testModeBlocksCredentialWrite
        }
        let existing = try? String(contentsOf: envFileURL, encoding: .utf8)
        let cleaned = existing.map { EnvFileParser.removing(contents: $0, keys: ["LARKY_MAI_BASE_URL"]) }
        let updated = EnvFileParser.upsert(
            contents: cleaned,
            updates: [("LARKY_BASE_URL", origin), ("LARKY_API_KEY", apiKey)]
        )
        try writePrivateFileAtomically(Data(updated.utf8), to: envFileURL)
    }

    public func deleteKey(forOrigin origin: String) throws {
        guard !isTestMode else {
            throw CredentialStoreError.testModeBlocksCredentialWrite
        }
        guard let existing = try? String(contentsOf: envFileURL, encoding: .utf8) else {
            return
        }
        let updated = EnvFileParser.removing(contents: existing, keys: ["LARKY_API_KEY"])
        if updated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try? FileManager.default.removeItem(at: envFileURL)
            return
        }
        try writePrivateFileAtomically(Data(updated.utf8), to: envFileURL)
    }

    public func resolveGoogleDecision() -> ResolvedLarkyCredentials {
        let fallbackURL = QuillConfig.defaultGoogleDecisionBaseURL
        guard !isTestMode else {
            return ResolvedLarkyCredentials(baseURL: fallbackURL, apiKey: nil, source: .unset)
        }
        if let data = try? Data(contentsOf: magpieProvidersURL),
           let parsed = MagpieProvidersParser.extractGoogleDecision(from: data) {
            return ResolvedLarkyCredentials(
                baseURL: parsed.baseURL,
                apiKey: parsed.apiKey,
                source: .magpieConfig
            )
        }
        if let envKey = firstNonEmpty(environment, keys: ["GOOGLE_DECISION_API_KEY", "GEMINI_API_KEY"]) {
            return ResolvedLarkyCredentials(baseURL: fallbackURL, apiKey: envKey, source: .environment)
        }
        return ResolvedLarkyCredentials(baseURL: fallbackURL, apiKey: nil, source: .unset)
    }

    private func firstNonEmpty(_ dict: [String: String], keys: [String]) -> String? {
        for key in keys {
            if let value = dict[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                return value
            }
        }
        return nil
    }

    private func loadEnvFile() -> [String: String]? {
        guard let content = try? String(contentsOf: envFileURL, encoding: .utf8) else {
            return nil
        }
        return EnvFileParser.parse(content)
    }

    private func writePrivateFileAtomically(_ data: Data, to destination: URL) throws {
        let dir = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let tmpURL = dir.appendingPathComponent(".\(destination.lastPathComponent).tmp-\(UUID().uuidString)")
        let fd = open(tmpURL.path, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
        guard fd >= 0 else {
            throw CredentialStoreError.writeFailed(errno)
        }
        defer { try? FileManager.default.removeItem(at: tmpURL) }
        var writeErr: Int32 = 0
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var remaining = raw.count
            var offset = 0
            while remaining > 0 {
                let written = write(fd, base.advanced(by: offset), remaining)
                if written < 0 {
                    writeErr = errno
                    break
                }
                offset += written
                remaining -= written
            }
        }
        _ = fchmod(fd, S_IRUSR | S_IWUSR)
        _ = close(fd)
        guard writeErr == 0 else {
            throw CredentialStoreError.writeFailed(writeErr)
        }
        guard rename(tmpURL.path, destination.path) == 0 else {
            throw CredentialStoreError.writeFailed(errno)
        }
    }
}
