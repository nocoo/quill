import AVFoundation
import Foundation
import QuillCore

// Realtime HAL AudioUnit callback writes exclusively into the pre-allocated lock-free SPSC ring
// using an immutable epoch. AudioUnit is created lazily on start and disposed immediately on stop
// so Bluetooth headphones never remain stuck in low-bitrate HFP mode.
final class AVAudioCaptureAdapter: @unchecked Sendable {
    private static let chunkByteCount = 640 // 20ms @ 16kHz mono Int16LE
    private static let segmentSilenceMs = 850.0
    private static let segmentMinSpeechMs = 320.0
    private static let segmentMaxDurationMs = 15_000.0
    private static let speechRMSFloor: Float = NoAudioSpeechMonitor.speechRMSThreshold

    private static let controlQueueKey = DispatchSpecificKey<UInt8>()
    private let controlQueue = DispatchQueue(label: "ai.hexly.quill.audio.control", qos: .userInteractive)
    private let consumerQueue = DispatchQueue(label: "ai.hexly.quill.audio.consumer", qos: .userInteractive)
    private let ring = AudioRingBuffer(capacity: 96, maxSamplesPerFrame: 4_096)
    private let tapScratch: UnsafeMutablePointer<Float>
    private var analyzer = SpeechSpectrumAnalyzer()
    private var normalizer = AudioLoudnessNormalizer()
    private var rememberedGainByUID: [String: Float] = [:]
    private var resampler = LinearPCMResampler(targetSampleRate: 16_000)
    private var accumulator = PCMBufferAccumulator(speechRMSFloor: AVAudioCaptureAdapter.speechRMSFloor)
    private var pendingPCMBytes: [UInt8] = []
    private var pendingPCMReadOffset = 0
    private var recordWAV = true
    private var emitRealtimeChunks = true
    private var maxWAVBytes = PCMBufferAccumulator.maxPCMByteCount
    private var totalPCMBytes = 0
    private var lightweightSpeechMs = 0.0
    private var lightweightPeakRMS: Float = 0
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
    enum OutboxItem: Sendable, Equatable {
        case pcm(Data)
        case commitSegment
    }

    private let outboxLock = NSLock()
    private var outbox: [(gen: UInt64, item: OutboxItem)] = []
    private var halSession: HALInputSession?
    private var consumeTimer: DispatchSourceTimer?
    private var callbacks: AudioCaptureCallbacks?
    private var currentActiveUID: String?
    private var currentActiveName: String?
    var onFallbackDevice: (@Sendable (UInt64, String) -> Void)?
    var onDeviceInterrupted: (@Sendable (UInt64, String) -> Void)?
    var remoteAudioSource: RemoteBLEAudioAdapter?

    init() {
        tapScratch = .allocate(capacity: 4_096)
        tapScratch.initialize(repeating: 0, count: 4_096)
        controlQueue.setSpecific(key: Self.controlQueueKey, value: 1)
    }

    deinit {
        if DispatchQueue.getSpecific(key: Self.controlQueueKey) != nil {
            halSession?.stopAndDispose()
        } else {
            controlQueue.sync { halSession?.stopAndDispose() }
        }
        tapScratch.deinitialize(count: 4_096)
        tapScratch.deallocate()
    }

    @discardableResult
    func start(
        recordWAV: Bool = true,
        emitRealtimeChunks: Bool = true,
        maxWAVBytes: Int = PCMBufferAccumulator.maxPCMByteCount,
        microphoneMode: MicrophoneMode = .autoBuiltIn,
        selectedMicrophoneUID: String? = nil,
        callbacks: AudioCaptureCallbacks
    ) -> UInt64 {
        let gen = consumerQueue.sync { () -> UInt64 in
            self.captureGeneration &+= 1
            let nextGen = self.captureGeneration
            self.activeGeneration = nextGen
            self.resetPipelineStateLocked()
            if let uid = selectedMicrophoneUID, let savedGain = self.rememberedGainByUID[uid] {
                self.normalizer.seedInitialGainIfUnadapted(savedGain)
            }
            self.recordWAV = recordWAV
            self.emitRealtimeChunks = emitRealtimeChunks
            self.maxWAVBytes = max(0, min(maxWAVBytes, PCMBufferAccumulator.maxPCMByteCount))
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
            self?.startEngineLocked(
                generation: gen,
                sessionEpoch: sessionEpoch,
                microphoneMode: microphoneMode,
                selectedMicrophoneUID: selectedMicrophoneUID,
                onStartResult: callbacks.onStartResult
            )
        }
        startConsumerTimer(generation: gen, sessionEpoch: sessionEpoch)
        return gen
    }

    func currentUsableSpeechMs() -> Double {
        consumerQueue.sync { segmentSpeechMs }
    }

    func finish(includeWAV: Bool = false) -> AudioCaptureFinishSummary {
        stopConsumerTimer()
        let finishedUID = currentActiveDeviceUID()
        // Seal the ring epoch immediately and dispose HAL AudioUnit off the main thread so a
        // concurrent Bluetooth disconnect cannot AB-BA deadlock UI teardown.
        let sealed = ring.sealForFinish()
        _ = ring.advanceSessionEpoch()
        controlQueue.async { [weak self] in
            self?.teardownEngineLocked()
        }
        var summary = AudioCaptureFinishSummary.empty
        consumerQueue.sync {
            let drained = self.ring.drain(through: sealed.sealedWriteSeq, activeSessionEpoch: sealed.sessionEpoch)
            self.processFramesLocked(drained, emitLiveChunks: false, allowSegmentCommit: false)
            let tail = self.resampler.flushTail()
            if !tail.isEmpty {
                self.appendResampledLocked(tail, emitLiveChunks: false, allowSegmentCommit: false, isSpeechFrame: false)
            }
            if self.normalizer.hasAdaptedSpeech, let activeUID = finishedUID {
                self.rememberedGainByUID[activeUID] = self.normalizer.currentGain
            }
            let available = self.emitRealtimeChunks ? (self.pendingPCMBytes.count - self.pendingPCMReadOffset) : 0
            let remainingTail = available > 0 ? Data(self.pendingPCMBytes[self.pendingPCMReadOffset...]) : nil
            let speechGate = SpeechGateEvaluator.passes(
                hadContinuousSpeech: self.speechMonitor.hadSpeech,
                usableSpeechDurationMs: self.lightweightSpeechMs,
                peakRMS: self.lightweightPeakRMS
            )
            let wav = includeWAV && self.recordWAV && self.accumulator.pcmByteCount > 0
                ? self.accumulator.consumeFinalizedWAVData() : nil
            summary = AudioCaptureFinishSummary(
                passesSpeechGate: speechGate,
                pcmByteCount: self.totalPCMBytes,
                queuedEvents: self.drainQueuedOutboxLocked(),
                tailChunk: remainingTail,
                wavData: wav
            )
            self.captureGeneration &+= 1
            self.activeGeneration = 0
            self.resetPipelineStateLocked(releaseBuffers: true)
            self.callbacks = nil
        }
        return summary
    }

    private func drainQueuedOutboxLocked() -> [OutboxItem] {
        outboxLock.withLock {
            let items = outbox.filter { $0.gen == activeGeneration }.map(\.item)
            outbox.removeAll(keepingCapacity: false)
            return items
        }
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
        outboxLock.withLock { outbox.removeAll(keepingCapacity: false) }
        consumerQueue.sync {
            self.captureGeneration &+= 1
            self.activeGeneration = 0
            self.resetPipelineStateLocked(releaseBuffers: true)
            self.callbacks = nil
        }
        controlQueue.async { [weak self] in
            self?.teardownEngineLocked()
        }
    }

    func currentActiveDeviceUID() -> String? {
        outboxLock.withLock { currentActiveUID }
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
        var latestNormalized: (samples: [Float], sampleRate: Double)?
        for frame in frames {
            let normalized = normalizer.process(samples: frame.samples, sampleRate: frame.header.sampleRate)
            latestNormalized = (normalized.samples, frame.header.sampleRate)
            let resampled = resampler.process(
                samples: normalized.samples,
                sampleRate: frame.header.sampleRate,
                engineEpoch: engineEpoch
            )
            if !resampled.isEmpty {
                appendResampledLocked(
                    resampled,
                    emitLiveChunks: emitLiveChunks,
                    allowSegmentCommit: allowSegmentCommit,
                    isSpeechFrame: normalized.isSpeech
                )
            }
        }
        if emitLiveChunks, let latest = latestNormalized, let cb = callbacks {
            let spectrum = analyzer.analyze(samples: latest.samples, sampleRate: latest.sampleRate)
            cb.onSpectrum(activeGeneration, spectrum)
        }
    }

    private func appendResampledLocked(
        _ samples: [Int16],
        emitLiveChunks: Bool,
        allowSegmentCommit: Bool,
        isSpeechFrame: Bool
    ) {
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
        let speechRMS: Float = isSpeechFrame ? rms : 0
        if recordWAV {
            if accumulator.pcmByteCount + encoded.count <= maxWAVBytes {
                accumulator.appendEncoded(bytes: encoded, rms: speechRMS, sampleCount: slice.count)
            } else {
                // Exceeded Decision-only audio cap: drop oversized WAV buffer early while keeping lightweight metrics.
                recordWAV = false
                accumulator = PCMBufferAccumulator(speechRMSFloor: Self.speechRMSFloor)
            }
        }
        if emitRealtimeChunks {
            pendingPCMBytes.append(contentsOf: encoded)
        }
        totalPCMBytes += slice.count * MemoryLayout<Int16>.size
        if emitLiveChunks && emitRealtimeChunks { emitAvailableChunksLocked() }
        updateSegmentTrackerLocked(
            sampleCount: slice.count,
            rms: speechRMS,
            allowSegmentCommit: allowSegmentCommit && emitRealtimeChunks
        )
        if totalPCMBytes >= PCMBufferAccumulator.maxPCMByteCount {
            notifyMaxDurationIfNeeded()
        }
    }
}

private extension AVAudioCaptureAdapter {
    func startEngineLocked(
        generation: UInt64,
        sessionEpoch: UInt64,
        microphoneMode: MicrophoneMode,
        selectedMicrophoneUID: String?,
        onStartResult: @escaping @Sendable (UInt64, Result<AudioCaptureStartInfo, Error>) -> Void
    ) {
        teardownEngineLocked()
        if let remoteStart = tryStartRemoteBLELocked(
            generation: generation,
            sessionEpoch: sessionEpoch,
            microphoneMode: microphoneMode,
            selectedMicrophoneUID: selectedMicrophoneUID
        ) {
            onStartResult(generation, .success(remoteStart))
            return
        }
        do {
            let session = halSession ?? HALInputSession(scratch: tapScratch)
            halSession = session
            let context = HALInputSession.StartContext(
                ring: ring,
                sessionEpoch: sessionEpoch,
                generation: generation
            ) { [weak self] gen, reason in
                self?.onDeviceInterrupted?(gen, reason)
            }
            let report = try session.start(
                mode: microphoneMode,
                selectedUID: selectedMicrophoneUID,
                context: context
            )
            outboxLock.withLock {
                currentActiveUID = report.deviceUID
                currentActiveName = report.deviceName
            }
            if let uid = report.deviceUID {
                seedRememberedGain(forUID: uid, generation: generation)
                if let id = AudioInputDeviceManager.deviceID(forUID: uid), !AudioInputDeviceManager.isDeviceAlive(id) {
                    onDeviceInterrupted?(generation, "麦克风已断开 · 已自动收尾")
                }
            }
            if report.didFallback, let name = report.deviceName { onFallbackDevice?(generation, name) }
            onStartResult(
                generation,
                .success(AudioCaptureStartInfo(
                    deviceUID: report.deviceUID,
                    hardwareStartUptime: nil,
                    recordingTimeLimitSeconds: nil
                ))
            )
        } catch let err as AudioCaptureStartError {
            onStartResult(generation, .failure(err))
        } catch {
            onStartResult(generation, .failure(AudioCaptureStartError.engineStartFailed(error.localizedDescription)))
        }
    }

    func tryStartRemoteBLELocked(
        generation: UInt64,
        sessionEpoch: UInt64,
        microphoneMode: MicrophoneMode,
        selectedMicrophoneUID: String?
    ) -> AudioCaptureStartInfo? {
        guard microphoneMode == .specific,
              selectedMicrophoneUID == AudioInputDeviceInfo.xiaomiRemoteBLEUID,
              let start = remoteAudioSource?.beginCapture(
                ring: ring,
                sessionEpoch: sessionEpoch,
                generation: generation,
                onInterrupt: { [weak self] gen, reason in self?.onDeviceInterrupted?(gen, reason) }
              ) else {
            return nil
        }
        outboxLock.withLock {
            currentActiveUID = AudioInputDeviceInfo.xiaomiRemoteBLEUID
            currentActiveName = start.deviceName
        }
        seedRememberedGain(forUID: AudioInputDeviceInfo.xiaomiRemoteBLEUID, generation: generation)
        return AudioCaptureStartInfo(
            deviceUID: AudioInputDeviceInfo.xiaomiRemoteBLEUID,
            hardwareStartUptime: start.hardwareStreamStartUptime,
            recordingTimeLimitSeconds: start.safeDurationLimitSeconds
        )
    }

    func teardownEngineLocked() {
        remoteAudioSource?.endCapture()
        halSession?.stopAndDispose()
        outboxLock.withLock {
            currentActiveUID = nil
            currentActiveName = nil
        }
    }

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

    func updateSegmentTrackerLocked(sampleCount: Int, rms: Float, allowSegmentCommit: Bool) {
        let durationMs = Double(sampleCount) / 16.0
        let elapsedSeconds = max(0, ProcessInfo.processInfo.systemUptime - captureStartUptime)
        let warning = speechMonitor.ingest(
            rms: rms,
            durationSeconds: durationMs / 1_000.0,
            elapsedSeconds: elapsedSeconds
        )
        if allowSegmentCommit, warning != lastReportedWarning, let cb = callbacks {
            lastReportedWarning = warning
            cb.onNoAudioWarning(activeGeneration, warning)
        }
        if rms > lightweightPeakRMS { lightweightPeakRMS = rms }
        if rms >= Self.speechRMSFloor {
            lightweightSpeechMs += durationMs
        }
        guard allowSegmentCommit else { return }
        segmentDurationMs += durationMs
        if rms >= Self.speechRMSFloor {
            segmentSpeechMs += durationMs
            trailingSilenceMs = 0
        } else {
            trailingSilenceMs += durationMs
        }
        let shouldCommitSilence = segmentSpeechMs >= Self.segmentMinSpeechMs
            && trailingSilenceMs >= Self.segmentSilenceMs
        if shouldCommitSilence || segmentDurationMs >= Self.segmentMaxDurationMs {
            segmentDurationMs = 0
            segmentSpeechMs = 0
            trailingSilenceMs = 0
            outboxLock.withLock { outbox.append((activeGeneration, .commitSegment)) }
            callbacks?.onCommitSegment(activeGeneration)
        }
    }

    func seedRememberedGain(forUID uid: String, generation: UInt64) {
        consumerQueue.async { [weak self] in
            guard let self, self.activeGeneration == generation,
                  let savedGain = self.rememberedGainByUID[uid] else { return }
            self.normalizer.seedInitialGainIfUnadapted(savedGain)
        }
    }

    func resetPipelineStateLocked(releaseBuffers: Bool = false) {
        engineEpoch &+= 1
        analyzer.reset()
        normalizer.reset()
        resampler = LinearPCMResampler(targetSampleRate: 16_000)
        accumulator = PCMBufferAccumulator(speechRMSFloor: Self.speechRMSFloor)
        pendingPCMBytes.removeAll(keepingCapacity: !releaseBuffers)
        pendingPCMReadOffset = 0
        totalPCMBytes = 0
        lightweightSpeechMs = 0
        lightweightPeakRMS = 0
        segmentDurationMs = 0
        segmentSpeechMs = 0
        trailingSilenceMs = 0
        speechMonitor.reset()
        lastReportedWarning = false
        didHitMaxDuration = false
    }
}
