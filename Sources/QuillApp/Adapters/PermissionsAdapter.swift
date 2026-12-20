import AppKit
import ApplicationServices
import AVFoundation
import Foundation
import QuillCore

@MainActor
final class PermissionsAdapter {
    private var lastHotkeyBackend: HotkeyBackendStatus = .unavailable

    func updateHotkeyBackend(_ status: HotkeyBackendStatus) {
        lastHotkeyBackend = status
    }

    func snapshot() -> PermissionsSnapshot {
        let micStatus: MicAuthorization = switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .authorized
        case .denied: .denied
        case .restricted: .restricted
        default: .notDetermined
        }
        let promptKey = "AXTrustedCheckOptionPrompt" as CFString
        let trusted = AXIsProcessTrustedWithOptions([promptKey: false] as CFDictionary)
        // WindowServer can cache a negative CGPreflightPostEventAccess() per process until restart;
        // a live default CGEventTap proves Accessibility/PostEvent permission is already active.
        let postEventAccess = CGPreflightPostEventAccess() || (trusted && lastHotkeyBackend != .unavailable)
        return PermissionsSnapshot(
            microphone: micStatus,
            accessibilityTrusted: trusted,
            postEventAccess: postEventAccess,
            hotkeyBackend: lastHotkeyBackend,
            attribution: .appGUI
        )
    }

    func requestMicrophoneAccess(completion: @escaping @MainActor @Sendable (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            Task { @MainActor in
                completion(granted)
            }
        }
    }

    func promptAccessibilityTrust() {
        let promptKey = "AXTrustedCheckOptionPrompt" as CFString
        let options = [promptKey: true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        if !trusted {
            openPrivacyPane(.openAccessibilitySettings)
        }
    }

    func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    func openPrivacyPane(_ action: PermissionAction) {
        let urlString: String
        switch action {
        case .openMicrophoneSettings:
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        case .openAccessibilitySettings:
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        default:
            return
        }
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }
}
