import AppKit
import QuillCore
import SwiftUI

@MainActor
final class NotchIslandController {
    private let vm: IslandViewModel
    private let modeProvider: () -> IslandDisplayMode
    private let onStopTapped: () -> Void
    private let onCopyTapped: () -> Void
    private var panel: NotchIslandPanel?
    private weak var hostingView: PassThroughHostingView<NotchIslandView>?
    private var screenObserver: NSObjectProtocol?
    private var spaceObserver: NSObjectProtocol?

    init(
        vm: IslandViewModel,
        modeProvider: @escaping () -> IslandDisplayMode,
        onStopTapped: @escaping () -> Void,
        onCopyTapped: @escaping () -> Void
    ) {
        self.vm = vm
        self.modeProvider = modeProvider
        self.onStopTapped = onStopTapped
        self.onCopyTapped = onCopyTapped
    }

    func prewarmIfNeeded() {
        guard panel == nil else { return }
        if vm.geometry == nil {
            vm.geometry = NSScreenGeometryAdapter.resolveCurrentGeometry(mode: modeProvider())
        }
        let origin = vm.geometry.map { NSPoint(x: $0.panelFrame.x, y: $0.panelFrame.y) } ?? .zero
        mount(at: origin)
        panel?.orderOut(nil)
    }

    func presentIfNeeded() {
        if vm.geometry == nil {
            vm.geometry = NSScreenGeometryAdapter.resolveCurrentGeometry(mode: modeProvider())
        }
        let origin = vm.geometry.map { NSPoint(x: $0.panelFrame.x, y: $0.panelFrame.y) } ?? .zero
        if let panel {
            if panel.frame.origin != origin {
                panel.setFrameOrigin(origin)
            }
        } else {
            mount(at: origin)
        }
        updateMousePassthrough()
        if panel?.isVisible != true {
            panel?.orderFrontRegardless()
        }
    }

    func shutdown() {
        removeObservers()
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel?.close()
        panel = nil
    }

    private func mount(at origin: NSPoint) {
        let size = NSSize(width: NotchGeometryResolver.panelWidth, height: NotchGeometryResolver.panelHeight)
        let window = NotchIslandPanel(contentRect: NSRect(origin: origin, size: size))
        let root = NotchIslandView(vm: vm, onStopTapped: onStopTapped, onCopyTapped: onCopyTapped) { [weak self] path in
            self?.hostingView?.hitPath = path
            self?.updateMousePassthrough()
        }
        let host = PassThroughHostingView(rootView: root)
        host.frame = NSRect(origin: .zero, size: size)
        panel = window
        hostingView = host
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        installObservers()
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

    func scheduleToastDismiss(toastGeneration: UInt64, after delaySeconds: Double? = nil) {
        let delay = delaySeconds ?? (vm.pendingCopyText != nil ? 8.0 : 2.6)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.vm.finalizeToastIfCurrent(toastGeneration: toastGeneration) else { return }
            self.panel?.ignoresMouseEvents = true
            self.teardownAfterAnimation()
        }
    }

    private func teardownAfterAnimation() {
        let generation = vm.mountGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.20) { [weak self] in
            guard let self, self.vm.finalizeTeardownIfCurrent(generation: generation) else { return }
            // Keep the borderless panel warm across sessions so repeated openings avoid cold NSHostingView stalls.
            self.panel?.orderOut(nil)
        }
    }

    private func installObservers() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.repositionForCurrentScreen() }
        }
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.repositionForCurrentScreen() }
        }
    }

    private func removeObservers() {
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        if let spaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver)
            self.spaceObserver = nil
        }
    }

    private func repositionForCurrentScreen() {
        guard let panel, panel.isVisible,
              let geometry = NSScreenGeometryAdapter.resolveCurrentGeometry(mode: modeProvider()) else {
            return
        }
        vm.geometry = geometry
        panel.setFrameOrigin(NSPoint(x: geometry.panelFrame.x, y: geometry.panelFrame.y))
    }
}
