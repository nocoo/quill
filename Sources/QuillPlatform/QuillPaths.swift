import Foundation

public struct QuillPaths: Sendable, Equatable {
    public let configDirectory: URL
    public let configFile: URL
    public let lockFile: URL
    public let historyFile: URL
    public let vocabularyFile: URL
    public let recordingsDirectory: URL
    public let logsDirectory: URL
    public let speechLogFile: URL
    public let speechLogArchiveFile: URL
    public let speechLogLockFile: URL
    public let isTestMode: Bool

    public init(configDirectory: URL, isTestMode: Bool, recordingsDirectory: URL? = nil) {
        self.configDirectory = configDirectory
        self.configFile = configDirectory.appendingPathComponent("config.json")
        self.lockFile = configDirectory.appendingPathComponent("quill.lock")
        self.historyFile = configDirectory.appendingPathComponent("history.json")
        self.vocabularyFile = configDirectory.appendingPathComponent("vocabulary.json")
        self.recordingsDirectory = recordingsDirectory
            ?? configDirectory.appendingPathComponent("recordings", isDirectory: true)
        let logsDir = configDirectory.appendingPathComponent("logs", isDirectory: true)
        self.logsDirectory = logsDir
        self.speechLogFile = logsDir.appendingPathComponent("speech.jsonl")
        self.speechLogArchiveFile = logsDir.appendingPathComponent("speech.1.jsonl")
        self.speechLogLockFile = logsDir.appendingPathComponent("speech.log.lock")
        self.isTestMode = isTestMode
    }

    public static func resolve(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default
    ) -> QuillPaths {
        let isTestMode = environment["QUILL_TEST_MODE"] == "1"
        if let idx = arguments.firstIndex(of: "--config-dir"), idx + 1 < arguments.count {
            let dir = URL(fileURLWithPath: arguments[idx + 1], isDirectory: true)
            return QuillPaths(configDirectory: dir, isTestMode: isTestMode)
        }
        if let envDir = environment["QUILL_CONFIG_DIR"], !envDir.isEmpty {
            let dir = URL(fileURLWithPath: envDir, isDirectory: true)
            return QuillPaths(configDirectory: dir, isTestMode: isTestMode)
        }
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        let configDir = appSupport.appendingPathComponent("Quill", isDirectory: true)
        let recordingsDir: URL
        if isTestMode {
            recordingsDir = configDir.appendingPathComponent("recordings", isDirectory: true)
        } else {
            let docs = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                .appendingPathComponent("Documents", isDirectory: true)
            recordingsDir = docs.appendingPathComponent("Quill/Recordings", isDirectory: true)
        }
        return QuillPaths(
            configDirectory: configDir,
            isTestMode: isTestMode,
            recordingsDirectory: recordingsDir
        )
    }

    public func ensureDirectoryExists() throws {
        try ensurePrivateDirectory(at: configDirectory)
    }

    public func ensureRecordingsDirectoryExists() throws {
        try ensurePrivateDirectory(at: recordingsDirectory)
    }

    public func ensureLogsDirectoryExists() throws {
        try ensurePrivateDirectory(at: logsDirectory)
    }

    private func ensurePrivateDirectory(at url: URL) throws {
        let manager = FileManager.default
        if !manager.fileExists(atPath: url.path) {
            try manager.createDirectory(
                at: url,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            return
        }
        let attrs = try manager.attributesOfItem(atPath: url.path)
        guard (attrs[.type] as? FileAttributeType) == .typeDirectory else {
            throw CocoaError(.fileWriteFileExists)
        }
        let currentMode = (attrs[.posixPermissions] as? NSNumber)?.intValue
        if currentMode != 0o700 {
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        }
    }
}
