import Darwin
import Foundation
import os
import QuillCore

public final class SpeechDiagnosticLogger: SpeechDiagnosticsSink, @unchecked Sendable {
    public static let defaultRingCapacity = 100
    public static let defaultQueueCapacity = 256
    public static let defaultMaxFileBytes = 512_000

    private struct RingState {
        var events: [SpeechDiagnosticEvent] = []
        var pendingDiskQueue: [SpeechDiagnosticEvent] = []
        var isFlushingDisk = false
        var droppedWriteCount = 0
    }

    private let paths: QuillPaths
    private let enableDiskAndOSLog: Bool
    private let ringCapacity: Int
    private let queueCapacity: Int
    private let maxFileBytes: Int
    private let state = OSAllocatedUnfairLock(initialState: RingState())
    private let writeQueue = DispatchQueue(label: "ai.hexly.quill.speech.diagnostics", qos: .utility)
    private let osLogger: Logger?
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(
        paths: QuillPaths,
        enableDiskLogging: Bool? = nil,
        ringCapacity: Int = SpeechDiagnosticLogger.defaultRingCapacity,
        queueCapacity: Int = SpeechDiagnosticLogger.defaultQueueCapacity,
        maxFileBytes: Int = SpeechDiagnosticLogger.defaultMaxFileBytes
    ) {
        self.paths = paths
        let diskEnabled = enableDiskLogging ?? !paths.isTestMode
        self.enableDiskAndOSLog = diskEnabled
        self.ringCapacity = max(1, ringCapacity)
        self.queueCapacity = max(1, queueCapacity)
        self.maxFileBytes = max(256, maxFileBytes)
        self.osLogger = diskEnabled ? Logger(subsystem: "ai.hexly.quill", category: "speech") : nil
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.sortedKeys]
        self.encoder = enc
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        self.decoder = dec
    }

    public func record(_ event: SpeechDiagnosticEvent) {
        let shouldScheduleFlush: Bool = state.withLock { box in
            box.events.append(event)
            if box.events.count > ringCapacity {
                box.events.removeFirst(box.events.count - ringCapacity)
            }
            guard enableDiskAndOSLog else { return false }
            if box.pendingDiskQueue.count >= queueCapacity {
                if let nonErrIdx = box.pendingDiskQueue.firstIndex(where: { $0.severity != .error }) {
                    box.pendingDiskQueue.remove(at: nonErrIdx)
                } else {
                    box.pendingDiskQueue.removeFirst()
                }
                box.droppedWriteCount += 1
            }
            box.pendingDiskQueue.append(event)
            guard !box.isFlushingDisk else { return false }
            box.isFlushingDisk = true
            return true
        }
        emitOSLog(event)
        if shouldScheduleFlush {
            writeQueue.async { [weak self] in
                self?.drainDiskQueue()
            }
        }
    }

    public func recentEvents(limit: Int) -> [SpeechDiagnosticEvent] {
        guard limit > 0 else { return [] }
        return state.withLock { Array($0.events.suffix(limit)) }
    }

    public func droppedWriteCount() -> Int {
        state.withLock { $0.droppedWriteCount }
    }

    public func flushForTesting() {
        writeQueue.sync {}
    }

    public func readPersistedTail(limit: Int) -> SpeechDiagnosticsSnapshot {
        guard enableDiskAndOSLog, limit > 0 else {
            return SpeechDiagnosticsSnapshot(events: [], droppedWriteCount: droppedWriteCount())
        }
        let events = withLogLock { () -> [SpeechDiagnosticEvent] in
            var parsed: [SpeechDiagnosticEvent] = []
            for fileURL in [paths.speechLogArchiveFile, paths.speechLogFile] {
                parsed.append(contentsOf: decodeJSONLLines(at: fileURL))
            }
            return Array(parsed.suffix(limit))
        } ?? []
        return SpeechDiagnosticsSnapshot(events: events, droppedWriteCount: droppedWriteCount())
    }

    private func emitOSLog(_ event: SpeechDiagnosticEvent) {
        guard let osLogger else { return }
        let summary = "provider=\(event.provider.rawValue) stage=\(event.stage.rawValue)"
            + " kind=\(event.kind.rawValue) reason=\(event.reason.rawValue)"
            + " latencyMs=\(event.latencyMs ?? -1) http=\(event.httpStatus ?? -1)"
            + " ws=\(event.wsCloseCode ?? -1)"
        switch event.severity {
        case .info:
            osLogger.info("\(summary, privacy: .public)")
        case .warning:
            osLogger.warning("\(summary, privacy: .public)")
        case .error:
            osLogger.error("\(summary, privacy: .public)")
        }
    }

    private func drainDiskQueue() {
        while true {
            let batch: [SpeechDiagnosticEvent] = state.withLock { box in
                if box.pendingDiskQueue.isEmpty {
                    box.isFlushingDisk = false
                    return []
                }
                let drained = box.pendingDiskQueue
                box.pendingDiskQueue.removeAll(keepingCapacity: true)
                return drained
            }
            if batch.isEmpty { return }
            appendBatchToDisk(batch)
        }
    }

    private func appendBatchToDisk(_ events: [SpeechDiagnosticEvent]) {
        _ = withLogLock {
            for event in events {
                guard var encoded = try? encoder.encode(event) else { continue }
                encoded.append(0x0A)
                appendLineUnlocked(encoded)
            }
        }
    }

    private func appendLineUnlocked(_ line: Data) {
        let currentSize = fileSize(at: paths.speechLogFile)
        if currentSize > 0 && currentSize + line.count > maxFileBytes {
            rotateLogUnlocked()
        }
        let fd = open(paths.speechLogFile.path, O_CREAT | O_WRONLY | O_APPEND, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { return }
        defer { close(fd) }
        _ = fchmod(fd, S_IRUSR | S_IWUSR)
        line.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < raw.count {
                let count = write(fd, base.advanced(by: written), raw.count - written)
                if count <= 0 { break }
                written += count
            }
        }
    }

    private func rotateLogUnlocked() {
        let manager = FileManager.default
        if manager.fileExists(atPath: paths.speechLogArchiveFile.path) {
            try? manager.removeItem(at: paths.speechLogArchiveFile)
        }
        if manager.fileExists(atPath: paths.speechLogFile.path) {
            try? manager.moveItem(at: paths.speechLogFile, to: paths.speechLogArchiveFile)
            try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: paths.speechLogArchiveFile.path)
        }
    }

    private func fileSize(at url: URL) -> Int {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return 0 }
        return Int(max(0, info.st_size))
    }

    private func decodeJSONLLines(at url: URL) -> [SpeechDiagnosticEvent] {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return [] }
        var result: [SpeechDiagnosticEvent] = []
        for rawLine in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            if let decoded = try? decoder.decode(SpeechDiagnosticEvent.self, from: Data(rawLine)) {
                result.append(decoded)
            }
        }
        return result
    }

    private func withLogLock<T>(_ body: () -> T) -> T? {
        do {
            try paths.ensureLogsDirectoryExists()
        } catch {
            return nil
        }
        let fd = open(paths.speechLogLockFile.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        _ = fchmod(fd, S_IRUSR | S_IWUSR)
        let deadline = Date().addingTimeInterval(1.0)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            if errno != EWOULDBLOCK || Date() >= deadline {
                return nil
            }
            usleep(5_000)
        }
        defer { flock(fd, LOCK_UN) }
        return body()
    }
}
