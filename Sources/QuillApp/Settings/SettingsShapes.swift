import SwiftUI

struct ScallopedSealShape: Shape {
    var lobes: Int = 12
    var amplitude: CGFloat = 0.06

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let baseRadius = min(rect.width, rect.height) * (0.5 - amplitude)
        let steps = 120
        var path = Path()
        for step in 0...steps {
            let angle = (Double(step) / Double(steps)) * 2.0 * .pi
            let wave = cos(Double(lobes) * angle)
            let radius = baseRadius + min(rect.width, rect.height) * amplitude * CGFloat(wave)
            let point = CGPoint(
                x: center.x + cos(angle) * radius,
                y: center.y + sin(angle) * radius
            )
            if step == 0 {
                path.move(to: point)
            } else {
                path.addLine(to: point)
            }
        }
        path.closeSubpath()
        return path
    }
}

private struct SealButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1.0)
            .animation(SettingsTheme.spring, value: configuration.isPressed)
    }
}

struct ScallopedSealButton: View {
    let symbolName: String
    let tooltip: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                ScallopedSealShape(lobes: 12, amplitude: 0.058)
                    .fill(
                        LinearGradient(
                            colors: [SettingsTheme.accent.opacity(0.96), SettingsTheme.accent],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .shadow(color: SettingsTheme.accent.opacity(0.24), radius: 12, x: 0, y: 6)
                Circle()
                    .fill(.white)
                    .frame(width: 46, height: 46)
                Image(systemName: symbolName)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(SettingsTheme.accent)
            }
            .frame(width: 90, height: 90)
        }
        .buttonStyle(SealButtonStyle())
        .help(tooltip)
    }
}

struct SparklineChart: View {
    let samples: [Int]
    var tint: Color = SettingsTheme.accent
    var height: CGFloat = 56
    var horizontalInset: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            let insetSize = CGSize(
                width: max(1, geo.size.width - horizontalInset * 2),
                height: geo.size.height
            )
            ZStack {
                if samples.count >= 2 {
                    let pts = normalizedPoints(in: insetSize)
                    fillPath(from: pts, in: insetSize)
                        .fill(
                            LinearGradient(
                                colors: [tint.opacity(0.18), tint.opacity(0.01)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    linePath(from: pts)
                        .stroke(tint, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                    if let last = pts.last {
                        Circle()
                            .fill(SettingsTheme.cardBg)
                            .frame(width: 8, height: 8)
                            .position(last)
                        Circle()
                            .fill(tint)
                            .frame(width: 4.5, height: 4.5)
                            .position(last)
                    }
                } else {
                    baselinePath(in: insetSize)
                        .stroke(
                            SettingsTheme.inkSubtle.opacity(0.24),
                            style: StrokeStyle(lineWidth: 1.0, lineCap: .round, dash: [3, 4])
                        )
                    if samples.count == 1 {
                        let dot = CGPoint(x: insetSize.width * 0.5, y: insetSize.height * 0.55)
                        Circle()
                            .fill(tint.opacity(0.18))
                            .frame(width: 12, height: 12)
                            .position(dot)
                        Circle()
                            .fill(tint)
                            .frame(width: 5, height: 5)
                            .position(dot)
                    }
                }
            }
            .frame(width: insetSize.width, height: insetSize.height)
            .offset(x: horizontalInset)
        }
        .frame(height: height)
    }

    private func baselinePath(in size: CGSize) -> Path {
        let midY = size.height * 0.55
        var path = Path()
        path.move(to: CGPoint(x: 0, y: midY))
        path.addLine(to: CGPoint(x: size.width, y: midY))
        return path
    }

    private func normalizedPoints(in size: CGSize) -> [CGPoint] {
        let padTop: CGFloat = 6
        let padBottom: CGFloat = 6
        let usableH = max(size.height - padTop - padBottom, 8)
        let maxVal = samples.max() ?? 1
        let minVal = samples.min() ?? 0
        let span = max(Double(maxVal - minVal), 1.0)
        let stepX = size.width / CGFloat(samples.count - 1)
        return samples.enumerated().map { index, value in
            let ratio = maxVal == minVal ? 0.5 : CGFloat(Double(value - minVal) / span)
            return CGPoint(x: CGFloat(index) * stepX, y: size.height - padBottom - ratio * usableH)
        }
    }

    private func linePath(from points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        for index in 1..<points.count {
            let prev = points[index - 1]
            let current = points[index]
            let mid = CGPoint(x: (prev.x + current.x) * 0.5, y: (prev.y + current.y) * 0.5)
            path.addQuadCurve(to: mid, control: prev)
        }
        if let last = points.last {
            path.addLine(to: last)
        }
        return path
    }

    private func fillPath(from points: [CGPoint], in size: CGSize) -> Path {
        var path = linePath(from: points)
        guard let first = points.first, let last = points.last else { return path }
        path.addLine(to: CGPoint(x: last.x, y: size.height))
        path.addLine(to: CGPoint(x: first.x, y: size.height))
        path.closeSubpath()
        return path
    }
}
