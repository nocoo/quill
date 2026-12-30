import QuillCore
import SwiftUI

struct IslandSpectrum: View {
    let vm: IslandViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var motion = IslandWaveMotionState()

    private var alive: Bool { vm.phase == .refining || (vm.spectrum.isAudioAlive && !vm.noAudioWarning) }
    private var isActive: Bool { vm.phase.isListening || vm.phase == .refining }
    private var alertTint: Color {
        !vm.spectrum.isAudioAlive && vm.phase != .refining ? IslandPalette.criticalRed : IslandPalette.amber
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion || !isActive)) { ctx in
            let frame = motion.advance(
                to: ctx.date,
                phase: vm.phase,
                spectrum: vm.spectrum,
                alive: alive,
                reduceMotion: reduceMotion
            )
            IslandSymmetricalWaveCanvas(frame: frame, alive: alive, alertTint: alertTint)
        }
        .frame(width: 52, height: 24)
        .onDisappear { motion.reset() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(alive ? "听写波形" : "麦克风无信号")
    }
}

private struct IslandWaveFrame {
    var phase: Double
    var level: CGFloat
    var bands: [CGFloat]

    static let rest = IslandWaveFrame(phase: 0, level: 0, bands: Array(repeating: 0, count: 7))
}

@MainActor
private final class IslandWaveMotionState {
    private var lastDate: Date?
    private var state = IslandWaveFrame.rest

    func reset() {
        lastDate = nil
        state = .rest
    }

    func advance(
        to now: Date,
        phase: IslandPhase,
        spectrum: AudioSpectrumFrame,
        alive: Bool,
        reduceMotion: Bool
    ) -> IslandWaveFrame {
        guard !reduceMotion else {
            let staticLevel: CGFloat = alive ? 0.35 : 0
            return IslandWaveFrame(
                phase: 0,
                level: staticLevel,
                bands: Array(repeating: staticLevel, count: 7)
            )
        }
        let dt = lastDate.map { min(max(now.timeIntervalSince($0), 0), 0.05) } ?? (1.0 / 30.0)
        lastDate = now

        let targets = targetValues(phase: phase, spectrum: spectrum, alive: alive)
        state.level = smooth(state.level, toward: targets.level, dt: dt, attack: 8.5, release: 4.0)
        for idx in 0..<7 {
            state.bands[idx] = smooth(state.bands[idx], toward: targets.bands[idx], dt: dt, attack: 9.0, release: 4.2)
        }
        let speed = 0.85 + Double(state.level) * 1.15
        state.phase += dt * speed
        return state
    }

    private func targetValues(
        phase: IslandPhase,
        spectrum: AudioSpectrumFrame,
        alive: Bool
    ) -> (level: CGFloat, bands: [CGFloat]) {
        guard alive else { return (0, Array(repeating: 0, count: 7)) }
        if phase == .refining {
            let breathe = CGFloat(0.28 + 0.12 * sin(state.phase * 2.2))
            return (breathe, Array(repeating: breathe, count: 7))
        }
        let bands = (0..<7).map { idx -> CGFloat in
            let raw = spectrum.bands.indices.contains(idx) ? Double(spectrum.bands[idx]) : 0
            return CGFloat(pow(min(1, max(0, raw)), 0.72))
        }
        let avg = bands.reduce(0, +) / CGFloat(bands.count)
        let level = max(CGFloat(pow(min(1, max(0, Double(spectrum.level))), 0.72)), avg)
        return (level, bands)
    }

    private func smooth(
        _ current: CGFloat,
        toward target: CGFloat,
        dt: Double,
        attack: Double,
        release: Double
    ) -> CGFloat {
        let rate = target > current ? attack : release
        let alpha = CGFloat(min(1, dt * rate))
        return current + (target - current) * alpha
    }
}

private struct IslandSymmetricalWaveCanvas: View {
    let frame: IslandWaveFrame
    let alive: Bool
    let alertTint: Color

    var body: some View {
        Canvas { context, size in
            let midY = size.height * 0.5
            let shading: GraphicsContext.Shading = alive
                ? .linearGradient(
                    Gradient(colors: [IslandPalette.ice, IslandPalette.sky, IslandPalette.violet]),
                    startPoint: CGPoint(x: 0, y: midY),
                    endPoint: CGPoint(x: size.width, y: midY)
                )
                : .color(alertTint)

            var axis = Path()
            axis.move(to: CGPoint(x: 1, y: midY))
            axis.addLine(to: CGPoint(x: size.width - 1, y: midY))
            context.stroke(
                axis,
                with: alive ? .color(.white.opacity(0.32)) : .color(alertTint.opacity(0.45)),
                lineWidth: 0.85
            )

            guard alive else { return }
            let paths = mirroredPaths(in: size, midY: midY)
            context.blendMode = .plusLighter
            context.opacity = 0.24 + 0.24 * Double(frame.level)
            context.fill(paths.filled, with: shading)
            context.opacity = 0.88
            context.stroke(paths.upper, with: shading, lineWidth: 1.5)
            context.stroke(paths.lower, with: shading, lineWidth: 1.5)
            context.opacity = 0.52
            context.stroke(paths.upper, with: .color(.white.opacity(0.7)), lineWidth: 0.55)
            context.stroke(paths.lower, with: .color(.white.opacity(0.7)), lineWidth: 0.55)
        }
        .shadow(color: (alive ? IslandPalette.sky : alertTint).opacity(0.5), radius: 3.5, y: 1)
    }

    private struct IslandWavePaths {
        let upper: Path
        let lower: Path
        let filled: Path
    }

    private func mirroredPaths(in size: CGSize, midY: CGFloat) -> IslandWavePaths {
        let steps = 28
        let maxHalf = Double(size.height) * 0.46
        var upperPts: [CGPoint] = []
        var lowerPts: [CGPoint] = []
        upperPts.reserveCapacity(steps + 1)
        lowerPts.reserveCapacity(steps + 1)

        for step in 0...steps {
            let progress = Double(step) / Double(steps)
            let x = 1 + (size.width - 2) * CGFloat(progress)
            let window = pow(sin(.pi * progress), 1.25)
            let bandEnergy = sampledBandEnergy(at: progress)
            let base = 0.14 + 0.86 * bandEnergy
            let gentleMotion = 0.90 + 0.10 * sin(2.0 * .pi * 1.5 * progress - frame.phase * 1.8)
            let half = CGFloat(min(maxHalf, maxHalf * window * base * gentleMotion))
            upperPts.append(CGPoint(x: x, y: midY - half))
            lowerPts.append(CGPoint(x: x, y: midY + half))
        }

        let upper = smooth(upperPts)
        let lower = smooth(lowerPts)
        var filled = upper
        for pt in lowerPts.reversed() { filled.addLine(to: pt) }
        filled.closeSubpath()
        return IslandWavePaths(upper: upper, lower: lower, filled: filled)
    }

    private func sampledBandEnergy(at progress: Double) -> Double {
        let symU = 1.0 - abs(progress * 2.0 - 1.0)
        let pos = symU * 3.0
        let lo = min(3, max(0, Int(floor(pos))))
        let hi = min(3, lo + 1)
        let frac = pos - Double(lo)
        let folded: [Double] = [
            Double(frame.bands[0] + frame.bands[6]) * 0.5,
            Double(frame.bands[1] + frame.bands[5]) * 0.5,
            Double(frame.bands[2] + frame.bands[4]) * 0.5,
            Double(frame.bands[3])
        ]
        let bandVal = folded[lo] + (folded[hi] - folded[lo]) * frac
        return max(Double(frame.level) * 0.72, bandVal)
    }

    private func smooth(_ points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        for idx in 1..<(points.count - 1) {
            let cur = points[idx]
            let next = points[idx + 1]
            path.addQuadCurve(to: CGPoint(x: (cur.x + next.x) * 0.5, y: (cur.y + next.y) * 0.5), control: cur)
        }
        if let last = points.last { path.addLine(to: last) }
        return path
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
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                if !isCopied, let hint = shortcutHint {
                    Text(hint)
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(isCopied ? IslandPalette.mint : .white)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .islandControl(style: warningStyle ? .warningPrimary : .normal)
            .scaleEffect(copyBounce && !reduceMotion ? 1.09 : 1.0)
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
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
