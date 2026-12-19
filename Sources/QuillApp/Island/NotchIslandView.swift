import QuillCore
import SwiftUI

private struct SpectrumBarsView: View {
    let frame: AudioSpectrumFrame
    let isCompact: Bool

    private var activeGradient: LinearGradient {
        if frame.isAudioAlive {
            return LinearGradient(
                colors: [
                    Color(red: 1.0, green: 0.99, blue: 0.96),
                    Color(red: 0.90, green: 0.79, blue: 0.60)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        return LinearGradient(
            colors: [
                Color(red: 0.99, green: 0.76, blue: 0.32),
                Color(red: 0.90, green: 0.54, blue: 0.18)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private let restHeights: [CGFloat] = [0.22, 0.36, 0.54, 0.68, 0.52, 0.34, 0.22]

    var body: some View {
        TimelineView(.animation(paused: !frame.isAudioAlive)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2.6) {
                ForEach(0..<AudioSpectrumFrame.bandCount, id: \.self) { index in
                    let raw = index < frame.bands.count ? CGFloat(frame.bands[index]) : 0
                    let breathe = 0.08 * CGFloat(sin(time * 4.4 + Double(index) * 0.75))
                    let idle = max(0.18, restHeights[index] * (0.48 + breathe))
                    let target = frame.isAudioAlive ? max(idle, min(1.0, raw * 1.15)) : 0.14
                    let barHeight = (isCompact ? 3.0 : 2.5) + target * (isCompact ? 13.5 : 11.5)
                    Capsule(style: .continuous)
                        .fill(activeGradient)
                        .frame(width: 2.7, height: barHeight)
                        .shadow(
                            color: frame.isAudioAlive
                                ? Color(red: 0.96, green: 0.85, blue: 0.64).opacity(Double(target) * 0.35)
                                : Color.orange.opacity(0.45),
                            radius: 3
                        )
                        .animation(.interpolatingSpring(stiffness: 340, damping: 22), value: target)
                }
            }
        }
        .frame(width: 38, height: 18)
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
            return notchWidth + 128
        case .listeningExpanded:
            return min(468, max(356, notchWidth + 216))
        case .refining:
            return notchWidth + 96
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
            let energy = CGFloat(min(1.0, max(0.08, vm.spectrum.level)))
            RadialGradient(
                colors: [
                    (vm.spectrum.isAudioAlive
                        ? Color(red: 0.95, green: 0.84, blue: 0.62)
                        : Color(red: 0.96, green: 0.56, blue: 0.16))
                        .opacity(0.14 * Double(energy) * Double(max(0.35, descentProgress))),
                    Color.clear
                ],
                center: .bottom,
                startRadius: 4,
                endRadius: 110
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
                    .frame(width: 44, alignment: .leading)
                    .transition(.opacity.combined(with: .scale(scale: 0.82)))
                Spacer(minLength: max(84, notchWidth - 26))
                rightWing
                    .frame(width: 44, alignment: .trailing)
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
