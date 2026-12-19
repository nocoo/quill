import QuillCore
import SwiftUI

struct NotchIslandView: View {
    let vm: IslandViewModel
    let onStopTapped: () -> Void
    let onCopyTapped: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var transcriptTrayHeight: CGFloat = 38

    static let expandedMaxTrayHeight: CGFloat = 156
    static let innerHorizontalInset: CGFloat = 14
    static let feedbackCopyTrayHeight: CGFloat = 84
    static let feedbackCompactTrayHeight: CGFloat = 38

    private var notchWidth: CGFloat { CGFloat(vm.geometry?.notchWidth ?? 186) }
    private var notchHeight: CGFloat { CGFloat(vm.geometry?.notchHeight ?? 36) }
    private var topShoulder: CGFloat {
        vm.geometry?.isNotched == false ? 0 : CGFloat(vm.geometry?.topShoulderRadius ?? 12)
    }
    private var contentHorizontalPadding: CGFloat { topShoulder + Self.innerHorizontalInset }
    private var hasRefiningTranscript: Bool { vm.phase == .refining && !vm.preview.combined.isEmpty }

    private var islandWidth: CGFloat {
        switch vm.phase {
        case .hidden:
            return notchWidth + topShoulder * 2
        case .committed:
            return vm.didCompletePulse ? notchWidth + 92 : notchWidth + topShoulder * 2
        case .listeningCompact:
            return notchWidth + 152
        case .refining:
            return hasRefiningTranscript ? min(520, max(420, notchWidth + 260)) : notchWidth + 152
        case .listeningExpanded:
            return min(520, max(420, notchWidth + 260))
        case .feedback:
            return vm.pendingCopyText != nil ? 468 : 376
        }
    }

    private var islandHeight: CGFloat {
        switch vm.phase {
        case .hidden, .committed, .listeningCompact:
            return notchHeight
        case .listeningExpanded:
            return notchHeight + transcriptTrayHeight
        case .refining:
            return hasRefiningTranscript ? notchHeight + transcriptTrayHeight : notchHeight
        case .feedback:
            let tray = vm.pendingCopyText != nil ? Self.feedbackCopyTrayHeight : Self.feedbackCompactTrayHeight
            return notchHeight + tray
        }
    }

    private var descentProgress: CGFloat {
        min(1.0, max(0, islandHeight - notchHeight) / 14.0)
    }

    private var isTrayVisible: Bool {
        switch vm.phase {
        case .listeningExpanded, .feedback: return true
        case .refining: return hasRefiningTranscript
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
        NotchIslandShape(topRadius: topShoulder, bottomRadius: 12 + 10 * descentProgress)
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
                .padding(.horizontal, contentHorizontalPadding)
                .frame(width: islandWidth, height: islandHeight, alignment: .top)
                .clipShape(shape)

                rimOverlay
                refiningOverlay
            }
            .contentShape(shape)
            .onTapGesture {
                if hasRefiningTranscript {
                    onStopTapped()
                }
            }
            .frame(width: islandWidth, height: islandHeight, alignment: .top)
            .animation(widthAnimation, value: islandWidth)
            .animation(heightAnimation, value: islandHeight)
            .animation(.easeInOut(duration: 0.16), value: vm.phase)
        }
        .frame(
            width: CGFloat(NotchGeometryResolver.panelWidth),
            height: CGFloat(NotchGeometryResolver.panelHeight),
            alignment: .top
        )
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
                .transition(.opacity)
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
            RefiningShimmerBar(reduceMotion: reduceMotion)
                .clipShape(shape)
                .allowsHitTesting(false)
                .transition(.opacity)
        } else if vm.isConnecting && (vm.phase == .listeningCompact || vm.phase == .listeningExpanded) {
            RefiningShimmerBar(reduceMotion: reduceMotion)
                .opacity(0.45)
                .clipShape(shape)
                .allowsHitTesting(false)
                .transition(.opacity)
        }
    }

    private var wingHeader: some View {
        HStack(spacing: 0) {
            if vm.phase == .committed && vm.didCompletePulse {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Color(red: 0.24, green: 0.88, blue: 0.56))
                    .frame(width: 14, height: 14, alignment: .center)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
                Spacer(minLength: 0)
            } else if vm.phase != .hidden && vm.phase != .committed {
                SpectrumBarsView(frame: vm.spectrum, isCompact: vm.phase == .listeningCompact)
                    .opacity(vm.phase == .refining ? 0.42 : 1.0)
                    .transition(.opacity.combined(with: .scale(scale: 0.84)))
                Spacer(minLength: max(40, notchWidth - 16))
                rightWing
                    .transition(.opacity.combined(with: .scale(scale: 0.84)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    @ViewBuilder
    private var rightWing: some View {
        if vm.phase == .refining {
            RefiningDotsView(reduceMotion: reduceMotion)
        } else if vm.isLatched && (vm.phase == .listeningCompact || vm.phase == .listeningExpanded) {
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
        case .listeningExpanded, .refining:
            MultilineTranscriptView(
                preview: vm.preview,
                maxHeight: Self.expandedMaxTrayHeight
            ) { measured in
                transcriptTrayHeight = measured
            }
            .opacity(vm.phase == .refining ? 0.76 : 1.0)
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
            .padding(.top, vm.pendingCopyText != nil ? 4 : 6)
            .padding(.bottom, 14)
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
