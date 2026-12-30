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
        return hovered ? 0.45 : 0
    }

    private var timelinePaused: Bool {
        reduceMotion || (!isActive && !settling)
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: timelinePaused)) { ctx in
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
                    try? await Task.sleep(for: .milliseconds(560))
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
                let width = proxy.size.width * (compact ? 0.56 : 0.68)
                let center = UnitPoint(x: compact ? 0.84 : 0.75, y: 0.50)
                RadialGradient(
                    colors: [
                        Color.indigo.opacity(0.62 + 0.24 * Double(sample.level)),
                        Color.blue.opacity(0.18 + 0.16 * Double(sample.low)),
                        .clear
                    ],
                    center: center,
                    startRadius: 0,
                    endRadius: width * (0.58 + 0.12 * sample.level)
                )
                SymmetricalVoiceWave(sample: sample, hoverLift: hoverLift)
                    .drawingGroup()
                    .frame(width: width, height: proxy.size.height)
                    .mask {
                        LinearGradient(
                            colors: [.clear, .black.opacity(0.78), .black, .black.opacity(0.86)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    }
                    .offset(x: proxy.size.width - width)
                    .animation(reduceMotion ? nil : .smooth(duration: 0.45), value: hoverLift)
            }
            .opacity(contrast == .increased ? 0.6 : 1)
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
        let dt = lastDate.map { min(max(now.timeIntervalSince($0), 0), 0.05) } ?? (1.0 / 30.0)
        lastDate = now

        let target = targetSample(phase: phase, spectrum: spectrum, noAudio: noAudio)
        sample.activity = smooth(sample.activity, toward: target.activity, dt: dt, attack: 6.5, release: 3.6)
        sample.level = smooth(sample.level, toward: target.level, dt: dt, attack: 8.0, release: 3.8)
        sample.low = smooth(sample.low, toward: target.low, dt: dt, attack: 7.5, release: 3.6)
        sample.mid = smooth(sample.mid, toward: target.mid, dt: dt, attack: 8.5, release: 4.0)
        sample.high = smooth(sample.high, toward: target.high, dt: dt, attack: 9.0, release: 4.4)

        let speed = 0.72 + Double(sample.level) * 1.10
        sample.phase += dt * speed * max(0.35, Double(sample.activity))
        return sample
    }

    private func targetSample(
        phase: IslandPhase,
        spectrum: AudioSpectrumFrame,
        noAudio: Bool
    ) -> WaveSample {
        if phase == .refining {
            return WaveSample(phase: 0, activity: 0.62, level: 0.24, low: 0.22, mid: 0.20, high: 0.14)
        }
        guard phase.isListening else { return .rest }
        guard spectrum.isAudioAlive && !noAudio else {
            return WaveSample(phase: 0, activity: 0.30, level: 0.04, low: 0.04, mid: 0.03, high: 0.02)
        }
        let low = perceptual(average(spectrum.bands, range: 0..<2))
        let mid = perceptual(average(spectrum.bands, range: 2..<5))
        let high = perceptual(average(spectrum.bands, range: 5..<7))
        let weighted = Double(low) * 0.30 + Double(mid) * 0.48 + Double(high) * 0.22
        let level = perceptual(max(Double(spectrum.level) * 0.85, weighted))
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
        return CGFloat(pow(clamped, 0.78))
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

private struct SymmetricalVoiceWave: View, Animatable {
    let sample: WaveSample
    var hoverLift: CGFloat

    nonisolated var animatableData: CGFloat {
        get { hoverLift }
        set { hoverLift = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let midY = size.height * 0.50
            let spectrum = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [IslandPalette.ice, IslandPalette.sky, IslandPalette.violet]),
                startPoint: CGPoint(x: 0, y: midY),
                endPoint: CGPoint(x: size.width, y: midY)
            )
            let axisShading = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [.clear, .white.opacity(0.32), .white.opacity(0.46), .clear]),
                startPoint: CGPoint(x: 0, y: midY),
                endPoint: CGPoint(x: size.width, y: midY)
            )

            var axis = Path()
            axis.move(to: CGPoint(x: 0, y: midY))
            axis.addLine(to: CGPoint(x: size.width, y: midY))
            context.stroke(axis, with: axisShading, lineWidth: 0.85)

            context.blendMode = .plusLighter
            let outer = envelopePaths(in: size, midY: midY, scale: 1.0, phaseShift: 0)
            let inner = envelopePaths(in: size, midY: midY, scale: 0.62, phaseShift: 0.72)

            context.drawLayer { glow in
                glow.addFilter(.blur(radius: 9))
                glow.opacity = 0.24 + 0.28 * Double(sample.level)
                glow.fill(outer.filled, with: spectrum)
            }

            context.opacity = 0.14 + 0.16 * Double(sample.level)
            context.fill(outer.filled, with: spectrum)
            context.opacity = 0.12 + 0.12 * Double(sample.mid)
            context.fill(inner.filled, with: spectrum)

            context.opacity = 0.55 + 0.35 * Double(sample.level)
            context.stroke(outer.upper, with: spectrum, lineWidth: 1.55)
            context.stroke(outer.lower, with: spectrum, lineWidth: 1.55)

            context.opacity = 0.30 + 0.26 * Double(sample.mid)
            context.stroke(inner.upper, with: spectrum, lineWidth: 1.0)
            context.stroke(inner.lower, with: spectrum, lineWidth: 1.0)

            context.opacity = 0.42 + 0.26 * Double(sample.level)
            context.stroke(outer.upper, with: .color(.white.opacity(0.65)), lineWidth: 0.6)
            context.stroke(outer.lower, with: .color(.white.opacity(0.65)), lineWidth: 0.6)
        }
    }

    private struct VoiceWavePaths {
        let upper: Path
        let lower: Path
        let filled: Path
    }

    private func envelopePaths(
        in size: CGSize,
        midY: CGFloat,
        scale: Double,
        phaseShift: Double
    ) -> VoiceWavePaths {
        let steps = 48
        let maxHalf = Double(size.height) * 0.42 * scale
        let restAmp = 0.10 + 0.08 * Double(hoverLift)
        let activeBase = 0.08 + 0.76 * Double(sample.level)
        let overallAmp = restAmp * (1.0 - Double(sample.activity)) + activeBase * Double(sample.activity)

        var upperPoints: [CGPoint] = []
        var lowerPoints: [CGPoint] = []
        upperPoints.reserveCapacity(steps + 1)
        lowerPoints.reserveCapacity(steps + 1)

        for step in 0...steps {
            let progress = Double(step) / Double(steps)
            let x = size.width * CGFloat(progress)
            let window = pow(sin(.pi * progress), 1.45)

            // Gentle, calm symmetrical breathing + smooth low/mid voice shaping around midY.
            let body = 0.62 + 0.22 * cos(2.0 * .pi * (progress - 0.5) * 1.15)
            let slowDrift = 0.16 * (0.35 + 0.65 * Double(sample.mid))
                * sin(2.0 * .pi * 1.65 * progress - sample.phase * 1.45 + phaseShift)
            let softHarmonic = 0.08 * Double(sample.high)
                * sin(2.0 * .pi * 2.85 * progress + sample.phase * 1.9 - phaseShift)
            let modulation = max(0.22, body + Double(sample.activity) * (slowDrift + softHarmonic))
            let displacement = CGFloat(min(maxHalf, maxHalf * overallAmp * window * modulation))

            upperPoints.append(CGPoint(x: x, y: midY - displacement))
            lowerPoints.append(CGPoint(x: x, y: midY + displacement))
        }

        let upper = smoothPath(through: upperPoints)
        let lower = smoothPath(through: lowerPoints)
        var filled = upper
        for point in lowerPoints.reversed() {
            filled.addLine(to: point)
        }
        filled.closeSubpath()
        return VoiceWavePaths(upper: upper, lower: lower, filled: filled)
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
