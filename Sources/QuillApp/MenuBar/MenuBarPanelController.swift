import AppKit
import QuillCore
import SwiftUI

@MainActor
final class MenuBarPanelController: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let content: () -> MenuBarPopoverView?
    private let island: IslandViewModel
    private var panel: MenuPanel?
    private var globalClickMonitor: Any?
    private var localMonitor: Any?
    private var waveTimer: DispatchSourceTimer?
    private var lastWaveKey = -1

    init(island: IslandViewModel, content: @escaping () -> MenuBarPopoverView?) {
        self.island = island
        self.content = content
        super.init()
        guard let button = item.button else { return }
        button.image = StatusWave.image()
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
        item.button?.toolTip = active ? "Quill · 正在听写" : "Quill"
        guard active, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            waveTimer?.cancel()
            waveTimer = nil
            lastWaveKey = active ? -2 : -1
            item.button?.image = StatusWave.image(active: active)
            return
        }
        guard waveTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(160), leeway: .milliseconds(30))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let bucket = StatusWave.quantizedBucket(bands: self.island.spectrum.bands)
            guard bucket != self.lastWaveKey else { return }
            self.lastWaveKey = bucket
            self.item.button?.image = StatusWave.cachedActiveImage(bucket: bucket)
        }
        waveTimer = timer
        timer.resume()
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
            } else if event.window !== self.panel && event.window !== self.item.button?.window {
                self.dismiss()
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
    private static let idleImage = render(active: false, level: 0, phaseIndex: 0)
    private static let activeStaticImage = render(active: true, level: 0.5, phaseIndex: 0)
    private static var activeCache: [Int: NSImage] = [:]

    static func image(active: Bool = false) -> NSImage {
        active ? activeStaticImage : idleImage
    }

    static func quantizedBucket(bands: [Float]) -> Int {
        let peak = bands.max() ?? 0
        let level = min(7, max(0, Int(round(Double(peak) * 7.0))))
        let phaseIndex = Int(ProcessInfo.processInfo.systemUptime * 6.0) % 8
        return level * 8 + phaseIndex
    }

    static func cachedActiveImage(bucket: Int) -> NSImage {
        if let existing = activeCache[bucket] {
            return existing
        }
        let level = Double(bucket / 8) / 7.0
        let phaseIndex = bucket % 8
        let built = render(active: true, level: level, phaseIndex: phaseIndex)
        activeCache[bucket] = built
        return built
    }

    private static func render(active: Bool, level: Double, phaseIndex: Int) -> NSImage {
        let base: [CGFloat] = active ? [7, 12, 16, 12, 7] : [5, 10, 15, 10, 5]
        let phase = Double(phaseIndex) * (.pi / 4.0)
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.setFill()
            for (index, height) in base.enumerated() {
                var extent = height
                if active {
                    let pulse = sin(phase - Double(index) * 0.85) * 0.28 + 0.62
                    extent = min(17, max(3.5, 3 + max(height * pulse, 14 * level * pulse)))
                }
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
    }
}
