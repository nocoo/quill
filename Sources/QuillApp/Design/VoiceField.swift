import QuillCore
import SwiftUI

struct VoiceField: View {
    let island: IslandViewModel
    let compact: Bool
    let hovered: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var motion = WaveMotionState()
    @State private var settling = false
    @State private var settleTask: Task<Void, Never>?

    private var isActive: Bool {
        island.phase.isListening || island.phase == .refining
    }

    private var hoverLift: CGFloat {
        if reduceMotion || isActive { return 0 }
        return hovered ? 0.65 : 0
    }

    private var timelinePaused: Bool {
        reduceMotion || (!isActive && !settling)
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: timelinePaused)) { ctx in
            let sample = motion.advance(
                to: ctx.date,
                phase: island.phase,
                spectrum: island.spectrum,
                noAudio: island.noAudioWarning,
                reduceMotion: reduceMotion
            )
            backdrop(sample: sample)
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
                    try? await Task.sleep(for: .milliseconds(480))
                    guard !Task.isCancelled else { return }
                    settling = false
                    motion.resetToRest()
                }
            } else {
                motion.resetToRest()
            }
        }
        .onDisappear {
            settleTask?.cancel()
            settling = false
            motion.resetToRest()
        }
    }

    private func backdrop(sample: WaveSample) -> some View {
        ZStack(alignment: .trailing) {
            LinearGradient(
                colors: [Color(red: 0.05, green: 0.09, blue: 0.21), Color(red: 0.11, green: 0.16, blue: 0.42)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            GeometryReader { proxy in
                let width = proxy.size.width * (compact ? 0.52 : 0.68)
                let center = UnitPoint(x: compact ? 0.90 : 0.77, y: 0.53)
                RadialGradient(
                    colors: [
                        Color.indigo.opacity(0.78 + 0.20 * Double(sample.level)),
                        Color.blue.opacity(0.24 + 0.16 * Double(sample.low)),
                        .clear
                    ],
                    center: center,
                    startRadius: 0,
                    endRadius: width * (0.60 + 0.10 * sample.level)
                )
                WaveThreads(sample: sample, hoverLift: hoverLift)
                    .drawingGroup()
                    .frame(width: width, height: proxy.size.height)
                    .mask {
                        LinearGradient(
                            colors: [.clear, .black.opacity(0.72), .black, .black],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    }
                    .offset(x: proxy.size.width - width)
                    .animation(reduceMotion ? nil : .smooth(duration: 0.45), value: hoverLift)
            }
            .opacity(contrast == .increased ? 0.55 : 1)
        }
    }
}

private struct WaveSample {
    var phase: Double
    var activity: CGFloat
    var level: CGFloat
    var low: CGFloat
    var mid: CGFloat
    var high: CGFloat

    static let rest = WaveSample(phase: 0, activity: 0, level: 0, low: 0, mid: 0, high: 0)
}

@MainActor
private final class WaveMotionState {
    private var lastDate: Date?
    private var sample = WaveSample.rest

    func resetToRest() {
        lastDate = nil
        sample = .rest
    }

    func advance(
        to now: Date,
        phase: IslandPhase,
        spectrum: AudioSpectrumFrame,
        noAudio: Bool,
        reduceMotion: Bool
    ) -> WaveSample {
        guard !reduceMotion else {
            sample = .rest
            lastDate = nil
            return sample
        }
        let dt = lastDate.map { min(max(now.timeIntervalSince($0), 0), 0.05) } ?? (1.0 / 60.0)
        lastDate = now

        let target = targetSample(phase: phase, spectrum: spectrum, noAudio: noAudio)
        sample.activity = smooth(sample.activity, toward: target.activity, dt: dt, attack: 10, release: 5.5)
        sample.level = smooth(sample.level, toward: target.level, dt: dt, attack: 18, release: 7.5)
        sample.low = smooth(sample.low, toward: target.low, dt: dt, attack: 16, release: 7.0)
        sample.mid = smooth(sample.mid, toward: target.mid, dt: dt, attack: 20, release: 8.5)
        sample.high = smooth(sample.high, toward: target.high, dt: dt, attack: 24, release: 10.5)

        let speed = 1.15 + Double(sample.level) * 2.5 + Double(sample.high) * 0.9
        sample.phase += dt * speed * Double(sample.activity)
        return sample
    }

    private func targetSample(
        phase: IslandPhase,
        spectrum: AudioSpectrumFrame,
        noAudio: Bool
    ) -> WaveSample {
        if phase == .refining {
            return WaveSample(phase: 0, activity: 0.72, level: 0.30, low: 0.28, mid: 0.24, high: 0.12)
        }
        guard phase.isListening else { return .rest }
        guard spectrum.isAudioAlive && !noAudio else {
            return WaveSample(phase: 0, activity: 0.32, level: 0.04, low: 0.04, mid: 0.03, high: 0.01)
        }
        let low = perceptual(average(spectrum.bands, range: 0..<2))
        let mid = perceptual(average(spectrum.bands, range: 2..<5))
        let high = perceptual(average(spectrum.bands, range: 5..<7))
        let rawLevel = max(Double(spectrum.level) * 1.45, Double(low + mid + high) / 3.0)
        let level = perceptual(rawLevel)
        return WaveSample(phase: 0, activity: 1, level: level, low: low, mid: mid, high: high)
    }

    private func average(_ bands: [Float], range: Range<Int>) -> Double {
        let valid = range.filter { bands.indices.contains($0) }
        guard !valid.isEmpty else { return 0 }
        let sum = valid.reduce(0.0) { $0 + Double(bands[$1]) }
        return sum / Double(valid.count)
    }

    private func perceptual(_ value: Double) -> CGFloat {
        let clamped = min(1, max(0, value))
        return CGFloat(pow(clamped, 0.65))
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

private struct WaveThreads: View, Animatable {
    let sample: WaveSample
    var hoverLift: CGFloat

    nonisolated var animatableData: CGFloat {
        get { hoverLift }
        set { hoverLift = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let spectrum = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [.cyan, .mint, .cyan, .blue, .indigo, .purple, .pink]),
                startPoint: .zero,
                endPoint: CGPoint(x: size.width, y: 0)
            )
            context.blendMode = .plusLighter
            for reverse in [false, true] {
                let spine = curve(in: size, spread: 0, reverse: reverse)
                context.drawLayer { glow in
                    glow.addFilter(.blur(radius: 10))
                    glow.opacity = 0.54 + 0.18 * Double(sample.level)
                    glow.stroke(spine, with: spectrum, lineWidth: size.height * (0.15 + 0.04 * sample.low))
                }
                for strand in 0...16 {
                    let spread = CGFloat(strand) / 16
                    let line = curve(in: size, spread: spread, reverse: reverse)
                    context.opacity = 0.13 + 0.50 * pow(1 - Double(spread), 3.8)
                    context.stroke(line, with: spectrum, lineWidth: strand == 0 ? 1.7 : 0.72)
                }
                context.opacity = 0.85
                context.stroke(spine, with: .color(.white.opacity(0.72)), lineWidth: 0.68)
            }
        }
    }

    private func curve(in size: CGSize, spread: CGFloat, reverse: Bool) -> Path {
        let steps = 36
        let xShift: CGFloat = reverse ? -0.07 : 0
        let sign: CGFloat = reverse ? -0.84 : 1
        let revPhase: Double = reverse ? 1.45 : 0
        let act = Double(sample.activity)
        let spreadD = Double(spread)
        let fan = (0.19 + 0.08 * Double(hoverLift) + 0.16 * Double(sample.mid) + 0.08 * Double(sample.level)) * spreadD

        var points: [CGPoint] = []
        points.reserveCapacity(steps + 1)
        for step in 0...steps {
            let progress = Double(step) / Double(steps)
            let env = pow(sin(.pi * progress), 1.15)
            let restLift = 1.0 + 0.22 * Double(hoverLift)
            let base = (0.24 * restLift) * sin(2 * .pi * progress - 0.65 + spreadD * 0.42) * (0.42 + 0.58 * env)
            let primary = (0.045 + 0.23 * Double(sample.low))
                * sin(2 * .pi * 1.35 * progress - sample.phase * 2.1 + revPhase - spreadD * 0.55)
            let formant = (0.022 + 0.16 * Double(sample.mid))
                * sin(2 * .pi * 2.55 * progress - sample.phase * 3.4 - revPhase * 0.65 + spreadD * 0.95)
            let flutter = (0.008 + 0.085 * Double(sample.high))
                * sin(2 * .pi * 4.5 * progress + sample.phase * 5.2 + spreadD * 2.1)
            let fanOffset = fan * cos(.pi * progress * 1.15 - 0.35 + sample.phase * 0.6 * act)
            let wave = act * env * (primary + formant + flutter)
            let rawY = (base * (1.0 - 0.22 * act) + wave + fanOffset) * Double(sign)
            let boundedY = 0.42 * tanh(rawY / 0.42)
            points.append(CGPoint(
                x: size.width * (CGFloat(progress) * 1.12 + xShift),
                y: size.height * (0.52 + CGFloat(boundedY))
            ))
        }
        return smoothPath(through: points)
    }

    private func smoothPath(through points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        guard points.count > 2 else {
            if let last = points.last { path.addLine(to: last) }
            return path
        }
        for idx in 1..<(points.count - 1) {
            let prev = points[idx]
            let next = points[idx + 1]
            let mid = CGPoint(x: (prev.x + next.x) * 0.5, y: (prev.y + next.y) * 0.5)
            path.addQuadCurve(to: mid, control: prev)
        }
        if let last = points.last { path.addLine(to: last) }
        return path
    }
}
