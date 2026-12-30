import QuillCore
import SwiftUI

private struct IslandSpindle: Shape {
    func path(in rect: CGRect) -> Path {
        let top = CGPoint(x: rect.midX, y: rect.minY)
        let bottom = CGPoint(x: rect.midX, y: rect.maxY)
        var path = Path()
        path.move(to: top)
        path.addQuadCurve(to: bottom, control: CGPoint(x: rect.maxX + rect.width / 2, y: rect.midY))
        path.addQuadCurve(to: top, control: CGPoint(x: rect.minX - rect.width / 2, y: rect.midY))
        path.closeSubpath()
        return path
    }
}

struct IslandSpectrum: View {
    let vm: IslandViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let rest: [CGFloat] = [5, 8, 12, 15, 12, 8, 5]

    private var alive: Bool { vm.phase == .refining || (vm.spectrum.isAudioAlive && !vm.noAudioWarning) }
    private var alertTint: Color {
        !vm.spectrum.isAudioAlive && vm.phase != .refining ? IslandPalette.criticalRed : IslandPalette.amber
    }

    var body: some View {
        ZStack {
            if alive {
                IslandPalette.spectrum
            } else {
                alertTint
            }
            LinearGradient(colors: [.white.opacity(0.66), .clear], startPoint: .top, endPoint: .bottom)
        }
        .frame(width: 44, height: 24)
        .mask {
            HStack(spacing: 2.5) {
                ForEach(0..<AudioSpectrumFrame.bandCount, id: \.self) { band in
                    let height = height(for: band)
                    IslandSpindle()
                        .frame(width: 4, height: height)
                        .animation(reduceMotion ? nil : .smooth(duration: 0.085), value: height)
                }
            }
        }
        .shadow(color: (alive ? IslandPalette.sky : alertTint).opacity(0.58), radius: 4, y: 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(alive ? "听写波形" : "麦克风无信号")
    }

    private func height(for band: Int) -> CGFloat {
        guard alive else { return 5 }
        let base = Self.rest[band]
        let bands = vm.spectrum.bands
        guard vm.phase != .refining, bands.indices.contains(band), !reduceMotion else { return base }
        let energy = pow(min(1, max(0, CGFloat(bands[band]))), 0.65)
        return base + (24 - base) * energy
    }
}

struct IslandPrompt: View {
    let vm: IslandViewModel

    private var status: (text: String, color: Color) {
        if vm.phase == .refining { return ("正在定稿…", IslandPalette.violet) }
        if !vm.spectrum.isAudioAlive { return ("麦克风无信号", IslandPalette.criticalRed) }
        if vm.noAudioWarning { return ("未收到语音", IslandPalette.warningTop) }
        if vm.isRecordingLimitWarning {
            let color = vm.borderAlert == .critical ? IslandPalette.criticalRed : IslandPalette.warningTop
            return ("即将达到上限", color)
        }
        if vm.isConnecting {
            if let count = vm.selectedTextCount {
                return ("已选 \(count) 字 · 正在连接…", IslandPalette.ice)
            }
            return ("正在建立连接…", IslandPalette.sky)
        }
        if vm.isBatchFallback { return ("停止后转写", IslandPalette.warningTop) }
        if !vm.preview.isEmpty { return ("正在听写", IslandPalette.mint) }
        if let count = vm.selectedTextCount {
            return ("已选 \(count) 字 · 说出改写指令", IslandPalette.ice)
        }
        return (vm.isLocalOnly ? "已就绪 · 请开始说话" : "已连接 · 请开始说话", IslandPalette.mint)
    }

    var body: some View {
        let current = status
        HStack(spacing: 7) {
            Circle()
                .fill(current.color)
                .frame(width: 6, height: 6)
                .shadow(color: current.color.opacity(0.62), radius: 4, y: 1)
            Text(current.text)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.91))
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct TranscriptViewportLayout: Layout {
    let maxHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let ideal = subview.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? ideal.width, height: min(ceil(ideal.height), maxHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let subview = subviews.first else { return }
        let ideal = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        subview.place(
            at: CGPoint(x: bounds.minX, y: bounds.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: ceil(ideal.height))
        )
    }
}

struct IslandTranscript: View {
    let preview: RealtimeTranscriptPreview
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var contentHeight: CGFloat = 0
    private let maxHeight: CGFloat = 134

    private var scrollOffset: CGFloat {
        preview.isEmpty ? 0 : max(0, contentHeight - maxHeight)
    }

    private var transcript: AttributedString {
        var confirmed = AttributedString(preview.confirmed)
        confirmed.font = .system(size: 14.5, weight: .medium)
        confirmed.foregroundColor = .white
        var pending = AttributedString(preview.hypothesis)
        pending.font = .system(size: 14.5, weight: .medium)
        pending.foregroundColor = contrast == .increased ? IslandPalette.ice : Color(red: 0.68, green: 0.8, blue: 1)
        confirmed.append(pending)
        return confirmed
    }

    var body: some View {
        TranscriptViewportLayout(maxHeight: maxHeight) {
            Text(transcript)
                .lineSpacing(5)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    ceil(proxy.size.height)
                } action: { newHeight in
                    contentHeight = newHeight
                }
                .offset(y: -scrollOffset)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: scrollOffset)
        }
        .clipped()
        .mask(
            LinearGradient(
                colors: [scrollOffset > 0 ? .clear : .black, .black],
                startPoint: .top,
                endPoint: UnitPoint(x: 0.5, y: 0.12)
            )
        )
    }
}

struct IslandTimerReadout: View {
    let vm: IslandViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var displayedSeconds: Int {
        vm.remainingRecordingSeconds ?? vm.elapsedSeconds
    }

    private var formattedTime: String {
        String(format: "%d:%02d", displayedSeconds / 60, displayedSeconds % 60)
    }

    private var accessibilityText: String {
        if let remaining = vm.remainingRecordingSeconds {
            return "遥控器剩余 \(remaining) 秒"
        }
        return "已录制 \(vm.elapsedSeconds) 秒"
    }

    var body: some View {
        if vm.isRecordingLimitWarning {
            warningCountdown
        } else {
            Text(formattedTime)
                .font(.system(size: 12.5, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundStyle(.white.opacity(0.86))
                .contentTransition(.numericText(countsDown: vm.remainingRecordingSeconds != nil))
                .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: displayedSeconds)
                .accessibilityLabel(accessibilityText)
        }
    }

    private var warningCountdown: some View {
        let color = vm.borderAlert == .critical ? IslandPalette.criticalRed : IslandPalette.warningTop
        return TimelineView(.animation(minimumInterval: 1.0 / 24, paused: reduceMotion)) { context in
            let wave = pulseFactor(at: context.date)
            Text(formattedTime)
                .font(.system(size: 12.5, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(color.opacity(0.55 + 0.45 * wave))
                .contentTransition(.numericText(countsDown: true))
                .animation(reduceMotion ? nil : .smooth(duration: 0.16), value: displayedSeconds)
                .accessibilityLabel(accessibilityText)
        }
    }

    private func pulseFactor(at date: Date) -> Double {
        guard !reduceMotion else { return 1.0 }
        let speed = displayedSeconds <= 5 ? 9.0 : 5.5
        return 0.5 + 0.5 * sin(date.timeIntervalSinceReferenceDate * speed)
    }
}

enum IslandControlStyle {
    case normal
    case stop
    case warningPrimary
    case warningSecondary
}

struct IslandCopyButton: View {
    var label = "复制"
    var shortcutHint: String?
    var isCopied = false
    var warningStyle = false
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copyBounce = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: isCopied ? "checkmark.circle.fill" : "doc.on.doc")
                    .font(.system(size: 11.5, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                Text(isCopied ? "已复制" : label)
                    .font(.system(size: 11.5, weight: .semibold))
                if !isCopied, let hint = shortcutHint {
                    Text(hint)
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.84))
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background(.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
            }
            .foregroundStyle(isCopied ? IslandPalette.mint : .white)
            .padding(.horizontal, 9)
            .frame(minWidth: 70, minHeight: 24)
            .islandControl(style: warningStyle ? .warningPrimary : .normal)
            .scaleEffect(copyBounce && !reduceMotion ? 1.09 : 1.0)
        }
        .buttonStyle(.plain)
        .animation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.36), value: isCopied)
        .animation(reduceMotion ? nil : .spring(duration: 0.18, bounce: 0.45), value: copyBounce)
        .onChange(of: isCopied) { _, copied in
            guard copied, !reduceMotion else { return }
            copyBounce = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                copyBounce = false
            }
        }
        .help(shortcutHint.map { "点击复制或按 \($0)" } ?? "复制识别结果")
        .accessibilityLabel(isCopied ? "已复制" : "复制识别结果")
    }
}

extension View {
    func islandControl(stop: Bool = false) -> some View {
        modifier(IslandControl(style: stop ? .stop : .normal))
    }

    func islandControl(style: IslandControlStyle) -> some View {
        modifier(IslandControl(style: style))
    }
}

private struct IslandControl: ViewModifier {
    let style: IslandControlStyle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var hovering = false

    private var tint: Color {
        switch style {
        case .stop: Color(red: 0.94, green: 0.23, blue: 0.28)
        case .normal: IslandPalette.sky
        case .warningPrimary: IslandPalette.warningInk
        case .warningSecondary: IslandPalette.warningInk
        }
    }

    private var foreground: Color {
        style == .warningSecondary ? IslandPalette.warningInk : .white
    }

    @ViewBuilder
    private var backgroundShape: some View {
        switch style {
        case .normal:
            Capsule().fill(Color(red: 0.15, green: 0.22, blue: 0.36).gradient)
            glassOverlay(opacity: 0.22)
        case .stop:
            Capsule().fill(tint.gradient)
            glassOverlay(opacity: 0.86)
        case .warningPrimary:
            Capsule().fill(IslandPalette.warningInk.opacity(0.92))
        case .warningSecondary:
            Capsule().fill(IslandPalette.warningInk.opacity(hovering ? 0.22 : 0.13))
        }
    }

    @ViewBuilder
    private func glassOverlay(opacity: Double) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *), !reduceTransparency {
            Color.clear.glassEffect(.regular.tint(tint.opacity(opacity)).interactive(!reduceMotion))
        }
        #endif
    }

    func body(content: Content) -> some View {
        content
            .foregroundStyle(foreground)
            .background { backgroundShape }
            .contentShape(Capsule())
            .brightness(hovering && style != .warningSecondary ? 0.12 : 0)
            .scaleEffect(hovering && !reduceMotion ? 1.05 : 1)
            .animation(reduceMotion ? nil : .smooth(duration: 0.14), value: hovering)
            .onHover { hovering = $0 }
    }
}
