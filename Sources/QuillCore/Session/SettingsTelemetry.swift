import Foundation

public enum SettingsTab: String, CaseIterable, Sendable, Identifiable {
    case overview
    case general
    case shortcuts
    case engine
    case vocabulary
    case triggers
    case history
    case about

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .overview: "概览"
        case .general: "通用"
        case .shortcuts: "快捷键"
        case .engine: "双擎"
        case .vocabulary: "热词"
        case .triggers: "触发词"
        case .history: "历史"
        case .about: "关于"
        }
    }

    public var symbolName: String {
        switch self {
        case .overview: "square.grid.2x2.fill"
        case .general: "gearshape"
        case .shortcuts: "command"
        case .engine: "waveform.path.ecg"
        case .vocabulary: "character.book.closed"
        case .triggers: "terminal"
        case .history: "clock.arrow.circlepath"
        case .about: "info.circle"
        }
    }
}

public struct SettingsTelemetrySummary: Sendable, Equatable {
    public let primarySamples: [Int]
    public let secondarySamples: [Int]
    public let latestPrimaryMs: Int?
    public let peakPrimaryMs: Int?
    public let latestSecondaryMs: Int?
    public let peakSecondaryMs: Int?
    public let latestBatchMs: Int?
    public let latestLLMMs: Int?
    public let latestFirstTextMs: Int?
    public let latestReused: Bool

    public static let empty = SettingsTelemetrySummary(metrics: [])

    public init(metrics: [RealtimeLatencyMetrics]) {
        let primary = metrics.map(\.finishMs)
        let secondary = metrics.compactMap { $0.llmMs ?? $0.batchMs }
        let latest = metrics.last
        self.primarySamples = primary
        self.secondarySamples = secondary
        self.latestPrimaryMs = latest?.finishMs
        self.peakPrimaryMs = primary.max()
        self.latestSecondaryMs = latest.flatMap { $0.llmMs ?? $0.batchMs }
        self.peakSecondaryMs = secondary.max()
        self.latestBatchMs = latest?.batchMs
        self.latestLLMMs = latest?.llmMs
        self.latestFirstTextMs = latest?.firstTextMs
        self.latestReused = latest?.reusedConnection ?? false
    }

    public static func gatewayHost(from rawURL: String) -> String {
        guard let components = URLComponents(string: rawURL),
              let host = components.host, !host.isEmpty else {
            return rawURL
        }
        return host
    }

    public static func filterHotwords(_ terms: [String], query: String) -> [String] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return terms }
        let needle = trimmed.lowercased()
        return terms.filter { $0.lowercased().contains(needle) }
    }
}
