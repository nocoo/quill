import QuillCore
import SwiftUI

struct SurfaceCard<Content: View>: View {
    var padding: CGFloat = 16
    var blushRight = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                ZStack(alignment: .trailing) {
                    SettingsTheme.cardBg
                    if blushRight {
                        RadialGradient(
                            colors: [SettingsTheme.accentSoft.opacity(0.95), SettingsTheme.accentSoft.opacity(0)],
                            center: .trailing,
                            startRadius: 12,
                            endRadius: 230
                        )
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: SettingsTheme.cardRadius, style: .continuous))
            }
            .overlay(
                RoundedRectangle(cornerRadius: SettingsTheme.cardRadius, style: .continuous)
                    .strokeBorder(SettingsTheme.darkHairline, lineWidth: 0.75)
            )
            .shadow(color: SettingsTheme.cardShadow, radius: 12, x: 0, y: 4)
    }
}

struct StatusPill: View {
    let text: String
    let color: Color
    var filled = true

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(filled ? .white : color)
                .frame(width: 6, height: 6)
            Text(text)
                .font(.system(size: 11.5, weight: .semibold))
        }
        .foregroundStyle(filled ? .white : color)
        .padding(.horizontal, 9)
        .padding(.vertical, 3.5)
        .background(Capsule().fill(filled ? color : color.opacity(0.14)))
    }
}

struct TagChip: View {
    let text: String
    var tint: Color = SettingsTheme.inkMuted
    var background: Color = SettingsTheme.wellBg

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(background))
    }
}

struct WarmToggle: View {
    let label: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button {
            withAnimation(SettingsTheme.spring) { action() }
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule()
                    .fill(isOn ? SettingsTheme.accent : SettingsTheme.toggleOff)
                    .frame(width: 44, height: 24)
                Circle()
                    .fill(.white)
                    .frame(width: 18, height: 18)
                    .shadow(color: .black.opacity(0.16), radius: 2, x: 0, y: 1)
                    .padding(3)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(isOn ? "已开启" : "已关闭")
    }
}

struct ScallopedSealShape: Shape {
    var lobes: Int = 12
    var amplitude: CGFloat = 0.065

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
                ScallopedSealShape(lobes: 12, amplitude: 0.06)
                    .fill(
                        LinearGradient(
                            colors: [SettingsTheme.accent.opacity(0.95), SettingsTheme.accent],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .shadow(color: SettingsTheme.accent.opacity(0.28), radius: 10, x: 0, y: 5)
                Circle()
                    .fill(.white)
                    .frame(width: 42, height: 42)
                Image(systemName: symbolName)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(SettingsTheme.accent)
            }
            .frame(width: 82, height: 82)
        }
        .buttonStyle(SealButtonStyle())
        .help(tooltip)
    }
}

struct SparklineChart: View {
    let samples: [Int]
    var tint: Color = SettingsTheme.accent

    var body: some View {
        GeometryReader { geo in
            let pts = normalizedPoints(in: geo.size)
            ZStack {
                fillPath(from: pts, in: geo.size)
                    .fill(
                        LinearGradient(
                            colors: [tint.opacity(0.24), tint.opacity(0.02)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                linePath(from: pts)
                    .stroke(tint, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
            }
        }
        .frame(height: 52)
    }

    private func normalizedPoints(in size: CGSize) -> [CGPoint] {
        let baseY = size.height - 4
        guard samples.count >= 2 else {
            return [CGPoint(x: 0, y: baseY), CGPoint(x: size.width, y: baseY)]
        }
        let maxVal = max(samples.max() ?? 1, 1)
        let minVal = min(samples.min() ?? 0, 0)
        let span = max(Double(maxVal - minVal), 1.0)
        let stepX = size.width / CGFloat(samples.count - 1)
        let usableH = max(size.height - 10, 8)
        return samples.enumerated().map { index, value in
            let ratio = CGFloat(Double(value - minVal) / span)
            return CGPoint(x: CGFloat(index) * stepX, y: baseY - ratio * usableH)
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

struct EngineSegmentedBar: View {
    let selectedMode: EngineMode
    let onSelect: (EngineMode) -> Void
    @Namespace private var pillNamespace

    private struct EngineOption {
        let mode: EngineMode
        let title: String
        let symbol: String
    }

    private let options: [EngineOption] = [
        EngineOption(mode: .demo, title: "演示", symbol: "sparkles"),
        EngineOption(mode: .rtOnly, title: "实时 RT", symbol: "waveform"),
        EngineOption(mode: .batchOnly, title: "批处理", symbol: "doc.text"),
        EngineOption(mode: .hybrid, title: "双擎", symbol: "bolt.horizontal.fill")
    ]

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 12, weight: .semibold))
                Text("引擎")
                    .font(.system(size: 12.5, weight: .semibold))
            }
            .foregroundStyle(SettingsTheme.inkMuted)
            .padding(.leading, 10)
            .padding(.trailing, 4)

            ForEach(options, id: \.mode) { option in
                let isSelected = option.mode == selectedMode
                Button {
                    withAnimation(SettingsTheme.spring) { onSelect(option.mode) }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: option.symbol)
                            .font(.system(size: 11.5, weight: .semibold))
                        Text(option.title)
                            .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                    }
                    .foregroundStyle(isSelected ? .white : SettingsTheme.ink)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background {
                        if isSelected {
                            Capsule()
                                .fill(SettingsTheme.accent)
                                .matchedGeometryEffect(id: "engine-pill", in: pillNamespace)
                        } else {
                            Capsule().fill(SettingsTheme.wellBg.opacity(0.65))
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(5)
        .background(
            Capsule()
                .fill(SettingsTheme.cardBg)
                .shadow(color: SettingsTheme.cardShadow, radius: 10, x: 0, y: 3)
        )
        .overlay(Capsule().strokeBorder(SettingsTheme.darkHairline, lineWidth: 0.75))
    }
}

struct MetricTile: View {
    let symbolName: String
    let title: String
    let valueText: String
    let unit: String
    let subtitle: String
    let peakText: String
    let samples: [Int]

    var body: some View {
        SurfaceCard(padding: 0) {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label(title, systemImage: symbolName)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(SettingsTheme.inkMuted)
                        Spacer()
                        Text(peakText)
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(SettingsTheme.inkSubtle)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(valueText)
                            .font(.system(size: 28, weight: .bold).monospacedDigit())
                            .foregroundStyle(SettingsTheme.ink)
                        if !unit.isEmpty {
                            Text(unit)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(SettingsTheme.inkMuted)
                        }
                    }
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(SettingsTheme.inkSubtle)
                }
                .padding([.horizontal, .top], 16)
                .padding(.bottom, 2)
                SparklineChart(samples: samples)
                    .padding(.top, 4)
            }
            .clipShape(RoundedRectangle(cornerRadius: SettingsTheme.cardRadius, style: .continuous))
        }
    }
}

struct QuickToggleTile: View {
    let symbolName: String
    let title: String
    let subtitle: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        SurfaceCard(padding: 14) {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(isOn ? SettingsTheme.accent : SettingsTheme.wellBg)
                        .frame(width: 34, height: 34)
                    Image(systemName: symbolName)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(isOn ? .white : SettingsTheme.inkMuted)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(SettingsTheme.ink)
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(SettingsTheme.inkSubtle)
                }
                Spacer(minLength: 8)
                WarmToggle(label: title, isOn: isOn, action: action)
            }
        }
    }
}

struct MiniStatusTile: View {
    let symbolName: String
    let label: String
    let valueText: String
    let dotColor: Color

    var body: some View {
        HStack(spacing: 8) {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: symbolName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(SettingsTheme.ink)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(SettingsTheme.cardBg))
                Circle()
                    .fill(dotColor)
                    .frame(width: 7, height: 7)
                    .overlay(Circle().stroke(SettingsTheme.wellBg, lineWidth: 1.5))
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(SettingsTheme.inkSubtle)
                Text(valueText)
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(SettingsTheme.ink)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: SettingsTheme.innerRadius, style: .continuous)
                .fill(SettingsTheme.wellBg)
        )
    }
}

struct CircleActionButton: View {
    let symbolName: String
    let tooltip: String
    var background: Color = SettingsTheme.cardBg
    var foreground: Color = SettingsTheme.ink
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbolName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(foreground)
                .frame(width: 32, height: 32)
                .background(
                    Circle()
                        .fill(background)
                        .shadow(color: SettingsTheme.cardShadow, radius: 6, x: 0, y: 2)
                )
        }
        .buttonStyle(.plain)
        .help(tooltip)
    }
}

struct SidebarNavItem: View {
    let tab: SettingsTab
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button {
            withAnimation(SettingsTheme.spring) { action() }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: tab.symbolName)
                    .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? SettingsTheme.ink : SettingsTheme.inkMuted)
                    .frame(width: 18)
                Text(tab.title)
                    .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? SettingsTheme.ink : SettingsTheme.inkMuted)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8.5)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected ? SettingsTheme.activeRow : .clear)
            )
            .overlay(alignment: .leading) {
                if isSelected {
                    Capsule()
                        .fill(SettingsTheme.accent)
                        .frame(width: 3.5, height: 18)
                        .offset(x: -6)
                }
            }
        }
        .buttonStyle(.plain)
    }
}
