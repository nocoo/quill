import QuillCore
import SwiftUI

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

    private let restHeights: [CGFloat] = [0.46, 0.68, 0.88, 1.0, 0.86, 0.66, 0.44]

    var body: some View {
        TimelineView(.animation(paused: !frame.isAudioAlive)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            let hueDrift = Angle.degrees(sin(time * 0.95) * 18.0)
            HStack(spacing: 3.2) {
                ForEach(0..<AudioSpectrumFrame.bandCount, id: \.self) { index in
                    let raw = index < frame.bands.count ? max(0, Double(frame.bands[index])) : 0
                    let boosted = pow(raw, 0.75) * 1.35
                    let waveA = sin(time * 5.6 - Double(index) * 0.72)
                    let waveB = sin(time * 3.1 + Double(index) * 0.58)
                    let ambient = (0.34 + 0.26 * waveA + 0.14 * waveB) * Double(restHeights[index])
                    let target = frame.isAudioAlive
                        ? CGFloat(max(0.24, min(1.0, max(ambient, boosted))))
                        : 0.14
                    let maxTravel: CGFloat = isCompact ? 19.5 : 17.5
                    let barHeight = 4.0 + target * maxTravel
                    let palette = Self.barPalettes[index % Self.barPalettes.count]
                    let fill = frame.isAudioAlive
                        ? LinearGradient(
                            colors: [Color.white.opacity(0.92), palette.top, palette.bottom],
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
                    Capsule(style: .continuous)
                        .fill(fill)
                        .frame(width: 3.4, height: barHeight)
                        .shadow(
                            color: (frame.isAudioAlive ? palette.glow : Color.orange)
                                .opacity(frame.isAudioAlive ? 0.58 : 0.45),
                            radius: frame.isAudioAlive ? 4.5 : 3.0
                        )
                        .animation(.interpolatingSpring(stiffness: 360, damping: 20), value: target)
                }
            }
            .hueRotation(frame.isAudioAlive ? hueDrift : .zero)
        }
        .frame(width: 48, height: 26)
        .accessibilityLabel(frame.isAudioAlive ? "Live microphone spectrum" : "Dead microphone warning")
    }
}

struct KineticTokenView: View {
    let token: TranscriptToken
    @State private var appeared = false

    var body: some View {
        Text(token.text)
            .font(.system(size: 13.5, weight: token.isConfirmed ? .medium : .regular))
            .foregroundStyle(
                token.isConfirmed
                    ? Color.white.opacity(0.95)
                    : Color(red: 0.88, green: 0.84, blue: 0.76).opacity(0.62)
            )
            .opacity(appeared ? 1 : 0)
            .blur(radius: appeared ? 0 : 2.0)
            .offset(y: appeared ? 0 : 3.5)
            .scaleEffect(appeared ? 1 : 0.94)
            .onAppear {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
                    appeared = true
                }
            }
            .animation(.easeOut(duration: 0.14), value: token.isConfirmed)
    }
}

struct KineticTranscriptLine: View {
    let preview: RealtimeTranscriptPreview

    private var tokens: [TranscriptToken] {
        StreamingTokenSegmenter.tokens(from: preview)
    }

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                ForEach(tokens) { token in
                    KineticTokenView(token: token)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .animation(.smooth(duration: 0.16), value: preview.combined)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .frame(height: 32)
        .padding(.horizontal, 14)
        .clipped()
        .mask(
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: .black, location: 0.14),
                    .init(color: .black, location: 1.0)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        )
    }
}

struct AuroraBeamBorder: View {
    let shape: NotchIslandShape
    let reduceMotion: Bool

    var body: some View {
        if reduceMotion {
            shape.stroke(
                LinearGradient(
                    colors: [
                        Color.clear,
                        Color(red: 0.96, green: 0.86, blue: 0.66).opacity(0.68),
                        Color.clear
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                ),
                lineWidth: 1.3
            )
        } else {
            TimelineView(.animation) { context in
                let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.25) / 1.25
                let gradient = AngularGradient(
                    gradient: Gradient(colors: [
                        Color.clear,
                        Color(red: 0.96, green: 0.86, blue: 0.64).opacity(0.92),
                        Color.white.opacity(0.98),
                        Color(red: 0.82, green: 0.74, blue: 0.56).opacity(0.42),
                        Color.clear,
                        Color.clear
                    ]),
                    center: .center,
                    angle: .degrees(phase * 360.0)
                )
                ZStack {
                    shape.stroke(gradient, lineWidth: 4.0)
                        .blur(radius: 3.5)
                        .opacity(0.62)
                    shape.stroke(gradient, lineWidth: 1.2)
                }
            }
        }
    }
}

struct StopControlButton: View {
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(Color(red: 0.96, green: 0.36, blue: 0.32))
                .frame(width: 16, height: 16)
                .overlay(
                    RoundedRectangle(cornerRadius: 1.8, style: .continuous)
                        .fill(Color.white)
                        .frame(width: 5.5, height: 5.5)
                )
                .shadow(color: Color.red.opacity(hovered ? 0.55 : 0.35), radius: hovered ? 6 : 4)
                .scaleEffect(hovered ? 1.15 : 1.0)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.spring(response: 0.18, dampingFraction: 0.72)) { hovered = hovering }
        }
        .help("结束并插入光标")
        .accessibilityLabel("Stop dictation")
    }
}
