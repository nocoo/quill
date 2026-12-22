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

    @Test("persists and updates dictation history entries under quill.lock with 0600 permissions")
    func historyIntegrationPersistence() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = QuillPaths(configDirectory: dir, isTestMode: true)
        let store = FileLockAndAtomicStore(paths: paths)
        let entry = DictationHistoryEntry(
            engineMode: .hybrid,
            strategyLabel: "Hybrid+LLM融合",
            finalText: "最终输出",
            realtimeText: "实时识别",
            batchText: "批量转写",
            llmTrace: HistoryLLMTrace(model: "group/fast", outcome: "cleaned", cleanedText: "最终输出"),
            decisionTrace: HistoryDecisionTrace(statusSummary: "Decision 筛选中…"),
            insertionStatus: "已插入",
            insertionSucceeded: true
        )
        _ = try store.appendHistory(entry)
        let updated = try store.updateHistoryDecision(
            entryID: entry.id,
            candidates: ["Quill"],
            kept: ["Quill"],
            statusSummary: "候选 1 → 保留 1（Quill）"
        )
        #expect(updated.count == 1)
        #expect(updated[0].decisionTrace?.keptHotwords == ["Quill"])
        let attrs = try FileManager.default.attributesOfItem(atPath: paths.historyFile.path)
        #expect((attrs[.posixPermissions] as? Int) == 0o600)
    }

    @Test("syncs recording WAV files with historyLimit trims, replace, and clear under quill.lock")
    func audioRecordingsSyncedWithHistoryLimit() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = QuillPaths(configDirectory: dir, isTestMode: true)
        let store = FileLockAndAtomicStore(paths: paths)
        _ = try store.updateConfig { $0.historyLimit = 2 }

        let wav = Data(repeating: 0x05, count: 44 + 16_000)
        let e1 = DictationHistoryEntry(
            engineMode: .hybrid,
            strategyLabel: "Hybrid",
            finalText: "第一条",
            insertionStatus: "已插入",
            insertionSucceeded: true
        )
        let e2 = DictationHistoryEntry(
            engineMode: .hybrid,
            strategyLabel: "Hybrid",
            finalText: "第二条",
            insertionStatus: "已插入",
            insertionSucceeded: true
        )
        let list1 = try store.appendHistory(e1, audioData: wav)
        let list2 = try store.appendHistory(e2, audioData: wav)
        let f1 = try #require(list1.first?.audioFileName)
        let f2 = try #require(list2.first?.audioFileName)
        let u1 = try #require(store.audioFileURL(fileName: f1))
        let u2 = try #require(store.audioFileURL(fileName: f2))
        #expect(try store.loadHistoryAudio(fileName: f1) == wav)
        #expect(try store.loadHistoryAudio(fileName: f2) == wav)

        let updated = DictationHistoryEntry(
            id: list2[0].id,
            createdAt: list2[0].createdAt,
            engineMode: .hybrid,
            strategyLabel: "重跑 · Batch",
            finalText: "第二条重跑",
            insertionStatus: "已重跑 · 待复制",
            insertionSucceeded: true,
            audioFileName: f2
        )
        #expect(try store.replaceHistoryEntry(updated).first?.finalText == "第二条重跑")

        _ = try store.updateConfig { $0.historyLimit = 1 }
        #expect(!FileManager.default.fileExists(atPath: u1.path))
        #expect(FileManager.default.fileExists(atPath: u2.path))

        try store.clearHistory()
        #expect(!FileManager.default.fileExists(atPath: u2.path))
    }
}
