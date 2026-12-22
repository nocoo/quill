import AVFoundation
import Foundation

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
