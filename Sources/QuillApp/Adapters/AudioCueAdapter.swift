import AppKit
import Foundation

@MainActor
final class AudioCueAdapter {
    enum Cue {
        case start
        case stop
        case warning
        case copy
    }

    private let isTestMode: Bool
    private var startSound: NSSound?
    private var stopSound: NSSound?
    private var warningSound: NSSound?
    private var copySound: NSSound?
    private var didLoad = false
    private var previewTask: Task<Void, Never>?

    init(isTestMode: Bool) {
        self.isTestMode = isTestMode
    }

    deinit {
        previewTask?.cancel()
    }

    func preload() {
        guard !isTestMode else { return }
        loadIfNeeded()
    }

    func play(_ cue: Cue) {
        guard !isTestMode else { return }
        loadIfNeeded()
        startSound?.stop()
        stopSound?.stop()
        warningSound?.stop()
        copySound?.stop()
        let sound: NSSound?
        switch cue {
        case .start: sound = startSound
        case .stop: sound = stopSound
        case .warning: sound = warningSound
        case .copy: sound = copySound
        }
        sound?.currentTime = 0
        sound?.play()
    }

    func previewPair() {
        guard !isTestMode else { return }
        previewTask?.cancel()
        play(.start)
        previewTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 340_000_000)
            guard !Task.isCancelled else { return }
            self?.play(.stop)
        }
    }

    func stopAll() {
        previewTask?.cancel()
        previewTask = nil
        startSound?.stop()
        stopSound?.stop()
        warningSound?.stop()
        copySound?.stop()
    }

    private func loadIfNeeded() {
        guard !didLoad else { return }
        didLoad = true
        guard let resourceURL = Bundle.main.resourceURL else { return }
        startSound = NSSound(contentsOf: resourceURL.appendingPathComponent("cue-start.wav"), byReference: true)
        stopSound = NSSound(contentsOf: resourceURL.appendingPathComponent("cue-stop.wav"), byReference: true)
        warningSound = NSSound(contentsOf: resourceURL.appendingPathComponent("cue-warning.wav"), byReference: true)
        copySound = NSSound(contentsOf: resourceURL.appendingPathComponent("cue-copy.wav"), byReference: true)
    }
}
