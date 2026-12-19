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

enum AudioCaptureStartError: Error, Sendable, LocalizedError {
    case microphoneDenied
    case invalidInputFormat
    case engineStartFailed(String)

    var errorDescription: String? {
        switch self {
        case .microphoneDenied:
            return "未授予麦克风权限 · 请在偏好设置中开启"
        case .invalidInputFormat:
            return "未检测到可用麦克风输入格式"
        case .engineStartFailed(let detail):
            return "麦克风启动失败 · \(detail)"
        }
    }
}

struct AudioCaptureCallbacks: Sendable {
    let onStartResult: @Sendable (UInt64, Result<Void, Error>) -> Void
    let onSpectrum: @Sendable (UInt64, AudioSpectrumFrame) -> Void
    let onPCMChunk: @Sendable (UInt64, Data) -> Void
    let onCommitSegment: @Sendable (UInt64) -> Void
    let onNoAudioWarning: @Sendable (UInt64, Bool) -> Void
    let onMaxDurationReached: @Sendable (UInt64) -> Void
}

// Realtime audio tap writes exclusively into the pre-allocated lock-free SPSC ring using an immutable epoch.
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
    private let tapScratch: UnsafeMutablePointer<Float>
    private var analyzer = SpeechSpectrumAnalyzer()
    private var resampler = LinearPCMResampler(targetSampleRate: 16_000)
    private var accumulator = PCMBufferAccumulator(speechRMSFloor: AVAudioCaptureAdapter.speechRMSFloor)
    private var pendingPCMBytes: [UInt8] = []
    private var pendingPCMReadOffset = 0
    private var recordWAV = true
    private var totalPCMBytes = 0
    private var lightweightSpeechMs = 0.0
    private var segmentDurationMs: Double = 0
    private var segmentSpeechMs: Double = 0
    private var trailingSilenceMs: Double = 0
    private var speechMonitor = NoAudioSpeechMonitor()
    private var lastReportedWarning = false
    private var didHitMaxDuration = false
    private var captureStartUptime: TimeInterval = 0
    private var engineEpoch: UInt64 = 1
    private var captureGeneration: UInt64 = 0
    private var activeGeneration: UInt64 = 0
    enum OutboxItem: Sendable {
        case pcm(Data)
        case commitSegment
    }

    private let outboxLock = NSLock()
    private var outbox: [(gen: UInt64, item: OutboxItem)] = []
    private var engine: AVAudioEngine?
    private var consumeTimer: DispatchSourceTimer?
    private var callbacks: AudioCaptureCallbacks?

    init() {
        tapScratch = .allocate(capacity: 4_096)
        tapScratch.initialize(repeating: 0, count: 4_096)
    }

    deinit {
        tapScratch.deinitialize(count: 4_096)
        tapScratch.deallocate()
    }

    @discardableResult
    func start(recordWAV: Bool = true, callbacks: AudioCaptureCallbacks) -> UInt64 {
        let gen = consumerQueue.sync { () -> UInt64 in
            self.captureGeneration &+= 1
            let nextGen = self.captureGeneration
            self.activeGeneration = nextGen
            self.resetPipelineStateLocked()
            self.recordWAV = recordWAV
            self.captureStartUptime = ProcessInfo.processInfo.systemUptime
            self.callbacks = callbacks
            self.outboxLock.withLock { self.outbox.removeAll(keepingCapacity: true) }
            return nextGen
        }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            callbacks.onStartResult(gen, .failure(AudioCaptureStartError.microphoneDenied))
            return gen
        }
        let sessionEpoch = ring.advanceSessionEpoch()
        controlQueue.async { [weak self] in
            self?.startEngineLocked(generation: gen, sessionEpoch: sessionEpoch, onStartResult: callbacks.onStartResult)
        }
        startConsumerTimer(generation: gen, sessionEpoch: sessionEpoch)
        return gen
    }

    func currentUsableSpeechMs() -> Double {
        consumerQueue.sync { segmentSpeechMs }
    }

    func finish(includeWAV: Bool = false) -> AudioCaptureFinishSummary {
        stopConsumerTimer()
        var sealed: (sealedWriteSeq: UInt64, sessionEpoch: UInt64) = (0, 0)
        controlQueue.sync { [weak self] in
            guard let self else { return }
            self.teardownEngineLocked()
            sealed = self.ring.sealForFinish()
            _ = self.ring.advanceSessionEpoch()
        }
        var summary = AudioCaptureFinishSummary(passesSpeechGate: false, pcmByteCount: 0, tailChunk: nil, wavData: nil)
        consumerQueue.sync {
            let drained = self.ring.drain(through: sealed.sealedWriteSeq, activeSessionEpoch: sealed.sessionEpoch)
            self.processFramesLocked(drained, emitLiveChunks: false, allowSegmentCommit: false)
            let tail = self.resampler.flushTail()
            if !tail.isEmpty {
                self.appendResampledLocked(tail, emitLiveChunks: false, allowSegmentCommit: false)
            }
            let available = self.pendingPCMBytes.count - self.pendingPCMReadOffset
            let remainingTail = available > 0
                ? Data(self.pendingPCMBytes[self.pendingPCMReadOffset...])
                : nil
            let byteCount = self.recordWAV ? self.accumulator.pcmByteCount : self.totalPCMBytes
            let speechGate = self.recordWAV
                ? self.accumulator.passesSpeechGate
                : self.lightweightSpeechMs >= 180.0
            let wav = includeWAV && self.recordWAV && self.accumulator.pcmByteCount > 0
                ? self.accumulator.consumeFinalizedWAVData()
                : nil
            let queued = self.outboxLock.withLock { () -> [Data] in
                var chunks: [Data] = []
                for entry in self.outbox where entry.gen == self.activeGeneration {
                    if case .pcm(let data) = entry.item { chunks.append(data) }
                }
                self.outbox.removeAll(keepingCapacity: true)
                return chunks
            }
            var combinedTail = Data()
            for chunk in queued { combinedTail.append(chunk) }
            if let remainingTail { combinedTail.append(remainingTail) }
            summary = AudioCaptureFinishSummary(
                passesSpeechGate: speechGate,
                pcmByteCount: byteCount,
                tailChunk: combinedTail.isEmpty ? nil : combinedTail,
                wavData: wav
            )
            self.captureGeneration &+= 1
            self.activeGeneration = 0
            self.resetPipelineStateLocked()
            self.callbacks = nil
        }
        return summary
    }

    func takeOutboxEvents(for generation: UInt64) -> [OutboxItem] {
        outboxLock.withLock {
            var matching: [OutboxItem] = []
            var remaining: [(gen: UInt64, item: OutboxItem)] = []
            for entry in outbox {
                if entry.gen == generation {
                    matching.append(entry.item)
                } else {
                    remaining.append(entry)
                }
            }
            outbox = remaining
            return matching
        }
    }

    func abort() {
        _ = ring.advanceSessionEpoch()
        stopConsumerTimer()
        outboxLock.withLock { outbox.removeAll(keepingCapacity: true) }
        consumerQueue.sync {
            self.captureGeneration &+= 1
            self.activeGeneration = 0
            self.resetPipelineStateLocked()
            self.callbacks = nil
        }
        controlQueue.async { [weak self] in
            self?.teardownEngineLocked()
        }
    }

    private func startEngineLocked(
        generation: UInt64,
        sessionEpoch: UInt64,
        onStartResult: @escaping @Sendable (UInt64, Result<Void, Error>) -> Void
    ) {
        teardownEngineLocked()
        let nextEngine = AVAudioEngine()
        let inputNode = nextEngine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            onStartResult(generation, .failure(AudioCaptureStartError.invalidInputFormat))
            return
        }
        let capturedRing = ring
        let scratch = tapScratch
        var swiftError: Error?
        let objCErr = QuillCatchObjCException {
            inputNode.installTap(onBus: 0, bufferSize: 1_024, format: nil) { buffer, _ in
                Self.copyIntoRing(buffer: buffer, ring: capturedRing, scratch: scratch, sessionEpoch: sessionEpoch)
            }
            nextEngine.prepare()
            do {
                try nextEngine.start()
            } catch {
                swiftError = error
            }
        }
        if objCErr == nil && swiftError == nil {
            engine = nextEngine
            onStartResult(generation, .success(()))
        } else {
            _ = QuillCatchObjCException {
                inputNode.removeTap(onBus: 0)
                nextEngine.stop()
            }
            let detail = swiftError?.localizedDescription ?? objCErr?.localizedDescription ?? "unknown"
            onStartResult(generation, .failure(AudioCaptureStartError.engineStartFailed(detail)))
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

    nonisolated private static func copyIntoRing(
        buffer: AVAudioPCMBuffer,
        ring: AudioRingBuffer,
        scratch: UnsafeMutablePointer<Float>,
        sessionEpoch: UInt64
    ) {
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0, let channelData = buffer.floatChannelData else { return }
        let channels = Int(buffer.format.channelCount)
        guard channels > 0 else { return }
        let clampedCount = min(frameLength, ring.maxSamplesPerFrame)
        if buffer.format.isInterleaved {
            AudioDownmixer.downmixInterleaved(
                source: channelData[0],
                channelCount: channels,
                frameCount: clampedCount,
                into: scratch
            )
        } else {
            AudioDownmixer.downmixPlanar(
                channels: channelData,
                channelCount: channels,
                frameCount: clampedCount,
                into: scratch
            )
        }
        let pointer = UnsafeBufferPointer(start: scratch, count: clampedCount)
        _ = ring.writeFrame(
            samples: pointer,
            sampleRate: buffer.format.sampleRate,
            channelCount: UInt16(channels),
            sessionEpoch: sessionEpoch
        )
    }

    private func startConsumerTimer(generation: UInt64, sessionEpoch: UInt64) {
        stopConsumerTimer()
        let timer = DispatchSource.makeTimerSource(queue: consumerQueue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(20))
        timer.setEventHandler { [weak self] in
            self?.drainLiveFramesLocked(generation: generation, sessionEpoch: sessionEpoch)
        }
        consumeTimer = timer
        timer.resume()
    }

    private func stopConsumerTimer() {
        consumeTimer?.cancel()
        consumeTimer = nil
    }

    private func drainLiveFramesLocked(generation: UInt64, sessionEpoch: UInt64) {
        guard activeGeneration == generation else { return }
        let elapsed = max(0, ProcessInfo.processInfo.systemUptime - captureStartUptime)
        let warning = speechMonitor.checkTimeout(elapsedSeconds: elapsed)
        if warning != lastReportedWarning, let cb = callbacks {
            lastReportedWarning = warning
            cb.onNoAudioWarning(activeGeneration, warning)
        }
        let frames = ring.drain(activeSessionEpoch: sessionEpoch)
        guard !frames.isEmpty else { return }
        processFramesLocked(frames, emitLiveChunks: true, allowSegmentCommit: true)
    }

    private func processFramesLocked(
        _ frames: [AudioRingFrame],
        emitLiveChunks: Bool,
        allowSegmentCommit: Bool
    ) {
        for frame in frames {
            let resampled = resampler.process(
                samples: frame.samples,
                sampleRate: frame.header.sampleRate,
                engineEpoch: engineEpoch
            )
            if !resampled.isEmpty {
                appendResampledLocked(
                    resampled,
                    emitLiveChunks: emitLiveChunks,
                    allowSegmentCommit: allowSegmentCommit
                )
            }
        }
        if emitLiveChunks, let latest = frames.last, let cb = callbacks {
            let spectrum = analyzer.analyze(samples: latest.samples, sampleRate: latest.header.sampleRate)
            cb.onSpectrum(activeGeneration, spectrum)
        }
    }

    private func appendResampledLocked(_ samples: [Int16], emitLiveChunks: Bool, allowSegmentCommit: Bool) {
        let remainingBytes = max(0, PCMBufferAccumulator.maxPCMByteCount - totalPCMBytes)
        let allowedCount = min(samples.count, remainingBytes / MemoryLayout<Int16>.size)
        guard allowedCount > 0 else {
            notifyMaxDurationIfNeeded()
            return
        }
        let slice = allowedCount == samples.count ? samples : Array(samples.prefix(allowedCount))
        var encoded: [UInt8] = []
        encoded.reserveCapacity(slice.count * 2)
        var sumSquares: Double = 0
        for sample in slice {
            encoded.append(UInt8(truncatingIfNeeded: sample))
            encoded.append(UInt8(truncatingIfNeeded: sample >> 8))
            let normalized = Double(sample) / 32_768.0
            sumSquares += normalized * normalized
        }
        let rms = Float(sqrt(sumSquares / Double(slice.count)))
        if recordWAV {
            accumulator.appendEncoded(bytes: encoded, rms: rms, sampleCount: slice.count)
        }
        pendingPCMBytes.append(contentsOf: encoded)
        totalPCMBytes += slice.count * MemoryLayout<Int16>.size
        if emitLiveChunks {
            emitAvailableChunksLocked()
        }
        if allowSegmentCommit {
            updateSegmentTrackerLocked(sampleCount: slice.count, rms: rms)
        }
        if totalPCMBytes >= PCMBufferAccumulator.maxPCMByteCount {
            notifyMaxDurationIfNeeded()
        }
    }
}

private extension AVAudioCaptureAdapter {
    func emitAvailableChunksLocked() {
        guard let cb = callbacks else { return }
        while pendingPCMBytes.count - pendingPCMReadOffset >= Self.chunkByteCount {
            let end = pendingPCMReadOffset + Self.chunkByteCount
            let chunk = Data(pendingPCMBytes[pendingPCMReadOffset..<end])
            pendingPCMReadOffset = end
            outboxLock.withLock { outbox.append((activeGeneration, .pcm(chunk))) }
            cb.onPCMChunk(activeGeneration, chunk)
        }
        if pendingPCMReadOffset == pendingPCMBytes.count {
            pendingPCMBytes.removeAll(keepingCapacity: true)
            pendingPCMReadOffset = 0
        } else if pendingPCMReadOffset >= Self.chunkByteCount * 16 {
            pendingPCMBytes.removeFirst(pendingPCMReadOffset)
            pendingPCMReadOffset = 0
        }
    }

    func notifyMaxDurationIfNeeded() {
        guard !didHitMaxDuration, let cb = callbacks else { return }
        didHitMaxDuration = true
        cb.onMaxDurationReached(activeGeneration)
    }

    func updateSegmentTrackerLocked(sampleCount: Int, rms: Float) {
        let durationMs = Double(sampleCount) / 16.0
        let elapsedSeconds = max(0, ProcessInfo.processInfo.systemUptime - captureStartUptime)
        let warning = speechMonitor.ingest(
            rms: rms,
            durationSeconds: durationMs / 1_000.0,
            elapsedSeconds: elapsedSeconds
        )
        if warning != lastReportedWarning, let cb = callbacks {
            lastReportedWarning = warning
            cb.onNoAudioWarning(activeGeneration, warning)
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
            outboxLock.withLock { outbox.append((activeGeneration, .commitSegment)) }
            callbacks?.onCommitSegment(activeGeneration)
        }
    }

    func resetPipelineStateLocked() {
        engineEpoch &+= 1
        analyzer.reset()
        resampler = LinearPCMResampler(targetSampleRate: 16_000)
        accumulator = PCMBufferAccumulator(speechRMSFloor: Self.speechRMSFloor)
        pendingPCMBytes.removeAll(keepingCapacity: true)
        pendingPCMReadOffset = 0
        totalPCMBytes = 0
        lightweightSpeechMs = 0
        segmentDurationMs = 0
        segmentSpeechMs = 0
        trailingSilenceMs = 0
        speechMonitor.reset()
        lastReportedWarning = false
        didHitMaxDuration = false
    }
}
