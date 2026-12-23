import Foundation

public enum RemoteATVVProtocol {
    public static let serviceUUID = "AB5E0001-5A21-4F05-BC7D-AF01F617B664"
    public static let transmitUUID = "AB5E0002-5A21-4F05-BC7D-AF01F617B664"
    public static let audioUUID = "AB5E0003-5A21-4F05-BC7D-AF01F617B664"
    public static let controlUUID = "AB5E0004-5A21-4F05-BC7D-AF01F617B664"
    public static let batteryServiceUUID = "180F"
    public static let batteryLevelUUID = "2A19"
    public static let deviceInfoServiceUUID = "180A"
    public static let modelNumberUUID = "2A24"

    public static let supportedSampleRate = 16_000.0
    public static let getCapabilitiesV10 = Data([0x0A, 0x01, 0x00, 0x00, 0x03, 0x03])

    private static let xiaomiAdvertisedNames: Set<String> = [
        "mi rc",
        "xiaomi bluetooth remote 2",
        "xiaomi bluetooth remote 2 pro",
        "小米蓝牙语音遥控器",
        "小米蓝牙遥控器2",
        "小米蓝牙遥控器2 pro",
        "arn9"
    ]

    private static let foreignAdvertisedNames: Set<String> = [
        "chromecast",
        "chromecast remote",
        "chromecast 遥控器",
        "remote g10",
        "remoteg10",
        "g10"
    ]

    public static func supportsAudio(sampleRate: Double) -> Bool {
        sampleRate == supportedSampleRate
    }

    public static func microphoneOpen(version: UInt16, codec: UInt8) -> Data {
        if version >= 0x0100 {
            return Data([0x0C, 0x00])
        }
        return Data([0x0C, 0x00, codec])
    }

    public static func microphoneClose(version: UInt16, sessionID: UInt8) -> Data {
        if version >= 0x0100 {
            return Data([0x0D, sessionID])
        }
        return Data([0x0D])
    }

    public static func microphoneExtend(version: UInt16, sessionID: UInt8) -> Data? {
        guard version >= 0x0100 else { return nil }
        return Data([0x0E, sessionID])
    }

    public static func isRecognizedXiaomiName(_ rawName: String?) -> Bool {
        guard let normalized = normalizeName(rawName) else { return false }
        return xiaomiAdvertisedNames.contains(normalized)
    }

    public static func isForeignRemoteName(_ rawName: String?) -> Bool {
        guard let normalized = normalizeName(rawName) else { return false }
        return foreignAdvertisedNames.contains(normalized)
    }

    public static func usesLowNibbleFirst(modelNumber: String) -> Bool {
        modelNumber.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().contains("ARN9")
    }

    private static func normalizeName(_ rawName: String?) -> String? {
        guard let rawName else { return nil }
        let cleaned = rawName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .split(separator: " ")
            .joined(separator: " ")
        return cleaned.isEmpty ? nil : cleaned
    }
}

public struct RemoteATVVCapabilities: Sendable, Equatable {
    public static let defaultV10 = RemoteATVVCapabilities(
        version: 0x0100,
        codecs: 0x02,
        interaction: 0x03,
        frameSize: 120,
        selectedCodec: 0x02,
        sampleRate: 16_000
    )

    public let version: UInt16
    public let codecs: UInt8
    public let interaction: UInt8
    public let frameSize: Int
    public let selectedCodec: UInt8
    public let sampleRate: Double

    public init(
        version: UInt16,
        codecs: UInt8,
        interaction: UInt8,
        frameSize: Int,
        selectedCodec: UInt8,
        sampleRate: Double
    ) {
        self.version = version
        self.codecs = codecs
        self.interaction = interaction
        self.frameSize = frameSize
        self.selectedCodec = selectedCodec
        self.sampleRate = sampleRate
    }

    public static func parse(_ data: Data) -> RemoteATVVCapabilities? {
        let bytes = Array(data)
        guard bytes.count >= 7, bytes[0] == 0x0B else { return nil }
        let version = UInt16(bytes[1]) << 8 | UInt16(bytes[2])
        var codecs: UInt8
        var interaction: UInt8
        if version >= 0x0100 {
            codecs = bytes[3]
            interaction = bytes[4]
            if codecs == 0, bytes.count >= 9, bytes[4] & 0x03 != 0 {
                codecs = bytes[4]
                interaction = 0x03
            }
        } else {
            guard bytes.count >= 9 else { return nil }
            codecs = bytes[4]
            interaction = 0
        }
        let frameSize = Int(bytes[5]) << 8 | Int(bytes[6])
        let selectedCodec: UInt8 = (codecs & 0x02) != 0 ? 0x02 : 0x01
        return RemoteATVVCapabilities(
            version: version,
            codecs: codecs,
            interaction: interaction,
            frameSize: frameSize == 0 ? 120 : frameSize,
            selectedCodec: selectedCodec,
            sampleRate: selectedCodec == 0x02 ? 16_000 : 8_000
        )
    }
}

public enum RemoteATVVControlEvent: Sendable, Equatable {
    case capabilities(RemoteATVVCapabilities)
    case micOpenRequest
    case audioStart(interaction: UInt8?, codec: UInt8?, sessionID: UInt8)
    case audioStop(isTimeout: Bool)
    case audioSync(predictor: Int, stepIndex: Int)
    case unknown(UInt8)

    public static func parse(_ data: Data) -> RemoteATVVControlEvent? {
        let bytes = Array(data)
        guard let opcode = bytes.first else { return nil }
        switch opcode {
        case 0x0B:
            return RemoteATVVCapabilities.parse(data).map(Self.capabilities)
        case 0x08:
            return .micOpenRequest
        case 0x04:
            let interaction = bytes.count >= 2 ? bytes[1] : nil
            let codec = bytes.count >= 3 ? bytes[2] : nil
            let sessionID = bytes.count >= 4 ? bytes[3] : 0
            return .audioStart(interaction: interaction, codec: codec, sessionID: sessionID)
        case 0x00:
            let isTimeout = bytes.count >= 2 && bytes[1] == 0x08
            return .audioStop(isTimeout: isTimeout)
        case 0x0A:
            guard bytes.count >= 7 else { return nil }
            let predictorBits = UInt16(bytes[4]) << 8 | UInt16(bytes[5])
            let predictor = Int(Int16(bitPattern: predictorBits))
            return .audioSync(predictor: predictor, stepIndex: Int(bytes[6]))
        default:
            return .unknown(opcode)
        }
    }
}

public struct RemoteIMAADPCMDecoder: Sendable {
    private static let stepTable = [
        7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31,
        34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88, 97, 107, 118, 130,
        143, 157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449,
        494, 544, 598, 658, 724, 796, 876, 963, 1060, 1166, 1282, 1411,
        1552, 1707, 1878, 2066, 2272, 2499, 2749, 3024, 3327, 3660, 4026,
        4428, 4871, 5358, 5894, 6484, 7132, 7845, 8630, 9493, 10442,
        11487, 12635, 13899, 15289, 16818, 18500, 20350, 22385, 24623,
        27086, 29794, 32767
    ]
    private static let indexTable = [-1, -1, -1, -1, 2, 4, 6, 8]

    public private(set) var predictor = 0
    public private(set) var stepIndex = 0
    public var lowNibbleFirst: Bool

    public init(lowNibbleFirst: Bool = false) {
        self.lowNibbleFirst = lowNibbleFirst
    }

    public mutating func reset(predictor: Int = 0, stepIndex: Int = 0) {
        self.predictor = min(32_767, max(-32_768, predictor))
        self.stepIndex = min(88, max(0, stepIndex))
    }

    public mutating func decode(_ data: Data) -> [Int16] {
        var samples: [Int16] = []
        decodeSlice(data[...], into: &samples)
        return samples
    }

    mutating func decodeSlice(_ bytes: Data.SubSequence, into samples: inout [Int16]) {
        samples.removeAll(keepingCapacity: true)
        samples.reserveCapacity(bytes.count * 2)
        for byte in bytes {
            if lowNibbleFirst {
                samples.append(decodeNibble(Int(byte & 0x0F)))
                samples.append(decodeNibble(Int(byte >> 4)))
            } else {
                samples.append(decodeNibble(Int(byte >> 4)))
                samples.append(decodeNibble(Int(byte & 0x0F)))
            }
        }
    }

    private mutating func decodeNibble(_ nibble: Int) -> Int16 {
        let step = Self.stepTable[stepIndex]
        var diff = step >> 3
        if (nibble & 1) != 0 { diff += step >> 2 }
        if (nibble & 2) != 0 { diff += step >> 1 }
        if (nibble & 4) != 0 { diff += step }
        predictor += (nibble & 8) != 0 ? -diff : diff
        predictor = min(32_767, max(-32_768, predictor))
        stepIndex = min(88, max(0, stepIndex + Self.indexTable[nibble & 7]))
        return Int16(predictor)
    }
}

public struct RemoteATVVAudioDecoder: Sendable {
    public private(set) var frameSize: Int
    private var pending = Data()
    private var pendingSync: (predictor: Int, stepIndex: Int)?
    private var decoder: RemoteIMAADPCMDecoder
    private var scratchDecoded: [Int16] = []

    public init(frameSize: Int = 120, lowNibbleFirst: Bool = false) {
        self.frameSize = max(1, frameSize)
        self.decoder = RemoteIMAADPCMDecoder(lowNibbleFirst: lowNibbleFirst)
    }

    public var pendingByteCount: Int { pending.count }
    public var lowNibbleFirst: Bool { decoder.lowNibbleFirst }

    public mutating func configure(frameSize: Int, lowNibbleFirst: Bool? = nil) {
        self.frameSize = max(1, frameSize)
        if let lowNibbleFirst {
            decoder.lowNibbleFirst = lowNibbleFirst
        }
    }

    public mutating func applySync(predictor: Int, stepIndex: Int) {
        pendingSync = (predictor, stepIndex)
        pending.removeAll(keepingCapacity: true)
    }

    public mutating func resetStream() {
        pending.removeAll(keepingCapacity: true)
        pendingSync = nil
        decoder.reset()
    }

    public mutating func ingestAudioPacket(_ data: Data) -> [Float] {
        guard !data.isEmpty else { return [] }
        pending.append(data)
        var out: [Float] = []
        let expectedFrames = pending.count / frameSize
        if expectedFrames > 0 {
            out.reserveCapacity(expectedFrames * frameSize * 2)
        }
        while pending.count >= frameSize {
            if let sync = pendingSync {
                decoder.reset(predictor: sync.predictor, stepIndex: sync.stepIndex)
                pendingSync = nil
            }
            decoder.decodeSlice(pending.prefix(frameSize), into: &scratchDecoded)
            pending.removeFirst(frameSize)
            Self.appendSmoothedFloat(from: scratchDecoded, into: &out)
        }
        return out
    }

    private static func appendSmoothedFloat(from input: [Int16], into out: inout [Float]) {
        let count = input.count
        guard count > 0 else { return }
        if count < 3 {
            for sample in input {
                out.append(min(1.0, max(-1.0, Float(sample) / 32_767.0)))
            }
            return
        }
        out.append(min(1.0, max(-1.0, Float(input[0]) / 32_767.0)))
        for index in 1..<(count - 1) {
            let value = (Int(input[index - 1]) + 2 * Int(input[index]) + Int(input[index + 1])) >> 2
            let clamped = Int16(min(32_767, max(-32_768, value)))
            out.append(min(1.0, max(-1.0, Float(clamped) / 32_767.0)))
        }
        out.append(min(1.0, max(-1.0, Float(input[count - 1]) / 32_767.0)))
    }

    public static func smoothThreePoint(_ input: [Int16]) -> [Int16] {
        guard input.count >= 3 else { return input }
        var result = input
        for index in 1..<(input.count - 1) {
            let value = (Int(input[index - 1]) + 2 * Int(input[index]) + Int(input[index + 1])) >> 2
            result[index] = Int16(min(32_767, max(-32_768, value)))
        }
        return result
    }
}
