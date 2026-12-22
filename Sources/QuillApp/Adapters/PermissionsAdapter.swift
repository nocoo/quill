import AppKit
import ApplicationServices
import AVFoundation
import Foundation
import QuillCore

@MainActor
final class PermissionsAdapter {
    private var lastHotkeyBackend: HotkeyBackendStatus = .unavailable
    private var sawUntrustedAccessibility = false
    private var didPromptRestartForAccessibility = false

    func updateHotkeyBackend(_ status: HotkeyBackendStatus) {
        lastHotkeyBackend = status
    }

    func consumeRestartPromptIfNeeded(for snapshot: PermissionsSnapshot) -> Bool {
        if !snapshot.accessibilityTrusted {
            sawUntrustedAccessibility = true
            return false
        }
        guard snapshot.needsRestartForInsertion, sawUntrustedAccessibility, !didPromptRestartForAccessibility else {
            return false
        }
        didPromptRestartForAccessibility = true
        return true
    }

    func promptRestartForAccessibility(onRelaunch: () -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "已获得辅助功能权限，建议重启 Quill"
        alert.informativeText = "macOS 可能会在当前进程中缓存旧的键盘事件权限，导致听写结果暂时无法自动上屏。重启 Quill 后即可立即生效。"
        alert.addButton(withTitle: "立即重启")
        alert.addButton(withTitle: "稍后")
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn {
            onRelaunch()
        }
    }

    @discardableResult
    func scheduleRelaunchAndTerminate() -> Bool {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 0.35 && /usr/bin/open -n \"$1\"", "_", Bundle.main.bundlePath]
        task.standardInput = nil
        task.standardOutput = nil
        task.standardError = nil
        do {
            try task.run()
            NSApp.terminate(nil)
            return true
        } catch {
            return false
        }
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
        // allow insertion attempts via a live default CGEventTap while surfacing a restart recommendation.
        let rawPostEvent = CGPreflightPostEventAccess()
        let postEventAccess = rawPostEvent || (trusted && lastHotkeyBackend != .unavailable)
        let needsRestartForInsertion = trusted && !rawPostEvent
        return PermissionsSnapshot(
            microphone: micStatus,
            accessibilityTrusted: trusted,
            postEventAccess: postEventAccess,
            hotkeyBackend: lastHotkeyBackend,
            attribution: .appGUI,
            needsRestartForInsertion: needsRestartForInsertion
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
