import AVFoundation
import Foundation
import ObjCAudioExceptionBridge
import QuillCore

// Realtime audio tap writes exclusively into the pre-allocated lock-free SPSC ring.
// AVAudioEngine is created lazily on listening start and destroyed immediately on stop
// so Bluetooth headphones never remain stuck in low-bitrate HFP mode.
final class AVAudioCaptureAdapter: @unchecked Sendable {
    private let controlQueue = DispatchQueue(label: "com.nocoo.quill.audio.control")
    private let ring = AudioRingBuffer(capacity: 96, maxSamplesPerFrame: 4_096)
    private let analyzer = SpeechSpectrumAnalyzer()
    private var engine: AVAudioEngine?
    private var consumeTimer: DispatchSourceTimer?
    private var onSpectrum: (@Sendable (AudioSpectrumFrame) -> Void)?

    func start(onSpectrum: @escaping @Sendable (AudioSpectrumFrame) -> Void) {
        self.onSpectrum = onSpectrum
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            return
        }
        controlQueue.async { [weak self] in
            self?.startEngineLocked()
        }
        startConsumerTimer()
    }

    func finish() {
        stopConsumerTimer()
        controlQueue.sync { [weak self] in
            guard let self else { return }
            self.teardownEngineLocked()
            let sealed = self.ring.sealForFinish()
            _ = self.ring.drain(through: sealed.sealedWriteSeq, activeSessionEpoch: sealed.sessionEpoch)
            _ = self.ring.advanceSessionEpoch()
        }
        analyzer.reset()
        onSpectrum = nil
    }

    func abort() {
        _ = ring.advanceSessionEpoch()
        stopConsumerTimer()
        controlQueue.async { [weak self] in
            self?.teardownEngineLocked()
        }
        analyzer.reset()
        onSpectrum = nil
    }

    private func startEngineLocked() {
        teardownEngineLocked()
        let nextEngine = AVAudioEngine()
        let inputNode = nextEngine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            return
        }
        let capturedRing = ring
        let err = QuillCatchObjCException {
            inputNode.installTap(onBus: 0, bufferSize: 1_024, format: nil) { buffer, _ in
                Self.copyIntoRing(buffer: buffer, ring: capturedRing)
            }
            nextEngine.prepare()
            try? nextEngine.start()
        }
        if err == nil {
            engine = nextEngine
        } else {
            inputNode.removeTap(onBus: 0)
            nextEngine.stop()
        }
    }

    private func teardownEngineLocked() {
        guard let current = engine else { return }
        _ = QuillCatchObjCException {
            current.inputNode.removeTap(onBus: 0)
            current.stop()
        }
        engine = nil
    }

    nonisolated private static func copyIntoRing(buffer: AVAudioPCMBuffer, ring: AudioRingBuffer) {
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0, let channelData = buffer.floatChannelData else { return }
        let channels = Int(buffer.format.channelCount)
        guard channels > 0 else { return }
        let firstChannel = channelData[0]
        let clampedCount = min(frameLength, ring.maxSamplesPerFrame)
        let pointer = UnsafeBufferPointer(start: firstChannel, count: clampedCount)
        _ = ring.writeFrame(samples: pointer, sampleRate: buffer.format.sampleRate, channelCount: UInt16(channels))
    }

    private func startConsumerTimer() {
        stopConsumerTimer()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInteractive))
        timer.schedule(deadline: .now(), repeating: .milliseconds(30))
        timer.setEventHandler { [weak self] in
            self?.drainSpectrumFrames()
        }
        consumeTimer = timer
        timer.resume()
    }

    private func stopConsumerTimer() {
        consumeTimer?.cancel()
        consumeTimer = nil
    }

    private func drainSpectrumFrames() {
        let frames = ring.drain()
        guard let latest = frames.last else { return }
        let frame = analyzer.analyze(samples: latest.samples, sampleRate: latest.header.sampleRate)
        onSpectrum?(frame)
    }
}
