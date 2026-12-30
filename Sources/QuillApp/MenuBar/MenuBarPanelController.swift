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
    private var smoothedLevel: Double = 0
    private var smoothedMid: Double = 0
    private var smoothedOuter: Double = 0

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
            smoothedLevel = 0
            smoothedMid = 0
            smoothedOuter = 0
            lastWaveKey = active ? -2 : -1
            item.button?.image = StatusWave.image(active: active)
            return
        }
        guard waveTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(120), leeway: .milliseconds(25))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let bucket = self.nextSmoothedWaveBucket()
            guard bucket != self.lastWaveKey else { return }
            self.lastWaveKey = bucket
            self.item.button?.image = StatusWave.cachedActiveImage(bucket: bucket)
        }
        waveTimer = timer
        timer.resume()
    }

    private func nextSmoothedWaveBucket() -> Int {
        let spectrum = island.spectrum
        let isRefining = island.phase == .refining
        let targetLevel: Double
        let targetMid: Double
        let targetOuter: Double
        if isRefining {
            let breath = 0.34 + 0.14 * sin(ProcessInfo.processInfo.systemUptime * 2.4)
            targetLevel = breath
            targetMid = breath * 0.82
            targetOuter = breath * 0.55
        } else if spectrum.isAudioAlive && !island.noAudioWarning {
            let bands = spectrum.bands
            let bandVal: (Int) -> Double = { idx in
                bands.indices.contains(idx) ? min(1, max(0, Double(bands[idx]))) : 0
            }
            let outerRaw = (bandVal(0) + bandVal(1) + bandVal(5) + bandVal(6)) * 0.25
            let midRaw = (bandVal(2) + bandVal(4)) * 0.5
            let centerRaw = max(Double(spectrum.level), bandVal(3))
            targetLevel = pow(min(1, max(0, centerRaw)), 0.72)
            targetMid = pow(min(1, max(0, max(midRaw, centerRaw * 0.75))), 0.75)
            targetOuter = pow(min(1, max(0, max(outerRaw, centerRaw * 0.45))), 0.78)
        } else {
            targetLevel = 0
            targetMid = 0
            targetOuter = 0
        }
        smoothedLevel = smoothStep(smoothedLevel, toward: targetLevel)
        smoothedMid = smoothStep(smoothedMid, toward: targetMid)
        smoothedOuter = smoothStep(smoothedOuter, toward: targetOuter)
        return StatusWave.quantizedBucket(center: smoothedLevel, mid: smoothedMid, outer: smoothedOuter)
    }

    private func smoothStep(_ current: Double, toward target: Double) -> Double {
        let alpha = target > current ? 0.46 : 0.26
        return current + (target - current) * alpha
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
    private static let idleImage = render(active: false, center: 0, mid: 0, outer: 0)
    private static let activeStaticImage = render(active: true, center: 0.65, mid: 0.50, outer: 0.35)
    private static var activeCache: [Int: NSImage] = [:]

    static func image(active: Bool = false) -> NSImage {
        active ? activeStaticImage : idleImage
    }

    static func quantizedBucket(center: Double, mid: Double, outer: Double) -> Int {
        let centerIdx = min(9, max(0, Int(round(center * 9.0))))
        let midIdx = min(5, max(0, Int(round(mid * 5.0))))
        let outerIdx = min(3, max(0, Int(round(outer * 3.0))))
        return (centerIdx * 6 + midIdx) * 4 + outerIdx
    }

    static func cachedActiveImage(bucket: Int) -> NSImage {
        if let existing = activeCache[bucket] {
            return existing
        }
        let outerLevel = Double(bucket % 4) / 3.0
        let midLevel = Double((bucket / 4) % 6) / 5.0
        let centerLevel = Double(bucket / 24) / 9.0
        let built = render(active: true, center: centerLevel, mid: midLevel, outer: outerLevel)
        activeCache[bucket] = built
        return built
    }

    private static func render(active: Bool, center: Double, mid: Double, outer: Double) -> NSImage {
        let heights: [CGFloat] = if active {
            [
                3.0 + CGFloat(outer) * 7.0,
                4.2 + CGFloat(mid) * 10.6,
                5.4 + CGFloat(center) * 12.2,
                4.2 + CGFloat(mid) * 10.6,
                3.0 + CGFloat(outer) * 7.0
            ]
        } else {
            [4.5, 8.5, 13.0, 8.5, 4.5]
        }
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            if active {
                NSColor.black.withAlphaComponent(0.35).setFill()
                NSBezierPath(roundedRect: NSRect(x: 0.8, y: 8.5, width: 16.4, height: 1.0), xRadius: 0.5, yRadius: 0.5)
                    .fill()
            }
            NSColor.black.setFill()
            let barWidth: CGFloat = active ? 2.2 : 2.0
            for (index, rawHeight) in heights.enumerated() {
                let extent = min(17.6, max(2.6, rawHeight))
                let xCenter = 2.0 + CGFloat(index) * 3.5
                let rect = NSRect(
                    x: xCenter - barWidth * 0.5,
                    y: 9.0 - extent * 0.5,
                    width: barWidth,
                    height: extent
                )
                NSBezierPath(roundedRect: rect, xRadius: barWidth * 0.5, yRadius: barWidth * 0.5).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
