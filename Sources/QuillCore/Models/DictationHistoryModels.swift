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

    public init(
        model: String?,
        outcome: String,
        cleanedText: String?,
        latencyMs: Int? = nil
    ) {
        self.model = model
        self.outcome = outcome
        self.cleanedText = cleanedText
        self.latencyMs = latencyMs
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
    public let id: UUID
    public let createdAt: Date
    public let engineMode: EngineMode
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

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        engineMode: EngineMode,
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
        latencySummary: String? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.engineMode = engineMode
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
                entry.selectedSourceText,
                entry.strategyLabel,
                entry.insertionStatus,
                entry.llmTrace?.cleanedText,
                entry.llmTrace?.model,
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
    func appendHistory(_ entry: DictationHistoryEntry) throws -> [DictationHistoryEntry]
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
}
