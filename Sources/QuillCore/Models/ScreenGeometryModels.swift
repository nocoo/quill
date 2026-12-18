import Foundation

public struct RectValue: Sendable, Equatable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var minX: Double { x }
    public var minY: Double { y }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var midX: Double { x + width * 0.5 }
    public var midY: Double { y + height * 0.5 }

    public func contains(x px: Double, y py: Double) -> Bool {
        px >= minX && px <= maxX && py >= minY && py <= maxY
    }

    public func intersectionArea(with other: RectValue) -> Double {
        let overlapW = min(maxX, other.maxX) - max(minX, other.minX)
        let overlapH = min(maxY, other.maxY) - max(minY, other.minY)
        guard overlapW > 0, overlapH > 0 else { return 0 }
        return overlapW * overlapH
    }
}

public struct ScreenDescriptor: Sendable, Equatable {
    public let displayID: UInt32
    public let frame: RectValue
    public let visibleFrame: RectValue
    public let safeAreaTop: Double
    public let auxiliaryTopLeft: RectValue?
    public let auxiliaryTopRight: RectValue?
    public let backingScaleFactor: Double

    public init(
        displayID: UInt32,
        frame: RectValue,
        visibleFrame: RectValue,
        safeAreaTop: Double = 0,
        auxiliaryTopLeft: RectValue? = nil,
        auxiliaryTopRight: RectValue? = nil,
        backingScaleFactor: Double = 2.0
    ) {
        self.displayID = displayID
        self.frame = frame
        self.visibleFrame = visibleFrame
        self.safeAreaTop = safeAreaTop
        self.auxiliaryTopLeft = auxiliaryTopLeft
        self.auxiliaryTopRight = auxiliaryTopRight
        self.backingScaleFactor = backingScaleFactor
    }
}

public struct IslandVisualGeometry: Sendable, Equatable {
    public let displayID: UInt32
    public let isNotched: Bool
    public let notchWidth: Double
    public let notchHeight: Double
    public let panelFrame: RectValue
    public let topEdgeY: Double
    public let topShoulderRadius: Double

    public init(
        displayID: UInt32,
        isNotched: Bool,
        notchWidth: Double,
        notchHeight: Double,
        panelFrame: RectValue,
        topEdgeY: Double,
        topShoulderRadius: Double
    ) {
        self.displayID = displayID
        self.isNotched = isNotched
        self.notchWidth = notchWidth
        self.notchHeight = notchHeight
        self.panelFrame = panelFrame
        self.topEdgeY = topEdgeY
        self.topShoulderRadius = topShoulderRadius
    }
}
