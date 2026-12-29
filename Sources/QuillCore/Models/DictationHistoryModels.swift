import Foundation

public enum HistoryEntryKind: String, Codable, Sendable, Equatable {
    case dictation
    case command
    case trigger
    case skipWait

    public var title: String {
        switch self {
        case .dictation: "听写"
        case .command: "选区指令"
        case .trigger: "触发词"
        case .skipWait: "立即上屏"
        }
    }
}

public struct HistoryLLMTrace: Codable, Sendable, Equatable {
    public let model: String?
    public let outcome: String
    public let cleanedText: String?
    public let latencyMs: Int?
    public let failureReason: String?

    public init(
        model: String?,
        outcome: String,
        cleanedText: String?,
        latencyMs: Int? = nil,
        failureReason: String? = nil
    ) {
        self.model = model
        self.outcome = outcome
        self.cleanedText = cleanedText
        self.latencyMs = latencyMs
        self.failureReason = failureReason
    }
}

public struct HistoryDecisionTrace: Codable, Sendable, Equatable {
    public var mergeResultText: String?
    public var hotwordCandidates: [String]
    public var keptHotwords: [String]
    public var statusSummary: String

    public init(
        mergeResultText: String? = nil,
        hotwordCandidates: [String] = [],
        keptHotwords: [String] = [],
        statusSummary: String = "未启用"
    ) {
        self.mergeResultText = mergeResultText
        self.hotwordCandidates = hotwordCandidates
        self.keptHotwords = keptHotwords
        self.statusSummary = statusSummary
    }
}

public struct DictationHistoryEntry: Codable, Sendable, Equatable, Identifiable {
    public static let wavHeaderBytes = 44
    public static let pcm16kMonoBytesPerSecond = 32_000.0

    public let id: UUID
    public let createdAt: Date
    public let engineMode: EngineMode
    public var realtimeProvider: SpeechProviderID?
    public var batchProvider: SpeechProviderID?
    public let kind: HistoryEntryKind
    public let strategyLabel: String
    public let finalText: String
    public let realtimeText: String?
    public let batchText: String?
    public let selectedSourceText: String?
    public let llmTrace: HistoryLLMTrace?
    public var decisionTrace: HistoryDecisionTrace?
    public let insertionStatus: String
    public let insertionSucceeded: Bool
    public let latencySummary: String?
    public var audioFileName: String?
    public var audioDurationSeconds: Double?

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        engineMode: EngineMode,
        realtimeProvider: SpeechProviderID? = nil,
        batchProvider: SpeechProviderID? = nil,
        kind: HistoryEntryKind = .dictation,
        strategyLabel: String,
        finalText: String,
        realtimeText: String? = nil,
        batchText: String? = nil,
        selectedSourceText: String? = nil,
        llmTrace: HistoryLLMTrace? = nil,
        decisionTrace: HistoryDecisionTrace? = nil,
        insertionStatus: String,
        insertionSucceeded: Bool,
        latencySummary: String? = nil,
        audioFileName: String? = nil,
        audioDurationSeconds: Double? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.engineMode = engineMode
        self.realtimeProvider = realtimeProvider
        self.batchProvider = batchProvider
        self.kind = kind
        self.strategyLabel = strategyLabel
        self.finalText = finalText
        self.realtimeText = realtimeText
        self.batchText = batchText
        self.selectedSourceText = selectedSourceText
        self.llmTrace = llmTrace
        self.decisionTrace = decisionTrace
        self.insertionStatus = insertionStatus
        self.insertionSucceeded = insertionSucceeded
        self.latencySummary = latencySummary
        self.audioFileName = audioFileName
        self.audioDurationSeconds = audioDurationSeconds
    }

    public static func makeAudioFileName(createdAt: Date, id: UUID) -> String {
        let cal = Calendar(identifier: .gregorian)
        let stamp = String(
            format: "%04d%02d%02d-%02d%02d%02d",
            cal.component(.year, from: createdAt),
            cal.component(.month, from: createdAt),
            cal.component(.day, from: createdAt),
            cal.component(.hour, from: createdAt),
            cal.component(.minute, from: createdAt),
            cal.component(.second, from: createdAt)
        )
        let shortID = String(id.uuidString.prefix(8)).lowercased()
        return "\(stamp)-\(shortID).wav"
    }

    public static func isSafeAudioFileName(_ name: String) -> Bool {
        guard !name.isEmpty,
              !name.hasPrefix("."),
              !name.contains("/"),
              !name.contains("\\"),
              !name.contains(".."),
              name.hasSuffix(".wav") || name.hasSuffix(".m4a") else {
            return false
        }
        return true
    }

    public static func isGeneratedAudioFileName(_ name: String) -> Bool {
        guard isSafeAudioFileName(name) else { return false }
        let stem = String(name.dropLast(4))
        let bytes = Array(stem.utf8)
        // Format: YYYYMMDD-HHMMSS-<8 lowercase hex chars> (24 ASCII chars).
        guard bytes.count == 24, bytes[8] == 0x2D, bytes[15] == 0x2D else { return false }
        let isDigit: (UInt8) -> Bool = { $0 >= 0x30 && $0 <= 0x39 }
        let isLowerHex: (UInt8) -> Bool = { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
        return bytes[0..<8].allSatisfy(isDigit)
            && bytes[9..<15].allSatisfy(isDigit)
            && bytes[16..<24].allSatisfy(isLowerHex)
    }

    public static func wavDurationSeconds(for wavData: Data) -> Double? {
        guard wavData.count > wavHeaderBytes else { return nil }
        let pcmBytes = Double(wavData.count - wavHeaderBytes)
        return (pcmBytes / pcm16kMonoBytesPerSecond * 10).rounded() / 10
    }
}

public struct DictationHistoryArchive: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public private(set) var entries: [DictationHistoryEntry]

    public init(
        schemaVersion: Int = DictationHistoryArchive.currentSchemaVersion,
        entries: [DictationHistoryEntry] = []
    ) {
        self.schemaVersion = schemaVersion
        self.entries = entries
    }

    public var referencedAudioFileNames: Set<String> {
        Set(entries.compactMap { entry in
            guard let name = entry.audioFileName, DictationHistoryEntry.isSafeAudioFileName(name) else {
                return nil
            }
            return name
        })
    }

    public mutating func append(_ entry: DictationHistoryEntry, limit: Int) {
        guard limit > 0 else {
            entries.removeAll()
            return
        }
        entries.removeAll { $0.id == entry.id }
        entries.insert(entry, at: 0)
        trim(to: limit)
    }

    @discardableResult
    public mutating func replace(_ updated: DictationHistoryEntry) -> Bool {
        guard let index = entries.firstIndex(where: { $0.id == updated.id }) else { return false }
        entries[index] = updated
        return true
    }

    @discardableResult
    public mutating func updateDecision(
        entryID: UUID,
        candidates: [String],
        kept: [String],
        statusSummary: String
    ) -> Bool {
        guard let index = entries.firstIndex(where: { $0.id == entryID }) else { return false }
        var trace = entries[index].decisionTrace ?? HistoryDecisionTrace()
        trace.hotwordCandidates = candidates
        trace.keptHotwords = kept
        trace.statusSummary = statusSummary
        entries[index].decisionTrace = trace
        return true
    }

    public mutating func remove(id: UUID) {
        entries.removeAll { $0.id == id }
    }

    public mutating func trim(to limit: Int) {
        guard limit > 0 else {
            entries.removeAll()
            return
        }
        if entries.count > limit {
            entries.removeLast(entries.count - limit)
        }
    }

    public static func filter(_ entries: [DictationHistoryEntry], query: String) -> [DictationHistoryEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return entries }
        let needle = trimmed.lowercased()
        return entries.filter { entry in
            let fields: [String?] = [
                entry.finalText,
                entry.realtimeText,
                entry.batchText,
                entry.realtimeProvider?.rawValue,
                entry.batchProvider?.rawValue,
                entry.selectedSourceText,
                entry.strategyLabel,
                entry.insertionStatus,
                entry.llmTrace?.cleanedText,
                entry.llmTrace?.model,
                entry.llmTrace?.failureReason,
                entry.decisionTrace?.mergeResultText,
                entry.decisionTrace?.statusSummary
            ]
            if fields.compactMap({ $0 }).contains(where: { $0.lowercased().contains(needle) }) {
                return true
            }
            let terms = (entry.decisionTrace?.hotwordCandidates ?? []) + (entry.decisionTrace?.keptHotwords ?? [])
            return terms.contains { $0.lowercased().contains(needle) }
        }
    }
}

public protocol HistoryStoreProviding: Sendable {
    func loadHistory() throws -> [DictationHistoryEntry]
    @discardableResult
    func appendHistory(_ entry: DictationHistoryEntry, audioData: Data?) throws -> [DictationHistoryEntry]
    @discardableResult
    func replaceHistoryEntry(_ entry: DictationHistoryEntry) throws -> [DictationHistoryEntry]
    @discardableResult
    func updateHistoryDecision(
        entryID: UUID,
        candidates: [String],
        kept: [String],
        statusSummary: String
    ) throws -> [DictationHistoryEntry]
    @discardableResult
    func removeHistory(id: UUID) throws -> [DictationHistoryEntry]
    func clearHistory() throws
    func loadHistoryAudio(fileName: String) throws -> Data
    func audioFileURL(fileName: String) -> URL?
    var recordingsDirectoryURL: URL? { get }
}

public extension HistoryStoreProviding {
    @discardableResult
    func appendHistory(_ entry: DictationHistoryEntry) throws -> [DictationHistoryEntry] {
        try appendHistory(entry, audioData: nil)
    }
}
