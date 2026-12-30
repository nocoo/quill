import Foundation

public enum MicrophoneMode: String, Codable, Sendable, Equatable, CaseIterable {
    case autoBuiltIn
    case systemDefault
    case specific

    public var title: String {
        switch self {
        case .autoBuiltIn: "自动优先内建"
        case .systemDefault: "系统默认"
        case .specific: "指定设备"
        }
    }
}

public enum AudioDeviceTransportKind: String, Sendable, Equatable {
    case builtIn
    case wired
    case bluetooth
    case virtual
    case other
}

public struct AudioInputDeviceInfo: Sendable, Equatable, Identifiable {
    public static let xiaomiRemoteBLEUID = "ai.hexly.quill.remote.ble.xiaomi"

    public let uid: String
    public let name: String
    public let isBuiltIn: Bool
    public let isDefault: Bool
    public let transport: AudioDeviceTransportKind
    public let isAlive: Bool
    public let isHoggedByOther: Bool

    public var id: String { uid }
    public var isBluetooth: Bool { transport == .bluetooth }
    public var isRemoteBLE: Bool { uid == Self.xiaomiRemoteBLEUID }

    public static func xiaomiRemoteBLE(
        name: String = "小米遥控器 2 Pro",
        isAlive: Bool
    ) -> AudioInputDeviceInfo {
        AudioInputDeviceInfo(
            uid: xiaomiRemoteBLEUID,
            name: name,
            isBuiltIn: false,
            isDefault: false,
            transport: .bluetooth,
            isAlive: isAlive,
            isHoggedByOther: false
        )
    }

    public init(
        uid: String,
        name: String,
        isBuiltIn: Bool,
        isDefault: Bool,
        transport: AudioDeviceTransportKind? = nil,
        isAlive: Bool = true,
        isHoggedByOther: Bool = false
    ) {
        self.uid = uid
        self.name = name
        self.isBuiltIn = isBuiltIn
        self.isDefault = isDefault
        self.transport = transport ?? (isBuiltIn ? .builtIn : .other)
        self.isAlive = isAlive
        self.isHoggedByOther = isHoggedByOther
    }
}

public struct ResolvedMicrophone: Sendable, Equatable {
    public let device: AudioInputDeviceInfo?
    public let didFallback: Bool

    public init(device: AudioInputDeviceInfo?, didFallback: Bool) {
        self.device = device
        self.didFallback = didFallback
    }
}

public enum MicrophoneSelectionResolver {
    public static func resolve(
        mode: MicrophoneMode,
        selectedUID: String?,
        devices: [AudioInputDeviceInfo]
    ) -> ResolvedMicrophone {
        let ordered = orderedCandidates(mode: mode, selectedUID: selectedUID, devices: devices)
        return ResolvedMicrophone(device: ordered.candidates.first, didFallback: ordered.primaryMissed)
    }

    public static func orderedCandidates(
        mode: MicrophoneMode,
        selectedUID: String?,
        devices: [AudioInputDeviceInfo]
    ) -> (candidates: [AudioInputDeviceInfo], primaryMissed: Bool) {
        let alive = devices.filter(\.isAlive)
        guard !alive.isEmpty else {
            let trimmed = selectedUID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return ([], mode == .specific && !trimmed.isEmpty)
        }
        let ranked = alive.sorted { priorityRank(for: $0) < priorityRank(for: $1) }
        switch mode {
        case .autoBuiltIn:
            return (ranked, false)
        case .systemDefault:
            let preferred = alive.first { $0.isDefault && !$0.isHoggedByOther }
                ?? alive.first(where: \.isDefault)
            return (prepend(preferred, to: ranked), false)
        case .specific:
            let trimmed = selectedUID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !trimmed.isEmpty else {
                return (ranked, false)
            }
            if let match = alive.first(where: { $0.uid == trimmed }) {
                return (prepend(match, to: ranked), false)
            }
            return (ranked, true)
        }
    }

    private static func prepend(
        _ first: AudioInputDeviceInfo?,
        to list: [AudioInputDeviceInfo]
    ) -> [AudioInputDeviceInfo] {
        guard let first else { return list }
        return [first] + list.filter { $0.uid != first.uid }
    }

    // Prefer built-in mic, then non-hogged wired/other hardware over Bluetooth HFP and virtual drivers.
    // On Mac mini/Studio (no built-in mic) this avoids hijacking Bluetooth headsets or BlackHole.
    private static func priorityRank(for device: AudioInputDeviceInfo) -> Int {
        let hogPenalty = device.isHoggedByOther ? 10 : 0
        let defaultBonus = device.isDefault ? 0 : 1
        let base: Int = switch device.transport {
        case .builtIn: 0
        case .wired: 2
        case .other: 4
        case .bluetooth: 6
        case .virtual: 8
        }
        return hogPenalty + base + defaultBonus
    }
}

public enum MicrophoneQuickOption: Hashable, Sendable, Equatable {
    case autoBuiltIn
    case systemDefault
    case specific(uid: String)
}

public struct MicrophoneQuickMenuItem: Sendable, Equatable {
    public let option: MicrophoneQuickOption
    public let title: String

    public init(option: MicrophoneQuickOption, title: String) {
        self.option = option
        self.title = title
    }
}

public enum MicrophoneQuickMenuBuilder {
    public static func currentSelection(
        mode: MicrophoneMode,
        selectedUID: String?,
        devices: [AudioInputDeviceInfo]
    ) -> MicrophoneQuickOption {
        switch mode {
        case .autoBuiltIn:
            return .autoBuiltIn
        case .systemDefault:
            return .systemDefault
        case .specific:
            let trimmed = selectedUID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmed.isEmpty {
                return .specific(uid: trimmed)
            }
            if let fallbackUID = MicrophoneSelectionResolver.resolve(
                mode: .autoBuiltIn,
                selectedUID: nil,
                devices: devices
            ).device?.uid {
                return .specific(uid: fallbackUID)
            }
            return .autoBuiltIn
        }
    }

    public static func buildItems(
        mode: MicrophoneMode,
        selectedUID: String?,
        devices: [AudioInputDeviceInfo]
    ) -> [MicrophoneQuickMenuItem] {
        var items: [MicrophoneQuickMenuItem] = [
            MicrophoneQuickMenuItem(option: .autoBuiltIn, title: "自动优先内建"),
            MicrophoneQuickMenuItem(option: .systemDefault, title: "跟随系统默认")
        ]
        var seenUIDs = Set<String>()
        for device in devices where seenUIDs.insert(device.uid).inserted {
            var tags: [String] = []
            if device.isRemoteBLE {
                tags.append(device.isAlive ? "BLE" : "未连接")
            } else {
                if device.isBuiltIn { tags.append("内建") }
                if device.isDefault { tags.append("默认") }
            }
            let suffix = tags.isEmpty ? "" : " · \(tags.joined(separator: "/"))"
            items.append(MicrophoneQuickMenuItem(
                option: .specific(uid: device.uid),
                title: "\(device.name)\(suffix)"
            ))
        }
        if mode == .specific,
           let saved = selectedUID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !saved.isEmpty,
           !seenUIDs.contains(saved) {
            items.insert(
                MicrophoneQuickMenuItem(
                    option: .specific(uid: saved),
                    title: "未连接 · \(saved.prefix(16))"
                ),
                at: 2
            )
        }
        return items
    }
}
