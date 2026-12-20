import Foundation

public struct RemoteHardwareProfile: Sendable, Equatable {
    public let vendorID: Int
    public let productID: Int
    public let voiceKeySourceUsage: UInt64
    public let displayName: String

    public init(
        vendorID: Int,
        productID: Int,
        voiceKeySourceUsage: UInt64,
        displayName: String
    ) {
        self.vendorID = vendorID
        self.productID = productID
        self.voiceKeySourceUsage = voiceKeySourceUsage
        self.displayName = displayName
    }

    public static let xiaomiRC003 = RemoteHardwareProfile(
        vendorID: 0x2717,
        productID: 0x32B8,
        voiceKeySourceUsage: RemoteHIDUsage.keyboardF5,
        displayName: "小米蓝牙语音遥控器"
    )
}

public enum RemoteHIDUsage {
    public static let keyboardF5: UInt64 = 0x0000_0007_0000_003E
    public static let keyboardF19: UInt64 = 0x0000_0007_0000_006E
    public static let appleFn: UInt64 = 0x0000_00FF_0000_0003
    public static let leftControl: UInt64 = 0x0000_0007_0000_00E0
    public static let leftShift: UInt64 = 0x0000_0007_0000_00E1
    public static let leftOption: UInt64 = 0x0000_0007_0000_00E2
    public static let leftCommand: UInt64 = 0x0000_0007_0000_00E3
    public static let rightControl: UInt64 = 0x0000_0007_0000_00E4
    public static let rightShift: UInt64 = 0x0000_0007_0000_00E5
    public static let rightOption: UInt64 = 0x0000_0007_0000_00E6
    public static let rightCommand: UInt64 = 0x0000_0007_0000_00E7
    public static let directTriggerKeyCode = 80 // kVK_F19

    private static let modifierUsageByKeyCode: [Int: UInt64] = [
        63: appleFn,
        59: leftControl,
        56: leftShift,
        58: leftOption,
        55: leftCommand,
        62: rightControl,
        60: rightShift,
        61: rightOption,
        54: rightCommand
    ]

    public static func modifierUsage(forKeyCode keyCode: Int) -> UInt64? {
        modifierUsageByKeyCode[keyCode]
    }
}

public enum RemoteVoiceKeyTarget: String, Codable, Sendable, Equatable, CaseIterable {
    case followPrimary
    case fn
    case rightOption
    case rightCommand
    case directTrigger

    public var title: String {
        switch self {
        case .followPrimary: "跟随听写快捷键"
        case .fn: "Fn / 地球键"
        case .rightOption: "Right ⌥"
        case .rightCommand: "Right ⌘"
        case .directTrigger: "仅触发 Quill（F19）"
        }
    }
}

public struct ResolvedRemoteVoiceMapping: Sendable, Equatable {
    public let sourceUsage: UInt64
    public let destinationUsage: UInt64
    public let directTriggerKeyCode: Int?
    public let displayLabel: String

    public init(
        sourceUsage: UInt64,
        destinationUsage: UInt64,
        directTriggerKeyCode: Int?,
        displayLabel: String
    ) {
        self.sourceUsage = sourceUsage
        self.destinationUsage = destinationUsage
        self.directTriggerKeyCode = directTriggerKeyCode
        self.displayLabel = displayLabel
    }
}

public struct RemoteHIDKeyMappingEntry: Codable, Sendable, Equatable {
    public static let sourceKey = "HIDKeyboardModifierMappingSrc"
    public static let destinationKey = "HIDKeyboardModifierMappingDst"

    public let source: UInt64
    public let destination: UInt64

    public init(source: UInt64, destination: UInt64) {
        self.source = source
        self.destination = destination
    }
}

public enum RemoteKeyMappingPolicy {
    public static func applying(
        _ entry: RemoteHIDKeyMappingEntry,
        to existing: [RemoteHIDKeyMappingEntry]
    ) -> [RemoteHIDKeyMappingEntry] {
        existing.filter { $0.source != entry.source } + [entry]
    }

    public static func restoring(
        original: RemoteHIDKeyMappingEntry?,
        forSource source: UInt64,
        in current: [RemoteHIDKeyMappingEntry]
    ) -> [RemoteHIDKeyMappingEntry] {
        let stripped = current.filter { $0.source != source }
        if let original {
            return stripped + [original]
        }
        return stripped
    }
}

public enum RemoteControlButton: String, Codable, Sendable, Equatable, Hashable, CaseIterable, CodingKeyRepresentable {
    case voice
    case power
    case up
    case down
    case left
    case right
    case select
    case back
    case home
    case menu
    case tv
    case volumeUp
    case volumeDown

    private struct Metadata {
        let usage: UInt16
        let title: String
    }

    private static let table: [RemoteControlButton: Metadata] = [
        .voice: Metadata(usage: 0x3E, title: "语音键"),
        .power: Metadata(usage: 0x66, title: "电源键"),
        .up: Metadata(usage: 0x52, title: "方向上"),
        .down: Metadata(usage: 0x51, title: "方向下"),
        .left: Metadata(usage: 0x50, title: "方向左"),
        .right: Metadata(usage: 0x4F, title: "方向右"),
        .select: Metadata(usage: 0x28, title: "确认键"),
        .back: Metadata(usage: 0xF1, title: "返回键"),
        .home: Metadata(usage: 0x4A, title: "主页键"),
        .menu: Metadata(usage: 0x65, title: "菜单键"),
        .tv: Metadata(usage: 0x35, title: "TV 键"),
        .volumeUp: Metadata(usage: 0x80, title: "音量 +"),
        .volumeDown: Metadata(usage: 0x81, title: "音量 -")
    ]

    private static let buttonByUsage: [UInt16: RemoteControlButton] = Dictionary(
        uniqueKeysWithValues: table.map { ($0.value.usage, $0.key) }
    )

    public var hidUsage: UInt16 {
        Self.table[self]?.usage ?? 0
    }

    public var title: String {
        Self.table[self]?.title ?? rawValue
    }

    public static func from(hidUsage: UInt16) -> RemoteControlButton? {
        buttonByUsage[hidUsage]
    }
}

public enum RemoteButtonPhase: String, Sendable, Equatable {
    case down
    case up
}

public struct RemoteButtonEvent: Sendable, Equatable {
    public let button: RemoteControlButton
    public let phase: RemoteButtonPhase
    public let timestampMs: Int64

    public init(button: RemoteControlButton, phase: RemoteButtonPhase, timestampMs: Int64) {
        self.button = button
        self.phase = phase
        self.timestampMs = timestampMs
    }
}

public enum RemoteButtonAction: Codable, Sendable, Equatable {
    case none
    case dictationTrigger
    case launchApplication(bundleIdentifier: String)

    public func validate() throws {
        if case .launchApplication(let bundleID) = self {
            let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw ConfigError.invalidValue(key: "remoteButtonBindings", value: "empty_bundle_id")
            }
        }
    }
}

public struct RemoteButtonBinding: Codable, Sendable, Equatable, Identifiable {
    public let button: RemoteControlButton
    public var action: RemoteButtonAction

    public var id: RemoteControlButton { button }

    public init(button: RemoteControlButton, action: RemoteButtonAction) {
        self.button = button
        self.action = action
    }
}

public struct RemoteConnectionStatus: Sendable, Equatable {
    public let isDeviceConnected: Bool
    public let matchedServiceCount: Int
    public let voiceMappingApplied: Bool
    public let inputMonitoringGranted: Bool
    public let isCapturingAllButtons: Bool
    public let lastCapturedEvent: RemoteButtonEvent?

    public init(
        isDeviceConnected: Bool = false,
        matchedServiceCount: Int = 0,
        voiceMappingApplied: Bool = false,
        inputMonitoringGranted: Bool = false,
        isCapturingAllButtons: Bool = false,
        lastCapturedEvent: RemoteButtonEvent? = nil
    ) {
        self.isDeviceConnected = isDeviceConnected
        self.matchedServiceCount = matchedServiceCount
        self.voiceMappingApplied = voiceMappingApplied
        self.inputMonitoringGranted = inputMonitoringGranted
        self.isCapturingAllButtons = isCapturingAllButtons
        self.lastCapturedEvent = lastCapturedEvent
    }

    public static let disconnected = RemoteConnectionStatus()

    public func summaryText(enabled: Bool, mappingLabel: String?) -> String {
        guard enabled else {
            return "已停用 · 遥控器按键保持系统默认行为"
        }
        guard isDeviceConnected else {
            return "未检测到遥控器 · 蓝牙连接后自动映射右上角语音键"
        }
        if voiceMappingApplied, let mappingLabel {
            return "已连接 · 右上角语音键已映射为 \(mappingLabel)"
        }
        return "已连接 · 等待完成语音键映射"
    }
}
