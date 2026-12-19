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
        #expect(!defaultPaths.isTestMode)

        let argPaths = QuillPaths.resolve(
            arguments: ["quill", "--config-dir", dir.path],
            environment: ["QUILL_TEST_MODE": "1", "QUILL_CONFIG_DIR": "/tmp/ignored"]
        )
        #expect(argPaths.isTestMode && argPaths.configDirectory.path == dir.path)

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
}
