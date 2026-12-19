import Accelerate
import Foundation

// Clean-room 7-band vDSP speech spectrum analyzer with +2.2 dB/band tilt and 400ms dead-mic detection.
public final class SpeechSpectrumAnalyzer: @unchecked Sendable {
    public static let fftSize = 1_024
    public static let bandCount = AudioSpectrumFrame.bandCount
    public static let deadMicThresholdMs = 400.0

    private let log2n = vDSP_Length(10)
    private let fftSetup: FFTSetup
    private var window: [Float]
    private var windowed: [Float]
    private var real: [Float]
    private var imag: [Float]
    private var magnitudes: [Float]
    private var smoothedBands: [Float]
    private var deadMicElapsedMs: Double = 0

    private let bandEdgesHz: [Float] = [80, 220, 460, 900, 1_800, 3_400, 5_600, 8_000]

    public init() {
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
            fatalError("Failed to create vDSP FFT setup")
        }
        fftSetup = setup
        window = [Float](repeating: 0, count: Self.fftSize)
        vDSP_hann_window(&window, vDSP_Length(Self.fftSize), Int32(vDSP_HANN_NORM))
        windowed = [Float](repeating: 0, count: Self.fftSize)
        real = [Float](repeating: 0, count: Self.fftSize / 2)
        imag = [Float](repeating: 0, count: Self.fftSize / 2)
        magnitudes = [Float](repeating: 0, count: Self.fftSize / 2)
        smoothedBands = [Float](repeating: 0, count: Self.bandCount)
    }

    deinit {
        vDSP_destroy_fftsetup(fftSetup)
    }

    public func reset() {
        smoothedBands = [Float](repeating: 0, count: Self.bandCount)
        deadMicElapsedMs = 0
    }

    public func analyze(samples: [Float], sampleRate: Double) -> AudioSpectrumFrame {
        guard !samples.isEmpty, sampleRate.isFinite, sampleRate > 0 else {
            return AudioSpectrumFrame.silence
        }
        let durationMs = Double(samples.count) / sampleRate * 1_000.0
        let allZero = samples.allSatisfy { $0 == 0 }
        if allZero {
            deadMicElapsedMs += durationMs
        } else {
            deadMicElapsedMs = 0
        }

        prepareWindowedInput(from: samples)
        computeMagnitudes()
        let rawBands = computeTiltedBands(sampleRate: Float(sampleRate))
        let level = smoothAndComputeLevel(rawBands: rawBands, durationMs: durationMs)
        let isAlive = deadMicElapsedMs < Self.deadMicThresholdMs
        return AudioSpectrumFrame(bands: smoothedBands, level: level, isAudioAlive: isAlive)
    }

    private func prepareWindowedInput(from samples: [Float]) {
        if samples.count >= Self.fftSize {
            let start = samples.count - Self.fftSize
            samples[start..<samples.count].withUnsafeBufferPointer { src in
                if let base = src.baseAddress {
                    vDSP_vmul(base, 1, window, 1, &windowed, 1, vDSP_Length(Self.fftSize))
                }
            }
        } else {
            windowed.withUnsafeMutableBufferPointer { dst in
                dst.initialize(repeating: 0)
            }
            let offset = Self.fftSize - samples.count
            for idx in 0..<samples.count {
                windowed[offset + idx] = samples[idx] * window[offset + idx]
            }
        }
    }

    private func computeMagnitudes() {
        let half = Self.fftSize / 2
        real.withUnsafeMutableBufferPointer { realBuf in
            imag.withUnsafeMutableBufferPointer { imagBuf in
                guard let realBase = realBuf.baseAddress, let imagBase = imagBuf.baseAddress else { return }
                var split = DSPSplitComplex(realp: realBase, imagp: imagBase)
                windowed.withUnsafeBytes { raw in
                    let complexPtr = raw.bindMemory(to: DSPComplex.self)
                    guard let base = complexPtr.baseAddress else { return }
                    vDSP_ctoz(base, 2, &split, 1, vDSP_Length(half))
                }
                vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &magnitudes, 1, vDSP_Length(half))
            }
        }
    }

    private func computeTiltedBands(sampleRate: Float) -> [Float] {
        let binHz = sampleRate / Float(Self.fftSize)
        guard binHz.isFinite, binHz > 0 else {
            return [Float](repeating: 0, count: Self.bandCount)
        }
        let maxBin = magnitudes.count - 1
        var out = [Float](repeating: 0, count: Self.bandCount)
        let normFactor = Float(Self.fftSize) * 0.5
        for band in 0..<Self.bandCount {
            let lo = max(1, Int(floor(bandEdgesHz[band] / binHz)))
            guard lo <= maxBin else {
                out[band] = 0
                continue
            }
            let hi = min(maxBin, max(lo, Int(ceil(bandEdgesHz[band + 1] / binHz))))
            var peak: Float = 0
            for bin in lo...hi {
                let value = sqrt(magnitudes[bin]) / normFactor
                if value > peak { peak = value }
            }
            let db = 20.0 * log10(max(peak, 1e-6)) + Float(band) * 2.2
            let normalized = max(0.0, min(1.0, (db + 54.0) / 48.0))
            out[band] = normalized
        }
        return out
    }

    private func smoothAndComputeLevel(rawBands: [Float], durationMs: Double) -> Float {
        let attackCoeff = Float(1.0 - exp(-durationMs / 35.0))
        let releaseCoeff = Float(1.0 - exp(-durationMs / 140.0))
        var maxBand: Float = 0
        for idx in 0..<Self.bandCount {
            let target = rawBands[idx]
            let prev = smoothedBands[idx]
            let coeff = target >= prev ? attackCoeff : releaseCoeff
            let next = prev + (target - prev) * coeff
            smoothedBands[idx] = next
            if next > maxBand { maxBand = next }
        }
        return maxBand
    }
}
