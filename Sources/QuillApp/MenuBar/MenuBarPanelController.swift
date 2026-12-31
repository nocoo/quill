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
            let breath = 0.28 + 0.34 * pow(0.5 + 0.5 * sin(ProcessInfo.processInfo.systemUptime * 3.2), 1.6)
            targetLevel = breath
            targetMid = breath * 0.80
            targetOuter = breath * 0.52
        } else if spectrum.isAudioAlive && !island.noAudioWarning {
            let bands = spectrum.bands
            let bandVal: (Int) -> Double = { idx in
                guard bands.indices.contains(idx) else { return 0 }
                let raw = min(1, max(0, Double(bands[idx])))
                return max(0, raw - 0.08) / 0.92
            }
            let levelGated = max(0, min(1, Double(spectrum.level)) - 0.08) / 0.92
            let outerRaw = (bandVal(0) + bandVal(5) + bandVal(6)) * 0.30 + levelGated * 0.16
            let midRaw = (bandVal(1) + bandVal(4)) * 0.48 + levelGated * 0.25
            let centerRaw = (bandVal(2) + bandVal(3)) * 0.55 + levelGated * 0.35
            targetLevel = min(1, pow(max(0, centerRaw), 0.78) * 1.15)
            targetMid = min(1, pow(max(0, midRaw), 0.78) * 1.12)
            targetOuter = min(1, pow(max(0, outerRaw), 0.80) * 1.08)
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
    private static let columnCenters: [CGFloat] = [2.4, 5.7, 9.0, 12.3, 15.6]
    private static let idleLayers = [1, 1, 2, 1, 1]
    private static let idleImage = render(active: false, layerCounts: idleLayers)
    private static let activeStaticImage = render(active: true, layerCounts: [1, 2, 3, 2, 1])
    private static var activeCache: [Int: NSImage] = [:]

    static func image(active: Bool = false) -> NSImage {
        active ? activeStaticImage : idleImage
    }

    static func quantizedBucket(center: Double, mid: Double, outer: Double) -> Int {
        let centerLayers = quantizedLayerCount(value: center, minHeight: 5.0, maxHeight: 17.2)
        let midLayers = quantizedLayerCount(value: mid, minHeight: 4.0, maxHeight: 14.4)
        let outerLayers = quantizedLayerCount(value: outer, minHeight: 3.0, maxHeight: 10.4)
        return ((centerLayers - 1) * 3 + (midLayers - 1)) * 3 + (outerLayers - 1)
    }

    static func cachedActiveImage(bucket: Int) -> NSImage {
        if let existing = activeCache[bucket] {
            return existing
        }
        let outerLayers = (bucket % 3) + 1
        let midLayers = ((bucket / 3) % 3) + 1
        let centerLayers = (bucket / 9) + 1
        let built = render(
            active: true,
            layerCounts: [outerLayers, midLayers, centerLayers, midLayers, outerLayers]
        )
        activeCache[bucket] = built
        return built
    }

    private static func quantizedLayerCount(value: Double, minHeight: Double, maxHeight: Double) -> Int {
        let extent = minHeight + (maxHeight - minHeight) * min(1.0, max(0.0, value))
        return max(1, min(3, Int(round((extent / 17.2) * 3.0))))
    }

    private static func render(active: Bool, layerCounts: [Int]) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            let midY: CGFloat = 9.0
            if active {
                NSColor.black.withAlphaComponent(0.34).setFill()
                NSBezierPath(
                    roundedRect: NSRect(x: 1.0, y: midY - 0.45, width: 16.0, height: 0.9),
                    xRadius: 0.45,
                    yRadius: 0.45
                ).fill()
            }
            NSColor.black.setFill()
            let tickWidth: CGFloat = 2.3
            let tickHeight: CGFloat = 1.65
            let centerGap: CGFloat = 0.85
            let stepY: CGFloat = 2.55
            for (index, layers) in layerCounts.enumerated() where columnCenters.indices.contains(index) {
                let centerX = columnCenters[index]
                for layer in 0..<max(1, min(3, layers)) {
                    let offset = centerGap + CGFloat(layer) * stepY
                    let upper = NSRect(
                        x: centerX - tickWidth * 0.5,
                        y: midY + offset,
                        width: tickWidth,
                        height: tickHeight
                    )
                    let lower = NSRect(
                        x: centerX - tickWidth * 0.5,
                        y: midY - offset - tickHeight,
                        width: tickWidth,
                        height: tickHeight
                    )
                    NSBezierPath(roundedRect: upper, xRadius: tickHeight * 0.5, yRadius: tickHeight * 0.5).fill()
                    NSBezierPath(roundedRect: lower, xRadius: tickHeight * 0.5, yRadius: tickHeight * 0.5).fill()
                }
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
