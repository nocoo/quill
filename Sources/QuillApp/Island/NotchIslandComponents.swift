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

    var body: some View {
        ZStack {
            if alive {
                IslandPalette.spectrum
            } else {
                IslandPalette.amber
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
        .shadow(color: (alive ? IslandPalette.sky : IslandPalette.amber).opacity(0.58), radius: 4, y: 1)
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
        if vm.noAudioWarning { return ("未收到语音 · 请检查麦克风", IslandPalette.amber) }
        if !vm.spectrum.isAudioAlive { return ("麦克风无信号", IslandPalette.amber) }
        if vm.isRecordingLimitWarning, let remaining = vm.remainingRecordingSeconds {
            return ("遥控器即将到达上限 · 剩 \(remaining) 秒", IslandPalette.warningTop)
        }
        if vm.isConnecting {
            if let count = vm.selectedTextCount {
                return ("已选 \(count) 字 · 正在连接…", IslandPalette.ice)
            }
            return ("正在建立连接…", IslandPalette.sky)
        }
        if vm.isBatchFallback { return ("实时中断 · 停止后转写", IslandPalette.amber) }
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

struct IslandTranscript: View {
    let preview: RealtimeTranscriptPreview
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var textHeight: CGFloat = 20
    private let maxHeight: CGFloat = 134

    private var transcript: AttributedString {
        var confirmed = AttributedString(preview.confirmed)
        confirmed.font = .system(size: 14.5, weight: .medium)
        confirmed.foregroundColor = .white
        var pending = AttributedString(preview.hypothesis)
        pending.font = .system(size: 14.5)
        pending.foregroundColor = contrast == .increased ? IslandPalette.ice : Color(red: 0.68, green: 0.8, blue: 1)
        confirmed.append(pending)
        return confirmed
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                Text(transcript)
                    .lineSpacing(5)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        ceil(proxy.size.height)
                    } action: { textHeight = $0 }
                    .id("transcript")
            }
            .defaultScrollAnchor(.bottom)
            .frame(height: min(textHeight, maxHeight))
            .mask(
                LinearGradient(
                    colors: [textHeight > maxHeight ? .clear : .black, .black],
                    startPoint: .top,
                    endPoint: UnitPoint(x: 0.5, y: 0.1)
                )
            )
            .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: textHeight)
            .onChange(of: preview) { _, _ in
                guard textHeight > maxHeight else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.13)) {
                    proxy.scrollTo("transcript", anchor: .bottom)
                }
            }
        }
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
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: reduceMotion)) { context in
            let wave = pulseFactor(at: context.date)
            Text(formattedTime)
                .font(.system(size: 12.5, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(IslandPalette.warningTop.opacity(0.62 + 0.38 * wave))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    IslandPalette.warningTop.opacity(0.12 + 0.18 * wave),
                    in: Capsule()
                )
                .overlay {
                    Capsule()
                        .strokeBorder(IslandPalette.warningTop.opacity(0.40 + 0.55 * wave), lineWidth: 1.0)
                }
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
    var warningStyle = false
    let action: () -> Void
    @State private var copied = false

    var body: some View {
        Button {
            action()
            copied = true
        } label: {
            Label(copied ? "已复制" : label, systemImage: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(copied ? IslandPalette.mint : .white)
                .padding(.horizontal, 9)
                .frame(minWidth: 70, minHeight: 24)
                .islandControl(style: warningStyle ? .warningPrimary : .normal)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(copied ? "已复制" : "复制识别结果")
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
