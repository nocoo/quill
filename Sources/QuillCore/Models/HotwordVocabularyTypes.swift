import Foundation

public struct VocabularyMapping: Codable, Sendable, Equatable {
    public let wrong: String
    public let right: String

    public init(wrong: String, right: String) {
        self.wrong = wrong
        self.right = right
    }

    public var displayText: String {
        "\(wrong) → \(right)"
    }
}

public enum HotwordSource: String, Codable, Sendable, Equatable {
    case manual
    case auto
    case correction

    public var label: String {
        switch self {
        case .manual: "手动"
        case .auto: "自动"
        case .correction: "纠错"
        }
    }
}

public enum HotwordRetireReason: String, Codable, Sendable, Equatable {
    case redundant
    case generic
    case noise
    case overflow

    public var label: String {
        switch self {
        case .redundant: "冗余"
        case .generic: "泛化"
        case .noise: "噪声"
        case .overflow: "超限"
        }
    }
}

public enum HotwordHeatLevel: Int, Sendable, Equatable, Comparable, CaseIterable {
    case cold = 0
    case warm = 1
    case active = 2
    case hot = 3
    case blazing = 4

    public static func < (lhs: HotwordHeatLevel, rhs: HotwordHeatLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public static func from(hitCount: Int) -> HotwordHeatLevel {
        switch hitCount {
        case ...0: .cold
        case 1...2: .warm
        case 3...5: .active
        case 6...12: .hot
        default: .blazing
        }
    }
}

public enum HotwordSortOrder: String, CaseIterable, Sendable, Equatable, Identifiable {
    case heat
    case recent
    case newest
    case name

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .heat: "热度"
        case .recent: "最近使用"
        case .newest: "最近添加"
        case .name: "名称"
        }
    }
}

public struct HotwordEntry: Codable, Sendable, Equatable, Identifiable {
    public var term: String
    public var hitCount: Int
    public var lastUsedAt: Date?
    public var createdAt: Date
    public var source: HotwordSource
    public var isLocked: Bool

    public var id: String { term.lowercased() }
    public var heatLevel: HotwordHeatLevel { .from(hitCount: hitCount) }

    public init(
        term: String,
        hitCount: Int = 0,
        lastUsedAt: Date? = nil,
        createdAt: Date = Date(),
        source: HotwordSource = .auto,
        isLocked: Bool = false
    ) {
        self.term = term
        self.hitCount = max(0, hitCount)
        self.lastUsedAt = lastUsedAt
        self.createdAt = createdAt
        self.source = source
        self.isLocked = isLocked
    }

    public func heatScore(referenceDate: Date = Date()) -> Double {
        let base = Double(hitCount)
        guard let lastUsedAt else { return base }
        let ageDays = max(0, referenceDate.timeIntervalSince(lastUsedAt) / 86_400.0)
        let recencyBonus = max(0, 1.5 * (1.0 - min(ageDays, 14.0) / 14.0))
        return base + recencyBonus
    }
}

public struct RetiredHotwordEntry: Codable, Sendable, Equatable, Identifiable {
    public let term: String
    public let reason: HotwordRetireReason
    public let supersededBy: String?
    public let confidence: Double
    public let hitCount: Int
    public let retiredAt: Date

    public var id: String { term.lowercased() }

    public var reasonSummary: String {
        if reason == .redundant, let supersededBy, !supersededBy.isEmpty {
            return "冗余 · 被 \(supersededBy) 替代"
        }
        return reason.label
    }

    public init(
        term: String,
        reason: HotwordRetireReason,
        supersededBy: String? = nil,
        confidence: Double = 1.0,
        hitCount: Int = 0,
        retiredAt: Date = Date()
    ) {
        self.term = term
        self.reason = reason
        self.supersededBy = supersededBy
        self.confidence = confidence
        self.hitCount = max(0, hitCount)
        self.retiredAt = retiredAt
    }
}
