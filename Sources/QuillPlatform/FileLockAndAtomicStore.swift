import Darwin
import Foundation
import os
import QuillCore

public final class FileLockAndAtomicStore:
    @unchecked Sendable,
    QuillConfigStoreProviding,
    HotwordStoreProviding,
    HistoryStoreProviding {
    public let paths: QuillPaths
    private let configEncoder: JSONEncoder
    private let compactEncoder: JSONEncoder
    private let decoder: JSONDecoder
    private let clearEpoch = OSAllocatedUnfairLock(initialState: UInt64(0))

    public init(paths: QuillPaths) {
        self.paths = paths
        let configEncoder = JSONEncoder()
        configEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.configEncoder = configEncoder
        let compactEncoder = JSONEncoder()
        compactEncoder.outputFormatting = [.sortedKeys]
        self.compactEncoder = compactEncoder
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
        return try HistoryAudioCodec.decodeToWAV(fileURL: url)
    }

    public func loadConfig() throws -> QuillConfig {
        try withExclusiveLock {
            try loadConfigUnlocked()
        }
    }

    public func updateConfig(_ transform: (inout QuillConfig) throws -> Void) throws -> QuillConfig {
        try withExclusiveLock {
            let previous = try loadConfigUnlocked()
            var config = previous
            try transform(&config)
            try config.validate()
            try writeConfigUnlocked(config)
            if config.historyLimit == 0 {
                if previous.historyLimit != 0 || FileManager.default.fileExists(atPath: paths.historyFile.path) {
                    try purgeHistoryFilesUnlocked()
                }
            } else if config.historyLimit != previous.historyLimit {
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
            let original = try loadVocabularyUnlocked()
            var vocab = original
            try transform(&vocab)
            guard vocab != original || !FileManager.default.fileExists(atPath: paths.vocabularyFile.path) else {
                return vocab
            }
            let data = try compactEncoder.encode(vocab)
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

    public var currentClearEpoch: UInt64 {
        clearEpoch.withLock { $0 }
    }

    @discardableResult
    public func appendHistory(_ entry: DictationHistoryEntry, audioData: Data?) throws -> [DictationHistoryEntry] {
        try appendHistory(entry, audioData: audioData, expectedClearEpoch: nil)
    }

    @discardableResult
    public func appendHistory(
        _ entry: DictationHistoryEntry,
        audioData: Data?,
        expectedClearEpoch: UInt64?
    ) throws -> [DictationHistoryEntry] {
        let startClearEpoch = expectedClearEpoch ?? clearEpoch.withLock { $0 }
        if clearEpoch.withLock({ $0 }) != startClearEpoch {
            return try withExclusiveLock { try loadHistoryArchiveUnlocked().entries }
        }
        let initialLimit: Int = try withExclusiveLock {
            let limit = try loadConfigUnlocked().historyLimit
            if limit == 0 { try purgeHistoryFilesUnlocked() }
            return limit
        }
        guard initialLimit > 0 else { return [] }

        let stagedAudio = stageCompressedAudioOffLock(entry: entry, audioData: audioData)
        var stagedConsumed = false
        defer {
            if !stagedConsumed, let stagedAudio {
                try? FileManager.default.removeItem(at: stagedAudio.tempURL)
            }
        }
        return try withExclusiveLock {
            let limit = try loadConfigUnlocked().historyLimit
            guard limit > 0 else {
                try purgeHistoryFilesUnlocked()
                return []
            }
            if clearEpoch.withLock({ $0 }) != startClearEpoch {
                return try loadHistoryArchiveUnlocked().entries
            }
            // Load the existing archive BEFORE committing audio so corrupt-index recovery never drops it.
            var archive = try loadHistoryArchiveUnlocked()
            let previousAudio = archive.referencedAudioFileNames
            var storedEntry = entry
            let newlySavedAudio = commitAudioUnlocked(
                entry: &storedEntry,
                audioData: audioData,
                staged: stagedAudio,
                stagedConsumed: &stagedConsumed
            )
            archive.append(storedEntry, limit: limit)
            do {
                try writeHistoryArchiveUnlocked(archive)
            } catch {
                if let newlySavedAudio {
                    try? FileManager.default.removeItem(
                        at: paths.recordingsDirectory.appendingPathComponent(newlySavedAudio)
                    )
                }
                throw error
            }
            removeUnreferencedAudioUnlocked(previous: previousAudio, keeping: archive.referencedAudioFileNames)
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
            let previousAudio = archive.referencedAudioFileNames
            if archive.replace(entry) {
                try writeHistoryArchiveUnlocked(archive)
                removeUnreferencedAudioUnlocked(previous: previousAudio, keeping: archive.referencedAudioFileNames)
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
            let previousAudio = archive.referencedAudioFileNames
            archive.remove(id: id)
            try writeHistoryArchiveUnlocked(archive)
            removeUnreferencedAudioUnlocked(previous: previousAudio, keeping: archive.referencedAudioFileNames)
            return archive.entries
        }
    }

    public func clearHistory() throws {
        try purgeHistoryFiles()
    }

    public func reconcileRecordings() throws {
        try withExclusiveLock {
            // Only sweep stale staging temp files automatically; preserve unindexed recordings until explicit purge.
            cleanTemporaryRecordingsUnlocked()
        }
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
        let data = try compactEncoder.encode(archive)
        try writeAtomicUnlocked(data: data, to: paths.historyFile, tempPrefix: ".history.tmp-")
    }

    private func trimHistoryUnlocked(to limit: Int) throws {
        guard FileManager.default.fileExists(atPath: paths.historyFile.path),
              let data = try? Data(contentsOf: paths.historyFile),
              var archive = try? decoder.decode(DictationHistoryArchive.self, from: data) else {
            return
        }
        let previousAudio = archive.referencedAudioFileNames
        if archive.entries.count > limit {
            archive.trim(to: limit)
            try writeHistoryArchiveUnlocked(archive)
            removeUnreferencedAudioUnlocked(previous: previousAudio, keeping: archive.referencedAudioFileNames)
        }
    }

    private func writeConfigUnlocked(_ config: QuillConfig) throws {
        let data = try configEncoder.encode(config)
        try writeAtomicUnlocked(data: data, to: paths.configFile, tempPrefix: ".config.tmp-")
    }
}

extension FileLockAndAtomicStore {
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
        clearEpoch.withLock { $0 &+= 1 }
        let manager = FileManager.default
        let items = try manager.contentsOfDirectory(at: paths.configDirectory, includingPropertiesForKeys: nil)
        for item in items {
            let name = item.lastPathComponent
            if name == "history.json" || name.hasPrefix("history.corrupt-") || name.hasPrefix(".history.tmp-") {
                try manager.removeItem(at: item)
            }
        }
        purgeManagedRecordingsUnlocked()
    }
}
