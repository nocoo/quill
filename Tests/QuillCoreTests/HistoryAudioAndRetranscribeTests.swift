import Foundation
import QuillCore
import QuillPlatform
import Testing

@Suite("HistoryAudioAndRetranscribe")
struct HistoryAudioAndRetranscribeTests {
    static func makeSampleWAV(durationSeconds: Double = 1.0) -> Data {
        let pcmBytes = max(2, Int(durationSeconds * 32_000.0))
        return Data(repeating: 0x01, count: 44 + pcmBytes)
    }

    private static func makeFailedAudioEntry() -> DictationHistoryEntry {
        DictationHistoryEntry(
            engineMode: .hybrid,
            strategyLabel: "云端识别失败",
            finalText: "",
            realtimeText: "旧实时文本",
            insertionStatus: "识别失败",
            insertionSucceeded: false,
            audioFileName: "20261223-100000-abcdef01.wav",
            audioDurationSeconds: 2.0
        )
    }

    @MainActor
    private static func makeSettingsVM(store: InMemoryHistoryStore) -> SettingsViewModel {
        let perms = PermissionsSnapshot(
            microphone: .authorized,
            accessibilityTrusted: true,
            postEventAccess: true,
            hotkeyBackend: .hidTap
        )
        return SettingsViewModel(
            store: store,
            permissionsReader: { perms },
            micRequester: {},
            axPrompter: {},
            openSettings: { _ in },
            hotwordStore: store,
            historyStore: store
        )
    }

    @Test("audio file name helpers, wav duration, archive replace, and failureReason search work")
    func audioMetadataAndArchiveReplace() throws {
        let id = try #require(UUID(uuidString: "12345678-1234-1234-1234-1234567890AB"))
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let name = DictationHistoryEntry.makeAudioFileName(createdAt: date, id: id)
        #expect(DictationHistoryEntry.isSafeAudioFileName(name))
        #expect(name.hasSuffix("-12345678.wav"))
        #expect(!DictationHistoryEntry.isSafeAudioFileName("../escape.wav"))
        #expect(!DictationHistoryEntry.isSafeAudioFileName("sub/file.wav"))
        #expect(!DictationHistoryEntry.isSafeAudioFileName("short.txt"))
        #expect(!DictationHistoryEntry.isSafeAudioFileName(".wav"))

        let wav = Self.makeSampleWAV(durationSeconds: 1.5)
        #expect(DictationHistoryEntry.wavDurationSeconds(for: wav) == 1.5)
        #expect(DictationHistoryEntry.wavDurationSeconds(for: Data(repeating: 0, count: 44)) == nil)

        let entry = DictationHistoryEntry(
            id: id,
            createdAt: date,
            engineMode: .hybrid,
            strategyLabel: "Hybrid",
            finalText: "旧文本",
            llmTrace: HistoryLLMTrace(
                model: "group/fast",
                outcome: CleanupOutcome.rawFallback.rawValue,
                cleanedText: nil,
                failureReason: "超时 5000ms"
            ),
            insertionStatus: "已插入",
            insertionSucceeded: true,
            audioFileName: name
        )
        var archive = DictationHistoryArchive(entries: [entry])
        #expect(archive.referencedAudioFileNames == [name])
        #expect(DictationHistoryArchive.filter(archive.entries, query: "5000ms").map(\.id) == [entry.id])

        let updated = HistoryTestFixtures.makeEntry(id: entry.id, finalText: "新文本")
        let replaced = archive.replace(updated)
        let replacedMissing = archive.replace(HistoryTestFixtures.makeEntry(finalText: "不存在"))
        #expect(replaced && !replacedMissing)
        #expect(archive.entries.first?.finalText == "新文本")
    }

    @Test("DualEnginePostProcessor retranscribes history audio with LLM cleanup and Decision hotwords")
    func retranscribeHistoryEntrySuccess() async {
        let base = Self.makeFailedAudioEntry()
        let proc = HistoryProcStub(
            cleanupResult: CleanupResult(
                text: "使用 SwiftPM 构建 Quill",
                outcome: .cleaned,
                latencyMs: 80,
                model: "group/fast",
                candidateTerms: ["SwiftPM", "Quill"]
            ),
            decisionResult: CleanupResult(text: "", outcome: .skipped, latencyMs: 0),
            hotwords: ["SwiftPM"]
        )
        let wav = Self.makeSampleWAV(durationSeconds: 1.0)
        let ok = await DualEnginePostProcessor.retranscribeHistoryEntry(
            base,
            wavData: wav,
            batchClient: HistoryBatchStub(result: .usable(text: "使用 swift pm 构建 quill", completeness: .complete)),
            postProcessor: proc,
            config: QuillConfig(llmEnabled: true)
        )
        #expect(ok.errorMessage == nil && ok.keptHotwords == ["SwiftPM"])
        #expect(ok.updatedEntry?.id == base.id && ok.updatedEntry?.createdAt == base.createdAt)
        #expect(ok.updatedEntry?.audioFileName == base.audioFileName)
        #expect(ok.updatedEntry?.realtimeText == "旧实时文本")
        #expect(ok.updatedEntry?.finalText == "使用 SwiftPM 构建 Quill")
        #expect(ok.updatedEntry?.insertionStatus == "已重跑 · 待复制")
        #expect(ok.updatedEntry?.decisionTrace?.keptHotwords == ["SwiftPM"])
    }

    @Test("DualEnginePostProcessor retranscribe handles LLM disabled, failed, and empty batch responses")
    func retranscribeHistoryEntryFallbacks() async {
        let base = Self.makeFailedAudioEntry()
        let wav = Self.makeSampleWAV(durationSeconds: 1.0)
        let noLLM = await DualEnginePostProcessor.retranscribeHistoryEntry(
            base,
            wavData: wav,
            batchClient: HistoryBatchStub(result: .usable(text: "纯批量结果", completeness: .complete)),
            postProcessor: nil,
            config: QuillConfig(llmEnabled: false)
        )
        #expect(noLLM.updatedEntry?.finalText == "纯批量结果")
        #expect(noLLM.updatedEntry?.decisionTrace?.statusSummary == "未启用")

        let failed = await DualEnginePostProcessor.retranscribeHistoryEntry(
            base,
            wavData: wav,
            batchClient: HistoryBatchStub(result: .failed(makeStubFailure(stage: .batch, kind: .upstreamServerError))),
            postProcessor: nil,
            config: QuillConfig(llmEnabled: true)
        )
        #expect(failed.updatedEntry == nil && failed.errorMessage?.contains("服务暂时异常") == true)

        let empty = await DualEnginePostProcessor.retranscribeHistoryEntry(
            base,
            wavData: wav,
            batchClient: HistoryBatchStub(result: .empty),
            postProcessor: nil,
            config: QuillConfig(llmEnabled: true)
        )
        #expect(empty.updatedEntry == nil && empty.errorMessage?.contains("未识别到") == true)
    }

    @Test("SettingsViewModel toggles playback, opens folder, and stops playback when entry is evicted")
    @MainActor
    func settingsViewModelHistoryPlayback() {
        let store = InMemoryHistoryStore()
        var entry = HistoryTestFixtures.makeEntry(finalText: "原句")
        entry.audioFileName = "20261223-100000-11223344.wav"
        store.entries = [entry]
        let vm = Self.makeSettingsVM(store: store)
        var toggledID: UUID?
        var stopCount = 0
        var openedFolder = false
        vm.historyAudioToggler = { toggledID = $0.id }
        vm.historyAudioStopper = { stopCount += 1 }
        vm.historyFolderOpener = { openedFolder = true }

        vm.toggleHistoryPlayback(for: entry)
        vm.applyPlayingHistoryEntry(entry.id)
        vm.openRecordingsFolder()
        #expect(toggledID == entry.id && vm.playingHistoryEntryID == entry.id && openedFolder)

        let other = HistoryTestFixtures.makeEntry(finalText: "另一条")
        vm.applyHistoryEntries([other])
        #expect(vm.playingHistoryEntryID == nil && stopCount == 1)

        store.entries = [other]
        vm.applyPlayingHistoryEntry(entry.id)
        vm.refreshHistory()
        #expect(vm.playingHistoryEntryID == nil && stopCount == 2)

        store.entries = [entry]
        vm.applyHistoryEntries([entry])
        vm.applyPlayingHistoryEntry(entry.id)
        vm.removeHistoryEntry(id: entry.id)
        #expect(vm.playingHistoryEntryID == nil && stopCount == 3)
    }

    @Test("SettingsViewModel retranscribes history audio, merges hotwords, and surfaces failures")
    @MainActor
    func settingsViewModelRetranscribe() async {
        let store = InMemoryHistoryStore()
        var entry = HistoryTestFixtures.makeEntry(finalText: "原句")
        entry.audioFileName = "20261223-100000-11223344.wav"
        store.entries = [entry]
        store.audioFiles["20261223-100000-11223344.wav"] = Self.makeSampleWAV(durationSeconds: 1.0)
        let vm = Self.makeSettingsVM(store: store)

        vm.retranscribeHistoryEntry(HistoryTestFixtures.makeEntry(finalText: "无录音"))
        #expect(vm.statusMessage?.contains("没有可重跑") == true)

        var updatedDraft = HistoryTestFixtures.makeEntry(id: entry.id, finalText: "重跑后文本")
        updatedDraft.audioFileName = entry.audioFileName
        let updatedEntry = updatedDraft
        vm.historyRetranscriber = { _, _, _, _, _ in
            DualEnginePostProcessor.HistoryRetranscribeResult(
                updatedEntry: updatedEntry,
                keptHotwords: ["Magpie"]
            )
        }
        vm.retranscribeHistoryEntry(entry)
        for _ in 0..<40 where vm.retryingHistoryEntryIDs.contains(entry.id) {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(vm.historyEntries.first?.finalText == "重跑后文本")
        #expect(vm.hotwords.contains("Magpie") && vm.statusMessage == nil)

        vm.historyRetranscriber = { _, _, _, _, _ in
            DualEnginePostProcessor.HistoryRetranscribeResult(errorMessage: "批量转写失败 · HTTP 502")
        }
        vm.retranscribeHistoryEntry(updatedEntry)
        for _ in 0..<40 where vm.retryingHistoryEntryIDs.contains(updatedEntry.id) {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(vm.statusMessage == "批量转写失败 · HTTP 502")

        store.audioFiles.removeAll()
        vm.retranscribeHistoryEntry(updatedEntry)
        for _ in 0..<40 where vm.retryingHistoryEntryIDs.contains(updatedEntry.id) {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(vm.statusMessage?.contains("读取原始录音失败") == true)
    }
}
