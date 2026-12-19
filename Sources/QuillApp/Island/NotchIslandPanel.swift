import AppKit
import SwiftUI

final class PassThroughHostingView<Content: View>: NSHostingView<Content> {
    var hitPath: Path?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // hitTest receives the superview's bottom-up coordinates. SwiftUI reports a top-down path.
        guard let hitPath, hitPath.contains(convert(point, from: superview)) else { return nil }
        return super.hitTest(point)
    }
}

final class NotchIslandPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        appearance = NSAppearance(named: .darkAqua)
        animationBehavior = .none
        isReleasedWhenClosed = false
        hasShadow = false
        isMovable = false
        hidesOnDeactivate = false
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        ignoresMouseEvents = true
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}
