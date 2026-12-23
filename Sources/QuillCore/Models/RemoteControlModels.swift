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
        displayName: "小米蓝牙语音遥控器 2 Pro"
    )
}

public enum RemoteRecordingLimit {
    // RC003 firmware cuts voice streaming around ~60s; reserve 2s so Quill finishes cleanly first.
    public static let safeLimitSeconds = 58
    public static let warningThresholdSeconds = 10
    public static let criticalThresholdSeconds = 5
    public static let hardwareCutoffDetectMinSeconds: TimeInterval = 45.0
    public static let hardwareCutoffGraceMilliseconds = 250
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

public enum RemoteAudioLinkState: String, Sendable, Equatable {
    case disabled
    case standby
    case bluetoothOff
    case unauthorized
    case searching
    case connecting
    case ready
    case streaming
    case failed

    public var title: String {
        switch self {
        case .disabled: "未启用"
        case .standby: "待机中"
        case .bluetoothOff: "蓝牙已关闭"
        case .unauthorized: "未授予蓝牙权限"
        case .searching: "正在搜索遥控器…"
        case .connecting: "正在连接语音通道…"
        case .ready: "BLE 麦克风已就绪"
        case .streaming: "正在接收遥控器语音"
        case .failed: "语音通道连接失败"
        }
    }
}

public struct RemoteConnectionStatus: Sendable, Equatable {
    public let isDeviceConnected: Bool
    public let matchedServiceCount: Int
    public let voiceMappingApplied: Bool
    public let inputMonitoringGranted: Bool
    public let isCapturingAllButtons: Bool
    public let lastCapturedEvent: RemoteButtonEvent?
    public let audioLinkState: RemoteAudioLinkState
    public let audioDeviceName: String?
    public let batteryPercent: Int?

    public var isAudioReady: Bool {
        audioLinkState == .ready || audioLinkState == .streaming
    }

    public init(
        isDeviceConnected: Bool = false,
        matchedServiceCount: Int = 0,
        voiceMappingApplied: Bool = false,
        inputMonitoringGranted: Bool = false,
        isCapturingAllButtons: Bool = false,
        lastCapturedEvent: RemoteButtonEvent? = nil,
        audioLinkState: RemoteAudioLinkState = .disabled,
        audioDeviceName: String? = nil,
        batteryPercent: Int? = nil
    ) {
        self.isDeviceConnected = isDeviceConnected
        self.matchedServiceCount = matchedServiceCount
        self.voiceMappingApplied = voiceMappingApplied
        self.inputMonitoringGranted = inputMonitoringGranted
        self.isCapturingAllButtons = isCapturingAllButtons
        self.lastCapturedEvent = lastCapturedEvent
        self.audioLinkState = audioLinkState
        self.audioDeviceName = audioDeviceName
        self.batteryPercent = batteryPercent
    }

    public static let disconnected = RemoteConnectionStatus()

    public func summaryText(enabled: Bool, mappingLabel: String?) -> String {
        guard enabled else {
            return "已停用 · 遥控器按键保持系统默认行为"
        }
        guard isDeviceConnected else {
            return "未检测到遥控器（小米 2 Pro）· 蓝牙连接后自动映射右上角语音键"
        }
        if voiceMappingApplied, let mappingLabel {
            return "已连接 · 语音键已映射为 \(mappingLabel) · 录音中按确认键可结束"
        }
        return "已连接 · 等待完成语音键映射"
    }

    public func audioSummaryText(enabled: Bool) -> String {
        guard enabled else {
            return "仅适配小米蓝牙语音遥控器 2 Pro · 直连 BLE 16kHz 麦克风，无需虚拟声卡"
        }
        let batterySuffix = batteryPercent.map { " · 电量 \($0)%" } ?? ""
        switch audioLinkState {
        case .ready:
            return "小米遥控器 2 Pro · 16kHz BLE 就绪 · 单次约 60 秒\(batterySuffix)"
        case .streaming:
            return "小米遥控器 2 Pro · 正在采集语音（单次约 60 秒）\(batterySuffix)"
        case .unauthorized:
            return "请在「系统设置 → 隐私与安全性 → 蓝牙」允许 Quill"
        case .bluetoothOff:
            return "请先开启 Mac 蓝牙以连接遥控器麦克风"
        case .searching, .connecting:
            return "\(audioLinkState.title)（可按一下遥控器按键唤醒）"
        case .failed:
            return "蓝牙语音初始化失败，可点击重新连接"
        case .standby:
            return "蓝牙语音待机中，按遥控器语音键或点击重新连接"
        case .disabled:
            return "等待启动蓝牙语音通道"
        }
    }
}
