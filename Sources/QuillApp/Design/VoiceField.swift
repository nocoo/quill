import QuillCore
import SwiftUI

struct VoiceField: View {
    let island: IslandViewModel
    let compact: Bool
    let hovered: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    private var lift: CGFloat {
        if reduceMotion { return 0 }
        if island.phase.isListening { return min(1, CGFloat(island.spectrum.level) * 1.6) }
        return hovered ? 0.65 : 0
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            LinearGradient(
                colors: [Color(red: 0.05, green: 0.09, blue: 0.21), Color(red: 0.11, green: 0.16, blue: 0.42)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            GeometryReader { proxy in
                let width = proxy.size.width * (compact ? 0.49 : 0.66)
                let center = UnitPoint(x: compact ? 0.91 : 0.77, y: 0.54)
                RadialGradient(
                    colors: [Color.indigo.opacity(0.82), Color.blue.opacity(0.26), .clear],
                    center: center,
                    startRadius: 0,
                    endRadius: width * 0.62
                )
                WaveThreads(lift: lift)
                    .drawingGroup()
                    .frame(width: width, height: proxy.size.height)
                    .mask {
                        LinearGradient(
                            colors: [.clear, .black, .black, .black],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    }
                    .offset(x: proxy.size.width - width)
                    .animation(
                        reduceMotion ? nil : .smooth(duration: island.phase.isListening ? 0.16 : 0.52),
                        value: lift
                    )
            }
            .opacity(contrast == .increased ? 0.55 : 1)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct WaveThreads: View, Animatable {
    var lift: CGFloat

    nonisolated var animatableData: CGFloat {
        get { lift }
        set { lift = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let spectrum = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [.cyan, .mint, .cyan, .blue, .indigo, .purple, .pink]),
                startPoint: .zero,
                endPoint: CGPoint(x: size.width, y: 0)
            )
            context.blendMode = .plusLighter
            for reverse in [false, true] {
                let spine = curve(in: size, spread: 0, reverse: reverse)
                context.drawLayer { glow in
                    glow.addFilter(.blur(radius: 10))
                    glow.opacity = 0.58
                    glow.stroke(spine, with: spectrum, lineWidth: size.height * 0.16)
                }
                for strand in 0...18 {
                    let spread = CGFloat(strand) / 18
                    let line = curve(in: size, spread: spread, reverse: reverse)
                    context.opacity = 0.13 + 0.5 * pow(1 - Double(spread), 4)
                    context.stroke(line, with: spectrum, lineWidth: strand == 0 ? 1.7 : 0.7)
                }
                context.opacity = 0.85
                context.stroke(spine, with: .color(.white.opacity(0.72)), lineWidth: 0.65)
            }
        }
    }

    private func curve(in size: CGSize, spread: CGFloat, reverse: Bool) -> Path {
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            let offset: CGFloat = reverse ? -0.07 : 0
            let amplitude: CGFloat = reverse ? -0.82 : 1
            return CGPoint(x: size.width * (x + offset), y: size.height * (0.52 + y * amplitude))
        }
        let height = 0.31 + lift * 0.12
        let bend = 0.25 * spread
        var path = Path()
        path.move(to: point(0, 0.06))
        path.addCurve(
            to: point(0.35, -0.18 + bend),
            control1: point(0.21, 0.30 - bend),
            control2: point(0.21, -0.38 + bend)
        )
        path.addCurve(
            to: point(0.65 + 0.06 * spread, height - bend),
            control1: point(0.45, -0.03 + bend),
            control2: point(0.51, height + 0.12 - bend)
        )
        path.addCurve(
            to: point(1.12, -0.18 + bend),
            control1: point(0.83, height - 0.08 - bend),
            control2: point(0.83 - 0.1 * lift, -0.66 + bend)
        )
        return path
    }
}
