import Foundation

public enum MicAuthorization: String, Sendable, Equatable {
    case notDetermined
    case authorized
    case denied
    case restricted
}

public enum HotkeyBackendStatus: String, Sendable, Equatable {
    case hidTap
    case sessionTapFallback
    case unavailable
}

public enum PermissionAttribution: String, Sendable, Equatable {
    case appGUI = "app-gui"
    case cliHostTerminal = "host-terminal"
}

public struct PermissionsSnapshot: Sendable, Equatable {
    public let microphone: MicAuthorization
    public let accessibilityTrusted: Bool
    public let postEventAccess: Bool
    public let hotkeyBackend: HotkeyBackendStatus
    public let attribution: PermissionAttribution
    public let needsRestartForInsertion: Bool

    public init(
        microphone: MicAuthorization,
        accessibilityTrusted: Bool,
        postEventAccess: Bool,
        hotkeyBackend: HotkeyBackendStatus,
        attribution: PermissionAttribution = .appGUI,
        needsRestartForInsertion: Bool = false
    ) {
        self.microphone = microphone
        self.accessibilityTrusted = accessibilityTrusted
        self.postEventAccess = postEventAccess
        self.hotkeyBackend = hotkeyBackend
        self.attribution = attribution
        self.needsRestartForInsertion = needsRestartForInsertion
    }

    public var canCaptureRealAudio: Bool {
        microphone == .authorized
    }

    public var canInsertAtCursor: Bool {
        accessibilityTrusted && postEventAccess
    }

    public var canInterceptGlobalHotkey: Bool {
        hotkeyBackend != .unavailable
    }

    public var isFullyReady: Bool {
        canCaptureRealAudio && canInsertAtCursor && canInterceptGlobalHotkey && !needsRestartForInsertion
    }
}

public enum PermissionAction: Sendable, Equatable {
    case none
    case requestMicrophoneAccess
    case promptAccessibilityTrust
    case openMicrophoneSettings
    case openAccessibilitySettings
}

public struct PermissionsStateMachine: Sendable {
    public private(set) var snapshot: PermissionsSnapshot

    public init(initial: PermissionsSnapshot) {
        self.snapshot = initial
    }

    public mutating func refresh(_ next: PermissionsSnapshot) {
        snapshot = next
    }

    public func actionForMicrophoneButton() -> PermissionAction {
        switch snapshot.microphone {
        case .notDetermined:
            return .requestMicrophoneAccess
        case .denied, .restricted:
            return .openMicrophoneSettings
        case .authorized:
            return .none
        }
    }

    public func actionForAccessibilityButton() -> PermissionAction {
        snapshot.accessibilityTrusted ? .none : .promptAccessibilityTrust
    }
}
