import Foundation
import QuillCore
import QuillPlatform
import Testing

@Suite("PlatformStorageIntegration")
struct PlatformStorageIntegrationTests {
    private func makeTempDir() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("quill-int-\(UUID().uuidString)", isDirectory: true)
    }

    @Test("resolves config dir precedence and creates 0700/0600 files")
    func pathsAndPermissions() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let envPaths = QuillPaths.resolve(
            arguments: ["quill"],
            environment: ["QUILL_CONFIG_DIR": dir.path, "QUILL_TEST_MODE": "1"]
        )
        #expect(envPaths.isTestMode)
        #expect(envPaths.configDirectory.path == dir.path)

        let argDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: argDir) }
        let argPaths = QuillPaths.resolve(
            arguments: ["quill", "--config-dir", argDir.path],
            environment: ["QUILL_CONFIG_DIR": dir.path]
        )
        #expect(argPaths.configDirectory.path == argDir.path)

        let store = FileLockAndAtomicStore(paths: envPaths)
        #expect(store.isConfigDirectoryHealthy())
        _ = try store.updateConfig { $0.historyLimit = 40 }

        let dirAttrs = try FileManager.default.attributesOfItem(atPath: dir.path)
        let fileAttrs = try FileManager.default.attributesOfItem(atPath: envPaths.configFile.path)
        #expect((dirAttrs[.posixPermissions] as? Int) == 0o700)
        #expect((fileAttrs[.posixPermissions] as? Int) == 0o600)
    }

    @Test("recovers corrupt json, rejects future schema, and purges history backups under lock")
    func corruptAndFutureSchemaAndPurge() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = QuillPaths(configDirectory: dir, isTestMode: true)
        try paths.ensureDirectoryExists()
        let store = FileLockAndAtomicStore(paths: paths)

        try Data("{corrupt".utf8).write(to: paths.configFile)
        let recovered = try store.loadConfig()
        #expect(recovered == QuillConfig())
        let entries = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(entries.contains { $0.hasPrefix("config.corrupt-") })

        var future = QuillConfig()
        future.schemaVersion = 99
        try JSONEncoder().encode(future).write(to: paths.configFile)
        #expect(throws: ConfigError.futureSchemaVersion(found: 99, supported: 1)) {
            _ = try store.loadConfig()
        }

        try FileManager.default.removeItem(at: paths.configFile)
        try Data("[]".utf8).write(to: paths.historyFile)
        try Data("{}".utf8).write(to: dir.appendingPathComponent("history.corrupt-123.json"))
        _ = try store.updateConfig { $0.historyLimit = 0 }
        let afterPurge = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(!afterPurge.contains("history.json"))
        #expect(!afterPurge.contains { $0.hasPrefix("history.corrupt-") })
    }

    @Test("serializes concurrent RMW updates across threads via quill.lock")
    func concurrentLocking() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = QuillPaths(configDirectory: dir, isTestMode: true)
        let store = FileLockAndAtomicStore(paths: paths)
        _ = try store.updateConfig { $0.historyLimit = 0 }

        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<20 {
                group.addTask {
                    _ = try store.updateConfig { $0.historyLimit += 1 }
                }
            }
            try await group.waitForAll()
        }
        let finalConfig = try store.loadConfig()
        #expect(finalConfig.historyLimit == 20)
    }
}
