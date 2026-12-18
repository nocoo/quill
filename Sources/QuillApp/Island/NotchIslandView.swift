import QuillCore
import SwiftUI

private struct SpectrumBarsView: View {
    let frame: AudioSpectrumFrame

    private var activeGradient: LinearGradient {
        if frame.isAudioAlive {
            return LinearGradient(
                colors: [Color(red: 1.0, green: 0.98, blue: 0.94), Color(red: 0.87, green: 0.77, blue: 0.60)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        return LinearGradient(
            colors: [Color(red: 0.96, green: 0.72, blue: 0.30), Color(red: 0.88, green: 0.56, blue: 0.22)],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    var body: some View {
        HStack(spacing: 2.5) {
            ForEach(0..<AudioSpectrumFrame.bandCount, id: \.self) { index in
                let raw = index < frame.bands.count ? frame.bands[index] : 0
                let normalized = frame.isAudioAlive ? max(0.16, min(1.0, CGFloat(raw))) : 0.14
                Capsule()
                    .fill(activeGradient)
                    .frame(width: 2.6, height: 3 + normalized * 14)
                    .animation(.interpolatingSpring(stiffness: 320, damping: 24), value: normalized)
            }
        }
        .frame(width: 36, height: 18)
        .accessibilityLabel(frame.isAudioAlive ? "Live microphone spectrum" : "Dead microphone warning")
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
                        Color.white.opacity(0.0),
                        Color(red: 0.95, green: 0.86, blue: 0.68).opacity(0.65),
                        Color.white.opacity(0.0)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                ),
                lineWidth: 1.2
            )
        } else {
            TimelineView(.animation) { context in
                let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.4) / 1.4
                shape.stroke(
                    AngularGradient(
                        gradient: Gradient(colors: [
                            Color.clear,
                            Color(red: 0.96, green: 0.87, blue: 0.68).opacity(0.92),
                            Color.white.opacity(0.95),
                            Color(red: 0.80, green: 0.72, blue: 0.56).opacity(0.35),
                            Color.clear
                        ]),
                        center: .center,
                        angle: .degrees(phase * 360.0)
                    ),
                    lineWidth: 1.4
                )
            }
        }
    }
}

struct NotchIslandView: View {
    let vm: IslandViewModel
    let onStopTapped: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showTrayContent = false

    private var notchWidth: CGFloat {
        CGFloat(vm.geometry?.notchWidth ?? 186)
    }

    private var notchHeight: CGFloat {
        CGFloat(vm.geometry?.notchHeight ?? 36)
    }

    private var topShoulder: CGFloat {
        CGFloat(vm.geometry?.topShoulderRadius ?? 10)
    }

    private var islandWidth: CGFloat {
        switch vm.phase {
        case .hidden, .committed:
            return notchWidth
        case .listeningCompact:
            return notchWidth + 112
        case .listeningExpanded:
            return min(460, max(320, notchWidth + 180))
        case .refining:
            return notchWidth + 84
        case .feedback:
            return 340
        }
    }

    private var islandHeight: CGFloat {
        switch vm.phase {
        case .hidden, .committed:
            return notchHeight
        case .listeningCompact:
            return notchHeight
        case .listeningExpanded:
            return notchHeight + 36
        case .refining:
            return notchHeight + 4
        case .feedback:
            return notchHeight + 34
        }
    }

    private var descentProgress: CGFloat {
        let descent = max(0, islandHeight - notchHeight)
        return min(1.0, descent / 16.0)
    }

    private var islandAnimation: Animation {
        if reduceMotion {
            return .easeInOut(duration: 0.12)
        }
        switch vm.phase {
        case .listeningCompact:
            return .spring(response: 0.24, dampingFraction: 0.84)
        case .listeningExpanded:
            return .spring(response: 0.28, dampingFraction: 0.86)
        case .refining:
            return .spring(response: 0.22, dampingFraction: 0.94)
        case .feedback:
            return .spring(response: 0.26, dampingFraction: 0.86)
        case .committed, .hidden:
            return .smooth(duration: 0.14)
        }
    }

    private var shape: NotchIslandShape {
        NotchIslandShape(
            topRadius: vm.geometry?.isNotched == false ? 0 : topShoulder,
            bottomRadius: descentProgress > 0 ? 18 : 12
        )
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear
            ZStack(alignment: .top) {
                shape
                    .fill(Color.black)
                    .shadow(
                        color: Color.black.opacity(0.42 * descentProgress),
                        radius: 4 * descentProgress,
                        x: 0,
                        y: 2 * descentProgress
                    )
                    .shadow(
                        color: Color.black.opacity(0.28 * descentProgress),
                        radius: 16 * descentProgress,
                        x: 0,
                        y: 8 * descentProgress
                    )
                    .overlay(rimOverlay)
                    .overlay(refiningOverlay)

                VStack(spacing: 0) {
                    wingHeader
                        .frame(height: notchHeight)
                    if showTrayContent {
                        trayContent
                            .transition(.opacity)
                    }
                }
                .padding(.horizontal, topShoulder + 12)
                .frame(width: islandWidth, height: islandHeight, alignment: .top)
            }
            .frame(width: islandWidth, height: islandHeight)
            .clipShape(shape)
        }
        .frame(
            width: CGFloat(NotchGeometryResolver.panelWidth),
            height: CGFloat(NotchGeometryResolver.panelHeight),
            alignment: .top
        )
        .animation(islandAnimation, value: vm.phase)
        .onChange(of: vm.phase) { _, next in
            updateTrayVisibility(for: next)
        }
        .onAppear {
            updateTrayVisibility(for: vm.phase)
        }
    }

    @ViewBuilder
    private var rimOverlay: some View {
        if descentProgress > 0.01 {
            shape.stroke(
                LinearGradient(
                    colors: [Color.clear, Color.white.opacity(0.11 * descentProgress)],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 0.5
            )
        }
    }

    @ViewBuilder
    private var refiningOverlay: some View {
        if case .refining = vm.phase {
            AuroraBeamBorder(shape: shape, reduceMotion: reduceMotion)
        }
    }

    private var wingHeader: some View {
        HStack(spacing: 0) {
            if vm.phase != .hidden && vm.phase != .committed {
                SpectrumBarsView(frame: vm.spectrum)
                    .frame(width: 44, alignment: .leading)
                Spacer(minLength: max(80, notchWidth - 28))
                rightWing
                    .frame(width: 44, alignment: .trailing)
            }
        }
    }

    @ViewBuilder
    private var rightWing: some View {
        if vm.isLatched && (vm.phase == .listeningCompact || vm.phase == .listeningExpanded) {
            Button(action: onStopTapped) {
                Circle()
                    .fill(Color(red: 0.96, green: 0.38, blue: 0.34))
                    .frame(width: 14, height: 14)
                    .overlay(
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(Color.white)
                            .frame(width: 5, height: 5)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop dictation")
        } else {
            Text(Self.formatElapsed(vm.elapsedSeconds))
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(Color.white.opacity(0.72))
        }
    }

    @ViewBuilder
    private var trayContent: some View {
        switch vm.phase {
        case .listeningExpanded:
            HStack(spacing: 0) {
                Text(vm.preview.confirmed)
                    .foregroundStyle(Color.white.opacity(0.92))
                Text(vm.preview.hypothesis)
                    .foregroundStyle(Color.white.opacity(0.52))
            }
            .font(.system(size: 12.5, weight: .regular))
            .lineLimit(1)
            .truncationMode(.head)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: 0.08),
                        .init(color: .black, location: 1.0)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
        case .feedback(let message, let tone):
            HStack(spacing: 6) {
                Image(systemName: iconName(for: tone))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(iconColor(for: tone))
                Text(message)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.90))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .frame(height: 28)
        default:
            EmptyView()
        }
    }

    private func updateTrayVisibility(for next: IslandPhase) {
        switch next {
        case .listeningExpanded, .feedback:
            if reduceMotion {
                showTrayContent = true
            } else {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 55_000_000)
                    if vm.phase == .listeningExpanded || isFeedback(vm.phase) {
                        withAnimation(.easeOut(duration: 0.14)) {
                            showTrayContent = true
                        }
                    }
                }
            }
        default:
            showTrayContent = false
        }
    }

    private func isFeedback(_ phase: IslandPhase) -> Bool {
        if case .feedback = phase { return true }
        return false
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
        case .info: Color(red: 0.94, green: 0.85, blue: 0.66)
        case .warning: Color(red: 0.98, green: 0.72, blue: 0.28)
        case .error: Color(red: 0.96, green: 0.38, blue: 0.34)
        }
    }

    private static func formatElapsed(_ seconds: Int) -> String {
        let mins = seconds / 60
        let secs = seconds % 60
        return String(format: "%d:%02d", mins, secs)
    }
}
