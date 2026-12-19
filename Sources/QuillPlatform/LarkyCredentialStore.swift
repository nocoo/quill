import Foundation
import QuillCore
import Security

public enum CredentialStoreError: Error, Sendable, Equatable {
    case testModeBlocksKeychain
    case keychainFailure(Int32)
}

public final class LarkyCredentialStore: LarkyCredentialProviding, @unchecked Sendable {
    public static let keychainService = "com.nocoo.quill"
    public static let defaultEnvFileURL = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent(".config/larky/keys/quill.env")

    private let isTestMode: Bool
    private let environment: [String: String]
    private let envFileURL: URL
    private let readKeychain: @Sendable (String) -> String?
    private let writeKeychain: @Sendable (String, String) throws -> Void
    private let removeKeychain: @Sendable (String) throws -> Void

    public init(
        isTestMode: Bool,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        envFileURL: URL = LarkyCredentialStore.defaultEnvFileURL,
        readKeychain: (@Sendable (String) -> String?)? = nil,
        writeKeychain: (@Sendable (String, String) throws -> Void)? = nil,
        removeKeychain: (@Sendable (String) throws -> Void)? = nil
    ) {
        self.isTestMode = isTestMode
        self.environment = environment
        self.envFileURL = envFileURL
        self.readKeychain = readKeychain ?? { account in Self.defaultReadKeychain(account: account) }
        self.writeKeychain = writeKeychain ?? { account, value in
            try Self.defaultWriteKeychain(account: account, value: value)
        }
        self.removeKeychain = removeKeychain ?? { account in
            try Self.defaultRemoveKeychain(account: account)
        }
    }

    public func resolve(preferredBaseURL: String) -> ResolvedLarkyCredentials {
        // Test isolation strictly forbids reading host Keychain, host env, or ~/.config/larky/keys/quill.env.
        guard !isTestMode else {
            return ResolvedLarkyCredentials(baseURL: preferredBaseURL, apiKey: nil, source: .unset)
        }
        let origin = (try? LarkyEndpointResolver.resolve(preferredBaseURL).gatewayOrigin) ?? preferredBaseURL
        let account = "larky::\(origin)"
        if let stored = readKeychain(account), !stored.isEmpty {
            return ResolvedLarkyCredentials(baseURL: preferredBaseURL, apiKey: stored, source: .keychain)
        }
        if let envKey = environment["LARKY_API_KEY"], !envKey.isEmpty {
            let envURL = environment["LARKY_MAI_BASE_URL"] ?? environment["LARKY_BASE_URL"] ?? preferredBaseURL
            let envOrigin = (try? LarkyEndpointResolver.resolve(envURL).gatewayOrigin)
            if envOrigin == origin || envURL == preferredBaseURL || environment["LARKY_MAI_BASE_URL"] == nil {
                return ResolvedLarkyCredentials(baseURL: envURL, apiKey: envKey, source: .environment)
            }
        }
        if let parsed = loadEnvFile(), let fileKey = parsed["LARKY_API_KEY"], !fileKey.isEmpty {
            let fileURL = parsed["LARKY_MAI_BASE_URL"] ?? parsed["LARKY_BASE_URL"] ?? preferredBaseURL
            return ResolvedLarkyCredentials(baseURL: fileURL, apiKey: fileKey, source: .envFile)
        }
        return ResolvedLarkyCredentials(baseURL: preferredBaseURL, apiKey: nil, source: .unset)
    }

    public func saveKey(_ apiKey: String, forOrigin origin: String) throws {
        guard !isTestMode else {
            throw CredentialStoreError.testModeBlocksKeychain
        }
        try writeKeychain("larky::\(origin)", apiKey)
    }

    public func deleteKey(forOrigin origin: String) throws {
        guard !isTestMode else {
            throw CredentialStoreError.testModeBlocksKeychain
        }
        try removeKeychain("larky::\(origin)")
    }

    private func loadEnvFile() -> [String: String]? {
        guard let content = try? String(contentsOf: envFileURL, encoding: .utf8) else {
            return nil
        }
        return EnvFileParser.parse(content)
    }

    public static func readQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
    }

    public static func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: account
        ]
    }

    private static func defaultReadKeychain(account: String) -> String? {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(readQuery(account: account) as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            return nil
        }
        return String(bytes: data, encoding: .utf8)
    }

    private static func defaultWriteKeychain(account: String, value: String) throws {
        let data = Data(value.utf8)
        let query = baseQuery(account: account)
        if SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecSuccess {
            return
        }
        var addQuery = query
        addQuery[kSecValueData as String] = data
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus != errSecSuccess {
            throw CredentialStoreError.keychainFailure(addStatus)
        }
    }

    private static func defaultRemoveKeychain(account: String) throws {
        let status = SecItemDelete(baseQuery(account: account) as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            throw CredentialStoreError.keychainFailure(status)
        }
    }
}
