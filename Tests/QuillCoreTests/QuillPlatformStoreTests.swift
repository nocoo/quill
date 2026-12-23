import Foundation
import QuillCore
import QuillPlatform
import Testing

@Suite("QuillPlatformStore")
struct QuillPlatformStoreTests {
    private func makeTempDir() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("quill-unit-store-\(UUID().uuidString)", isDirectory: true)
    }

    @Test("resolves config directory priority and writes atomic 0600 config")
    func pathsAndAtomicWrite() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let defaultPaths = QuillPaths.resolve(arguments: ["quill"], environment: [:])
        #expect(defaultPaths.configDirectory.lastPathComponent == "Quill")
        #expect(defaultPaths.recordingsDirectory.path.hasSuffix("/Documents/Quill/Recordings"))
        #expect(!defaultPaths.isTestMode)

        let argPaths = QuillPaths.resolve(
            arguments: ["quill", "--config-dir", dir.path],
            environment: ["QUILL_TEST_MODE": "1", "QUILL_CONFIG_DIR": "/tmp/ignored"]
        )
        #expect(argPaths.isTestMode && argPaths.configDirectory.path == dir.path)
        #expect(argPaths.recordingsDirectory == dir.appendingPathComponent("recordings", isDirectory: true))

        let store = FileLockAndAtomicStore(paths: argPaths)
        #expect(store.isConfigDirectoryHealthy())
        let updated = try store.updateConfig { $0.historyLimit = 30 }
        #expect(updated.historyLimit == 30)
        #expect(try store.loadConfig().historyLimit == 30)
    }

    @Test("recovers corrupt JSON, protects future schema, and purges history backups")
    func recoveryAndPurge() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = QuillPaths(configDirectory: dir, isTestMode: true)
        try paths.ensureDirectoryExists()
        let store = FileLockAndAtomicStore(paths: paths)

        try Data("{bad".utf8).write(to: paths.configFile)
        #expect(try store.loadConfig() == QuillConfig())
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(files.contains { $0.hasPrefix("config.corrupt-") })

        var future = QuillConfig()
        future.schemaVersion = 42
        try JSONEncoder().encode(future).write(to: paths.configFile)
        #expect(throws: ConfigError.futureSchemaVersion(found: 42, supported: 1)) {
            _ = try store.loadConfig()
        }

        try FileManager.default.removeItem(at: paths.configFile)
        try Data("[]".utf8).write(to: paths.historyFile)
        try Data("{}".utf8).write(to: dir.appendingPathComponent("history.corrupt-1.json"))
        try store.purgeHistoryFiles()
        let cleaned = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(!cleaned.contains("history.json"))
        #expect(!cleaned.contains { $0.hasPrefix("history.corrupt-") })

        #expect(try store.loadVocabulary().terms.isEmpty)
        let saved = try store.updateVocabulary { $0.merge(["Larky", "SwiftPM"]) }
        #expect(saved.terms == ["SwiftPM", "Larky"])
        #expect(try store.loadVocabulary().terms == ["SwiftPM", "Larky"])
        let perms = try FileManager.default.attributesOfItem(atPath: paths.vocabularyFile.path)[.posixPermissions]
        #expect((perms as? Int) == 0o600)
    }

    @Test("saves 0600 audio recordings synced with historyLimit, replace, remove, clear, and orphan cleanup")
    func audioRecordingsLifecycle() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = QuillPaths(configDirectory: dir, isTestMode: true)
        let store = FileLockAndAtomicStore(paths: paths)
        #expect(store.recordingsDirectoryURL == paths.recordingsDirectory)
        _ = try store.updateConfig { $0.historyLimit = 2 }

        let wav1 = Data(repeating: 0x11, count: 44 + 32_000)
        let wav2 = Data(repeating: 0x22, count: 44 + 16_000)
        let wav3 = Data(repeating: 0x33, count: 44 + 16_000)
        let e1 = HistoryTestFixtures.makeEntry(finalText: "一")
        let e2 = HistoryTestFixtures.makeEntry(finalText: "二")
        let e3 = HistoryTestFixtures.makeEntry(finalText: "三")

        let after1 = try store.appendHistory(e1, audioData: wav1)
        let file1 = try #require(after1.first?.audioFileName)
        #expect(after1.first?.audioDurationSeconds == 1.0)
        #expect(try store.loadHistoryAudio(fileName: file1) == wav1)
        let url1 = try #require(store.audioFileURL(fileName: file1))
        let perms = try FileManager.default.attributesOfItem(atPath: url1.path)[.posixPermissions]
        #expect((perms as? Int) == 0o600)
        #expect(store.audioFileURL(fileName: "../bad.wav") == nil)
        #expect(throws: CocoaError(.fileReadInvalidFileName)) { _ = try store.loadHistoryAudio(fileName: "../bad.wav") }

        let staleTemp = paths.recordingsDirectory.appendingPathComponent(".rec.tmp-orphan.m4a")
        let userFile = paths.recordingsDirectory.appendingPathComponent("keep-me.txt")
        try Data([1]).write(to: staleTemp)
        try Data("note".utf8).write(to: userFile)

        let after2 = try store.appendHistory(e2, audioData: wav2)
        let file2 = try #require(after2.first?.audioFileName)
        let url2 = try #require(store.audioFileURL(fileName: file2))
        try store.reconcileRecordings()
        let tempExists = FileManager.default.fileExists(atPath: staleTemp.path)
        #expect(!tempExists && FileManager.default.fileExists(atPath: userFile.path))

        let after3 = try store.appendHistory(e3, audioData: wav3)
        let file3 = try #require(after3.first?.audioFileName)
        let url3 = try #require(store.audioFileURL(fileName: file3))
        #expect(!FileManager.default.fileExists(atPath: url1.path))
        #expect(FileManager.default.fileExists(atPath: url2.path))

        var replaced = HistoryTestFixtures.makeEntry(id: after3[0].id, finalText: "三-重跑")
        replaced.audioFileName = file3
        let afterReplace = try store.replaceHistoryEntry(replaced)
        #expect(afterReplace[0].finalText == "三-重跑")
        #expect(try store.loadHistoryAudio(fileName: file3) == wav3)

        _ = try store.updateConfig { $0.historyLimit = 1 }
        #expect(!FileManager.default.fileExists(atPath: url2.path))
        #expect(FileManager.default.fileExists(atPath: url3.path))

        _ = try store.removeHistory(id: e3.id)
        #expect(!FileManager.default.fileExists(atPath: url3.path))

        _ = try store.updateConfig { $0.historyLimit = 0 }
        #expect(try store.appendHistory(e1, audioData: wav1).isEmpty)
        let remaining = try FileManager.default.contentsOfDirectory(atPath: paths.recordingsDirectory.path)
        #expect(remaining == ["keep-me.txt"])
    }
}
