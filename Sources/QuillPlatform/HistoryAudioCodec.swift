import AVFoundation
import Darwin
import Foundation
import QuillCore

public enum HistoryAudioCodec {
    private static let pcmSampleRate: Double = 16_000
    private static let readChunkFrames: AVAudioFrameCount = 32_768

    @discardableResult
    public static func writeLosslessM4A(wavData: Data, to destinationURL: URL) -> Bool {
        guard let pcmByteCount = validateStandardPCM16Mono16kByteCount(from: wavData) else { return false }
        let frameCount = AVAudioFrameCount(pcmByteCount / MemoryLayout<Int16>.size)
        guard frameCount > 0,
              let format = AVAudioFormat(
                commonFormat: .pcmFormatInt16,
                sampleRate: pcmSampleRate,
                channels: 1,
                interleaved: true
              ),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount),
              let channelPtr = buffer.int16ChannelData?[0] else {
            return false
        }
        buffer.frameLength = frameCount
        wavData.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            memcpy(channelPtr, base.advanced(by: DictationHistoryEntry.wavHeaderBytes), pcmByteCount)
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatAppleLossless,
            AVSampleRateKey: pcmSampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitDepthHintKey: 16
        ]
        do {
            do {
                let file = try AVAudioFile(
                    forWriting: destinationURL,
                    settings: settings,
                    commonFormat: .pcmFormatInt16,
                    interleaved: true
                )
                try file.write(from: buffer)
            }
            let attrs = try FileManager.default.attributesOfItem(atPath: destinationURL.path)
            let encodedSize = (attrs[.size] as? NSNumber)?.intValue ?? 0
            guard encodedSize > 0, encodedSize < wavData.count else {
                try? FileManager.default.removeItem(at: destinationURL)
                return false
            }
            return true
        } catch {
            try? FileManager.default.removeItem(at: destinationURL)
            return false
        }
    }

    public static func decodeToWAV(fileURL: URL) throws -> Data {
        if fileURL.pathExtension.lowercased() == "wav" {
            return try Data(contentsOf: fileURL)
        }
        let file = try AVAudioFile(
            forReading: fileURL,
            commonFormat: .pcmFormatInt16,
            interleaved: true
        )
        let format = file.processingFormat
        guard format.channelCount == 1,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: readChunkFrames) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var pcmBytes = Data()
        let estimatedBytes = Int(file.length) * MemoryLayout<Int16>.size
        if estimatedBytes > 0 {
            pcmBytes.reserveCapacity(estimatedBytes)
        }
        while file.framePosition < file.length {
            buffer.frameLength = 0
            try file.read(into: buffer, frameCount: readChunkFrames)
            guard buffer.frameLength > 0, let channelPtr = buffer.int16ChannelData?[0] else { break }
            let byteCount = Int(buffer.frameLength) * MemoryLayout<Int16>.size
            pcmBytes.append(UnsafeBufferPointer(
                start: UnsafeRawPointer(channelPtr).assumingMemoryBound(to: UInt8.self),
                count: byteCount
            ))
        }
        return wrapPCM16MonoWAV(pcmBytes: pcmBytes, sampleRate: UInt32(format.sampleRate))
    }

    static func validateStandardPCM16Mono16kByteCount(from wavData: Data) -> Int? {
        guard wavData.count > DictationHistoryEntry.wavHeaderBytes else { return nil }
        let bytes = [UInt8](wavData.prefix(DictationHistoryEntry.wavHeaderBytes))
        guard bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
              bytes[8] == 0x57, bytes[9] == 0x41, bytes[10] == 0x56, bytes[11] == 0x45,
              bytes[12] == 0x66, bytes[13] == 0x6D, bytes[14] == 0x74, bytes[15] == 0x20,
              bytes[36] == 0x64, bytes[37] == 0x61, bytes[38] == 0x74, bytes[39] == 0x61 else {
            return nil
        }
        let fmtSize = readLE32(bytes, at: 16)
        let audioFormat = readLE16(bytes, at: 20)
        let channels = readLE16(bytes, at: 22)
        let sampleRate = readLE32(bytes, at: 24)
        let bitsPerSample = readLE16(bytes, at: 34)
        let dataSize = Int(readLE32(bytes, at: 40))
        guard fmtSize == 16, audioFormat == 1, channels == 1, sampleRate == 16_000, bitsPerSample == 16,
              dataSize > 0, dataSize.isMultiple(of: 2),
              DictationHistoryEntry.wavHeaderBytes + dataSize == wavData.count else {
            return nil
        }
        return dataSize
    }

    private static func wrapPCM16MonoWAV(pcmBytes: Data, sampleRate: UInt32) -> Data {
        let pcmCount = UInt32(pcmBytes.count)
        var header = [UInt8](repeating: 0, count: DictationHistoryEntry.wavHeaderBytes)
        header[0] = 0x52; header[1] = 0x49; header[2] = 0x46; header[3] = 0x46
        writeLE32(36 &+ pcmCount, into: &header, at: 4)
        header[8] = 0x57; header[9] = 0x41; header[10] = 0x56; header[11] = 0x45
        header[12] = 0x66; header[13] = 0x6D; header[14] = 0x74; header[15] = 0x20
        writeLE32(16, into: &header, at: 16)
        writeLE16(1, into: &header, at: 20)
        writeLE16(1, into: &header, at: 22)
        writeLE32(sampleRate, into: &header, at: 24)
        writeLE32(sampleRate &* 2, into: &header, at: 28)
        writeLE16(2, into: &header, at: 32)
        writeLE16(16, into: &header, at: 34)
        header[36] = 0x64; header[37] = 0x61; header[38] = 0x74; header[39] = 0x61
        writeLE32(pcmCount, into: &header, at: 40)
        var wav = Data(capacity: DictationHistoryEntry.wavHeaderBytes + pcmBytes.count)
        wav.append(contentsOf: header)
        wav.append(pcmBytes)
        return wav
    }

    private static func readLE16(_ bytes: [UInt8], at offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func readLE32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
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

extension FileLockAndAtomicStore {
    struct StagedCompressedAudio {
        let tempURL: URL
        let fileName: String
    }

    func stageCompressedAudioOffLock(entry: DictationHistoryEntry, audioData: Data?) -> StagedCompressedAudio? {
        guard let audioData, audioData.count > DictationHistoryEntry.wavHeaderBytes else { return nil }
        let candidate = entry.audioFileName
            ?? DictationHistoryEntry.makeAudioFileName(createdAt: entry.createdAt, id: entry.id)
        guard DictationHistoryEntry.isSafeAudioFileName(candidate), candidate.hasSuffix(".wav") else { return nil }
        guard (try? paths.ensureRecordingsDirectoryExists()) != nil else { return nil }
        let tempURL = paths.recordingsDirectory.appendingPathComponent(".rec.tmp-\(UUID().uuidString).m4a")
        guard HistoryAudioCodec.writeLosslessM4A(wavData: audioData, to: tempURL) else { return nil }
        let m4aName = String(candidate.dropLast(4)) + ".m4a"
        return StagedCompressedAudio(tempURL: tempURL, fileName: m4aName)
    }

    func commitAudioUnlocked(
        entry: inout DictationHistoryEntry,
        audioData: Data?,
        staged: StagedCompressedAudio?,
        stagedConsumed: inout Bool
    ) -> String? {
        guard let audioData, audioData.count > DictationHistoryEntry.wavHeaderBytes else { return nil }
        if let staged {
            do {
                try paths.ensureRecordingsDirectoryExists()
                let destination = paths.recordingsDirectory.appendingPathComponent(staged.fileName)
                try finalizeTempFileAtomicUnlocked(tempURL: staged.tempURL, destination: destination)
                stagedConsumed = true
                entry.audioFileName = staged.fileName
                entry.audioDurationSeconds = entry.audioDurationSeconds
                    ?? DictationHistoryEntry.wavDurationSeconds(for: audioData)
                return staged.fileName
            } catch {
                // Fall through to raw WAV fallback if finalizing staged ALAC fails.
            }
        }
        let candidate = entry.audioFileName
            ?? DictationHistoryEntry.makeAudioFileName(createdAt: entry.createdAt, id: entry.id)
        if let savedName = saveRawAudioUnlocked(audioData, preferredFileName: candidate) {
            entry.audioFileName = savedName
            entry.audioDurationSeconds = entry.audioDurationSeconds
                ?? DictationHistoryEntry.wavDurationSeconds(for: audioData)
            return savedName
        }
        entry.audioFileName = nil
        entry.audioDurationSeconds = nil
        return nil
    }

    func saveRawAudioUnlocked(_ data: Data, preferredFileName: String) -> String? {
        guard DictationHistoryEntry.isSafeAudioFileName(preferredFileName) else { return nil }
        do {
            try paths.ensureRecordingsDirectoryExists()
            let destination = paths.recordingsDirectory.appendingPathComponent(preferredFileName)
            try writeAtomicUnlocked(
                data: data,
                to: destination,
                inDirectory: paths.recordingsDirectory,
                tempPrefix: ".rec.tmp-"
            )
            return preferredFileName
        } catch {
            return nil
        }
    }

    func finalizeTempFileAtomicUnlocked(tempURL: URL, destination: URL) throws {
        var succeeded = false
        defer { if !succeeded { try? FileManager.default.removeItem(at: tempURL) } }
        let fd = open(tempURL.path, O_RDONLY)
        if fd >= 0 {
            defer { close(fd) }
            fsync(fd)
            fchmod(fd, S_IRUSR | S_IWUSR)
        }
        _ = try FileManager.default.replaceItemAt(destination, withItemAt: tempURL)
        succeeded = true
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
    }

    func removeUnreferencedAudioUnlocked(previous: Set<String>, keeping keep: Set<String>) {
        let dropped = previous.subtracting(keep)
        guard !dropped.isEmpty else { return }
        let manager = FileManager.default
        for name in dropped where DictationHistoryEntry.isSafeAudioFileName(name) {
            let url = paths.recordingsDirectory.appendingPathComponent(name)
            try? manager.removeItem(at: url)
        }
    }

    func cleanTemporaryRecordingsUnlocked() {
        let manager = FileManager.default
        guard let items = try? manager.contentsOfDirectory(
            at: paths.recordingsDirectory,
            includingPropertiesForKeys: nil
        ) else { return }
        for item in items where item.lastPathComponent.hasPrefix(".rec.tmp-") {
            try? manager.removeItem(at: item)
        }
    }

    func purgeManagedRecordingsUnlocked() {
        let manager = FileManager.default
        guard let items = try? manager.contentsOfDirectory(
            at: paths.recordingsDirectory,
            includingPropertiesForKeys: nil
        ) else { return }
        for item in items {
            let name = item.lastPathComponent
            if name.hasPrefix(".rec.tmp-") || DictationHistoryEntry.isSafeAudioFileName(name) {
                try? manager.removeItem(at: item)
            }
        }
    }
}
