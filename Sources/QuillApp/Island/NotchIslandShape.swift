import SwiftUI

struct NotchIslandShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set {
            topRadius = newValue.first
            bottomRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let clampedTop = max(0, min(topRadius, rect.width * 0.25, rect.height * 0.25))
        let clampedBottom = max(0, min(bottomRadius, rect.width * 0.5, rect.height * 0.5))

        var path = Path()
        if clampedTop > 0.01 {
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addQuadCurve(
                to: CGPoint(x: rect.minX + clampedTop, y: rect.minY + clampedTop),
                control: CGPoint(x: rect.minX + clampedTop, y: rect.minY)
            )
            path.addLine(to: CGPoint(x: rect.minX + clampedTop, y: rect.maxY - clampedBottom))
            path.addQuadCurve(
                to: CGPoint(x: rect.minX + clampedTop + clampedBottom, y: rect.maxY),
                control: CGPoint(x: rect.minX + clampedTop, y: rect.maxY)
            )
            path.addLine(to: CGPoint(x: rect.maxX - clampedTop - clampedBottom, y: rect.maxY))
            path.addQuadCurve(
                to: CGPoint(x: rect.maxX - clampedTop, y: rect.maxY - clampedBottom),
                control: CGPoint(x: rect.maxX - clampedTop, y: rect.maxY)
            )
            path.addLine(to: CGPoint(x: rect.maxX - clampedTop, y: rect.minY + clampedTop))
            path.addQuadCurve(
                to: CGPoint(x: rect.maxX, y: rect.minY),
                control: CGPoint(x: rect.maxX - clampedTop, y: rect.minY)
            )
            path.closeSubpath()
        } else {
            let corner = min(clampedBottom, rect.height * 0.5)
            path.addRoundedRect(
                in: rect,
                cornerRadii: RectangleCornerRadii(
                    topLeading: corner,
                    bottomLeading: corner,
                    bottomTrailing: corner,
                    topTrailing: corner
                )
            )
        }
        return path
    }
}
