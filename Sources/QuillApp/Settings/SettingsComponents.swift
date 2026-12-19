import QuillCore
import SwiftUI

struct SurfaceCard<Content: View>: View {
    var padding: CGFloat = SettingsTheme.cardPadding
    var blushRight = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background {
                ZStack(alignment: .trailing) {
                    SettingsTheme.cardBg
                    if blushRight {
                        RadialGradient(
                            colors: [SettingsTheme.accentSoft.opacity(0.95), SettingsTheme.accentSoft.opacity(0)],
                            center: .trailing,
                            startRadius: 16,
                            endRadius: 260
                        )
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: SettingsTheme.cardRadius, style: .continuous))
            }
            .shadow(color: SettingsTheme.cardShadow, radius: 14, x: 0, y: 4)
    }
}

struct StatusPill: View {
    let text: String
    let color: Color
    var filled = true

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(filled ? .white : color)
                .frame(width: 6.5, height: 6.5)
            Text(text)
                .font(SettingsType.badge)
                .lineLimit(1)
        }
        .foregroundStyle(filled ? .white : color)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(Capsule().fill(filled ? color : color.opacity(0.14)))
        .fixedSize(horizontal: true, vertical: false)
    }
}

struct TagChip: View {
    let text: String
    var tint: Color = SettingsTheme.inkMuted
    var background: Color = SettingsTheme.wellBg

    var body: some View {
        Text(text)
            .font(SettingsType.badge)
            .lineLimit(1)
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule().fill(background))
            .fixedSize(horizontal: true, vertical: false)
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
                    .frame(width: 48, height: 26)
                Circle()
                    .fill(.white)
                    .frame(width: 20, height: 20)
                    .shadow(color: .black.opacity(0.14), radius: 2, x: 0, y: 1)
                    .padding(3)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(isOn ? "已开启" : "已关闭")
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
                    .font(SettingsType.control)
                Text("引擎")
                    .font(SettingsType.sectionTitle)
            }
            .foregroundStyle(SettingsTheme.inkMuted)
            .padding(.leading, 12)
            .padding(.trailing, 6)

            ForEach(options, id: \.mode) { option in
                let isSelected = option.mode == selectedMode
                Button {
                    withAnimation(SettingsTheme.spring) { onSelect(option.mode) }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: option.symbol)
                            .font(.system(size: 12.5, weight: .semibold))
                        Text(option.title)
                            .font(SettingsType.control)
                    }
                    .foregroundStyle(isSelected ? .white : SettingsTheme.ink)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9.5)
                    .background {
                        if isSelected {
                            Capsule()
                                .fill(SettingsTheme.accent)
                                .matchedGeometryEffect(id: "engine-pill", in: pillNamespace)
                        } else {
                            Capsule().fill(SettingsTheme.wellBg)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(6)
        .background(
            Capsule()
                .fill(SettingsTheme.cardBg)
                .shadow(color: SettingsTheme.cardShadow, radius: 12, x: 0, y: 4)
        )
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
                            .font(SettingsType.sectionTitle)
                            .foregroundStyle(SettingsTheme.inkMuted)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text(peakText)
                            .font(SettingsType.metaDigits)
                            .foregroundStyle(SettingsTheme.inkSubtle)
                            .lineLimit(1)
                    }
                    .frame(height: SettingsTheme.cardHeaderHeight)
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(valueText)
                            .font(SettingsType.displayNumber)
                            .foregroundStyle(SettingsTheme.ink)
                        if !unit.isEmpty {
                            Text(unit)
                                .font(SettingsType.sectionTitle)
                                .foregroundStyle(SettingsTheme.inkMuted)
                        }
                    }
                    Text(subtitle)
                        .font(SettingsType.meta)
                        .foregroundStyle(SettingsTheme.inkSubtle)
                        .lineLimit(1)
                }
                .padding([.horizontal, .top], SettingsTheme.cardPadding)
                Spacer(minLength: 8)
                SparklineChart(samples: samples, height: 52, horizontalInset: SettingsTheme.cardPadding)
                    .padding(.bottom, 10)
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
        SurfaceCard(padding: 16) {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(isOn ? SettingsTheme.accent : SettingsTheme.wellBg)
                        .frame(width: 38, height: 38)
                    Image(systemName: symbolName)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isOn ? .white : SettingsTheme.inkMuted)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(SettingsType.rowTitle)
                        .foregroundStyle(SettingsTheme.ink)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(SettingsType.meta)
                        .foregroundStyle(SettingsTheme.inkSubtle)
                        .lineLimit(1)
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
        HStack(spacing: 10) {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: symbolName)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(SettingsTheme.ink)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(SettingsTheme.cardBg))
                Circle()
                    .fill(dotColor)
                    .frame(width: 8, height: 8)
                    .overlay(Circle().stroke(SettingsTheme.wellBg, lineWidth: 1.5))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(SettingsType.badge)
                    .foregroundStyle(SettingsTheme.inkSubtle)
                    .lineLimit(1)
                Text(valueText)
                    .font(SettingsType.metaDigits)
                    .foregroundStyle(SettingsTheme.ink)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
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
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(foreground)
                .frame(width: 36, height: 36)
                .background(
                    Circle()
                        .fill(background)
                        .shadow(color: SettingsTheme.cardShadow, radius: 8, x: 0, y: 2)
                )
                .contentShape(Circle())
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
            HStack(spacing: 11) {
                Image(systemName: tab.symbolName)
                    .font(.system(size: 14.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? SettingsTheme.accent : SettingsTheme.inkMuted)
                    .frame(width: 20)
                Text(tab.title)
                    .font(SettingsType.sectionTitle)
                    .foregroundStyle(isSelected ? SettingsTheme.ink : SettingsTheme.inkMuted)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(isSelected ? SettingsTheme.activeRow : .clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
