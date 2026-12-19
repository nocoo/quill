import QuillCore
import SwiftUI

private struct SpectrumBarsView: View {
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

private struct KineticTokenView: View {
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
            .blur(radius: appeared ? 0 : 3.2)
            .offset(y: appeared ? 0 : 4.5)
            .scaleEffect(appeared ? 1 : 0.92)
            .onAppear {
                withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                    appeared = true
                }
            }
            .animation(.easeOut(duration: 0.18), value: token.isConfirmed)
    }
}

private struct KineticTranscriptLine: View {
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
            .animation(.smooth(duration: 0.24), value: preview.combined)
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

private struct AuroraBeamBorder: View {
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

struct NotchIslandView: View {
    let vm: IslandViewModel
    let onStopTapped: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var notchWidth: CGFloat {
        CGFloat(vm.geometry?.notchWidth ?? 186)
    }

    private var notchHeight: CGFloat {
        CGFloat(vm.geometry?.notchHeight ?? 36)
    }

    private var topShoulder: CGFloat {
        vm.geometry?.isNotched == false ? 0 : CGFloat(vm.geometry?.topShoulderRadius ?? 12)
    }

    private var islandWidth: CGFloat {
        switch vm.phase {
        case .hidden, .committed:
            return notchWidth + topShoulder * 2
        case .listeningCompact:
            return notchWidth + 152
        case .listeningExpanded:
            return min(476, max(372, notchWidth + 228))
        case .refining:
            return notchWidth + 104
        case .feedback:
            return 376
        }
    }

    private var islandHeight: CGFloat {
        switch vm.phase {
        case .hidden, .committed:
            return notchHeight
        case .listeningCompact:
            return notchHeight + 2
        case .listeningExpanded:
            return notchHeight + 44
        case .refining:
            return notchHeight + 8
        case .feedback:
            return notchHeight + 38
        }
    }

    private var descentProgress: CGFloat {
        min(1.0, max(0, islandHeight - notchHeight) / 14.0)
    }

    private var isTrayVisible: Bool {
        switch vm.phase {
        case .listeningExpanded, .feedback:
            return true
        default:
            return false
        }
    }

    private var widthAnimation: Animation {
        if reduceMotion { return .easeInOut(duration: 0.14) }
        switch vm.phase {
        case .listeningCompact: return .spring(response: 0.30, dampingFraction: 0.78)
        case .listeningExpanded: return .spring(response: 0.34, dampingFraction: 0.80)
        case .refining: return .spring(response: 0.28, dampingFraction: 0.88)
        case .feedback: return .spring(response: 0.32, dampingFraction: 0.82)
        case .committed, .hidden: return .smooth(duration: 0.16)
        }
    }

    private var heightAnimation: Animation {
        if reduceMotion { return .easeInOut(duration: 0.14) }
        switch vm.phase {
        case .listeningExpanded: return .spring(response: 0.40, dampingFraction: 0.84)
        case .feedback: return .spring(response: 0.34, dampingFraction: 0.84)
        case .committed, .hidden: return .smooth(duration: 0.16)
        default: return .spring(response: 0.28, dampingFraction: 0.86)
        }
    }

    private var shape: NotchIslandShape {
        NotchIslandShape(
            topRadius: topShoulder,
            bottomRadius: descentProgress > 0.15 ? 22 : 13
        )
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear
            ZStack(alignment: .top) {
                // Shadows must stay outside clipShape so macOS contact depth is not clipped off.
                shape
                    .fill(Color.black)
                    .shadow(
                        color: Color.black.opacity(0.46 * descentProgress),
                        radius: 6 * descentProgress,
                        x: 0,
                        y: 3 * descentProgress
                    )
                    .shadow(
                        color: Color.black.opacity(0.32 * descentProgress),
                        radius: 22 * descentProgress,
                        x: 0,
                        y: 12 * descentProgress
                    )

                ambientGlow
                    .clipShape(shape)

                VStack(spacing: 0) {
                    wingHeader
                        .frame(height: notchHeight)
                    if isTrayVisible {
                        trayContent
                            .transition(
                                .asymmetric(
                                    insertion: .opacity
                                        .combined(with: .scale(scale: 0.94, anchor: .top))
                                        .combined(with: .offset(y: -4)),
                                    removal: .opacity
                                )
                            )
                    }
                }
                .padding(.horizontal, topShoulder + 12)
                .frame(width: islandWidth, height: islandHeight, alignment: .top)
                .clipShape(shape)

                rimOverlay
                refiningOverlay
            }
            .frame(width: islandWidth, height: islandHeight)
            .animation(widthAnimation, value: islandWidth)
            .animation(heightAnimation, value: islandHeight)
        }
        .frame(
            width: CGFloat(NotchGeometryResolver.panelWidth),
            height: CGFloat(NotchGeometryResolver.panelHeight),
            alignment: .top
        )
        .animation(heightAnimation, value: vm.phase)
    }

    @ViewBuilder
    private var ambientGlow: some View {
        if vm.phase == .listeningCompact || vm.phase == .listeningExpanded {
            let energy = CGFloat(min(1.0, max(0.22, vm.spectrum.level)))
            let glowGradient = vm.spectrum.isAudioAlive
                ? LinearGradient(
                    colors: [
                        Color(red: 0.22, green: 0.74, blue: 0.98).opacity(0.24 * Double(energy)),
                        Color(red: 0.68, green: 0.44, blue: 0.98).opacity(0.20 * Double(energy)),
                        Color(red: 0.98, green: 0.42, blue: 0.66).opacity(0.20 * Double(energy)),
                        Color(red: 0.20, green: 0.86, blue: 0.66).opacity(0.16 * Double(energy))
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                : LinearGradient(
                    colors: [Color.orange.opacity(0.18), Color.orange.opacity(0.10)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            glowGradient
                .mask(
                    LinearGradient(
                        colors: [Color.clear, Color.black],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .allowsHitTesting(false)
                .animation(.easeOut(duration: 0.18), value: energy)
        }
    }

    @ViewBuilder
    private var rimOverlay: some View {
        if descentProgress > 0.02 {
            shape.stroke(
                LinearGradient(
                    colors: [Color.clear, Color.white.opacity(0.13 * descentProgress)],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 0.5
            )
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var refiningOverlay: some View {
        if case .refining = vm.phase {
            AuroraBeamBorder(shape: shape, reduceMotion: reduceMotion)
                .allowsHitTesting(false)
        }
    }

    private var wingHeader: some View {
        HStack(spacing: 0) {
            if vm.phase != .hidden && vm.phase != .committed {
                SpectrumBarsView(frame: vm.spectrum, isCompact: vm.phase == .listeningCompact)
                    .frame(width: 56, alignment: .leading)
                    .transition(.opacity.combined(with: .scale(scale: 0.82)))
                Spacer(minLength: max(84, notchWidth - 26))
                rightWing
                    .frame(width: 48, alignment: .trailing)
                    .transition(.opacity.combined(with: .scale(scale: 0.82)))
            }
        }
    }

    @ViewBuilder
    private var rightWing: some View {
        if vm.isLatched && (vm.phase == .listeningCompact || vm.phase == .listeningExpanded) {
            Button(action: onStopTapped) {
                Circle()
                    .fill(Color(red: 0.96, green: 0.36, blue: 0.32))
                    .frame(width: 15, height: 15)
                    .overlay(
                        RoundedRectangle(cornerRadius: 1.8, style: .continuous)
                            .fill(Color.white)
                            .frame(width: 5.5, height: 5.5)
                    )
                    .shadow(color: Color.red.opacity(0.35), radius: 4)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop dictation")
        } else {
            Text(Self.formatElapsed(vm.elapsedSeconds))
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(Color.white.opacity(0.76))
                .contentTransition(.numericText())
        }
    }

    @ViewBuilder
    private var trayContent: some View {
        switch vm.phase {
        case .listeningExpanded:
            KineticTranscriptLine(preview: vm.preview)
                .padding(.top, 2)
        case .feedback(let message, let tone):
            HStack(spacing: 6) {
                Image(systemName: iconName(for: tone))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(iconColor(for: tone))
                Text(message)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.92))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .frame(height: 30)
        default:
            EmptyView()
        }
    }

    private func iconName(for tone: FeedbackTone) -> String {
        switch tone {
        case .info: "info.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        }
    }

    private func iconColor(for tone: FeedbackTone) -> Color {
        switch tone {
        case .info: Color(red: 0.96, green: 0.86, blue: 0.66)
        case .warning: Color(red: 0.99, green: 0.72, blue: 0.28)
        case .error: Color(red: 0.96, green: 0.38, blue: 0.34)
        }
    }

    private static func formatElapsed(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
