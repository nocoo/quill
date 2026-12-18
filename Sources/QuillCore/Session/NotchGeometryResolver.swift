import Foundation

public enum NotchGeometryResolver {
    public static let panelWidth = 520.0
    public static let panelHeight = 168.0
    public static let shadowPaddingX = 24.0
    public static let shadowPaddingBottom = 28.0
    public static let defaultTopShoulderRadius = 10.0
    public static let nonNotchTopMargin = 6.0

    public static func quartzToAppKit(quartzRect: RectValue, primaryScreenHeight: Double) -> RectValue {
        let appKitY = primaryScreenHeight - quartzRect.y - quartzRect.height
        return RectValue(x: quartzRect.x, y: appKitY, width: quartzRect.width, height: quartzRect.height)
    }

    public static func selectTargetScreen(
        screens: [ScreenDescriptor],
        displayMode: IslandDisplayMode,
        focusedWindowQuartzBounds: RectValue?,
        mouseLocation: (x: Double, y: Double)?
    ) -> ScreenDescriptor? {
        guard let primary = screens.first else { return nil }
        if displayMode == .primaryScreen {
            return primary
        }
        if let quartzBounds = focusedWindowQuartzBounds {
            let appKitWindow = quartzToAppKit(quartzRect: quartzBounds, primaryScreenHeight: primary.frame.height)
            let best = screens.max { lhs, rhs in
                lhs.frame.intersectionArea(with: appKitWindow) < rhs.frame.intersectionArea(with: appKitWindow)
            }
            if let best, best.frame.intersectionArea(with: appKitWindow) > 0 {
                return best
            }
        }
        if let mouse = mouseLocation,
           let underMouse = screens.first(where: { $0.frame.contains(x: mouse.x, y: mouse.y) }) {
            return underMouse
        }
        return primary
    }

    public static func resolveGeometry(for screen: ScreenDescriptor) -> IslandVisualGeometry {
        let isNotched = screen.safeAreaTop > 0
            && screen.auxiliaryTopLeft != nil
            && screen.auxiliaryTopRight != nil

        if isNotched, let left = screen.auxiliaryTopLeft, let right = screen.auxiliaryTopRight {
            let notchWidth = max(120.0, right.minX - left.maxX)
            let notchHeight = max(24.0, screen.safeAreaTop)
            let centerX = (left.maxX + right.minX) * 0.5
            let topEdgeY = screen.frame.maxY
            let panelFrame = RectValue(
                x: centerX - panelWidth * 0.5,
                y: topEdgeY - panelHeight,
                width: panelWidth,
                height: panelHeight
            )
            return IslandVisualGeometry(
                displayID: screen.displayID,
                isNotched: true,
                notchWidth: notchWidth,
                notchHeight: notchHeight,
                panelFrame: panelFrame,
                topEdgeY: topEdgeY,
                topShoulderRadius: defaultTopShoulderRadius
            )
        }

        let topEdgeY = screen.visibleFrame.maxY - nonNotchTopMargin
        let panelFrame = RectValue(
            x: screen.frame.midX - panelWidth * 0.5,
            y: topEdgeY - panelHeight,
            width: panelWidth,
            height: panelHeight
        )
        return IslandVisualGeometry(
            displayID: screen.displayID,
            isNotched: false,
            notchWidth: 160.0,
            notchHeight: 30.0,
            panelFrame: panelFrame,
            topEdgeY: topEdgeY,
            topShoulderRadius: 0
        )
    }
}
