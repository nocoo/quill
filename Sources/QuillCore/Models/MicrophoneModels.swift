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

public struct AudioInputDeviceInfo: Sendable, Equatable, Identifiable {
    public let uid: String
    public let name: String
    public let isBuiltIn: Bool
    public let isDefault: Bool

    public var id: String { uid }

    public init(uid: String, name: String, isBuiltIn: Bool, isDefault: Bool) {
        self.uid = uid
        self.name = name
        self.isBuiltIn = isBuiltIn
        self.isDefault = isDefault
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
        let builtIn = devices.first(where: \.isBuiltIn)
        let systemDefault = devices.first(where: \.isDefault) ?? devices.first
        switch mode {
        case .autoBuiltIn:
            return ResolvedMicrophone(device: builtIn ?? systemDefault, didFallback: false)
        case .systemDefault:
            return ResolvedMicrophone(device: systemDefault ?? builtIn, didFallback: false)
        case .specific:
            let trimmed = selectedUID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmed.isEmpty, let match = devices.first(where: { $0.uid == trimmed }) {
                return ResolvedMicrophone(device: match, didFallback: false)
            }
            return ResolvedMicrophone(device: builtIn ?? systemDefault, didFallback: !trimmed.isEmpty)
        }
    }
}
