import QuillCore
import SwiftUI

private struct QuillSpindleShape: Shape {
    func path(in rect: CGRect) -> Path {
        let midX = rect.midX
        let midY = rect.midY
        let halfW = rect.width * 0.5
        let halfH = rect.height * 0.5
        let tipR = min(halfW * 0.30, halfH * 0.14)

        var path = Path()
        path.move(to: CGPoint(x: midX - tipR, y: rect.minY + tipR * 0.5))
        path.addQuadCurve(
            to: CGPoint(x: midX + tipR, y: rect.minY + tipR * 0.5),
            control: CGPoint(x: midX, y: rect.minY)
        )
        path.addCurve(
            to: CGPoint(x: rect.maxX, y: midY),
            control1: CGPoint(x: midX + halfW * 0.72, y: rect.minY + halfH * 0.34),
            control2: CGPoint(x: rect.maxX, y: rect.minY + halfH * 0.68)
        )
        path.addCurve(
            to: CGPoint(x: midX + tipR, y: rect.maxY - tipR * 0.5),
            control1: CGPoint(x: rect.maxX, y: rect.maxY - halfH * 0.68),
            control2: CGPoint(x: midX + halfW * 0.72, y: rect.maxY - halfH * 0.34)
        )
        path.addQuadCurve(
            to: CGPoint(x: midX - tipR, y: rect.maxY - tipR * 0.5),
            control: CGPoint(x: midX, y: rect.maxY)
        )
        path.addCurve(
            to: CGPoint(x: rect.minX, y: midY),
            control1: CGPoint(x: midX - halfW * 0.72, y: rect.maxY - halfH * 0.34),
            control2: CGPoint(x: rect.minX, y: rect.maxY - halfH * 0.68)
        )
        path.addCurve(
            to: CGPoint(x: midX - tipR, y: rect.minY + tipR * 0.5),
            control1: CGPoint(x: rect.minX, y: rect.minY + halfH * 0.68),
            control2: CGPoint(x: midX - halfW * 0.72, y: rect.minY + halfH * 0.34)
        )
        path.closeSubpath()
        return path
    }
}

struct SpectrumBarsView: View {
    let frame: AudioSpectrumFrame
    let isCompact: Bool

    private struct BarPalette {
        let top: Color
        let bottom: Color
        let glow: Color
    }

    private static let barPalettes: [BarPalette] = [
        BarPalette(
            top: Color(red: 0.45, green: 0.90, blue: 1.00),
            bottom: Color(red: 0.14, green: 0.60, blue: 0.98),
            glow: Color(red: 0.22, green: 0.74, blue: 0.98)
        ),
        BarPalette(
            top: Color(red: 0.56, green: 0.74, blue: 1.00),
            bottom: Color(red: 0.39, green: 0.40, blue: 0.96),
            glow: Color(red: 0.46, green: 0.52, blue: 0.98)
        ),
        BarPalette(
            top: Color(red: 0.78, green: 0.60, blue: 1.00),
            bottom: Color(red: 0.58, green: 0.32, blue: 0.96),
            glow: Color(red: 0.68, green: 0.44, blue: 0.98)
        ),
        BarPalette(
            top: Color(red: 1.00, green: 0.62, blue: 0.80),
            bottom: Color(red: 0.96, green: 0.28, blue: 0.54),
            glow: Color(red: 0.98, green: 0.42, blue: 0.66)
        ),
        BarPalette(
            top: Color(red: 1.00, green: 0.72, blue: 0.42),
            bottom: Color(red: 0.96, green: 0.44, blue: 0.18),
            glow: Color(red: 0.98, green: 0.56, blue: 0.28)
        ),
        BarPalette(
            top: Color(red: 1.00, green: 0.90, blue: 0.42),
            bottom: Color(red: 0.66, green: 0.88, blue: 0.24),
            glow: Color(red: 0.86, green: 0.88, blue: 0.30)
        ),
        BarPalette(
            top: Color(red: 0.42, green: 0.96, blue: 0.78),
            bottom: Color(red: 0.08, green: 0.76, blue: 0.56),
            glow: Color(red: 0.20, green: 0.86, blue: 0.66)
        )
    ]

    private let restHeights: [CGFloat] = [0.34, 0.62, 0.88, 1.00, 0.88, 0.62, 0.34]

    var body: some View {
        TimelineView(.animation(paused: !frame.isAudioAlive)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            let hueDrift = Angle.degrees(sin(time * 0.95) * 18.0)
            HStack(spacing: 2.66) {
                ForEach(0..<AudioSpectrumFrame.bandCount, id: \.self) { index in
                    let raw = index < frame.bands.count ? max(0, Double(frame.bands[index])) : 0
                    let boosted = pow(raw, 0.72) * 1.45
                    let waveA = sin(time * 5.8 - Double(index) * 0.76)
                    let waveB = sin(time * 3.2 + Double(index) * 0.62)
                    let ambient = (0.34 + 0.28 * waveA + 0.14 * waveB) * Double(restHeights[index])
                    let target = frame.isAudioAlive
                        ? CGFloat(max(0.20, min(1.0, max(ambient, boosted))))
                        : 0.12
                    let maxTravel: CGFloat = isCompact ? 18.5 : 16.5
                    let barHeight = 5.0 + target * maxTravel
                    let palette = Self.barPalettes[index % Self.barPalettes.count]
                    let fill = frame.isAudioAlive
                        ? LinearGradient(
                            colors: [Color.white.opacity(0.95), palette.top, palette.bottom],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        : LinearGradient(
                            colors: [
                                Color(red: 0.99, green: 0.76, blue: 0.32),
                                Color(red: 0.90, green: 0.54, blue: 0.18)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    QuillSpindleShape()
                        .fill(fill)
                        .frame(width: 4.0, height: barHeight)
                        .shadow(
                            color: (frame.isAudioAlive ? palette.glow : Color.orange)
                                .opacity(frame.isAudioAlive ? 0.62 : 0.45),
                            radius: frame.isAudioAlive ? 4.5 : 3.0,
                            x: 0,
                            y: 0
                        )
                        .animation(.interpolatingSpring(stiffness: 380, damping: 18), value: target)
                }
            }
            .hueRotation(frame.isAudioAlive ? hueDrift : .zero)
        }
        .frame(width: 44, height: 24)
        .accessibilityLabel(frame.isAudioAlive ? "Live microphone spectrum" : "Dead microphone warning")
    }
}

struct ListeningReadyPromptView: View {
    let isConnecting: Bool
    let isLocalOnly: Bool
    let reduceMotion: Bool

    private var dotColor: Color {
        if isConnecting { return Color(red: 0.56, green: 0.78, blue: 1.00) }
        return Color(red: 0.24, green: 0.88, blue: 0.56)
    }

    private var label: String {
        if isConnecting { return "正在建立连接…" }
        return isLocalOnly ? "已就绪 · 请开始说话" : "已连接 · 请开始说话"
    }

    var body: some View {
        TimelineView(.animation(paused: !isConnecting || reduceMotion)) { context in
            let pulse = isConnecting && !reduceMotion
                ? 0.45 + 0.50 * max(0, sin(context.date.timeIntervalSinceReferenceDate * 5.2))
                : 0.95
            HStack(spacing: 6) {
                Circle()
                    .fill(dotColor.opacity(pulse))
                    .frame(width: 6, height: 6)
                    .shadow(color: dotColor.opacity(0.55 * pulse), radius: 3, x: 0, y: 0)
                Text(label)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(isConnecting ? 0.64 : 0.80))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.top, 2)
            .padding(.bottom, 10)
        }
        .accessibilityLabel(label)
    }
}

struct MultilineTranscriptView: View {
    let preview: RealtimeTranscriptPreview
    let maxHeight: CGFloat
    let onHeightMeasured: (CGFloat) -> Void

    private var attributedText: AttributedString {
        var result = AttributedString()
        if !preview.confirmed.isEmpty {
            var confirmed = AttributedString(preview.confirmed)
            confirmed.font = .system(size: 13.5, weight: .medium)
            confirmed.foregroundColor = Color.white.opacity(0.95)
            result.append(confirmed)
        }
        if !preview.hypothesis.isEmpty {
            var hypothesis = AttributedString(preview.hypothesis)
            hypothesis.font = .system(size: 13.5, weight: .regular)
            hypothesis.foregroundColor = Color(red: 0.90, green: 0.85, blue: 0.76).opacity(0.66)
            result.append(hypothesis)
        }
        return result
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(attributedText)
                        .lineSpacing(4)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 4)
                        .padding(.bottom, 14)
                        .background(
                            GeometryReader { geo in
                                Color.clear.preference(key: TranscriptHeightKey.self, value: geo.size.height)
                            }
                        )
                    Color.clear
                        .frame(height: 1)
                        .id("transcriptTail")
                }
            }
            .frame(height: min(maxHeight, max(38, measuredPlaceholder)))
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: measuredPlaceholder > maxHeight ? .clear : .black, location: 0.0),
                        .init(color: .black, location: 0.10),
                        .init(color: .black, location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .onPreferenceChange(TranscriptHeightKey.self) { height in
                let rounded = ceil(height)
                guard abs(measuredPlaceholder - rounded) > 0.5 else { return }
                measuredPlaceholder = rounded
                onHeightMeasured(min(maxHeight, max(38, rounded)))
            }
            .onChange(of: preview.combined) { _, _ in
                withAnimation(.easeOut(duration: 0.14)) {
                    proxy.scrollTo("transcriptTail", anchor: .bottom)
                }
            }
        }
    }

    @State private var measuredPlaceholder: CGFloat = 38
}

private struct TranscriptHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 38
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct IslandCopyButton: View {
    let action: () -> Void
    @State private var copied = false
    @State private var hovered = false

    var body: some View {
        Button {
            action()
            withAnimation(.spring(response: 0.20, dampingFraction: 0.78)) {
                copied = true
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 10.5, weight: .semibold))
                Text(copied ? "已复制" : "复制")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(copied ? Color(red: 0.24, green: 0.88, blue: 0.56) : Color.white.opacity(0.95))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(
                Capsule(style: .continuous)
                    .fill(
                        copied
                            ? Color(red: 0.24, green: 0.88, blue: 0.56).opacity(0.18)
                            : Color.white.opacity(hovered ? 0.24 : 0.14)
                    )
            )
            .overlay(
                Capsule(style: .continuous)
                    .stroke(Color.white.opacity(copied ? 0.0 : 0.22), lineWidth: 0.6)
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) { hovered = hovering }
        }
        .accessibilityLabel("复制识别结果")
    }
}

struct RefiningShimmerBar: View {
    let reduceMotion: Bool

    var body: some View {
        if reduceMotion {
            Capsule(style: .continuous)
                .fill(Color.white.opacity(0.26))
                .frame(width: 96, height: 2)
                .padding(.bottom, 5)
        } else {
            TimelineView(.animation) { context in
                let time = context.date.timeIntervalSinceReferenceDate
                let wave = sin(time * 3.4) // -1...1 smooth calm sweep
                let sweepWidth: CGFloat = 112
                GeometryReader { geo in
                    let travel = max(0, (geo.size.width - sweepWidth) * 0.42)
                    ZStack(alignment: .bottom) {
                        Capsule(style: .continuous)
                            .fill(Color.white.opacity(0.08))
                            .frame(width: max(60, geo.size.width - 56), height: 2)
                        Capsule(style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [
                                        Color.clear,
                                        Color(red: 0.72, green: 0.86, blue: 1.00).opacity(0.52),
                                        Color.white.opacity(0.72),
                                        Color(red: 0.72, green: 0.86, blue: 1.00).opacity(0.52),
                                        Color.clear
                                    ],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: sweepWidth, height: 2)
                            .offset(x: CGFloat(wave) * travel)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 4)
                }
            }
        }
    }
}

struct RefiningDotsView: View {
    let reduceMotion: Bool

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { index in
                    let pulse = reduceMotion ? 0.55 : (0.30 + 0.58 * max(0, sin(time * 5.0 - Double(index) * 0.85)))
                    Circle()
                        .fill(Color.white.opacity(pulse))
                        .frame(width: 4.5, height: 4.5)
                }
            }
        }
        .frame(height: 20, alignment: .center)
        .help("再按一次或点击即刻使用实时文本上屏")
        .accessibilityLabel("Finalizing transcript, press hotkey again to insert immediately")
    }
}

struct StopControlButton: View {
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .center) {
                Circle()
                    .fill(Color(red: 0.96, green: 0.36, blue: 0.32))
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(Color.white)
                    .frame(width: 6, height: 6)
            }
            .frame(width: 20, height: 20, alignment: .center)
            .contentShape(Circle())
            .shadow(color: Color.red.opacity(hovered ? 0.52 : 0.32), radius: hovered ? 6 : 3, x: 0, y: 0)
            .scaleEffect(hovered ? 1.12 : 1.0)
        }
        .buttonStyle(.plain)
        .frame(width: 20, height: 20, alignment: .center)
        .onHover { hovering in
            withAnimation(.spring(response: 0.18, dampingFraction: 0.72)) { hovered = hovering }
        }
        .help("结束并插入光标")
        .accessibilityLabel("Stop dictation")
    }
}
