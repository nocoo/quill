import QuillCore
import SwiftUI

struct VoiceField: View {
    let island: IslandViewModel
    let compact: Bool
    let hovered: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var motion = GlacierWaveformMotion(columns: GlacierWaveformStyle.hero.columns)
    @State private var settling = false
    @State private var settleTask: Task<Void, Never>?

    private var isActive: Bool {
        island.phase.isListening || island.phase == .refining
    }

    private var isAlive: Bool {
        island.phase == .refining || (island.spectrum.isAudioAlive && !island.noAudioWarning)
    }

    private var hoverLift: Double {
        if reduceMotion || isActive { return 0 }
        return hovered ? 0.65 : 0
    }

    private var timelinePaused: Bool {
        reduceMotion || (!isActive && !settling)
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: timelinePaused)) { ctx in
            let snapshot = motion.advance(
                to: ctx.date,
                phase: island.phase,
                spectrum: island.spectrum,
                alive: isAlive,
                hoverLift: hoverLift,
                reduceMotion: reduceMotion
            )
            backdrop(snapshot: snapshot)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: isActive) { _, active in
            settleTask?.cancel()
            if active {
                settling = false
            } else if !reduceMotion {
                settling = true
                settleTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(550))
                    guard !Task.isCancelled else { return }
                    settling = false
                    motion.reset()
                }
            } else {
                motion.reset()
            }
        }
        .onDisappear {
            settleTask?.cancel()
            settling = false
            motion.reset()
        }
    }

    private func backdrop(snapshot: GlacierWaveformSnapshot) -> some View {
        ZStack(alignment: .trailing) {
            LinearGradient(
                colors: [Color(red: 0.05, green: 0.09, blue: 0.21), Color(red: 0.11, green: 0.16, blue: 0.42)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            GeometryReader { proxy in
                let trailingInset: CGFloat = compact ? 14 : 22
                let waveWidth = compact
                    ? max(144, proxy.size.width - 196)
                    : max(180, proxy.size.width * 0.54)
                let center = UnitPoint(x: compact ? 0.78 : 0.74, y: 0.50)

                RadialGradient(
                    colors: [
                        Color(red: 0.282, green: 0.698, blue: 1.0).opacity(0.14 + 0.16 * snapshot.level),
                        Color(red: 0.149, green: 0.345, blue: 0.910).opacity(0.08 + 0.10 * snapshot.level),
                        .clear
                    ],
                    center: center,
                    startRadius: 2,
                    endRadius: waveWidth * (0.64 + 0.10 * snapshot.level)
                )

                GlacierWaveformCanvas(snapshot: snapshot, style: .hero)
                    .frame(width: waveWidth, height: proxy.size.height)
                    .mask {
                        LinearGradient(
                            colors: [.clear, .black.opacity(0.82), .black, .black],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    }
                    .offset(x: proxy.size.width - waveWidth - trailingInset)
                    .animation(reduceMotion ? nil : .smooth(duration: 0.32), value: hoverLift)
            }
            .opacity(contrast == .increased ? 0.62 : 1)
        }
    }
}
