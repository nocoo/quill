import QuillCore
import SwiftUI

struct NotchIslandView: View {
    let vm: IslandViewModel
    let onStopTapped: () -> Void
    let onCopyTapped: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var transcriptTrayHeight: CGFloat = 38

    static let expandedMaxTrayHeight: CGFloat = 156

    private var notchWidth: CGFloat { CGFloat(vm.geometry?.notchWidth ?? 186) }
    private var notchHeight: CGFloat { CGFloat(vm.geometry?.notchHeight ?? 36) }
    private var topShoulder: CGFloat {
        vm.geometry?.isNotched == false ? 0 : CGFloat(vm.geometry?.topShoulderRadius ?? 12)
    }

    private var islandWidth: CGFloat {
        switch vm.phase {
        case .hidden:
            return notchWidth + topShoulder * 2
        case .committed:
            return vm.didCompletePulse ? notchWidth + 72 : notchWidth + topShoulder * 2
        case .listeningCompact:
            return notchWidth + 152
        case .listeningExpanded:
            return min(520, max(420, notchWidth + 260))
        case .refining:
            return notchWidth + 104
        case .feedback:
            return vm.pendingCopyText != nil ? 468 : 376
        }
    }

    private var islandHeight: CGFloat {
        switch vm.phase {
        case .hidden:
            return notchHeight
        case .committed:
            return vm.didCompletePulse ? notchHeight + 4 : notchHeight
        case .listeningCompact:
            return notchHeight + 2
        case .listeningExpanded:
            return notchHeight + transcriptTrayHeight + 10
        case .refining:
            return notchHeight + 8
        case .feedback:
            return notchHeight + (vm.pendingCopyText != nil ? 86 : 38)
        }
    }

    private var descentProgress: CGFloat {
        min(1.0, max(0, islandHeight - notchHeight) / 14.0)
    }

    private var isTrayVisible: Bool {
        switch vm.phase {
        case .listeningExpanded, .feedback: return true
        default: return false
        }
    }

    private var widthAnimation: Animation {
        if reduceMotion { return .easeInOut(duration: 0.12) }
        switch vm.phase {
        case .listeningCompact: return .spring(response: 0.24, dampingFraction: 0.78)
        case .listeningExpanded: return .spring(response: 0.26, dampingFraction: 0.80)
        case .refining: return .spring(response: 0.24, dampingFraction: 0.86)
        case .feedback: return .spring(response: 0.28, dampingFraction: 0.82)
        case .committed, .hidden: return .smooth(duration: 0.15)
        }
    }

    private var heightAnimation: Animation {
        if reduceMotion { return .easeInOut(duration: 0.12) }
        switch vm.phase {
        case .listeningExpanded: return .spring(response: 0.26, dampingFraction: 0.86)
        case .feedback: return .spring(response: 0.28, dampingFraction: 0.84)
        case .committed, .hidden: return .smooth(duration: 0.15)
        default: return .spring(response: 0.24, dampingFraction: 0.84)
        }
    }

    private var shape: NotchIslandShape {
        NotchIslandShape(topRadius: topShoulder, bottomRadius: descentProgress > 0.15 ? 22 : 13)
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear
            ZStack(alignment: .top) {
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

                ambientGlow.clipShape(shape)

                VStack(spacing: 0) {
                    wingHeader.frame(height: notchHeight)
                    if isTrayVisible {
                        trayContent
                            .transition(
                                .asymmetric(
                                    insertion: .opacity
                                        .combined(with: .scale(scale: 0.96, anchor: .top))
                                        .combined(with: .offset(y: -3)),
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
        .onChange(of: vm.phase) { _, nextPhase in
            if nextPhase == .hidden || nextPhase == .listeningCompact {
                transcriptTrayHeight = 38
            }
        }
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
                .mask(LinearGradient(colors: [Color.clear, Color.black], startPoint: .top, endPoint: .bottom))
                .allowsHitTesting(false)
                .animation(.easeOut(duration: 0.16), value: energy)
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
            AuroraBeamBorder(shape: shape, reduceMotion: reduceMotion).allowsHitTesting(false)
        } else if vm.isConnecting && (vm.phase == .listeningCompact || vm.phase == .listeningExpanded) {
            AuroraBeamBorder(shape: shape, reduceMotion: reduceMotion)
                .opacity(0.45)
                .allowsHitTesting(false)
        }
    }

    private var wingHeader: some View {
        HStack(spacing: 0) {
            if vm.phase == .committed && vm.didCompletePulse {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Color(red: 0.24, green: 0.88, blue: 0.56))
                    .frame(width: 24, alignment: .leading)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
                Spacer(minLength: max(84, notchWidth - 40))
            } else if vm.phase != .hidden && vm.phase != .committed {
                SpectrumBarsView(frame: vm.spectrum, isCompact: vm.phase == .listeningCompact)
                    .frame(width: 56, alignment: .leading)
                    .transition(.opacity.combined(with: .scale(scale: 0.84)))
                Spacer(minLength: max(84, notchWidth - 26))
                rightWing
                    .frame(width: 48, alignment: .trailing)
                    .transition(.opacity.combined(with: .scale(scale: 0.84)))
            }
        }
    }

    @ViewBuilder
    private var rightWing: some View {
        if vm.isLatched && (vm.phase == .listeningCompact || vm.phase == .listeningExpanded) {
            StopControlButton(action: onStopTapped)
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
            MultilineTranscriptView(
                preview: vm.preview,
                maxHeight: Self.expandedMaxTrayHeight
            ) { measured in
                transcriptTrayHeight = measured
            }
            .padding(.top, 2)
        case .feedback(let message, let tone):
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: iconName(for: tone))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(iconColor(for: tone))
                    Text(message)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.92))
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    if vm.pendingCopyText != nil {
                        IslandCopyButton(action: onCopyTapped)
                    }
                }
                if let copyText = vm.pendingCopyText {
                    Text(copyText)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.72))
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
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
