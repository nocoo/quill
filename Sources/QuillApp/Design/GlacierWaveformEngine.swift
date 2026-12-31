import QuillCore
import SwiftUI

struct GlacierWaveformSnapshot {
    let values: [Double]
    let peaks: [Double]
    let level: Double

    static func rest(columns: Int) -> GlacierWaveformSnapshot {
        GlacierWaveformSnapshot(
            values: Array(repeating: 0, count: columns),
            peaks: Array(repeating: 0, count: columns),
            level: 0
        )
    }
}

struct GlacierWaveformStyle {
    let columns: Int
    let layers: Int
    let applyEdgeFade: Bool
    let ghostAlpha: Double
    let radiusRatio: Double
    let shadowRadius: CGFloat

    static let hero = GlacierWaveformStyle(
        columns: 19,
        layers: 8,
        applyEdgeFade: true,
        ghostAlpha: 0.032,
        radiusRatio: 0.45,
        shadowRadius: 5.0
    )

    static let island = GlacierWaveformStyle(
        columns: 9,
        layers: 5,
        applyEdgeFade: false,
        ghostAlpha: 0.0,
        radiusRatio: 0.45,
        shadowRadius: 3.2
    )
}

@MainActor
final class GlacierWaveformMotion {
    private let columns: Int
    private var lastDate: Date?
    private var elapsed: Double = 0
    private var values: [Double]
    private var peaks: [Double]
    private var holds: [Double]
    private var level: Double = 0

    init(columns: Int) {
        self.columns = max(1, columns)
        self.values = Array(repeating: 0, count: self.columns)
        self.peaks = Array(repeating: 0, count: self.columns)
        self.holds = Array(repeating: 0, count: self.columns)
    }

    func reset() {
        lastDate = nil
        elapsed = 0
        level = 0
        values = Array(repeating: 0, count: columns)
        peaks = Array(repeating: 0, count: columns)
        holds = Array(repeating: 0, count: columns)
    }

    func advance(
        to now: Date,
        phase: IslandPhase,
        spectrum: AudioSpectrumFrame,
        alive: Bool,
        hoverLift: Double = 0,
        reduceMotion: Bool
    ) -> GlacierWaveformSnapshot {
        if reduceMotion {
            return staticSnapshot(phase: phase, alive: alive, hoverLift: hoverLift)
        }
        let dt = lastDate.map { min(max(now.timeIntervalSince($0), 0.001), 0.05) } ?? (1.0 / 30.0)
        lastDate = now
        elapsed += dt

        let gatedBands = normalizedBands(from: spectrum, active: phase.isListening && alive)
        let targetLevel = computeTargetLevel(phase: phase, alive: alive, bands: gatedBands)
        let lvlRate = targetLevel > level ? 14.0 : 4.6
        level += (targetLevel - level) * min(1.0, dt * lvlRate)

        var stepped = Array(repeating: 0.0, count: columns)
        let signal = StepSignal(
            phase: phase,
            alive: alive,
            bands: gatedBands,
            sigLevel: targetLevel,
            hoverLift: hoverLift
        )
        for col in 0..<columns {
            let target = targetForColumn(col, signal: signal)
            let cur = values[col]
            let rate = target > cur ? 16.5 : 5.2
            stepped[col] = cur + (target - cur) * min(1.0, dt * rate)
        }

        let couple = 0.06
        for col in 0..<columns {
            let left = col > 0 ? stepped[col - 1] : stepped[col]
            let right = col < columns - 1 ? stepped[col + 1] : stepped[col]
            let blended = stepped[col] * (1.0 - couple) + ((left + right) * 0.5) * couple
            values[col] = blended
            if blended >= peaks[col] {
                peaks[col] = blended
                holds[col] = 0.18
            } else if holds[col] > 0 {
                holds[col] -= dt
            } else {
                peaks[col] = max(blended, peaks[col] - dt * 0.76)
            }
        }
        return GlacierWaveformSnapshot(values: values, peaks: peaks, level: level)
    }

    private func staticSnapshot(
        phase: IslandPhase,
        alive: Bool,
        hoverLift: Double
    ) -> GlacierWaveformSnapshot {
        let base: Double = if phase == .refining {
            0.34
        } else if phase.isListening && alive {
            0.42
        } else {
            0.03 + 0.10 * hoverLift
        }
        let vals = (0..<columns).map { col -> Double in
            let colU = columns > 1 ? Double(col) / Double(columns - 1) : 0.5
            let bell = pow(sin(.pi * (0.10 + 0.80 * colU)), 0.68)
            return min(1.0, base * bell)
        }
        return GlacierWaveformSnapshot(values: vals, peaks: vals, level: base)
    }

    private func normalizedBands(from spectrum: AudioSpectrumFrame, active: Bool) -> [Double] {
        guard active else { return Array(repeating: 0, count: 7) }
        return (0..<7).map { idx in
            let raw = spectrum.bands.indices.contains(idx) ? Double(spectrum.bands[idx]) : 0
            // Gate steady low-level room floor (~0.08) so pauses drop crisply to the center axis.
            let gated = max(0.0, raw - 0.08) / 0.92
            return min(1.0, gated)
        }
    }

    private func computeTargetLevel(phase: IslandPhase, alive: Bool, bands: [Double]) -> Double {
        if phase == .refining { return 0.34 }
        guard phase.isListening && alive else { return 0 }
        let avg = bands.reduce(0, +) / Double(bands.count)
        let peak = bands.max() ?? 0
        return min(1.0, max(avg * 1.18, peak * 0.92))
    }

    private struct StepSignal {
        let phase: IslandPhase
        let alive: Bool
        let bands: [Double]
        let sigLevel: Double
        let hoverLift: Double
    }

    private func targetForColumn(_ col: Int, signal: StepSignal) -> Double {
        let colU = columns > 1 ? Double(col) / Double(columns - 1) : 0.5
        let dist = abs(colU * 2.0 - 1.0)
        let bell = pow(sin(.pi * (0.10 + 0.80 * colU)), 0.68)

        if signal.phase == .refining {
            let wave = 0.5 + 0.5 * sin(elapsed * 3.6 - colU * .pi * 2.5)
            return min(1.0, (0.05 + 0.62 * pow(wave, 2.1)) * bell)
        }
        guard signal.phase.isListening && signal.alive else {
            let micro = 0.5 + 0.5 * sin(elapsed * 1.6 - dist * 2.0)
            return min(1.0, (0.015 + 0.025 * micro + 0.14 * signal.hoverLift) * bell)
        }

        let directIdx = min(6, Int(floor(colU * 6.999)))
        let mirrorIdx = min(6, Int(floor((1.0 - dist) * 3.9)))
        let raw = signal.bands[directIdx] * 0.58 + signal.bands[mirrorIdx] * 0.30 + signal.sigLevel * 0.12
        let crest = 0.78 + 0.22 * sin(elapsed * 5.4 + Double(col) * 1.45)
        let punched = pow(max(0.0, raw), 0.82) * 1.38
        return min(1.0, max(0.0, punched * bell * crest))
    }
}

struct GlacierWaveformCanvas: View {
    let snapshot: GlacierWaveformSnapshot
    let style: GlacierWaveformStyle
    var alertTint: Color?

    private struct RGBColor {
        let red: Double
        let green: Double
        let blue: Double
    }

    // Direction 1 (Glacier Ivory): deep cobalt -> azure -> glacier ice -> frost -> pure ivory white.
    private static let glacierStops: [RGBColor] = [
        RGBColor(red: 0.149, green: 0.345, blue: 0.910),
        RGBColor(red: 0.220, green: 0.616, blue: 1.000),
        RGBColor(red: 0.486, green: 0.886, blue: 1.000),
        RGBColor(red: 0.859, green: 0.969, blue: 1.000),
        RGBColor(red: 1.000, green: 1.000, blue: 1.000)
    ]

    private static let shadowGlow = Color(red: 0.282, green: 0.698, blue: 1.000)

    var body: some View {
        Canvas { context, size in
            drawGrid(in: &context, size: size)
        }
        .shadow(
            color: (alertTint ?? Self.shadowGlow).opacity(alertTint == nil ? 0.52 : 0.45),
            radius: style.shadowRadius,
            y: 0
        )
    }

    private func drawGrid(in context: inout GraphicsContext, size: CGSize) {
        let cols = min(style.columns, snapshot.values.count)
        guard cols > 0, size.width > 2, size.height > 2 else { return }

        let insetX: CGFloat = style.applyEdgeFade ? 2 : 1.5
        let usableWidth = size.width - insetX * 2
        let midY = size.height * 0.5
        let maxHalf = Double(size.height) * (style.applyEdgeFade ? 0.43 : 0.47)
        let step = Double(usableWidth) / Double(cols)
        let cellW = min(maxHalf * 0.27, step * 0.64)
        let centerGap = max(1.15, maxHalf * 0.055)
        let pitch = max(2.05, (maxHalf - centerGap) / Double(style.layers))
        let cellH = pitch * 0.57
        let cellGap = pitch - cellH

        for col in 0..<cols {
            let colU = cols > 1 ? Double(col) / Double(cols - 1) : 0.5
            let centerX = Double(insetX) + step * (Double(col) + 0.5)
            let edgeFade = style.applyEdgeFade
                ? (0.45 + 0.55 * pow(sin(.pi * ((Double(col) + 0.5) / Double(cols))), 0.36))
                : 1.0
            let colVal = snapshot.values[col]
            let colPeak = snapshot.peaks[col]

            let colGeometry = ColumnGeometry(
                centerX: centerX,
                midY: Double(midY),
                cellW: cellW,
                cellH: cellH,
                cellGap: cellGap,
                centerGap: centerGap,
                pitch: pitch,
                colU: colU,
                colVal: colVal,
                colPeak: colPeak,
                edgeFade: edgeFade
            )

            drawCenterTick(in: &context, col: colGeometry)
            if alertTint != nil { continue }

            drawColumnLayers(in: &context, col: colGeometry)
        }
    }

    private struct ColumnGeometry {
        let centerX: Double
        let midY: Double
        let cellW: Double
        let cellH: Double
        let cellGap: Double
        let centerGap: Double
        let pitch: Double
        let colU: Double
        let colVal: Double
        let colPeak: Double
        let edgeFade: Double
    }

    private func drawCenterTick(in context: inout GraphicsContext, col: ColumnGeometry) {
        let color: Color = if let alertTint {
            alertTint.opacity(0.72 * col.edgeFade)
        } else {
            glacierColor(colU: col.colU, layerFrac: 0.15, colEnergy: col.colVal)
                .opacity((0.42 + 0.40 * col.colVal) * col.edgeFade)
        }
        let rect = CGRect(x: col.centerX - col.cellW * 0.5, y: col.midY - 0.75, width: col.cellW, height: 1.5)
        context.fill(Path(roundedRect: rect, cornerRadius: 0.75), with: .color(color))
    }

    private func drawColumnLayers(in context: inout GraphicsContext, col: ColumnGeometry) {
        let layers = style.layers
        let activeLayers = col.colVal * Double(layers)
        let peakIdx = min(layers - 1, Int(floor(col.colPeak * Double(layers))))
        let radius = min(col.cellW, col.cellH) * style.radiusRatio

        for layer in 0..<layers {
            let layerFrac = layers > 1 ? Double(layer) / Double(layers - 1) : 1.0
            let fillFrac = min(1.0, max(0.0, activeLayers - Double(layer)))
            let isPeakCap = col.colPeak > 0.14 && layer == peakIdx && fillFrac < 0.42

            let yUp = col.midY - col.centerGap - Double(layer + 1) * col.cellH - Double(layer) * col.cellGap
            let yDn = col.midY + col.centerGap + Double(layer) * col.pitch
            let upRect = CGRect(x: col.centerX - col.cellW * 0.5, y: yUp, width: col.cellW, height: col.cellH)
            let dnRect = CGRect(x: col.centerX - col.cellW * 0.5, y: yDn, width: col.cellW, height: col.cellH)

            if fillFrac <= 0.02 && !isPeakCap {
                if style.ghostAlpha > 0 {
                    let ghost = Color(red: 0.765, green: 0.843, blue: 1.0).opacity(style.ghostAlpha * col.edgeFade)
                    context.fill(Path(roundedRect: upRect, cornerRadius: radius), with: .color(ghost))
                    context.fill(Path(roundedRect: dnRect, cornerRadius: radius), with: .color(ghost))
                }
                continue
            }

            if fillFrac > 0.02 {
                let lumCurve = 0.58 + 0.42 * pow(layerFrac, 0.80)
                let litAlpha = pow(fillFrac, 0.84) * lumCurve * 0.94 * col.edgeFade
                let color = glacierColor(colU: col.colU, layerFrac: layerFrac, colEnergy: col.colVal)
                context.fill(Path(roundedRect: upRect, cornerRadius: radius), with: .color(color.opacity(litAlpha)))
                context.fill(
                    Path(roundedRect: dnRect, cornerRadius: radius),
                    with: .color(color.opacity(litAlpha * 0.91))
                )
            } else if isPeakCap {
                context.fill(
                    Path(roundedRect: upRect, cornerRadius: radius),
                    with: .color(.white.opacity(0.92 * col.edgeFade))
                )
                context.fill(
                    Path(roundedRect: dnRect, cornerRadius: radius),
                    with: .color(.white.opacity(0.74 * col.edgeFade))
                )
            }
        }
    }

    private func glacierColor(colU: Double, layerFrac: Double, colEnergy: Double) -> Color {
        let edgeTint = (colU - 0.5) * 0.08
        let factor = max(0.0, min(1.0, layerFrac * 0.88 + colEnergy * 0.14 + edgeTint))
        let stops = Self.glacierStops
        let scaled = factor * Double(stops.count - 1)
        let lo = min(stops.count - 2, Int(floor(scaled)))
        let frac = scaled - Double(lo)
        let start = stops[lo]
        let end = stops[lo + 1]
        return Color(
            red: start.red + (end.red - start.red) * frac,
            green: start.green + (end.green - start.green) * frac,
            blue: start.blue + (end.blue - start.blue) * frac
        )
    }
}
