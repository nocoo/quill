import Foundation

public struct SpeechEndpointDetector: Sendable, Equatable {
    private struct BufferedFrame: Sendable, Equatable {
        let timestamp: TimeInterval
        let bands: [Float]
        let speechEnergy: Float
    }

    public static let maxBufferedFrames = 48
    public static let lookbackWindowSeconds = 1.6
    public static let lookbackGuardSeconds = 0.05
    public static let requiredUncalibratedSpeechSeconds = 0.30
    public static let minVoiceBandEnergy: Float = 0.18
    public static let minVoiceSimilarity: Float = 0.72
    public static let minSpeechDominance: Float = 0.06

    public private(set) var hasCalibratedVoice = false
    public private(set) var voiceTemplate: [Float] = Array(repeating: 0, count: 5)
    public private(set) var voicePeakEnergy: Float = 0
    public private(set) var backgroundEnergy: Float = 0.12
    public private(set) var lastVoiceTimestamp: TimeInterval?
    public private(set) var lastTextTimestamp: TimeInterval?
    public private(set) var hasStreamingText = false
    public private(set) var didTriggerStop = false

    private var lastObservedText = ""
    private var recentFrames: [BufferedFrame] = []
    private var lastIngestTimestamp: TimeInterval?
    private var uncalibratedSpeechSeconds = 0.0

    public init() {}

    public mutating func reset() {
        self = Self()
    }

    public mutating func recordStreamingText(_ text: String, at timestamp: TimeInterval) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != lastObservedText, timestamp.isFinite else { return }
        lastObservedText = trimmed
        hasStreamingText = true
        lastTextTimestamp = timestamp

        let start = timestamp - Self.lookbackWindowSeconds
        let end = timestamp - Self.lookbackGuardSeconds
        let window = recentFrames.filter { $0.timestamp >= start && $0.timestamp <= end }
        guard let calibrated = Self.calibrateTemplate(from: window) else {
            lastVoiceTimestamp = max(lastVoiceTimestamp ?? timestamp, timestamp - 0.25)
            return
        }
        if hasCalibratedVoice {
            voiceTemplate = zip(voiceTemplate, calibrated.template).map { $0 * 0.6 + $1 * 0.4 }
            voiceTemplate = Self.normalize(voiceTemplate)
            voicePeakEnergy = voicePeakEnergy * 0.6 + calibrated.peakEnergy * 0.4
        } else {
            voiceTemplate = calibrated.template
            voicePeakEnergy = calibrated.peakEnergy
            hasCalibratedVoice = true
        }
        if let peakTime = calibrated.latestPeakTimestamp {
            lastVoiceTimestamp = max(lastVoiceTimestamp ?? peakTime, peakTime)
        } else {
            lastVoiceTimestamp = max(lastVoiceTimestamp ?? timestamp, timestamp - 0.25)
        }
    }

    @discardableResult
    public mutating func ingest(
        frame: AudioSpectrumFrame,
        at timestamp: TimeInterval,
        isStreamingMode: Bool,
        thresholdSeconds: Double
    ) -> Bool {
        guard timestamp.isFinite, frame.bands.count >= AudioSpectrumFrame.bandCount else { return false }
        let dt = lastIngestTimestamp.map { min(0.25, max(0, timestamp - $0)) } ?? 0.02
        lastIngestTimestamp = timestamp

        let energy = Self.speechEnergy(of: frame.bands)
        let dominance = Self.speechDominance(of: frame.bands, speechEnergy: energy)
        recentFrames.append(BufferedFrame(timestamp: timestamp, bands: frame.bands, speechEnergy: energy))
        if recentFrames.count > Self.maxBufferedFrames {
            recentFrames.removeFirst(recentFrames.count - Self.maxBufferedFrames)
        }

        let isVoice = frame.isAudioAlive && classifyVoice(bands: frame.bands, energy: energy, dominance: dominance)
        if isVoice {
            lastVoiceTimestamp = timestamp
            if !hasCalibratedVoice {
                uncalibratedSpeechSeconds += dt
            }
        } else {
            backgroundEnergy = backgroundEnergy * 0.94 + energy * 0.06
            if !hasCalibratedVoice && uncalibratedSpeechSeconds < Self.requiredUncalibratedSpeechSeconds {
                uncalibratedSpeechSeconds = max(0, uncalibratedSpeechSeconds - dt * 0.5)
            }
        }
        return checkTimeout(at: timestamp, isStreamingMode: isStreamingMode, thresholdSeconds: thresholdSeconds)
    }

    @discardableResult
    public mutating func checkTimeout(
        at timestamp: TimeInterval,
        isStreamingMode: Bool,
        thresholdSeconds: Double
    ) -> Bool {
        guard thresholdSeconds.isFinite, thresholdSeconds > 0,
              !didTriggerStop, timestamp.isFinite,
              let lastVoice = lastVoiceTimestamp else {
            return false
        }
        let batchReady = !isStreamingMode && uncalibratedSpeechSeconds >= Self.requiredUncalibratedSpeechSeconds
        guard hasStreamingText || batchReady else { return false }
        guard timestamp - lastVoice >= thresholdSeconds else { return false }
        if hasStreamingText, let lastText = lastTextTimestamp {
            let textQuietWindow = max(1.2, thresholdSeconds - 0.8)
            guard timestamp - lastText >= textQuietWindow else { return false }
        }
        didTriggerStop = true
        return true
    }

    private func classifyVoice(bands: [Float], energy: Float, dominance: Float) -> Bool {
        if hasCalibratedVoice {
            let slice = Self.voiceSlice(of: bands)
            let similarity = Self.cosineSimilarity(slice, voiceTemplate)
            let energyFloor = max(
                Self.minVoiceBandEnergy,
                max(backgroundEnergy + 0.09, min(voicePeakEnergy * 0.45, 0.32))
            )
            if energy >= energyFloor && similarity >= Self.minVoiceSimilarity {
                return true
            }
            let loudSpeechFloor = max(0.20, backgroundEnergy + 0.11)
            return energy >= loudSpeechFloor && dominance >= Self.minSpeechDominance
        }
        let fallbackFloor = max(0.18, backgroundEnergy + 0.10)
        return energy >= fallbackFloor && dominance >= Self.minSpeechDominance
    }

    private struct CalibrationResult {
        let template: [Float]
        let peakEnergy: Float
        let latestPeakTimestamp: TimeInterval?
    }

    private static func calibrateTemplate(from window: [BufferedFrame]) -> CalibrationResult? {
        guard !window.isEmpty else { return nil }
        let sorted = window.sorted { $0.speechEnergy > $1.speechEnergy }
        let takeCount = max(1, Int(ceil(Double(sorted.count) * 0.4)))
        let voiced = sorted.prefix(takeCount).filter { $0.speechEnergy >= 0.16 }
        guard !voiced.isEmpty else { return nil }
        var sum = Array(repeating: Float(0), count: 5)
        var peakSum: Float = 0
        for item in voiced {
            let slice = voiceSlice(of: item.bands)
            for idx in 0..<5 { sum[idx] += slice[idx] }
            peakSum += item.speechEnergy
        }
        let mean = sum.map { $0 / Float(voiced.count) }
        let normalized = normalize(mean)
        guard normalized.contains(where: { $0 > 0 }) else { return nil }
        let avgPeak = peakSum / Float(voiced.count)
        let threshold = max(0.16, avgPeak * 0.65)
        let latest = window.last { $0.speechEnergy >= threshold }?.timestamp
        return CalibrationResult(template: normalized, peakEnergy: avgPeak, latestPeakTimestamp: latest)
    }

    private static func voiceSlice(of bands: [Float]) -> [Float] {
        // Bands 1..5 cover 220 Hz–5.6 kHz (fundamental vowels through sibilants), skipping rumble and hiss.
        Array(bands[1...5])
    }

    private static func speechEnergy(of bands: [Float]) -> Float {
        let peak = max(max(bands[1], bands[2]), max(bands[3], bands[4]))
        let mean = (bands[1] + bands[2] + bands[3] + bands[4]) * 0.25
        return peak * 0.5 + mean * 0.5
    }

    private static func speechDominance(of bands: [Float], speechEnergy: Float) -> Float {
        let nonVoice = max(bands[0] * 0.38, bands[6] * 0.60)
        return speechEnergy - nonVoice
    }

    private static func normalize(_ vector: [Float]) -> [Float] {
        let norm = sqrt(vector.reduce(0) { $0 + $1 * $1 })
        guard norm > 1e-5 else { return Array(repeating: 0, count: vector.count) }
        return vector.map { $0 / norm }
    }

    private static func cosineSimilarity(_ lhs: [Float], _ rhs: [Float]) -> Float {
        let dot = zip(lhs, rhs).reduce(Float(0)) { $0 + $1.0 * $1.1 }
        let leftNorm = sqrt(lhs.reduce(Float(0)) { $0 + $1 * $1 })
        let rightNorm = sqrt(rhs.reduce(Float(0)) { $0 + $1 * $1 })
        guard leftNorm > 1e-5, rightNorm > 1e-5 else { return 0 }
        return dot / (leftNorm * rightNorm)
    }
}
