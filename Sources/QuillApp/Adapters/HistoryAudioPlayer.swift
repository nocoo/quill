import AppKit
import AVFoundation
import Foundation
import QuillCore

@MainActor
final class HistoryAudioPlayer: NSObject, AVAudioPlayerDelegate {
    private let isTestMode: Bool
    private var player: AVAudioPlayer?
    private(set) var playingEntryID: UUID?
    var onStateChanged: ((UUID?) -> Void)?

    init(isTestMode: Bool) {
        self.isTestMode = isTestMode
        super.init()
    }

    @discardableResult
    func toggle(entryID: UUID, url: URL) -> Bool {
        if playingEntryID == entryID {
            stop()
            return true
        }
        stop()
        guard FileManager.default.fileExists(atPath: url.path) else {
            return false
        }
        if isTestMode {
            playingEntryID = entryID
            onStateChanged?(entryID)
            return true
        }
        do {
            let next = try AVAudioPlayer(contentsOf: url)
            next.delegate = self
            guard next.prepareToPlay(), next.play() else { return false }
            player = next
            playingEntryID = entryID
            onStateChanged?(entryID)
            return true
        } catch {
            stop()
            return false
        }
    }

    func stop() {
        player?.delegate = nil
        player?.stop()
        player = nil
        if playingEntryID != nil {
            playingEntryID = nil
            onStateChanged?(nil)
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let finishedID = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, self.player.map(ObjectIdentifier.init) == finishedID else { return }
            self.stop()
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        let failedID = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, self.player.map(ObjectIdentifier.init) == failedID else { return }
            self.stop()
        }
    }
}

extension AppDelegate {
    func bindVocabularyAndHistoryCallbacks(_ coordinator: DictationSessionCoordinator) {
        coordinator.onDictationCommitted = { [weak self] finalText in
            self?.recordHotwordHits(in: finalText)
        }
        coordinator.onVocabularyDecisionApplied = { [weak self] outcome in
            self?.applyCombinedVocabularyDecision(outcome)
        }
        coordinator.postInsertHooks = PostInsertObservationHooks(
            observe: { [weak self] req, completion in
                guard let self else {
                    completion(.unchanged)
                    return
                }
                self.postInsertEditObserver.observe(request: req, completion: completion)
            },
            flush: { [weak self] in
                self?.postInsertEditObserver.flushNow()
            }
        )
        coordinator.onHotwordStatus = { [weak self] status in
            self?.lastHotwordStatusText = status
            self?.activeSettingsVM?.updateHotwordStatus(status)
        }
        coordinator.onHistoryRecordedWithAudio = { [weak self] entry, audioData in
            guard let self else { return }
            let store = self.store
            let storeClearEpoch = store.currentClearEpoch
            self.enqueueHistoryMutation {
                try store.appendHistory(entry, audioData: audioData, expectedClearEpoch: storeClearEpoch)
            }
        }
        coordinator.onHistoryDecisionUpdated = { [weak self] entryID, candidates, kept, summary in
            guard let self else { return }
            let store = self.store
            self.enqueueHistoryMutation {
                try store.updateHistoryDecision(
                    entryID: entryID,
                    candidates: candidates,
                    kept: kept,
                    statusSummary: summary
                )
            }
        }
    }

    private func enqueueHistoryMutation(
        _ operation: @escaping @Sendable () throws -> [DictationHistoryEntry]
    ) {
        let expectedEpoch = activeSettingsVM?.historyMutationEpoch
        historyIOQueue.async { [weak self] in
            guard let updated = try? operation() else { return }
            Task { @MainActor [weak self] in
                guard let vm = self?.activeSettingsVM else { return }
                if expectedEpoch == nil || vm.historyMutationEpoch == expectedEpoch {
                    vm.applyHistoryEntries(updated)
                } else {
                    vm.refreshHistory()
                }
            }
        }
    }

    func attachHistoryHooks(to vm: SettingsViewModel) {
        historyAudioPlayer.onStateChanged = { [weak self] entryID in
            self?.activeSettingsVM?.applyPlayingHistoryEntry(entryID)
        }
        vm.historyAudioToggler = { [weak self] entry in
            guard let self,
                  let name = entry.audioFileName,
                  let url = self.store.audioFileURL(fileName: name) else {
                self?.activeSettingsVM?.statusMessage = "未找到该条目的原始录音文件"
                return
            }
            if !self.historyAudioPlayer.toggle(entryID: entry.id, url: url) {
                self.activeSettingsVM?.statusMessage = "无法播放该条原始录音，文件可能已被移走或损坏"
            }
        }
        vm.historyAudioStopper = { [weak self] in self?.historyAudioPlayer.stop() }
        vm.historyFolderOpener = { [weak self] in
            guard let self, let dir = self.store.recordingsDirectoryURL else { return }
            try? self.paths.ensureRecordingsDirectoryExists()
            NSWorkspace.shared.open(dir)
        }
        attachVocabularyHooks(to: vm)
        let creds = credentialStore
        let network = networkAdapter
        vm.historyRetranscriber = { entry, wavData, cfg, vocab, mappings in
            let resolved = creds.resolve(preferredBaseURL: cfg.larkyBaseURL)
            guard let apiKey = resolved.apiKey, !apiKey.isEmpty else {
                return DualEnginePostProcessor.HistoryRetranscribeResult(
                    errorMessage: "未配置 Larky API Key，无法使用批量模型重跑"
                )
            }
            let batchClient = MaiBatchTranscribeClient(
                config: MaiBatchConfig(baseURL: resolved.baseURL, apiKey: apiKey, phrases: vocab),
                transport: network
            )
            let postProcessor = MagpieCleanupClient(
                transport: network,
                googleDecisionCredentials: creds
            )
            return await DualEnginePostProcessor.retranscribeHistoryEntry(
                entry,
                wavData: wavData,
                batchClient: batchClient,
                postProcessor: postProcessor,
                config: cfg,
                vocabulary: vocab,
                mappings: mappings
            )
        }
    }
}
