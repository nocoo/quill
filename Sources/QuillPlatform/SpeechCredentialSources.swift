import Darwin
import Foundation
import QuillCore

public enum CredentialStoreError: Error, Sendable, Equatable {
    case testModeBlocksCredentialWrite
    case writeFailed(Int32)
}

public final class LocalSpeechCredentialSources: SpeechCredentialSourceAccess,
    GoogleDecisionCredentialProviding, Sendable {
    public static let defaultConfigRootURL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        .appendingPathComponent(".config", isDirectory: true)

    public let isTestMode: Bool
    private let environment: [String: String]
    private let configRootURL: URL

    public init(
        isTestMode: Bool,
        environment: [String: String]? = nil,
        configRootURL: URL = LocalSpeechCredentialSources.defaultConfigRootURL
    ) {
        self.isTestMode = isTestMode
        // Never capture host environment in test mode unless explicitly injected for isolated tests.
        self.environment = isTestMode ? [:] : (environment ?? ProcessInfo.processInfo.environment)
        self.configRootURL = configRootURL
    }

    public func environmentValue(forKey key: String) -> String? {
        guard !isTestMode else { return nil }
        guard let raw = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        return raw
    }

    public func readPrivateFileUTF8(at relativeConfigPath: String) -> String? {
        guard let data = readPrivateFileData(at: relativeConfigPath) else { return nil }
        return String(bytes: data, encoding: .utf8)
    }

    public func readPrivateFileData(at relativeConfigPath: String) -> Data? {
        guard !isTestMode, let url = resolveSafeURL(relativeConfigPath) else { return nil }
        return try? Data(contentsOf: url)
    }

    public func writePrivateFileAtomically(_ data: Data, at relativeConfigPath: String) throws {
        guard !isTestMode else {
            throw CredentialStoreError.testModeBlocksCredentialWrite
        }
        guard let destination = resolveSafeURL(relativeConfigPath) else {
            throw CredentialStoreError.writeFailed(EINVAL)
        }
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

    public func removePrivateFileIfPresent(at relativeConfigPath: String) throws {
        guard !isTestMode else {
            throw CredentialStoreError.testModeBlocksCredentialWrite
        }
        guard let destination = resolveSafeURL(relativeConfigPath) else { return }
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
    }

    public func resolveGoogleDecision() -> ResolvedDecisionCredentials {
        let fallbackURL = QuillConfig.defaultGoogleDecisionBaseURL
        guard !isTestMode else {
            return ResolvedDecisionCredentials(baseURL: fallbackURL, apiKey: nil, source: .unset)
        }
        if let data = readPrivateFileData(at: "magpie/providers.json"),
           let parsed = MagpieProvidersParser.extractGoogleDecision(from: data) {
            return ResolvedDecisionCredentials(
                baseURL: parsed.baseURL,
                apiKey: parsed.apiKey,
                source: .magpieConfig
            )
        }
        for key in ["GOOGLE_DECISION_API_KEY", "GEMINI_API_KEY"] {
            if let envKey = environmentValue(forKey: key) {
                return ResolvedDecisionCredentials(baseURL: fallbackURL, apiKey: envKey, source: .environment)
            }
        }
        return ResolvedDecisionCredentials(baseURL: fallbackURL, apiKey: nil, source: .unset)
    }

    private func resolveSafeURL(_ relativeConfigPath: String) -> URL? {
        let trimmed = relativeConfigPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("/"),
              !trimmed.contains("..") else {
            return nil
        }
        return configRootURL.appendingPathComponent(trimmed)
    }
}
