import Darwin
import Foundation
import QuillCore

public final class FileLockAndAtomicStore:
    @unchecked Sendable,
    QuillConfigStoreProviding,
    HotwordStoreProviding,
    HistoryStoreProviding {
    public let paths: QuillPaths
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(paths: QuillPaths) {
        self.paths = paths
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder = encoder
        self.decoder = JSONDecoder()
    }

    public var recordingsDirectoryURL: URL? {
        paths.recordingsDirectory
    }

    public func audioFileURL(fileName: String) -> URL? {
        guard DictationHistoryEntry.isSafeAudioFileName(fileName) else { return nil }
        return paths.recordingsDirectory.appendingPathComponent(fileName)
    }

    public func loadHistoryAudio(fileName: String) throws -> Data {
        guard let url = audioFileURL(fileName: fileName) else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        return try Data(contentsOf: url)
    }

    public func loadConfig() throws -> QuillConfig {
        try withExclusiveLock {
            try loadConfigUnlocked()
        }
    }

    public func updateConfig(_ transform: (inout QuillConfig) throws -> Void) throws -> QuillConfig {
        try withExclusiveLock {
            var config = try loadConfigUnlocked()
            try transform(&config)
            try config.validate()
            try writeConfigUnlocked(config)
            if config.historyLimit == 0 {
                try purgeHistoryFilesUnlocked()
            } else {
                try trimHistoryUnlocked(to: config.historyLimit)
            }
            return config
        }
    }

    public func loadVocabulary() throws -> HotwordVocabulary {
        try withExclusiveLock {
            try loadVocabularyUnlocked()
        }
    }

    @discardableResult
    public func updateVocabulary(_ transform: (inout HotwordVocabulary) throws -> Void) throws -> HotwordVocabulary {
        try withExclusiveLock {
            var vocab = try loadVocabularyUnlocked()
            try transform(&vocab)
            let data = try encoder.encode(vocab)
            try writeAtomicUnlocked(data: data, to: paths.vocabularyFile, tempPrefix: ".vocabulary.tmp-")
            return vocab
        }
    }

    public func purgeHistoryFiles() throws {
        try withExclusiveLock {
            try purgeHistoryFilesUnlocked()
        }
    }

    public func loadHistory() throws -> [DictationHistoryEntry] {
        try withExclusiveLock {
            try loadHistoryArchiveUnlocked().entries
        }
    }

    @discardableResult
    public func appendHistory(_ entry: DictationHistoryEntry, audioData: Data?) throws -> [DictationHistoryEntry] {
        try withExclusiveLock {
            let limit = try loadConfigUnlocked().historyLimit
            guard limit > 0 else {
                try purgeHistoryFilesUnlocked()
                return []
            }
            var storedEntry = entry
            if let audioData, audioData.count > DictationHistoryEntry.wavHeaderBytes {
                let candidate = storedEntry.audioFileName
                    ?? DictationHistoryEntry.makeAudioFileName(createdAt: storedEntry.createdAt, id: storedEntry.id)
                if saveAudioUnlocked(audioData, fileName: candidate) {
                    storedEntry.audioFileName = candidate
                    storedEntry.audioDurationSeconds = storedEntry.audioDurationSeconds
                        ?? DictationHistoryEntry.wavDurationSeconds(for: audioData)
                } else {
                    storedEntry.audioFileName = nil
                    storedEntry.audioDurationSeconds = nil
                }
            }
            var archive = try loadHistoryArchiveUnlocked()
            archive.append(storedEntry, limit: limit)
            try writeHistoryArchiveUnlocked(archive)
            syncRecordingsWithArchiveUnlocked(archive)
            return archive.entries
        }
    }

    @discardableResult
    public func replaceHistoryEntry(_ entry: DictationHistoryEntry) throws -> [DictationHistoryEntry] {
        try withExclusiveLock {
            let limit = try loadConfigUnlocked().historyLimit
            guard limit > 0 else {
                try purgeHistoryFilesUnlocked()
                return []
            }
            var archive = try loadHistoryArchiveUnlocked()
            if archive.replace(entry) {
                try writeHistoryArchiveUnlocked(archive)
                syncRecordingsWithArchiveUnlocked(archive)
            }
            return archive.entries
        }
    }

    @discardableResult
    public func updateHistoryDecision(
        entryID: UUID,
        candidates: [String],
        kept: [String],
        statusSummary: String
    ) throws -> [DictationHistoryEntry] {
        try withExclusiveLock {
            let limit = try loadConfigUnlocked().historyLimit
            guard limit > 0 else {
                try purgeHistoryFilesUnlocked()
                return []
            }
            var archive = try loadHistoryArchiveUnlocked()
            if archive.updateDecision(
                entryID: entryID,
                candidates: candidates,
                kept: kept,
                statusSummary: statusSummary
            ) {
                try writeHistoryArchiveUnlocked(archive)
            }
            return archive.entries
        }
    }

    @discardableResult
    public func removeHistory(id: UUID) throws -> [DictationHistoryEntry] {
        try withExclusiveLock {
            var archive = try loadHistoryArchiveUnlocked()
            archive.remove(id: id)
            try writeHistoryArchiveUnlocked(archive)
            syncRecordingsWithArchiveUnlocked(archive)
            return archive.entries
        }
    }

    public func clearHistory() throws {
        try purgeHistoryFiles()
    }

    public func isConfigDirectoryHealthy() -> Bool {
        do {
            try paths.ensureDirectoryExists()
            return FileManager.default.isWritableFile(atPath: paths.configDirectory.path)
        } catch {
            return false
        }
    }

    public func withExclusiveLock<T>(timeoutMs: Int = 3_000, _ body: () throws -> T) throws -> T {
        try paths.ensureDirectoryExists()
        let fd = open(paths.lockFile.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard fd >= 0 else {
            throw ConfigError.lockTimeout
        }
        defer { close(fd) }
        fchmod(fd, S_IRUSR | S_IWUSR)

        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1_000.0)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            if errno != EWOULDBLOCK || Date() >= deadline {
                throw ConfigError.lockTimeout
            }
            usleep(10_000)
        }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }

    private func loadConfigUnlocked() throws -> QuillConfig {
        let manager = FileManager.default
        guard manager.fileExists(atPath: paths.configFile.path) else {
            return QuillConfig()
        }
        let data = try Data(contentsOf: paths.configFile)
        do {
            let decoded = try decoder.decode(QuillConfig.self, from: data)
            if decoded.schemaVersion > QuillConfig.currentSchemaVersion {
                throw ConfigError.futureSchemaVersion(
                    found: decoded.schemaVersion,
                    supported: QuillConfig.currentSchemaVersion
                )
            }
            try decoded.validate()
            return decoded
        } catch let error as ConfigError {
            throw error
        } catch {
            let stamp = Int64(Date().timeIntervalSince1970 * 1_000)
            let backupName = "config.corrupt-\(stamp)-\(UUID().uuidString).json"
            let backup = paths.configDirectory.appendingPathComponent(backupName)
            try? manager.moveItem(at: paths.configFile, to: backup)
            return QuillConfig()
        }
    }

    private func loadVocabularyUnlocked() throws -> HotwordVocabulary {
        guard FileManager.default.fileExists(atPath: paths.vocabularyFile.path) else {
            return HotwordVocabulary()
        }
        let data = try Data(contentsOf: paths.vocabularyFile)
        return (try? decoder.decode(HotwordVocabulary.self, from: data)) ?? HotwordVocabulary()
    }

    private func loadHistoryArchiveUnlocked() throws -> DictationHistoryArchive {
        let manager = FileManager.default
        guard manager.fileExists(atPath: paths.historyFile.path) else {
            return DictationHistoryArchive()
        }
        let data = try Data(contentsOf: paths.historyFile)
        do {
            return try decoder.decode(DictationHistoryArchive.self, from: data)
        } catch {
            let stamp = Int64(Date().timeIntervalSince1970 * 1_000)
            let backupName = "history.corrupt-\(stamp)-\(UUID().uuidString).json"
            let backup = paths.configDirectory.appendingPathComponent(backupName)
            try? manager.moveItem(at: paths.historyFile, to: backup)
            return DictationHistoryArchive()
        }
    }

    private func writeHistoryArchiveUnlocked(_ archive: DictationHistoryArchive) throws {
        let data = try encoder.encode(archive)
        try writeAtomicUnlocked(data: data, to: paths.historyFile, tempPrefix: ".history.tmp-")
    }

    private func trimHistoryUnlocked(to limit: Int) throws {
        guard FileManager.default.fileExists(atPath: paths.historyFile.path) else { return }
        var archive = try loadHistoryArchiveUnlocked()
        if archive.entries.count > limit {
            archive.trim(to: limit)
            try writeHistoryArchiveUnlocked(archive)
        }
        syncRecordingsWithArchiveUnlocked(archive)
    }

    private func writeConfigUnlocked(_ config: QuillConfig) throws {
        let data = try encoder.encode(config)
        try writeAtomicUnlocked(data: data, to: paths.configFile, tempPrefix: ".config.tmp-")
    }
}

private extension FileLockAndAtomicStore {
    func saveAudioUnlocked(_ data: Data, fileName: String) -> Bool {
        guard DictationHistoryEntry.isSafeAudioFileName(fileName) else { return false }
        do {
            try paths.ensureRecordingsDirectoryExists()
            let destination = paths.recordingsDirectory.appendingPathComponent(fileName)
            try writeAtomicUnlocked(
                data: data,
                to: destination,
                inDirectory: paths.recordingsDirectory,
                tempPrefix: ".rec.tmp-"
            )
            return true
        } catch {
            return false
        }
    }

    func syncRecordingsWithArchiveUnlocked(_ archive: DictationHistoryArchive) {
        let manager = FileManager.default
        guard manager.fileExists(atPath: paths.recordingsDirectory.path),
              let items = try? manager.contentsOfDirectory(
                at: paths.recordingsDirectory,
                includingPropertiesForKeys: nil
              ) else {
            return
        }
        let keep = archive.referencedAudioFileNames
        for item in items {
            let name = item.lastPathComponent
            let isManagedAudio = DictationHistoryEntry.isSafeAudioFileName(name) || name.hasPrefix(".rec.tmp-")
            if isManagedAudio && !keep.contains(name) {
                try? manager.removeItem(at: item)
            }
        }
    }

    func writeAtomicUnlocked(
        data: Data,
        to destination: URL,
        inDirectory directory: URL? = nil,
        tempPrefix: String
    ) throws {
        let dir = directory ?? paths.configDirectory
        let tempURL = dir.appendingPathComponent("\(tempPrefix)\(UUID().uuidString)")
        let fd = open(tempURL.path, O_CREAT | O_WRONLY | O_TRUNC, S_IRUSR | S_IWUSR)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var succeeded = false
        defer {
            close(fd)
            if !succeeded {
                try? FileManager.default.removeItem(at: tempURL)
            }
        }
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < raw.count {
                let count = write(fd, base.advanced(by: written), raw.count - written)
                if count <= 0 {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                written += count
            }
        }
        fsync(fd)
        fchmod(fd, S_IRUSR | S_IWUSR)
        _ = try FileManager.default.replaceItemAt(destination, withItemAt: tempURL)
        succeeded = true
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
    }

    func purgeHistoryFilesUnlocked() throws {
        let manager = FileManager.default
        let items = try manager.contentsOfDirectory(at: paths.configDirectory, includingPropertiesForKeys: nil)
        for item in items {
            let name = item.lastPathComponent
            if name == "history.json" || name.hasPrefix("history.corrupt-") || name.hasPrefix(".history.tmp-") {
                try manager.removeItem(at: item)
            }
        }
        syncRecordingsWithArchiveUnlocked(DictationHistoryArchive())
    }
}
