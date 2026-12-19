import QuillCore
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
        let shoulder = max(0, min(topRadius, rect.width * 0.2, rect.height * 0.4))
        if shoulder < 0.1 {
            // Keep glass controls and the content behind them in the same custom clip on both screen types.
            let radius = min(bottomRadius, rect.height * 0.5)
            return Path(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        }
        let left = rect.minX + shoulder
        let right = rect.maxX - shoulder
        let bottom = min(bottomRadius, (right - left) / 2, rect.height - shoulder)
        let topLeft = CGPoint(x: left, y: rect.minY)
        let topRight = CGPoint(x: right, y: rect.minY)
        let bottomLeft = CGPoint(x: left, y: rect.maxY)
        let bottomRight = CGPoint(x: right, y: rect.maxY)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addArc(tangent1End: topLeft, tangent2End: bottomLeft, radius: shoulder)
        path.addArc(tangent1End: bottomLeft, tangent2End: bottomRight, radius: bottom)
        path.addArc(tangent1End: bottomRight, tangent2End: topRight, radius: bottom)
        path.addArc(tangent1End: topRight, tangent2End: CGPoint(x: rect.maxX, y: rect.minY), radius: shoulder)
        path.closeSubpath()
        return path
    }
}

enum IslandPalette {
    static let ice = Color(red: 0.46, green: 0.95, blue: 1)
    static let sky = Color(red: 0.37, green: 0.65, blue: 1)
    static let violet = Color(red: 0.79, green: 0.64, blue: 1)
    static let mint = Color(red: 0.34, green: 0.96, blue: 0.75)
    static let amber = Color(red: 1, green: 0.78, blue: 0.44)
    static let coral = Color(red: 1, green: 0.45, blue: 0.44)
    static let spectrum = LinearGradient(colors: [ice, sky, violet], startPoint: .leading, endPoint: .trailing)
}

extension FeedbackTone {
    var color: Color {
        switch self {
        case .info: IslandPalette.ice
        case .warning: IslandPalette.amber
        case .error: IslandPalette.coral
        }
    }

    var symbol: String {
        switch self {
        case .info: "info.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        }
    }

    var title: String {
        switch self {
        case .info: "提示"
        case .warning: "注意"
        case .error: "错误"
        }
    }
}

struct IslandSurface: View {
    let vm: IslandViewModel
    let outline: NotchIslandShape
    let open: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var light: LinearGradient {
        let colors: [Color]
        if case .feedback(_, let tone) = vm.phase {
            colors = [tone.color, tone.color.opacity(0.25)]
        } else if !vm.spectrum.isAudioAlive && vm.phase != .refining {
            colors = [IslandPalette.amber, IslandPalette.coral]
        } else {
            colors = [
                IslandPalette.sky.opacity(0.3),
                IslandPalette.ice,
                IslandPalette.sky.opacity(0.52),
                IslandPalette.violet,
                IslandPalette.sky.opacity(0.3)
            ]
        }
        return LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
    }

    private var intensity: Double {
        guard open else { return 0 }
        guard vm.phase == .listeningCompact || vm.phase == .listeningExpanded else { return 0.58 }
        if reduceMotion { return 0.6 }
        return 0.4 + 0.6 * min(1, max(0, Double(vm.spectrum.level)))
    }

    var body: some View {
        ZStack {
            outline.fill(.black)
                .shadow(color: .black.opacity(open ? 0.32 : 0), radius: 14, y: 8)
            if open {
                lowerLight
                    .mask {
                        VStack(spacing: 0) {
                            if outline.topRadius > 0 {
                                Color.clear.frame(height: vm.geometry?.notchHeight ?? 36)
                            }
                            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        }
                    }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var lowerLight: some View {
        ZStack {
            if !reduceTransparency && contrast == .standard {
                outline.fill(Color(red: 0.035, green: 0.065, blue: 0.12))
                outline.fill(light)
                    .opacity(0.055 + 0.10 * intensity)
            }
            outline.stroke(light, lineWidth: 1)
                .shadow(color: IslandPalette.sky.opacity(0.52), radius: 4, y: -2)
                .opacity(contrast == .increased ? 1 : intensity * 0.76)
            if !reduceMotion && (vm.phase == .refining || vm.isConnecting) {
                sweep
            }
        }
        .clipShape(outline)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.11), value: intensity)
    }

    private var sweep: some View {
        TimelineView(.animation) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            let center = 0.5 + 0.42 * sin(time * 3.8)
            let beam = LinearGradient(
                colors: [.clear, IslandPalette.ice, .white, IslandPalette.violet, .clear],
                startPoint: UnitPoint(x: center - 0.24, y: 0.5),
                endPoint: UnitPoint(x: center + 0.24, y: 0.5)
            )
            outline.stroke(beam, lineWidth: 1.6)
                .shadow(color: IslandPalette.ice.opacity(0.8), radius: 4, y: -2)
        }
    }
}
