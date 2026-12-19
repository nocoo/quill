import AppKit
import QuillCore
import SwiftUI

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let onClose: () -> Void

    init(
        vm: SettingsViewModel,
        onShortcutChanged: @escaping (ShortcutSpec, ShortcutSpec) -> Void,
        onConfigChanged: @escaping () -> Void,
        onPrewarmTapped: @escaping () -> Void,
        onRevealApp: @escaping () -> Void,
        onOpenAccessibilitySettings: @escaping () -> Void,
        onRunDemo: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.onClose = onClose
        let rootView = SettingsRootView(
            vm: vm,
            onShortcutChanged: onShortcutChanged,
            onConfigChanged: onConfigChanged,
            onPrewarmTapped: onPrewarmTapped,
            onRevealApp: onRevealApp,
            onOpenAccessibilitySettings: onOpenAccessibilitySettings,
            onRunDemo: onRunDemo
        )
        let host = NSHostingController(rootView: rootView)
        window = NSWindow(contentViewController: host)
        window.title = "Quill 偏好设置"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.center()
        super.init()
        window.delegate = self
    }

    func show() {
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        window.contentViewController = nil
        NSApp.setActivationPolicy(.accessory)
        onClose()
    }
}
