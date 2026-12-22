import Foundation
import QuillCore
import QuillPlatform
import Testing

struct HistoryBatchStub: BatchTranscriptionClient {
    let result: RealtimeTranscriptResult
    func transcribe(wavData: Data) async -> RealtimeTranscriptResult { result }
}

struct HistoryRTStub: RealtimeDictationClient {
    let result: RealtimeTranscriptResult
    func start() async throws {}
    func appendPCM(_ data: Data) async {}
    func commitSegment() async {}
    func finish() async -> RealtimeTranscriptResult { result }
    func abort() async {}
}

struct HistoryProcStub: TranscriptPostProcessor {
    let cleanupResult: CleanupResult
    let decisionResult: CleanupResult
    let hotwords: [String]

    func cleanup(
        rtText: String?,
        batchText: String?,
        config: QuillConfig,
        vocabulary: [String],
        mappings: [VocabularyMapping]
    ) async -> CleanupResult { cleanupResult }

    func selectWithDecision(
        rtText: String,
        batchText: String,
        config: QuillConfig,
        vocabulary: [String]
    ) async -> CleanupResult { decisionResult }

    func extractHotwords(
        from text: String,
        candidates: [String],
        config: QuillConfig
    ) async -> [String] { hotwords }

    func executeCommand(_ input: CommandCleanupInput, config: QuillConfig) async -> CleanupResult {
        cleanupResult
    }
}

struct HistoryCredsStub: LarkyCredentialProviding {
    func resolve(preferredBaseURL: String) -> ResolvedLarkyCredentials {
        ResolvedLarkyCredentials(baseURL: "https://larky.hexly.ai/mai", apiKey: "lky_ok", source: .envFile)
    }
    func saveKey(_ apiKey: String, forOrigin origin: String) throws {}
    func deleteKey(forOrigin origin: String) throws {}
}

struct HistoryTriggerExecStub: TriggerCommandExecuting {
    let result: TriggerCommandResult
    func execute(rule: TriggerWordRule, payload: String) async -> TriggerCommandResult { result }
}

struct DecisionUpdateRecord {
    let entryID: UUID
    let candidates: [String]
    let kept: [String]
    let summary: String
}

final class InMemoryHistoryStore:
    QuillConfigStoreProviding,
    HistoryStoreProviding,
    HotwordStoreProviding,
    @unchecked Sendable {
    var config = QuillConfig()
    var entries: [DictationHistoryEntry] = []
    var audioFiles: [String: Data] = [:]
    var vocabulary = HotwordVocabulary()
    var shouldThrow = false
    var recordingsDirectoryURL: URL? { FileManager.default.temporaryDirectory }

    func isConfigDirectoryHealthy() -> Bool { true }
    func loadConfig() throws -> QuillConfig { config }
    func updateConfig(_ transform: (inout QuillConfig) throws -> Void) throws -> QuillConfig {
        try transform(&config)
        var archive = DictationHistoryArchive(entries: entries)
        archive.trim(to: config.historyLimit)
        entries = archive.entries
        let keep = archive.referencedAudioFileNames
        audioFiles = audioFiles.filter { keep.contains($0.key) }
        return config
    }

    func loadVocabulary() throws -> HotwordVocabulary { vocabulary }
    func updateVocabulary(_ transform: (inout HotwordVocabulary) throws -> Void) throws -> HotwordVocabulary {
        try transform(&vocabulary)
        return vocabulary
    }

    func audioFileURL(fileName: String) -> URL? {
        guard DictationHistoryEntry.isSafeAudioFileName(fileName) else { return nil }
        return recordingsDirectoryURL?.appendingPathComponent(fileName)
    }

    func loadHistoryAudio(fileName: String) throws -> Data {
        if shouldThrow { throw ConfigError.lockTimeout }
        guard let data = audioFiles[fileName] else { throw CocoaError(.fileReadNoSuchFile) }
        return data
    }

    func loadHistory() throws -> [DictationHistoryEntry] {
        if shouldThrow { throw ConfigError.lockTimeout }
        return entries
    }

    func appendHistory(_ entry: DictationHistoryEntry, audioData: Data?) throws -> [DictationHistoryEntry] {
        if shouldThrow { throw ConfigError.lockTimeout }
        var stored = entry
        if let audioData, !audioData.isEmpty, config.historyLimit > 0 {
            let name = entry.audioFileName
                ?? DictationHistoryEntry.makeAudioFileName(createdAt: entry.createdAt, id: entry.id)
            audioFiles[name] = audioData
            stored.audioFileName = name
            stored.audioDurationSeconds = entry.audioDurationSeconds
                ?? DictationHistoryEntry.wavDurationSeconds(for: audioData)
        }
        var archive = DictationHistoryArchive(entries: entries)
        archive.append(stored, limit: config.historyLimit)
        entries = archive.entries
        let keep = archive.referencedAudioFileNames
        audioFiles = audioFiles.filter { keep.contains($0.key) }
        return entries
    }

    func replaceHistoryEntry(_ entry: DictationHistoryEntry) throws -> [DictationHistoryEntry] {
        if shouldThrow { throw ConfigError.lockTimeout }
        var archive = DictationHistoryArchive(entries: entries)
        _ = archive.replace(entry)
        entries = archive.entries
        return entries
    }

    func updateHistoryDecision(
        entryID: UUID,
        candidates: [String],
        kept: [String],
        statusSummary: String
    ) throws -> [DictationHistoryEntry] {
        var archive = DictationHistoryArchive(entries: entries)
        archive.updateDecision(entryID: entryID, candidates: candidates, kept: kept, statusSummary: statusSummary)
        entries = archive.entries
        return entries
    }

    func removeHistory(id: UUID) throws -> [DictationHistoryEntry] {
        if shouldThrow { throw ConfigError.lockTimeout }
        entries.removeAll { $0.id == id }
        let keep = DictationHistoryArchive(entries: entries).referencedAudioFileNames
        audioFiles = audioFiles.filter { keep.contains($0.key) }
        return entries
    }

    func clearHistory() throws {
        if shouldThrow { throw ConfigError.lockTimeout }
        entries.removeAll()
        audioFiles.removeAll()
    }
}

enum HistoryTestFixtures {
    static func makeSnapshot(
        generation: UInt64 = 1,
        window: String? = "win",
        element: String? = "el",
        securityBlocked: Bool = false,
        nonEditable: Bool = false
    ) -> TargetIdentitySnapshot {
        TargetIdentitySnapshot(
            capturedGeneration: generation,
            pid: 77,
            windowToken: window,
            elementToken: element,
            securityBlocked: securityBlocked,
            accessibilityTrusted: true,
            postEventAccess: true,
            axObservation: .opaqueUnsupported,
            isConfirmedNonEditable: nonEditable
        )
    }

    static func makeEntry(
        id: UUID = UUID(),
        finalText: String = "整理后的文本",
        rt: String? = "语音原稿",
        batch: String? = "批量原稿",
        merge: String? = nil,
        kept: [String] = []
    ) -> DictationHistoryEntry {
        DictationHistoryEntry(
            id: id,
            engineMode: .hybrid,
            kind: .dictation,
            strategyLabel: "Hybrid+LLM融合",
            finalText: finalText,
            realtimeText: rt,
            batchText: batch,
            llmTrace: HistoryLLMTrace(
                model: "group/fast",
                outcome: CleanupOutcome.cleaned.rawValue,
                cleanedText: finalText,
                latencyMs: 95
            ),
            decisionTrace: HistoryDecisionTrace(
                mergeResultText: merge,
                hotwordCandidates: ["Magpie", "Quill"],
                keptHotwords: kept,
                statusSummary: kept.isEmpty ? "未保留" : "候选 2 → 保留 1"
            ),
            insertionStatus: "已插入",
            insertionSucceeded: true
        )
    }
}

@Suite("DictationHistoryStore")
struct DictationHistoryStoreTests {
    @Test("DictationHistoryArchive appends, deduplicates, trims, updates Decision, removes, and filters")
    func historyArchiveLifecycle() {
        #expect(HistoryEntryKind.dictation.title == "听写")
        #expect(HistoryEntryKind.command.title == "选区指令")
        #expect(HistoryEntryKind.trigger.title == "触发词")
        #expect(HistoryEntryKind.skipWait.title == "立即上屏")

        var archive = DictationHistoryArchive()
        let first = HistoryTestFixtures.makeEntry(finalText: "第一条", rt: "rt一", kept: ["SwiftPM"])
        let second = HistoryTestFixtures.makeEntry(finalText: "第二条", batch: "batch二", merge: "决策优选句")
        archive.append(first, limit: 2)
        archive.append(second, limit: 2)
        #expect(archive.entries.map(\.id) == [second.id, first.id])

        let ok = archive.updateDecision(
            entryID: second.id,
            candidates: ["Larky", "Magpie"],
            kept: ["Larky"],
            statusSummary: "候选 2 → 保留 1（Larky）"
        )
        #expect(ok && !archive.updateDecision(entryID: UUID(), candidates: [], kept: [], statusSummary: ""))
        #expect(archive.entries[0].decisionTrace?.keptHotwords == ["Larky"])
        #expect(DictationHistoryArchive.filter(archive.entries, query: "  ").count == 2)
        #expect(DictationHistoryArchive.filter(archive.entries, query: "larky").map(\.id) == [second.id])
        #expect(DictationHistoryArchive.filter(archive.entries, query: "决策优选").map(\.id) == [second.id])
        #expect(DictationHistoryArchive.filter(archive.entries, query: "swiftpm").map(\.id) == [first.id])

        let third = HistoryTestFixtures.makeEntry(finalText: "第三条")
        archive.append(third, limit: 2)
        #expect(archive.entries.map(\.id) == [third.id, second.id])
        archive.remove(id: second.id)
        #expect(archive.entries.map(\.id) == [third.id])
        archive.append(first, limit: 0)
        #expect(archive.entries.isEmpty)
        archive.append(first, limit: 5)
        archive.trim(to: 0)
        #expect(archive.entries.isEmpty)
    }

    @Test("FileLockAndAtomicStore persists history with 0600, updates Decision, trims, and recovers")
    func platformHistoryPersistence() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("quill-hist-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = QuillPaths(configDirectory: dir, isTestMode: true)
        let store = FileLockAndAtomicStore(paths: paths)

        #expect(try store.loadHistory().isEmpty)
        let first = HistoryTestFixtures.makeEntry(finalText: "第一句")
        let second = HistoryTestFixtures.makeEntry(finalText: "第二句")
        _ = try store.appendHistory(first)
        let afterSecond = try store.appendHistory(second)
        #expect(afterSecond.map(\.id) == [second.id, first.id])

        let attrs = try FileManager.default.attributesOfItem(atPath: paths.historyFile.path)
        #expect((attrs[.posixPermissions] as? Int) == 0o600)

        let afterDecision = try store.updateHistoryDecision(
            entryID: second.id,
            candidates: ["Quill"],
            kept: ["Quill"],
            statusSummary: "候选 1 → 保留 1（Quill）"
        )
        #expect(afterDecision.first?.decisionTrace?.keptHotwords == ["Quill"])

        _ = try store.updateConfig { $0.historyLimit = 1 }
        #expect(try store.loadHistory().map(\.id) == [second.id])
        _ = try store.removeHistory(id: second.id)
        #expect(try store.loadHistory().isEmpty)

        _ = try store.appendHistory(first)
        try store.clearHistory()
        #expect(try store.loadHistory().isEmpty)

        try Data("{broken".utf8).write(to: paths.historyFile)
        #expect(try store.loadHistory().isEmpty)
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(files.contains { $0.hasPrefix("history.corrupt-") })

        _ = try store.updateConfig { $0.historyLimit = 0 }
        #expect(try store.appendHistory(first).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: paths.historyFile.path))
    }

    @Test("DualEnginePostProcessor records voice, LLM, and Decision traces across merge strategies")
    func dualEngineTraces() async {
        let proc = HistoryProcStub(
            cleanupResult: CleanupResult(
                text: "清理后句子",
                outcome: .cleaned,
                latencyMs: 90,
                model: "group/fast",
                candidateTerms: ["Quill"]
            ),
            decisionResult: CleanupResult(
                text: "逐句优选结果",
                outcome: .decisionSelected,
                latencyMs: 65,
                model: "gemini-decision-2"
            ),
            hotwords: ["Quill"]
        )
        let decisionCfg = QuillConfig(engineMode: .hybrid, hybridMergeStrategy: .decisionSelect, llmEnabled: true)
        let decisionOut = await DualEnginePostProcessor.runHybrid(
            rtResult: .usable(text: "实时原句", completeness: .complete),
            batchResult: .usable(text: "批量原句", completeness: .complete),
            batchMs: 120,
            postProcessor: proc,
            config: decisionCfg,
            vocabulary: [],
            mappings: []
        )
        #expect(decisionOut.realtimeText == "实时原句" && decisionOut.batchText == "批量原句")
        #expect(decisionOut.decisionMergeText == "逐句优选结果")
        #expect(decisionOut.llmTrace?.outcome == CleanupOutcome.decisionSelected.rawValue)

        let preferBatchCfg = QuillConfig(engineMode: .hybrid, hybridMergeStrategy: .preferBatch, llmEnabled: true)
        let preferBatchOut = await DualEnginePostProcessor.runHybrid(
            rtResult: .usable(text: "RT稿", completeness: .complete),
            batchResult: .usable(text: "Batch稿", completeness: .complete),
            batchMs: 100,
            postProcessor: proc,
            config: preferBatchCfg,
            vocabulary: [],
            mappings: []
        )
        #expect(preferBatchOut.realtimeText == "RT稿" && preferBatchOut.batchText == "Batch稿")
        #expect(preferBatchOut.llmTrace?.cleanedText == "清理后句子")
        #expect(preferBatchOut.llmTrace?.model == "group/fast")
    }

    @Test("SettingsViewModel loads, updates, removes, clears, and trims history entries")
    @MainActor
    func settingsViewModelHistory() {
        let store = InMemoryHistoryStore()
        let first = HistoryTestFixtures.makeEntry(finalText: "第一条")
        let second = HistoryTestFixtures.makeEntry(finalText: "第二条")
        store.entries = [first, second]
        let perms = PermissionsSnapshot(
            microphone: .authorized,
            accessibilityTrusted: true,
            postEventAccess: true,
            hotkeyBackend: .hidTap
        )
        let vm = SettingsViewModel(
            store: store,
            permissionsReader: { perms },
            micRequester: {},
            axPrompter: {},
            openSettings: { _ in },
            historyStore: store
        )
        #expect(vm.historyEntries.count == 2)
        vm.applyConfig(key: "historyLimit", value: "1")
        #expect(vm.historyEntries.count == 1)
        store.entries = [first, second]
        vm.applyHistoryEntries([first, second])
        #expect(vm.historyEntries.count == 2)
        vm.removeHistoryEntry(id: first.id)
        #expect(vm.historyEntries.map(\.id) == [second.id])
        vm.clearHistory()
        #expect(vm.historyEntries.isEmpty)

        store.shouldThrow = true
        vm.refreshHistory()
        #expect(vm.statusMessage?.contains("读取历史记录失败") == true)
        vm.removeHistoryEntry(id: second.id)
        #expect(vm.statusMessage?.contains("删除历史记录失败") == true)
        vm.clearHistory()
        #expect(vm.statusMessage?.contains("清空历史记录失败") == true)
    }
}
