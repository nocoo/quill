import AVFoundation
import Foundation
import ObjCAudioExceptionBridge
import QuillCore

struct AudioCaptureFinishSummary: Sendable, Equatable {
    let passesSpeechGate: Bool
    let pcmByteCount: Int
    let tailChunk: Data?
    let wavData: Data?
}

// Realtime audio tap writes exclusively into the pre-allocated lock-free SPSC ring.
// AVAudioEngine is created lazily on listening start and destroyed immediately on stop
// so Bluetooth headphones never remain stuck in low-bitrate HFP mode.
final class AVAudioCaptureAdapter: @unchecked Sendable {
    private static let chunkByteCount = 640 // 20ms @ 16kHz mono Int16LE
    private static let segmentSilenceMs = 850.0
    private static let segmentMinSpeechMs = 320.0
    private static let segmentMaxDurationMs = 15_000.0
    private static let speechRMSFloor: Float = 0.003

    private let controlQueue = DispatchQueue(label: "com.nocoo.quill.audio.control", qos: .userInteractive)
    private let consumerQueue = DispatchQueue(label: "com.nocoo.quill.audio.consumer", qos: .userInteractive)
    private let ring = AudioRingBuffer(capacity: 96, maxSamplesPerFrame: 4_096)
    private var analyzer = SpeechSpectrumAnalyzer()
    private var resampler = LinearPCMResampler(targetSampleRate: 16_000)
    private var accumulator = PCMBufferAccumulator(speechRMSFloor: AVAudioCaptureAdapter.speechRMSFloor)
    private var pendingPCMBytes: [UInt8] = []
    private var pendingPCMReadOffset = 0
    private var recordWAV = true
    private var lightweightPCMBytes = 0
    private var lightweightSpeechMs = 0.0
    private var segmentDurationMs: Double = 0
    private var segmentSpeechMs: Double = 0
    private var trailingSilenceMs: Double = 0
    private var speechMonitor = NoAudioSpeechMonitor()
    private var captureStartUptime: TimeInterval = 0
    private var didReportSpeech = false
    private var engineEpoch: UInt64 = 1

    private var engine: AVAudioEngine?
    private var consumeTimer: DispatchSourceTimer?
    private var onSpectrum: (@Sendable (AudioSpectrumFrame) -> Void)?
    private var onPCMChunk: (@Sendable (Data) -> Void)?
    private var onCommitSegment: (@Sendable () -> Void)?
    private var onSpeechDetected: (@Sendable () -> Void)?

    func start(
        recordWAV: Bool = true,
        onSpectrum: @escaping @Sendable (AudioSpectrumFrame) -> Void,
        onPCMChunk: (@Sendable (Data) -> Void)? = nil,
        onCommitSegment: (@Sendable () -> Void)? = nil,
        onSpeechDetected: (@Sendable () -> Void)? = nil
    ) {
        consumerQueue.sync {
            self.resetPipelineStateLocked()
            self.recordWAV = recordWAV
            self.captureStartUptime = ProcessInfo.processInfo.systemUptime
            self.onSpectrum = onSpectrum
            self.onPCMChunk = onPCMChunk
            self.onCommitSegment = onCommitSegment
            self.onSpeechDetected = onSpeechDetected
        }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            return
        }
        controlQueue.async { [weak self] in
            self?.startEngineLocked()
        }
        startConsumerTimer()
    }

    func currentUsableSpeechMs() -> Double {
        consumerQueue.sync { segmentSpeechMs }
    }

    func finish(includeWAV: Bool = false) -> AudioCaptureFinishSummary {
        stopConsumerTimer()
        var drained: [AudioRingFrame] = []
        controlQueue.sync { [weak self] in
            guard let self else { return }
            self.teardownEngineLocked()
            let sealed = self.ring.sealForFinish()
            drained = self.ring.drain(through: sealed.sealedWriteSeq, activeSessionEpoch: sealed.sessionEpoch)
            _ = self.ring.advanceSessionEpoch()
        }
        var summary = AudioCaptureFinishSummary(passesSpeechGate: false, pcmByteCount: 0, tailChunk: nil, wavData: nil)
        consumerQueue.sync {
            self.processFramesLocked(drained, allowSegmentCommit: false)
            let tail = self.resampler.flushTail()
            if !tail.isEmpty {
                self.appendResampledLocked(tail, allowSegmentCommit: false)
            }
            let available = self.pendingPCMBytes.count - self.pendingPCMReadOffset
            let remainingTail = available > 0
                ? Data(self.pendingPCMBytes[self.pendingPCMReadOffset...])
                : nil
            self.pendingPCMBytes.removeAll(keepingCapacity: true)
            self.pendingPCMReadOffset = 0
            let byteCount = self.recordWAV ? self.accumulator.pcmByteCount : self.lightweightPCMBytes
            let speechGate = self.recordWAV
                ? self.accumulator.passesSpeechGate
                : self.lightweightSpeechMs >= 180.0
            let wav = includeWAV && self.recordWAV && self.accumulator.pcmByteCount > 0
                ? self.accumulator.finalizedWAVData()
                : nil
            summary = AudioCaptureFinishSummary(
                passesSpeechGate: speechGate,
                pcmByteCount: byteCount,
                tailChunk: remainingTail,
                wavData: wav
            )
            self.resetPipelineStateLocked()
            self.onSpectrum = nil
            self.onPCMChunk = nil
            self.onCommitSegment = nil
            self.onSpeechDetected = nil
        }
        return summary
    }

    func abort() {
        _ = ring.advanceSessionEpoch()
        stopConsumerTimer()
        controlQueue.async { [weak self] in
            self?.teardownEngineLocked()
        }
        consumerQueue.sync {
            self.resetPipelineStateLocked()
            self.onSpectrum = nil
            self.onPCMChunk = nil
            self.onCommitSegment = nil
            self.onSpeechDetected = nil
        }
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
        let timer = DispatchSource.makeTimerSource(queue: consumerQueue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(20))
        timer.setEventHandler { [weak self] in
            self?.drainLiveFramesLocked()
        }
        consumeTimer = timer
        timer.resume()
    }

    private func stopConsumerTimer() {
        consumeTimer?.cancel()
        consumeTimer = nil
    }

    private func drainLiveFramesLocked() {
        let frames = ring.drain()
        guard !frames.isEmpty else { return }
        processFramesLocked(frames, allowSegmentCommit: true)
    }

    private func processFramesLocked(_ frames: [AudioRingFrame], allowSegmentCommit: Bool) {
        for frame in frames {
            let resampled = resampler.process(
                samples: frame.samples,
                sampleRate: frame.header.sampleRate,
                engineEpoch: engineEpoch
            )
            if !resampled.isEmpty {
                appendResampledLocked(resampled, allowSegmentCommit: allowSegmentCommit)
            }
        }
        if let latest = frames.last {
            let spectrum = analyzer.analyze(samples: latest.samples, sampleRate: latest.header.sampleRate)
            onSpectrum?(spectrum)
        }
    }

    private func appendResampledLocked(_ samples: [Int16], allowSegmentCommit: Bool) {
        if recordWAV {
            accumulator.append(samples: samples)
        } else {
            lightweightPCMBytes += samples.count * 2
        }
        guard onPCMChunk != nil else { return }
        for sample in samples {
            pendingPCMBytes.append(UInt8(truncatingIfNeeded: sample))
            pendingPCMBytes.append(UInt8(truncatingIfNeeded: sample >> 8))
        }
        while pendingPCMBytes.count - pendingPCMReadOffset >= Self.chunkByteCount {
            let end = pendingPCMReadOffset + Self.chunkByteCount
            let chunk = Data(pendingPCMBytes[pendingPCMReadOffset..<end])
            pendingPCMReadOffset = end
            onPCMChunk?(chunk)
        }
        if pendingPCMReadOffset == pendingPCMBytes.count {
            pendingPCMBytes.removeAll(keepingCapacity: true)
            pendingPCMReadOffset = 0
        } else if pendingPCMReadOffset >= Self.chunkByteCount * 16 {
            pendingPCMBytes.removeFirst(pendingPCMReadOffset)
            pendingPCMReadOffset = 0
        }
        guard allowSegmentCommit else { return }
        updateSegmentTrackerLocked(samples: samples)
    }

    private func updateSegmentTrackerLocked(samples: [Int16]) {
        let durationMs = Double(samples.count) / 16.0
        var sumSquares: Double = 0
        for sample in samples {
            let normalized = Double(sample) / 32_768.0
            sumSquares += normalized * normalized
        }
        let rms = Float(sqrt(sumSquares / Double(samples.count)))
        let elapsedSeconds = max(0, ProcessInfo.processInfo.systemUptime - captureStartUptime)
        speechMonitor.ingest(rms: rms, durationSeconds: durationMs / 1_000.0, elapsedSeconds: elapsedSeconds)
        if speechMonitor.hadSpeech && !didReportSpeech {
            didReportSpeech = true
            onSpeechDetected?()
        }
        segmentDurationMs += durationMs
        if rms >= Self.speechRMSFloor {
            segmentSpeechMs += durationMs
            lightweightSpeechMs += durationMs
            trailingSilenceMs = 0
        } else {
            trailingSilenceMs += durationMs
        }
        let shouldCommitSilence = segmentSpeechMs >= Self.segmentMinSpeechMs
            && trailingSilenceMs >= Self.segmentSilenceMs
        let shouldCommitMax = segmentDurationMs >= Self.segmentMaxDurationMs
        if shouldCommitSilence || shouldCommitMax {
            segmentDurationMs = 0
            segmentSpeechMs = 0
            trailingSilenceMs = 0
            onCommitSegment?()
        }
    }

    private func resetPipelineStateLocked() {
        engineEpoch &+= 1
        analyzer.reset()
        resampler = LinearPCMResampler(targetSampleRate: 16_000)
        accumulator = PCMBufferAccumulator(speechRMSFloor: Self.speechRMSFloor)
        pendingPCMBytes.removeAll(keepingCapacity: true)
        pendingPCMReadOffset = 0
        lightweightPCMBytes = 0
        lightweightSpeechMs = 0
        segmentDurationMs = 0
        segmentSpeechMs = 0
        trailingSilenceMs = 0
        speechMonitor.reset()
        didReportSpeech = false
    }
}
