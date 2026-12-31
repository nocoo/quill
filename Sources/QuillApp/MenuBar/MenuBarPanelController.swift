import AppKit
import SwiftUI

@MainActor
final class MenuBarPanelController: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let content: () -> MenuBarPopoverView?
    private var panel: MenuPanel?
    private var globalClickMonitor: Any?
    private var localMonitor: Any?

    init(content: @escaping () -> MenuBarPopoverView?) {
        self.content = content
        super.init()
        guard let button = item.button else { return }
        button.image = StatusWave.icon
        button.toolTip = "Quill"
        button.setAccessibilityLabel("Quill")
        #if compiler(>=6.4)
        if #available(macOS 27, *) {
            item.expandedInterfaceDelegate = self
            return
        }
        #endif
        button.target = self
        button.action = #selector(toggle)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    func setRecording(_ active: Bool) {
        // Keep the status bar icon static to avoid NSSceneStatusItem WindowServer fence contention.
        item.button?.toolTip = active ? "Quill · 正在听写" : "Quill"
    }

    @objc private func toggle() {
        if panel?.isVisible == true {
            dismiss()
        } else {
            show()
        }
    }

    private func show() {
        guard let button = item.button, let window = button.window, let view = content() else { return }
        let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        let bounds = (window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? window.frame)
            .insetBy(dx: 8, dy: 8)
        let width = MenuBarPopoverView.width
        let top = min(bounds.maxY, anchor.minY - 6)
        let host = NSHostingController(rootView: view)
        let popup = panel ?? MenuPanel()
        panel = popup
        host.sizingOptions = []
        popup.contentViewController = host
        let fitting = host.sizeThatFits(in: NSSize(width: width, height: 1_000))
        let height = min(ceil(fitting.height), max(1, top - bounds.minY))
        let left = min(max(bounds.minX, anchor.midX - width / 2), bounds.maxX - width)
        popup.setFrame(NSRect(x: round(left), y: round(top - height), width: width, height: height), display: true)
        popup.makeKeyAndOrderFront(nil)
        installMonitors()
    }

    func dismiss() {
        guard panel?.contentViewController != nil else { return }
        hide()
        #if compiler(>=6.4)
        if #available(macOS 27, *) { item.expandedInterfaceSession?.cancel() }
        #endif
    }

    private func hide() {
        removeMonitors()
        panel?.orderOut(nil)
        panel?.contentViewController = nil
    }

    private func installMonitors() {
        removeMonitors()
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            self?.dismiss()
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: clicks.union(.keyDown)) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown {
                if event.keyCode == 53 {
                    self.dismiss()
                    return nil
                }
            } else {
                let isPopupMenu = (event.window?.level.rawValue ?? 0) >= NSWindow.Level.popUpMenu.rawValue
                if !isPopupMenu && event.window !== self.panel && event.window !== self.item.button?.window {
                    self.dismiss()
                }
            }
            return event
        }
    }

    private func removeMonitors() {
        if let globalClickMonitor { NSEvent.removeMonitor(globalClickMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalClickMonitor = nil
        localMonitor = nil
    }
}

#if compiler(>=6.4)
@available(macOS 27, *)
extension MenuBarPanelController: @MainActor NSStatusItemExpandedInterfaceDelegate {
    func statusItem(_ statusItem: NSStatusItem, didBegin session: NSStatusItemExpandedInterfaceSession) {
        show()
    }

    func statusItemDidEndExpandedInterfaceSession(_ statusItem: NSStatusItem, animated: Bool) {
        hide()
    }
}
#endif

private final class MenuPanel: NSPanel {
    init() {
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .statusBar
        collectionBehavior = [.transient, .moveToActiveSpace, .ignoresCycle, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        animationBehavior = .none
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
private enum StatusWave {
    static let icon: NSImage = {
        let base: [CGFloat] = [5, 10, 15, 10, 5]
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.setFill()
            for (index, extent) in base.enumerated() {
                let center = 1.6 + CGFloat(index) * 3.7
                let path = NSBezierPath()
                let tip = NSPoint(x: center, y: 9 + extent / 2)
                path.move(to: tip)
                path.curve(
                    to: NSPoint(x: center, y: 9 - extent / 2),
                    controlPoint1: NSPoint(x: center + 1.8, y: 9 + extent / 5),
                    controlPoint2: NSPoint(x: center + 1.8, y: 9 - extent / 5)
                )
                path.curve(
                    to: tip,
                    controlPoint1: NSPoint(x: center - 1.8, y: 9 - extent / 5),
                    controlPoint2: NSPoint(x: center - 1.8, y: 9 + extent / 5)
                )
                path.fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }()
}
