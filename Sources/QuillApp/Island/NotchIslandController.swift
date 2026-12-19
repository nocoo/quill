import AppKit
import QuillCore
import SwiftUI

@MainActor
final class NotchIslandController {
    private let vm: IslandViewModel
    private let onStopTapped: () -> Void
    private let onCopyTapped: () -> Void
    private var panel: NotchIslandPanel?
    private var hostingView: PassThroughHostingView<NotchIslandView>?
    private var observers: [NSObjectProtocol] = []
    private var modeProvider: () -> IslandDisplayMode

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

    func presentIfNeeded() {
        let geometry = vm.geometry ?? NSScreenGeometryAdapter.resolveCurrentGeometry(mode: modeProvider())
        vm.geometry = geometry
        let frame = geometry.map {
            NSRect(x: $0.panelFrame.x, y: $0.panelFrame.y, width: $0.panelFrame.width, height: $0.panelFrame.height)
        } ?? NSRect(
            x: 400,
            y: 700,
            width: NotchGeometryResolver.panelWidth,
            height: NotchGeometryResolver.panelHeight
        )

        if let panel {
            panel.setFrameOrigin(frame.origin)
            updateMousePassthrough()
            panel.orderFrontRegardless()
            return
        }

        // Mount initially in collapsed notch state, lay out, show, then trigger expansion on the next tick
        // so the island visibly blooms out of the physical notch instead of popping in.
        let targetPhase = vm.phase
        let mountGen = vm.mountGeneration
        vm.phase = .hidden

        let newPanel = NotchIslandPanel(contentRect: frame)
        let host = PassThroughHostingView(
            rootView: NotchIslandView(vm: vm, onStopTapped: onStopTapped, onCopyTapped: onCopyTapped)
        )
        host.frame = NSRect(origin: .zero, size: frame.size)
        newPanel.contentView = host
        host.layoutSubtreeIfNeeded()

        panel = newPanel
        hostingView = host
        installObservers()
        newPanel.orderFrontRegardless()

        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.vm.mountGeneration == mountGen else { return }
                self.vm.phase = targetPhase
                self.updateMousePassthrough()
            }
        }
    }

    func updateMousePassthrough() {
        guard let panel, let hostingView else { return }
        let isCopyInteractive: Bool
        if case .feedback = vm.phase, vm.pendingCopyText != nil {
            isCopyInteractive = true
        } else {
            isCopyInteractive = false
        }
        let isStopInteractive = vm.isLatched && (vm.phase == .listeningCompact || vm.phase == .listeningExpanded)
        let isSkipRefiningInteractive = vm.phase == .refining && !vm.preview.combined.isEmpty
        let interactive = isStopInteractive || isCopyInteractive || isSkipRefiningInteractive
        panel.ignoresMouseEvents = !interactive
        if interactive {
            let notchW = vm.geometry?.notchWidth ?? 186
            let notchH = vm.geometry?.notchHeight ?? 36
            let hitW: Double
            let hitH: Double
            if isCopyInteractive {
                hitW = 468
                hitH = notchH + Double(NotchIslandView.feedbackCopyTrayHeight)
            } else if vm.phase == .listeningExpanded || isSkipRefiningInteractive {
                hitW = min(520, max(420, notchW + 260))
                hitH = notchH + Double(NotchIslandView.expandedMaxTrayHeight)
            } else {
                hitW = notchW + 152
                hitH = notchH
            }
            let x = (NotchGeometryResolver.panelWidth - hitW) * 0.5
            let y = NotchGeometryResolver.panelHeight - hitH
            hostingView.activeHitRect = CGRect(x: x, y: y, width: hitW, height: hitH)
        } else {
            hostingView.activeHitRect = .zero
        }
    }

    func scheduleCollapse(after delaySeconds: Double = 0.20) {
        panel?.ignoresMouseEvents = true
        hostingView?.activeHitRect = .zero
        let generation = vm.mountGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + delaySeconds) { [weak self] in
            MainActor.assumeIsolated {
                guard let self,
                      self.vm.mountGeneration == generation,
                      self.vm.phase == .committed else {
                    return
                }
                if self.vm.didCompletePulse {
                    self.vm.didCompletePulse = false
                    self.vm.phase = .hidden
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
                        MainActor.assumeIsolated {
                            self?.teardownIfCurrent(generation: generation)
                        }
                    }
                } else {
                    self.teardownIfCurrent(generation: generation)
                }
            }
        }
    }

    func scheduleToastDismiss(toastGeneration: UInt64, after delaySeconds: Double? = nil) {
        let effectiveDelay = delaySeconds ?? (vm.pendingCopyText != nil ? 8.0 : 2.6)
        DispatchQueue.main.asyncAfter(deadline: .now() + effectiveDelay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.vm.finalizeToastIfCurrent(toastGeneration: toastGeneration) else { return }
                let mountGen = self.vm.mountGeneration
                self.panel?.ignoresMouseEvents = true
                self.hostingView?.activeHitRect = .zero
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
                    MainActor.assumeIsolated {
                        self?.teardownIfCurrent(generation: mountGen)
                    }
                }
            }
        }
    }

    private func teardownIfCurrent(generation: UInt64) {
        guard vm.finalizeTeardownIfCurrent(generation: generation) else { return }
        removeObservers()
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel?.close()
        hostingView = nil
        panel = nil
    }

    private func installObservers() {
        removeObservers()
        let screenObs = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.repositionForCurrentScreen() }
        }
        let spaceObs = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.repositionForCurrentScreen() }
        }
        observers = [screenObs, spaceObs]
    }

    private func removeObservers() {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        observers.removeAll()
    }

    private func repositionForCurrentScreen() {
        guard let panel, let geometry = NSScreenGeometryAdapter.resolveCurrentGeometry(mode: modeProvider()) else {
            return
        }
        vm.geometry = geometry
        panel.setFrameOrigin(NSPoint(x: geometry.panelFrame.x, y: geometry.panelFrame.y))
        updateMousePassthrough()
    }
}
