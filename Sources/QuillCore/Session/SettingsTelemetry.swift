import Foundation

public enum SettingsSection: String, CaseIterable, Sendable, Identifiable {
    case workspace
    case localHardware
    case cloudIntelligence

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .workspace: "工作台"
        case .localHardware: "本机与硬件"
        case .cloudIntelligence: "远程与智能"
        }
    }

    public var tabs: [SettingsTab] {
        switch self {
        case .workspace: [.overview, .history]
        case .localHardware: [.devices, .controls, .system]
        case .cloudIntelligence: [.cloud, .vocabulary, .triggers]
        }
    }
}

public enum SettingsTab: String, CaseIterable, Sendable, Identifiable {
    case overview
    case history
    case devices
    case controls
    case system
    case cloud
    case vocabulary
    case triggers
    case about

    public static var primaryTabs: [SettingsTab] {
        SettingsSection.allCases.flatMap(\.tabs)
    }

    public var id: String { rawValue }

    public var section: SettingsSection? {
        switch self {
        case .overview, .history: .workspace
        case .devices, .controls, .system: .localHardware
        case .cloud, .vocabulary, .triggers: .cloudIntelligence
        case .about: nil
        }
    }

    public var title: String {
        switch self {
        case .overview: "概览"
        case .history: "历史记录"
        case .devices: "音频与外设"
        case .controls: "操控与灵动岛"
        case .system: "系统与权限"
        case .cloud: "云端与模型"
        case .vocabulary: "热词词典"
        case .triggers: "触发词"
        case .about: "关于"
        }
    }

    public var symbolName: String {
        switch self {
        case .overview: "square.grid.2x2.fill"
        case .history: "clock.arrow.circlepath"
        case .devices: "mic.and.signal.meter"
        case .controls: "command"
        case .system: "checkmark.shield"
        case .cloud: "cloud"
        case .vocabulary: "character.book.closed"
        case .triggers: "terminal"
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
