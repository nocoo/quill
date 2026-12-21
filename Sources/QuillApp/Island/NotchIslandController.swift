import AppKit
import os
import QuillCore
import SwiftUI

@MainActor
struct IslandControllerActions {
    let onStopTapped: () -> Void
    let onCopyTapped: () -> Void
    let onDismissTapped: () -> Void
    let onFeedbackDismissed: () -> Void
}

@MainActor
final class NotchIslandController {
    private static let logger = Logger(subsystem: "com.nocoo.quill", category: "island")

    private let vm: IslandViewModel
    private let modeProvider: () -> IslandDisplayMode
    private let actions: IslandControllerActions
    private var panel: NotchIslandPanel?
    private weak var hostingView: PassThroughHostingView<NotchIslandView>?
    private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    private var pendingRebuild = false

    init(
        vm: IslandViewModel,
        modeProvider: @escaping () -> IslandDisplayMode,
        actions: IslandControllerActions
    ) {
        self.vm = vm
        self.modeProvider = modeProvider
        self.actions = actions
    }

    func prewarmIfNeeded() {
        installObserversIfNeeded()
        guard panel == nil else { return }
        if vm.geometry == nil {
            vm.geometry = NSScreenGeometryAdapter.resolveCurrentGeometry(mode: modeProvider())
        }
        let origin = vm.geometry.map { NSPoint(x: $0.panelFrame.x, y: $0.panelFrame.y) } ?? .zero
        mount(at: origin)
        panel?.orderOut(nil)
    }

    func presentIfNeeded() {
        installObserversIfNeeded()
        let wasHidden = panel?.isVisible != true
        if wasHidden || vm.geometry == nil {
            if let fresh = NSScreenGeometryAdapter.resolveCurrentGeometry(mode: modeProvider()) {
                vm.geometry = fresh
            } else {
                Self.logger.warning("presentIfNeeded: resolveCurrentGeometry returned nil")
            }
        }
        let targetFrame = targetPanelFrame()
        let canReuse = !pendingRebuild
            && panel.map { $0.windowNumber > 0 && $0.contentView === hostingView } == true
        if canReuse, let existing = panel {
            if existing.frame != targetFrame {
                existing.setFrame(targetFrame, display: true)
            }
        } else {
            if panel != nil {
                Self.logger.notice("rebuilding island panel (pending=\(self.pendingRebuild, privacy: .public))")
            }
            pendingRebuild = false
            teardownPanel()
            mount(at: targetFrame.origin)
        }
        bringPanelFront(targetFrame: targetFrame, wasHidden: wasHidden)
    }

    private func targetPanelFrame() -> NSRect {
        let origin = vm.geometry.map { NSPoint(x: $0.panelFrame.x, y: $0.panelFrame.y) } ?? .zero
        let size = NSSize(width: NotchGeometryResolver.panelWidth, height: NotchGeometryResolver.panelHeight)
        return NSRect(origin: origin, size: size)
    }

    private func bringPanelFront(targetFrame: NSRect, wasHidden: Bool) {
        guard let panel else { return }
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.alphaValue = 1
        updateMousePassthrough()
        // Always re-assert front ordering; cached isVisible can lie after Space/fullscreen/wake transitions.
        panel.orderFrontRegardless()
        if !panel.isOnActiveSpace {
            Self.logger.warning("island panel not on active Space (win=\(panel.windowNumber)); rebuilding once")
            teardownPanel()
            mount(at: targetFrame.origin)
            guard let rebuilt = self.panel else { return }
            rebuilt.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
            rebuilt.alphaValue = 1
            updateMousePassthrough()
            rebuilt.orderFrontRegardless()
            hostingView?.layoutSubtreeIfNeeded()
            rebuilt.displayIfNeeded()
            return
        }
        if wasHidden {
            hostingView?.layoutSubtreeIfNeeded()
            panel.displayIfNeeded()
        }
    }

    func shutdown() {
        removeObservers()
        teardownPanel()
    }

    private func teardownPanel() {
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel?.close()
        panel = nil
        hostingView = nil
    }

    private func rebuildWarmPanelIfIdle() {
        guard vm.phase == .hidden else {
            pendingRebuild = true
            Self.logger.notice("deferring island panel rebuild until idle")
            repositionForCurrentScreen(forceFront: true)
            return
        }
        pendingRebuild = false
        teardownPanel()
        guard let fresh = NSScreenGeometryAdapter.resolveCurrentGeometry(mode: modeProvider()) else {
            vm.geometry = nil
            Self.logger.warning("rebuildWarmPanelIfIdle: resolveCurrentGeometry returned nil")
            return
        }
        vm.geometry = fresh
        prewarmIfNeeded()
    }

    private func mount(at origin: NSPoint) {
        let size = NSSize(width: NotchGeometryResolver.panelWidth, height: NotchGeometryResolver.panelHeight)
        let window = NotchIslandPanel(contentRect: NSRect(origin: origin, size: size))
        let root = NotchIslandView(
            vm: vm,
            onStopTapped: actions.onStopTapped,
            onCopyTapped: actions.onCopyTapped,
            onDismissTapped: actions.onDismissTapped
        ) { [weak self] path in
            self?.hostingView?.hitPath = path
            self?.updateMousePassthrough()
        }
        let host = PassThroughHostingView(rootView: root)
        host.frame = NSRect(origin: .zero, size: size)
        panel = window
        hostingView = host
        window.contentView = host
        host.layoutSubtreeIfNeeded()
    }

    func updateMousePassthrough() {
        let shouldIgnore = vm.islandAction == nil || hostingView?.hitPath == nil
        if panel?.ignoresMouseEvents != shouldIgnore {
            panel?.ignoresMouseEvents = shouldIgnore
        }
    }

    func scheduleCollapse(after delaySeconds: Double = 0.04) {
        panel?.ignoresMouseEvents = true
        let generation = vm.mountGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + delaySeconds) { [weak self] in
            guard let self, self.vm.mountGeneration == generation, self.vm.phase == .committed else { return }
            self.vm.phase = .hidden
            self.teardownAfterAnimation()
        }
    }

    func dismissFeedbackNow() {
        vm.dismissFeedback()
        panel?.ignoresMouseEvents = true
        actions.onFeedbackDismissed()
        teardownAfterAnimation()
    }

    func scheduleToastDismiss(toastGeneration: UInt64, after delaySeconds: Double? = nil) {
        let defaultDelay = vm.isPersistentFeedback ? 10.0 : (vm.pendingCopyText != nil ? 8.0 : 2.6)
        let delay = delaySeconds ?? defaultDelay
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.vm.finalizeToastIfCurrent(toastGeneration: toastGeneration) else { return }
            self.panel?.ignoresMouseEvents = true
            self.actions.onFeedbackDismissed()
            self.teardownAfterAnimation()
        }
    }

    private func teardownAfterAnimation() {
        let generation = vm.mountGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.20) { [weak self] in
            guard let self, self.vm.finalizeTeardownIfCurrent(generation: generation) else { return }
            if self.pendingRebuild {
                self.rebuildWarmPanelIfIdle()
            } else {
                // Keep the borderless panel warm across sessions so repeated openings avoid cold NSHostingView stalls.
                self.panel?.orderOut(nil)
            }
        }
    }

    private func installObserversIfNeeded() {
        guard observers.isEmpty else { return }
        let defaultCenter = NotificationCenter.default
        let wsCenter = NSWorkspace.shared.notificationCenter
        let rebuildEvents: [(NotificationCenter, Notification.Name)] = [
            (defaultCenter, NSApplication.didChangeScreenParametersNotification),
            (wsCenter, NSWorkspace.didWakeNotification),
            (wsCenter, NSWorkspace.screensDidWakeNotification),
            (wsCenter, NSWorkspace.sessionDidBecomeActiveNotification)
        ]
        for (center, name) in rebuildEvents {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.rebuildWarmPanelIfIdle() }
            }
            observers.append((center, token))
        }
        let spaceToken = wsCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.repositionForCurrentScreen(forceFront: true) }
        }
        observers.append((wsCenter, spaceToken))
    }

    private func removeObservers() {
        for entry in observers {
            entry.center.removeObserver(entry.token)
        }
        observers.removeAll()
    }

    private func repositionForCurrentScreen(forceFront: Bool = false) {
        guard let panel, panel.isVisible || vm.phase != .hidden,
              let geometry = NSScreenGeometryAdapter.resolveCurrentGeometry(mode: modeProvider()) else {
            return
        }
        vm.geometry = geometry
        panel.setFrameOrigin(NSPoint(x: geometry.panelFrame.x, y: geometry.panelFrame.y))
        if forceFront {
            panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
            panel.orderFrontRegardless()
        }
    }
}
