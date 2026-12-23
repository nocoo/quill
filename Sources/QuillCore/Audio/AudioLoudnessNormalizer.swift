import Foundation

public struct NormalizedAudioFrame: Sendable, Equatable {
    public let samples: [Float]
    public let postRMS: Float
    public let isSpeech: Bool

    public init(samples: [Float], postRMS: Float, isSpeech: Bool) {
        self.samples = samples
        self.postRMS = postRMS
        self.isSpeech = isSpeech
    }
}

// Device-agnostic front-end speech loudness normalizer:
// 90 Hz HPF -> speech-gated slow AGC targeting -16 dBFS -> gentle high-boost pause attenuation -> tanh soft limiter.
public struct AudioLoudnessNormalizer: Sendable, Equatable {
    public static let defaultTargetDBFS: Float = -16.0
    public static let defaultMinGain: Float = 0.2
    public static let defaultMaxGain: Float = 45.0
    public static let highPassCutoffHz: Double = 90.0
    private static let noiseCeilingRMS: Float = 0.032
    private static let limiterKnee: Float = 0.84
    private static let limiterCeilingSpan: Float = 0.11

    public let targetRMS: Float
    public let minGain: Float
    public let maxGain: Float

    public private(set) var currentGain: Float
    public private(set) var expanderGain: Float = 1.0
    public private(set) var noiseFloorRMS: Float?
    public private(set) var speechLevelRMS: Float?
    public private(set) var hasAdaptedSpeech = false

    private var hpfPrevInput: Float = 0
    private var hpfPrevOutput: Float = 0
    private var hasPrimedHPF = false
    private var speechStreak = 0
    private var silenceHoldSeconds = 0.0

    public init(
        targetDBFS: Float = AudioLoudnessNormalizer.defaultTargetDBFS,
        initialGain: Float = 1.0,
        minGain: Float = AudioLoudnessNormalizer.defaultMinGain,
        maxGain: Float = AudioLoudnessNormalizer.defaultMaxGain
    ) {
        self.targetRMS = powf(10.0, targetDBFS / 20.0)
        self.minGain = max(0.05, minGain)
        self.maxGain = max(self.minGain, maxGain)
        self.currentGain = min(self.maxGain, max(self.minGain, initialGain))
    }

    public mutating func reset(initialGain: Float = 1.0) {
        currentGain = min(maxGain, max(minGain, initialGain))
        expanderGain = 1.0
        noiseFloorRMS = nil
        speechLevelRMS = nil
        hasAdaptedSpeech = false
        hpfPrevInput = 0
        hpfPrevOutput = 0
        hasPrimedHPF = false
        speechStreak = 0
        silenceHoldSeconds = 0
    }

    public mutating func seedInitialGainIfUnadapted(_ gain: Float) {
        guard !hasAdaptedSpeech, gain.isFinite else { return }
        currentGain = min(maxGain, max(minGain, gain))
    }

    public mutating func process(samples: [Float], sampleRate: Double) -> NormalizedAudioFrame {
        guard !samples.isEmpty, sampleRate.isFinite, sampleRate > 0 else {
            return NormalizedAudioFrame(samples: samples, postRMS: 0, isSpeech: false)
        }
        let filtered = applyHighPassFilter(samples, sampleRate: sampleRate)
        let dt = Double(samples.count) / sampleRate
        updateNoiseFloor(frameRMS: filtered.rms, dt: dt)

        let noiseRef = noiseFloorRMS ?? 1e-5
        let crest = filtered.peak / max(filtered.rms, 1e-6)
        let snrOK = filtered.rms > max(noiseRef * 2.3, 0.0007)
        let loudRaw = filtered.rms >= 0.08
        if (snrOK || loudRaw) && crest < 9.5 {
            speechStreak = min(10, speechStreak + 1)
        } else {
            speechStreak = 0
        }
        let isSpeech = speechStreak >= 2 || loudRaw

        let prevTotalGain = currentGain * expanderGain
        updateGains(frameRMS: filtered.rms, isSpeech: isSpeech, dt: dt)
        let nextTotalGain = currentGain * expanderGain
        let rendered = renderSoftLimited(filtered.samples, fromGain: prevTotalGain, toGain: nextTotalGain)
        return NormalizedAudioFrame(samples: rendered.samples, postRMS: rendered.rms, isSpeech: isSpeech)
    }

    private struct FilteredFrame {
        let samples: [Float]
        let rms: Float
        let peak: Float
    }

    private mutating func applyHighPassFilter(
        _ samples: [Float],
        sampleRate: Double
    ) -> FilteredFrame {
        let rc = 1.0 / (2.0 * Double.pi * Self.highPassCutoffHz)
        let dt = 1.0 / sampleRate
        let alpha = Float(rc / (rc + dt))
        var out = [Float](repeating: 0, count: samples.count)
        if !hasPrimedHPF, let first = samples.first {
            hpfPrevInput = first
            hpfPrevOutput = 0
            hasPrimedHPF = true
        }
        var prevX = hpfPrevInput
        var prevY = hpfPrevOutput
        var sumSq = 0.0
        var peak: Float = 0
        for idx in 0..<samples.count {
            let input = samples[idx]
            let output = alpha * (prevY + input - prevX)
            out[idx] = output
            prevX = input
            prevY = output
            sumSq += Double(output) * Double(output)
            let mag = abs(output)
            if mag > peak { peak = mag }
        }
        hpfPrevInput = prevX
        hpfPrevOutput = prevY
        let rms = Float(sqrt(sumSq / Double(samples.count)))
        return FilteredFrame(samples: out, rms: rms, peak: peak)
    }

    private mutating func updateNoiseFloor(frameRMS: Float, dt: Double) {
        let clamped = max(frameRMS, 1e-5)
        guard let current = noiseFloorRMS else {
            noiseFloorRMS = clamped
            return
        }
        if clamped < current {
            let coeff = Float(1.0 - exp(-dt / 0.18))
            noiseFloorRMS = current + (clamped - current) * coeff
        } else if clamped < current * 2.5 {
            let coeff = Float(1.0 - exp(-dt / 1.8))
            noiseFloorRMS = current + (clamped - current) * coeff
        }
    }

    private mutating func updateGains(frameRMS: Float, isSpeech: Bool, dt: Double) {
        if isSpeech {
            hasAdaptedSpeech = true
            silenceHoldSeconds = 0.28
            if let existing = speechLevelRMS {
                let tau = frameRMS > existing ? 0.10 : 0.30
                let coeff = Float(1.0 - exp(-dt / tau))
                speechLevelRMS = existing + (frameRMS - existing) * coeff
            } else {
                speechLevelRMS = frameRMS
            }
            let speechRef = max(speechLevelRMS ?? frameRMS, 1e-5)
            let noiseRef = max(noiseFloorRMS ?? 1e-5, 1e-5)
            let desired = targetRMS / speechRef
            let noiseCap = Self.noiseCeilingRMS / noiseRef
            let targetGain = min(maxGain, max(minGain, min(desired, noiseCap)))
            let gainTau = targetGain < currentGain ? 0.06 : 0.14
            let gainCoeff = Float(1.0 - exp(-dt / gainTau))
            currentGain += (targetGain - currentGain) * gainCoeff
            let openCoeff = Float(1.0 - exp(-dt / 0.015))
            expanderGain += (1.0 - expanderGain) * openCoeff
            return
        }
        if silenceHoldSeconds > 0 {
            silenceHoldSeconds = max(0, silenceHoldSeconds - dt)
            return
        }
        let targetExpander: Float = currentGain > 3.0 ? 0.25 : 1.0
        let closeCoeff = Float(1.0 - exp(-dt / 0.15))
        expanderGain += (targetExpander - expanderGain) * closeCoeff
    }

    private func renderSoftLimited(
        _ samples: [Float],
        fromGain: Float,
        toGain: Float
    ) -> (samples: [Float], rms: Float) {
        var out = [Float](repeating: 0, count: samples.count)
        let step = (toGain - fromGain) / Float(samples.count)
        var gain = fromGain
        var sumSq = 0.0
        for idx in 0..<samples.count {
            gain += step
            let scaled = samples[idx] * gain
            let limited = Self.softLimit(scaled)
            out[idx] = limited
            sumSq += Double(limited) * Double(limited)
        }
        return (out, Float(sqrt(sumSq / Double(samples.count))))
    }

    public static func softLimit(_ sample: Float) -> Float {
        let mag = abs(sample)
        guard mag > limiterKnee else { return sample }
        let limited = limiterKnee + limiterCeilingSpan * tanhf((mag - limiterKnee) / limiterCeilingSpan)
        return sample < 0 ? -limited : limited
    }
}
