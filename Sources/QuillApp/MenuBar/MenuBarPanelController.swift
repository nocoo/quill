import AppKit
import SwiftUI

@MainActor
final class MenuBarPanelController {
    private static let popoverWidth: CGFloat = 352
    private var panel: NSPanel?
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?
    private weak var anchorButton: NSStatusBarButton?
    private let onDismiss: () -> Void

    var isShown: Bool {
        panel?.isVisible == true
    }

    init(onDismiss: @escaping () -> Void) {
        self.onDismiss = onDismiss
    }

    func toggle(anchor button: NSStatusBarButton, content: () -> some View) {
        if isShown {
            dismiss()
            return
        }
        show(anchor: button, content: content())
    }

    func show<Content: View>(anchor button: NSStatusBarButton, content: Content) {
        anchorButton = button
        let host = NSHostingController(rootView: content)
        let targetPanel = makeOrReusePanel()
        targetPanel.contentViewController = host
        let fitting = host.sizeThatFits(in: NSSize(width: Self.popoverWidth, height: 900))
        let size = NSSize(
            width: Self.popoverWidth,
            height: max(360, ceil(fitting.height))
        )
        let origin = Self.panelOrigin(for: button, panelSize: size)
        targetPanel.setFrame(NSRect(origin: origin, size: size), display: true)
        targetPanel.orderFrontRegardless()
        installMonitors()
    }

    func dismiss() {
        removeMonitors()
        if let panel {
            panel.orderOut(nil)
            panel.contentViewController = nil
        }
        anchorButton = nil
        onDismiss()
    }

    private func makeOrReusePanel() -> NSPanel {
        if let panel { return panel }
        let created = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.popoverWidth, height: 480),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        created.level = .statusBar
        created.collectionBehavior = [.transient, .moveToActiveSpace, .ignoresCycle]
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = true
        created.isReleasedWhenClosed = false
        panel = created
        return created
    }

    private func installMonitors() {
        removeMonitors()
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isShown else { return }
                let mouseLoc = NSEvent.mouseLocation
                if let buttonFrame = self.anchorButtonScreenFrame(), buttonFrame.contains(mouseLoc) {
                    return
                }
                if let panelFrame = self.panel?.frame, panelFrame.contains(mouseLoc) {
                    return
                }
                self.dismiss()
            }
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {
                self?.dismiss()
                return nil
            }
            return event
        }
    }

    private func removeMonitors() {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
    }

    private func anchorButtonScreenFrame() -> NSRect? {
        guard let button = anchorButton, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    private static func panelOrigin(for button: NSStatusBarButton, panelSize: NSSize) -> NSPoint {
        guard let buttonWindow = button.window else { return .zero }
        let buttonFrame = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = buttonWindow.screen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1_440, height: 900)
        let idealX = buttonFrame.maxX - panelSize.width
        let clampedX = max(visible.minX + 8, min(idealX, visible.maxX - panelSize.width - 8))
        let clampedY = max(visible.minY + 8, buttonFrame.minY - panelSize.height - 8)
        return NSPoint(x: round(clampedX), y: round(clampedY))
    }
}
