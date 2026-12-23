import Foundation

public struct LinearPCMResampler: Sendable {
    public let targetSampleRate: Double
    private var currentSampleRate: Double = 0
    private var currentEngineEpoch: UInt64 = 0
    private var sourcePosition: Double = 0
    private var pendingSamples: [Float] = []

    public init(targetSampleRate: Double = 16_000) {
        self.targetSampleRate = targetSampleRate
    }

    public mutating func process(samples: [Float], sampleRate: Double, engineEpoch: UInt64) -> [Int16] {
        guard !samples.isEmpty, sampleRate > 0 else { return [] }
        var output: [Int16] = []
        if currentSampleRate > 0 && (sampleRate != currentSampleRate || engineEpoch != currentEngineEpoch) {
            output.append(contentsOf: flushTail())
        }
        currentSampleRate = sampleRate
        currentEngineEpoch = engineEpoch
        pendingSamples.append(contentsOf: samples)

        let step = sampleRate / targetSampleRate
        guard step > 0, pendingSamples.count >= 2 else { return output }
        let estimated = max(0, Int((Double(pendingSamples.count) - sourcePosition) / step) + 1)
        output.reserveCapacity(output.count + estimated)

        while sourcePosition + 1.0 < Double(pendingSamples.count) {
            let index = Int(sourcePosition)
            let frac = Float(sourcePosition - Double(index))
            let s0 = pendingSamples[index]
            let s1 = pendingSamples[index + 1]
            let interpolated = s0 + (s1 - s0) * frac
            output.append(Self.floatToInt16(interpolated))
            sourcePosition += step
        }

        let consumed = min(Int(sourcePosition), max(0, pendingSamples.count - 1))
        if consumed > 0 {
            pendingSamples.removeFirst(consumed)
            sourcePosition -= Double(consumed)
        }
        return output
    }

    public mutating func flushTail() -> [Int16] {
        defer {
            pendingSamples.removeAll(keepingCapacity: true)
            sourcePosition = 0
        }
        guard !pendingSamples.isEmpty, currentSampleRate > 0 else { return [] }
        var output: [Int16] = []
        let step = currentSampleRate / targetSampleRate
        while sourcePosition < Double(pendingSamples.count) {
            let index = Int(sourcePosition)
            let nextIndex = min(index + 1, pendingSamples.count - 1)
            let frac = Float(sourcePosition - Double(index))
            let sample = pendingSamples[index] + (pendingSamples[nextIndex] - pendingSamples[index]) * frac
            output.append(Self.floatToInt16(sample))
            sourcePosition += step
        }
        return output
    }

    private static func floatToInt16(_ value: Float) -> Int16 {
        let clamped = max(-1.0, min(1.0, value))
        return Int16((clamped * 32_767.0).rounded())
    }
}
