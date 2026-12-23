import Darwin
import Foundation
import QuillCore
import QuillPlatform
import Testing

@Suite("ResourceOptimization")
struct ResourceOptimizationTests {
    private func makeTempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("quill-resopt-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeRealSpeechWAV(durationSeconds: Double = 1.5, sampleRate: Int = 16_000) -> Data {
        let totalSamples = Int(durationSeconds * Double(sampleRate))
        var pcm = Data(capacity: totalSamples * 2)
        for index in 0..<totalSamples {
            let time = Double(index) / Double(sampleRate)
            // Speech-like low-frequency envelope + silence gap compresses well under ALAC.
            let envelope = (index / 2_400).isMultiple(of: 2) ? 0.35 : 0.02
            let wave = sin(2.0 * .pi * 220.0 * time) * 0.6 + sin(2.0 * .pi * 440.0 * time) * 0.4
            let sample = Int16(max(-32_767, min(32_767, Int((wave * envelope) * 18_000.0))))
            var little = sample.littleEndian
            withUnsafeBytes(of: &little) { pcm.append(contentsOf: $0) }
        }
        return wrapWAV(pcmBytes: pcm, sampleRate: UInt32(sampleRate), channels: 1)
    }

    private func wrapWAV(pcmBytes: Data, sampleRate: UInt32, channels: UInt16, fmtSize: UInt32 = 16) -> Data {
        let pcmCount = UInt32(pcmBytes.count)
        var header = Data(count: 44)
        func put(_ bytes: [UInt8], at offset: Int) {
            for (idx, byte) in bytes.enumerated() { header[offset + idx] = byte }
        }
        func put16(_ val: UInt16, at offset: Int) {
            header[offset] = UInt8(val & 0xFF)
            header[offset + 1] = UInt8((val >> 8) & 0xFF)
        }
        func put32(_ val: UInt32, at offset: Int) {
            header[offset] = UInt8(val & 0xFF)
            header[offset + 1] = UInt8((val >> 8) & 0xFF)
            header[offset + 2] = UInt8((val >> 16) & 0xFF)
            header[offset + 3] = UInt8((val >> 24) & 0xFF)
        }
        put([0x52, 0x49, 0x46, 0x46], at: 0)
        put32(36 &+ pcmCount, at: 4)
        put([0x57, 0x41, 0x56, 0x45, 0x66, 0x6D, 0x74, 0x20], at: 8)
        put32(fmtSize, at: 16)
        put16(1, at: 20)
        put16(channels, at: 22)
        put32(sampleRate, at: 24)
        put32(sampleRate &* UInt32(channels) &* 2, at: 28)
        put16(channels &* 2, at: 32)
        put16(16, at: 34)
        put([0x64, 0x61, 0x74, 0x61], at: 36)
        put32(pcmCount, at: 40)
        return header + pcmBytes
    }

    @Test("HistoryAudioCodec encodes bit-exact lossless ALAC .m4a and falls back cleanly on invalid WAV")
    func losslessALACRoundTripAndFallbacks() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let realWAV = makeRealSpeechWAV(durationSeconds: 1.5)
        let m4aURL = dir.appendingPathComponent("sample.m4a")
        #expect(HistoryAudioCodec.writeLosslessM4A(wavData: realWAV, to: m4aURL))
        let encodedSize = try #require(
            (FileManager.default.attributesOfItem(atPath: m4aURL.path)[.size] as? NSNumber)?.intValue
        )
        #expect(encodedSize > 0 && encodedSize < realWAV.count)

        let decodedWAV = try HistoryAudioCodec.decodeToWAV(fileURL: m4aURL)
        #expect(decodedWAV == realWAV)

        let paths = QuillPaths(configDirectory: dir, isTestMode: true)
        let store = FileLockAndAtomicStore(paths: paths)
        let entry = HistoryTestFixtures.makeEntry(finalText: "无损压缩测试")
        let saved = try store.appendHistory(entry, audioData: realWAV)
        let fileName = try #require(saved.first?.audioFileName)
        #expect(fileName.hasSuffix(".m4a"))
        #expect(try store.loadHistoryAudio(fileName: fileName) == realWAV)
        let savedURL = try #require(store.audioFileURL(fileName: fileName))
        let perms = try FileManager.default.attributesOfItem(atPath: savedURL.path)[.posixPermissions]
        #expect((perms as? Int) == 0o600)

        let stereoWAV = wrapWAV(pcmBytes: Data(count: 1_600), sampleRate: 16_000, channels: 2)
        let badRateWAV = wrapWAV(pcmBytes: Data(count: 1_600), sampleRate: 44_100, channels: 1)
        let badFmtWAV = wrapWAV(pcmBytes: Data(count: 1_600), sampleRate: 16_000, channels: 1, fmtSize: 18)
        let probeURL = dir.appendingPathComponent("should-not-exist.m4a")
        #expect(!HistoryAudioCodec.writeLosslessM4A(wavData: Data(count: 10), to: probeURL))
        #expect(!HistoryAudioCodec.writeLosslessM4A(wavData: stereoWAV, to: probeURL))
        #expect(!HistoryAudioCodec.writeLosslessM4A(wavData: badRateWAV, to: probeURL))
        #expect(!HistoryAudioCodec.writeLosslessM4A(wavData: badFmtWAV, to: probeURL))

        let corruptM4A = dir.appendingPathComponent("corrupt.m4a")
        try Data("not-an-m4a".utf8).write(to: corruptM4A)
        #expect(throws: Error.self) { _ = try HistoryAudioCodec.decodeToWAV(fileURL: corruptM4A) }
    }

    @Test("FileLockAndAtomicStore skips no-op vocabulary writes, uses compact JSON, and avoids unnecessary trims")
    func storeWriteAmplificationGuards() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = QuillPaths(configDirectory: dir, isTestMode: true)
        let store = FileLockAndAtomicStore(paths: paths)

        _ = try store.updateVocabulary { _ = $0.merge(["Quill"], source: .manual) }
        var beforeStat = stat()
        #expect(stat(paths.vocabularyFile.path, &beforeStat) == 0)

        // No-op mutation must not replace vocabulary.json (same inode + mtime).
        _ = try store.updateVocabulary { _ = $0.recordHits(in: "无关文本") }
        var afterStat = stat()
        #expect(stat(paths.vocabularyFile.path, &afterStat) == 0)
        #expect(beforeStat.st_ino == afterStat.st_ino)
        #expect(beforeStat.st_mtimespec.tv_sec == afterStat.st_mtimespec.tv_sec)
        #expect(beforeStat.st_mtimespec.tv_nsec == afterStat.st_mtimespec.tv_nsec)

        // history.json and vocabulary.json are compact; config.json stays pretty-printed.
        _ = try store.updateConfig { $0.historyLimit = 10 }
        let entry = HistoryTestFixtures.makeEntry(finalText: "紧凑存储")
        _ = try store.appendHistory(entry, audioData: nil)
        let configText = try String(contentsOf: paths.configFile, encoding: .utf8)
        let vocabText = try String(contentsOf: paths.vocabularyFile, encoding: .utf8)
        let historyText = try String(contentsOf: paths.historyFile, encoding: .utf8)
        #expect(configText.contains("\n"))
        #expect(!vocabText.contains("\n"))
        #expect(!historyText.contains("\n"))

        // Updating an unrelated config key must not rewrite history.json or remove untouched files.
        let tempFile = paths.recordingsDirectory.appendingPathComponent(".rec.tmp-unused.m4a")
        try paths.ensureRecordingsDirectoryExists()
        try Data([0x01]).write(to: tempFile)
        _ = try store.updateConfig { $0.llmEnabled = false }
        #expect(FileManager.default.fileExists(atPath: tempFile.path))
        try store.reconcileRecordings()
        #expect(!FileManager.default.fileExists(atPath: tempFile.path))
    }

    @Test("SettingsViewModel defers history load when eagerLoadHistory is false and caps concurrent retries at 2")
    @MainActor
    func lazyHistoryLoadAndBoundedRetries() async {
        let store = CountingHistoryStore()
        let f1 = "20261223-100001-11111111.wav"
        let f2 = "20261223-100002-22222222.wav"
        let f3 = "20261223-100003-33333333.wav"
        var e1 = HistoryTestFixtures.makeEntry(finalText: "一")
        var e2 = HistoryTestFixtures.makeEntry(finalText: "二")
        var e3 = HistoryTestFixtures.makeEntry(finalText: "三")
        e1.audioFileName = f1
        e2.audioFileName = f2
        e3.audioFileName = f3
        let wav = Data(repeating: 0x01, count: 44 + 16_000)
        store.entries = [e1, e2, e3]
        store.audioFiles = [f1: wav, f2: wav, f3: wav]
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
            hotwordStore: store,
            historyStore: store,
            eagerLoadHistory: false
        )
        #expect(store.loadHistoryCount == 0 && vm.historyEntries.isEmpty)
        vm.ensureHistoryLoaded()
        #expect(store.loadHistoryCount == 1 && vm.historyEntries.count == 3)
        vm.ensureHistoryLoaded()
        #expect(store.loadHistoryCount == 1)

        vm.historyRetranscriber = { entry, _, _, _, _ in
            try? await Task.sleep(nanoseconds: 120_000_000)
            return DualEnginePostProcessor.HistoryRetranscribeResult(updatedEntry: entry)
        }
        vm.retranscribeHistoryEntry(e1)
        vm.retranscribeHistoryEntry(e2)
        vm.retranscribeHistoryEntry(e3)
        #expect(vm.retryingHistoryEntryIDs.count == 2)
        #expect(!vm.retryingHistoryEntryIDs.contains(e3.id))
        for _ in 0..<60 where !vm.retryingHistoryEntryIDs.isEmpty {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(vm.retryingHistoryEntryIDs.isEmpty)
    }

    @Test("RemoteATVVAudioDecoder fused smoothing matches smoothThreePoint across normal and short frames")
    func remoteATVVFusedSmoothingParity() {
        let payload = Data([0x12, 0x34, 0xAB, 0xCD, 0x56, 0x78, 0x90, 0xEF])
        var refDecoder = RemoteIMAADPCMDecoder()
        let decoded = refDecoder.decode(payload)
        let smoothed = RemoteATVVAudioDecoder.smoothThreePoint(decoded)
        let expected = smoothed.map { min(1.0, max(-1.0, Float($0) / 32_767.0)) }

        var streamDecoder = RemoteATVVAudioDecoder(frameSize: payload.count)
        let actual = streamDecoder.ingestAudioPacket(payload)
        #expect(actual == expected)

        // Short frame (< 3 samples: frameSize = 1 byte = 2 nibbles) exercises count < 3 path.
        var shortDecoder = RemoteATVVAudioDecoder(frameSize: 1)
        let shortOut = shortDecoder.ingestAudioPacket(Data([0x25]))
        #expect(shortOut.count == 2)
    }

    @Test("reconcile and corrupt-index recovery preserve unindexed recordings and honor clearEpoch")
    func reconcileSafetyAndCorruptIndexAppend() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = QuillPaths(configDirectory: dir, isTestMode: true)
        let store = FileLockAndAtomicStore(paths: paths)
        try paths.ensureRecordingsDirectoryExists()

        #expect(DictationHistoryEntry.isGeneratedAudioFileName("20261223-101530-1234abcd.m4a"))
        #expect(!DictationHistoryEntry.isGeneratedAudioFileName("meeting-notes.wav"))

        let customAudio = paths.recordingsDirectory.appendingPathComponent("meeting-notes.wav")
        let olderAudio = paths.recordingsDirectory.appendingPathComponent("20200101-000000-deadbeef.m4a")
        let staleTemp = paths.recordingsDirectory.appendingPathComponent(".rec.tmp-stale.m4a")
        try Data([1, 2, 3]).write(to: customAudio)
        try Data([4, 5, 6]).write(to: olderAudio)
        try Data([7, 8, 9]).write(to: staleTemp)

        // reconcileRecordings removes only .rec.tmp-* and never deletes recordings.
        try store.reconcileRecordings()
        #expect(!FileManager.default.fileExists(atPath: staleTemp.path))
        #expect(FileManager.default.fileExists(atPath: customAudio.path))
        #expect(FileManager.default.fileExists(atPath: olderAudio.path))

        // Corrupt history.json + changing positive historyLimit must NOT sweep existing recordings.
        try Data("{corrupt".utf8).write(to: paths.historyFile)
        _ = try store.updateConfig { $0.historyLimit = 50 }
        #expect(FileManager.default.fileExists(atPath: olderAudio.path))

        // Appending on top of corrupt history.json keeps both older unindexed audio and new audio.
        let realWAV = makeRealSpeechWAV(durationSeconds: 0.6)
        let saved = try store.appendHistory(HistoryTestFixtures.makeEntry(finalText: "恢复后新录音"), audioData: realWAV)
        let savedName = try #require(saved.first?.audioFileName)
        #expect(try store.loadHistoryAudio(fileName: savedName) == realWAV)
        try store.reconcileRecordings()
        #expect(FileManager.default.fileExists(atPath: olderAudio.path))
        #expect(FileManager.default.fileExists(atPath: customAudio.path))

        // Stale clearEpoch captured before clearHistory must drop queued appends cleanly.
        let staleEpoch = store.currentClearEpoch
        try store.clearHistory()
        let afterStaleAppend = try store.appendHistory(
            HistoryTestFixtures.makeEntry(finalText: "清空前排队录音"),
            audioData: realWAV,
            expectedClearEpoch: staleEpoch
        )
        #expect(afterStaleAppend.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: olderAudio.path))
    }

    @Test("SettingsViewModel force Magpie refresh invokes cache bypass hook and exposes retry capacity state")
    @MainActor
    func forceMagpieRefreshAndRetryCapacity() async {
        let store = CountingHistoryStore()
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
            hotwordStore: store,
            historyStore: store,
            eagerLoadHistory: false
        )
        var forcedCount = 0
        vm.onForceMagpieRefresh = { forcedCount += 1 }
        vm.magpieChecker = { _ in true }

        vm.refreshMagpieStatus(force: false)
        for _ in 0..<20 where vm.isCheckingMagpie { try? await Task.sleep(nanoseconds: 5_000_000) }
        #expect(forcedCount == 0 && vm.magpieReachable == true)

        vm.refreshMagpieStatus(force: true)
        for _ in 0..<20 where vm.isCheckingMagpie { try? await Task.sleep(nanoseconds: 5_000_000) }
        #expect(forcedCount == 1 && !vm.isRetryCapacityFull)
    }
}

private final class CountingHistoryStore: @unchecked Sendable, QuillConfigStoreProviding,
    HotwordStoreProviding, HistoryStoreProviding {
    private let lock = NSLock()
    var config = QuillConfig()
    var vocab = HotwordVocabulary()
    var entries: [DictationHistoryEntry] = []
    var audioFiles: [String: Data] = [:]
    var loadHistoryCount = 0

    var recordingsDirectoryURL: URL? { nil }
    func audioFileURL(fileName: String) -> URL? { nil }
    func isConfigDirectoryHealthy() -> Bool { true }
    func loadConfig() throws -> QuillConfig { lock.withLock { config } }
    func updateConfig(_ transform: (inout QuillConfig) throws -> Void) throws -> QuillConfig {
        try lock.withLock { try transform(&config); return config }
    }
    func loadVocabulary() throws -> HotwordVocabulary { lock.withLock { vocab } }
    func updateVocabulary(_ transform: (inout HotwordVocabulary) throws -> Void) throws -> HotwordVocabulary {
        try lock.withLock { try transform(&vocab); return vocab }
    }
    func loadHistory() throws -> [DictationHistoryEntry] {
        lock.withLock { loadHistoryCount += 1; return entries }
    }
    func appendHistory(_ entry: DictationHistoryEntry, audioData: Data?) throws -> [DictationHistoryEntry] {
        lock.withLock { entries.insert(entry, at: 0); return entries }
    }
    func replaceHistoryEntry(_ entry: DictationHistoryEntry) throws -> [DictationHistoryEntry] {
        lock.withLock { entries }
    }
    func updateHistoryDecision(
        entryID: UUID,
        candidates: [String],
        kept: [String],
        statusSummary: String
    ) throws -> [DictationHistoryEntry] { lock.withLock { entries } }
    func removeHistory(id: UUID) throws -> [DictationHistoryEntry] { lock.withLock { entries } }
    func clearHistory() throws { lock.withLock { entries.removeAll() } }
    func loadHistoryAudio(fileName: String) throws -> Data {
        guard let data = lock.withLock({ audioFiles[fileName] }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return data
    }
}
