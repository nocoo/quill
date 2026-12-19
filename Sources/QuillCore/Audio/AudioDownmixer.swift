import Foundation

public enum AudioDownmixer {
    public static func toMono(interleaved: [Float], channelCount: Int) -> [Float] {
        guard channelCount > 0, !interleaved.isEmpty else { return [] }
        if channelCount == 1 { return interleaved }
        let frameCount = interleaved.count / channelCount
        guard frameCount > 0 else { return [] }
        let scale = 1.0 / Float(channelCount)
        var mono = [Float](repeating: 0, count: frameCount)
        for frame in 0..<frameCount {
            let base = frame * channelCount
            var sum: Float = 0
            for ch in 0..<channelCount {
                sum += interleaved[base + ch]
            }
            mono[frame] = sum * scale
        }
        return mono
    }

    public static func toMono(channels: [[Float]]) -> [Float] {
        guard let first = channels.first, !first.isEmpty else { return [] }
        if channels.count == 1 { return first }
        let frameCount = channels.map(\.count).min() ?? 0
        guard frameCount > 0 else { return [] }
        let scale = 1.0 / Float(channels.count)
        var mono = [Float](repeating: 0, count: frameCount)
        for frame in 0..<frameCount {
            var sum: Float = 0
            for channel in channels {
                sum += channel[frame]
            }
            mono[frame] = sum * scale
        }
        return mono
    }

    public static func downmixPlanar(
        channels: UnsafePointer<UnsafeMutablePointer<Float>>,
        channelCount: Int,
        frameCount: Int,
        into destination: UnsafeMutablePointer<Float>
    ) {
        guard channelCount > 0, frameCount > 0 else { return }
        if channelCount == 1 {
            destination.update(from: channels[0], count: frameCount)
            return
        }
        let scale = 1.0 / Float(channelCount)
        for frame in 0..<frameCount {
            var sum: Float = 0
            for ch in 0..<channelCount {
                sum += channels[ch][frame]
            }
            destination[frame] = sum * scale
        }
    }

    public static func downmixInterleaved(
        source: UnsafePointer<Float>,
        channelCount: Int,
        frameCount: Int,
        into destination: UnsafeMutablePointer<Float>
    ) {
        guard channelCount > 0, frameCount > 0 else { return }
        if channelCount == 1 {
            destination.update(from: source, count: frameCount)
            return
        }
        let scale = 1.0 / Float(channelCount)
        for frame in 0..<frameCount {
            let base = frame * channelCount
            var sum: Float = 0
            for ch in 0..<channelCount {
                sum += source[base + ch]
            }
            destination[frame] = sum * scale
        }
    }
}
