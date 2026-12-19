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
        let shoulder = max(0, min(topRadius, rect.width * 0.22, rect.height * 0.42))
        let bottom = max(0, min(bottomRadius, (rect.width - shoulder * 2) * 0.48, rect.height * 0.72))

        var path = Path()
        if shoulder > 0.05 {
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addCurve(
                to: CGPoint(x: rect.minX + shoulder, y: rect.minY + shoulder),
                control1: CGPoint(x: rect.minX + shoulder * 0.62, y: rect.minY),
                control2: CGPoint(x: rect.minX + shoulder, y: rect.minY + shoulder * 0.36)
            )
            path.addLine(to: CGPoint(x: rect.minX + shoulder, y: rect.maxY - bottom))
            path.addCurve(
                to: CGPoint(x: rect.minX + shoulder + bottom, y: rect.maxY),
                control1: CGPoint(x: rect.minX + shoulder, y: rect.maxY - bottom * 0.36),
                control2: CGPoint(x: rect.minX + shoulder + bottom * 0.36, y: rect.maxY)
            )
            path.addLine(to: CGPoint(x: rect.maxX - shoulder - bottom, y: rect.maxY))
            path.addCurve(
                to: CGPoint(x: rect.maxX - shoulder, y: rect.maxY - bottom),
                control1: CGPoint(x: rect.maxX - shoulder - bottom * 0.36, y: rect.maxY),
                control2: CGPoint(x: rect.maxX - shoulder, y: rect.maxY - bottom * 0.36)
            )
            path.addLine(to: CGPoint(x: rect.maxX - shoulder, y: rect.minY + shoulder))
            path.addCurve(
                to: CGPoint(x: rect.maxX, y: rect.minY),
                control1: CGPoint(x: rect.maxX - shoulder, y: rect.minY + shoulder * 0.36),
                control2: CGPoint(x: rect.maxX - shoulder * 0.62, y: rect.minY)
            )
            path.closeSubpath()
        } else {
            let corner = min(bottom, rect.height * 0.5)
            path.addRoundedRect(
                in: rect,
                cornerRadii: RectangleCornerRadii(
                    topLeading: corner,
                    bottomLeading: corner,
                    bottomTrailing: corner,
                    topTrailing: corner
                ),
                style: .continuous
            )
        }
        return path
    }
}
