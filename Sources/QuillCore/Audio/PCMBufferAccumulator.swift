import Foundation

public struct PCMBufferAccumulator: Sendable {
    public static let wavHeaderSize = 44
    public static let maxDurationSeconds = 300.0
    public static let sampleRate = 16_000
    public static let maxPCMByteCount = Int(maxDurationSeconds) * sampleRate * MemoryLayout<Int16>.size

    private var buffer: [UInt8]
    public private(set) var pcmByteCount: Int = 0
    public private(set) var usableSpeechSamples: Int = 0
    public private(set) var peakRMS: Float = 0
    private let speechRMSFloor: Float

    public init(speechRMSFloor: Float = 0.012, reservedBytes: Int = 0) {
        self.speechRMSFloor = speechRMSFloor
        self.buffer = Array(repeating: 0, count: Self.wavHeaderSize)
        if reservedBytes > 0 {
            self.buffer.reserveCapacity(Self.wavHeaderSize + min(reservedBytes, Self.maxPCMByteCount))
        }
    }

    public mutating func append(samples: [Int16]) {
        guard !samples.isEmpty else { return }
        let remainingBytes = max(0, Self.maxPCMByteCount - pcmByteCount)
        let allowedSamples = min(samples.count, remainingBytes / MemoryLayout<Int16>.size)
        guard allowedSamples > 0 else { return }

        var sumSquares: Double = 0
        for index in 0..<allowedSamples {
            let sample = samples[index]
            let low = UInt8(truncatingIfNeeded: sample)
            let high = UInt8(truncatingIfNeeded: sample >> 8)
            buffer.append(low)
            buffer.append(high)
            let normalized = Double(sample) / 32_768.0
            sumSquares += normalized * normalized
        }
        pcmByteCount += allowedSamples * MemoryLayout<Int16>.size

        let rms = Float(sqrt(sumSquares / Double(allowedSamples)))
        if rms > peakRMS {
            peakRMS = rms
        }
        if rms >= speechRMSFloor {
            usableSpeechSamples += allowedSamples
        }
    }

    public mutating func appendEncoded(bytes: [UInt8], rms: Float, sampleCount: Int) {
        guard sampleCount > 0, !bytes.isEmpty else { return }
        let remainingBytes = max(0, Self.maxPCMByteCount - pcmByteCount)
        let allowedBytes = min(bytes.count, remainingBytes)
        guard allowedBytes > 0 else { return }
        buffer.append(contentsOf: bytes[0..<allowedBytes])
        pcmByteCount += allowedBytes
        if rms > peakRMS { peakRMS = rms }
        if rms >= speechRMSFloor {
            usableSpeechSamples += min(sampleCount, allowedBytes / MemoryLayout<Int16>.size)
        }
    }

    public var usableSpeechDurationMs: Double {
        Double(usableSpeechSamples) / Double(Self.sampleRate) * 1_000.0
    }

    public var passesSpeechGate: Bool {
        usableSpeechDurationMs >= 180.0 && peakRMS >= speechRMSFloor
    }

    public var pcmData: Data {
        guard pcmByteCount > 0 else { return Data() }
        return Data(buffer[Self.wavHeaderSize..<(Self.wavHeaderSize + pcmByteCount)])
    }

    public mutating func finalizedWAVData() -> Data {
        Self.writeHeader(into: &buffer, pcmByteCount: UInt32(pcmByteCount))
        return Data(buffer)
    }

    public mutating func consumeFinalizedWAVData() -> Data {
        Self.writeHeader(into: &buffer, pcmByteCount: UInt32(pcmByteCount))
        var bytes: [UInt8] = []
        swap(&buffer, &bytes)
        pcmByteCount = 0
        usableSpeechSamples = 0
        peakRMS = 0
        buffer = Array(repeating: 0, count: Self.wavHeaderSize)
        return Data(bytes)
    }

    private static func writeHeader(into bytes: inout [UInt8], pcmByteCount: UInt32) {
        let riffSize = 36 &+ pcmByteCount
        let sr = UInt32(sampleRate)
        let byteRate = sr &* 2
        let blockAlign: UInt16 = 2
        let bitsPerSample: UInt16 = 16
        let channels: UInt16 = 1

        bytes[0] = 0x52; bytes[1] = 0x49; bytes[2] = 0x46; bytes[3] = 0x46
        writeLE32(riffSize, into: &bytes, at: 4)
        bytes[8] = 0x57; bytes[9] = 0x41; bytes[10] = 0x56; bytes[11] = 0x45
        bytes[12] = 0x66; bytes[13] = 0x6D; bytes[14] = 0x74; bytes[15] = 0x20
        writeLE32(16, into: &bytes, at: 16)
        writeLE16(1, into: &bytes, at: 20)
        writeLE16(channels, into: &bytes, at: 22)
        writeLE32(sr, into: &bytes, at: 24)
        writeLE32(byteRate, into: &bytes, at: 28)
        writeLE16(blockAlign, into: &bytes, at: 32)
        writeLE16(bitsPerSample, into: &bytes, at: 34)
        bytes[36] = 0x64; bytes[37] = 0x61; bytes[38] = 0x74; bytes[39] = 0x61
        writeLE32(pcmByteCount, into: &bytes, at: 40)
    }

    private static func writeLE16(_ value: UInt16, into bytes: inout [UInt8], at offset: Int) {
        bytes[offset] = UInt8(value & 0xFF)
        bytes[offset + 1] = UInt8((value >> 8) & 0xFF)
    }

    private static func writeLE32(_ value: UInt32, into bytes: inout [UInt8], at offset: Int) {
        bytes[offset] = UInt8(value & 0xFF)
        bytes[offset + 1] = UInt8((value >> 8) & 0xFF)
        bytes[offset + 2] = UInt8((value >> 16) & 0xFF)
        bytes[offset + 3] = UInt8((value >> 24) & 0xFF)
    }
}
