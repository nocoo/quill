import QuillCore
import SwiftUI

struct LatencyTrends: View {
    let vm: SettingsViewModel
    var compact = false

    var body: some View {
        HStack(spacing: compact ? 12 : 22) {
            LatencyMetric(
                name: compact ? "收尾" : "收尾耗时",
                annotation: vm.telemetry.peakPrimaryMs.map { "峰值 \($0) ms" },
                value: vm.telemetry.latestPrimaryMs,
                samples: vm.telemetry.primarySamples,
                caption: primaryCaption,
                tint: QuillTheme.accent,
                compact: compact
            )
            Divider()
            LatencyMetric(
                name: compact ? "精校" : "批量与精校",
                annotation: compact ? vm.config.hybridMergeStrategy.title :
                    vm.telemetry.peakSecondaryMs.map { "峰值 \($0) ms" },
                value: vm.telemetry.latestSecondaryMs,
                samples: vm.telemetry.secondarySamples,
                caption: secondaryCaption,
                tint: QuillTheme.violet,
                compact: compact
            )
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var primaryCaption: String {
        guard let first = vm.telemetry.latestFirstTextMs else {
            return vm.recentLatencies.last?.strategyLabel ?? "听写结束后更新"
        }
        return "\(vm.telemetry.latestReused ? "复用" : "新建") · 首字 \(first) ms"
    }

    private var secondaryCaption: String {
        let batch = vm.telemetry.latestBatchMs.map { "Batch \($0) ms" }
        let llm = vm.telemetry.latestLLMMs.map { "LLM \($0) ms" }
        if compact {
            if llm != nil { return vm.config.llmModel }
            if batch != nil { return "\(vm.activeProviderShortName) Batch" }
        }
        let details = [batch, llm].compactMap { $0 }
        return details.isEmpty ? "批量或双擎后更新" : details.joined(separator: " · ")
    }
}

private struct LatencyMetric: View {
    let name: String
    let annotation: String?
    let value: Int?
    let samples: [Int]
    let caption: String
    let tint: Color
    let compact: Bool
    @State private var hovered: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var displayedValue: Int? {
        guard let hovered, samples.indices.contains(hovered) else { return value }
        return samples[hovered]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 5 : 8) {
            HStack {
                Text(name).font(QuillTheme.label)
                Spacer(minLength: 0)
                if let annotation {
                    Text(annotation)
                        .font(QuillTheme.caption.monospacedDigit())
                        .foregroundStyle(QuillTheme.detail)
                        .lineLimit(1)
                }
            }
            HStack(alignment: .center, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(displayedValue.map(String.init) ?? "—")
                        .font(.system(size: compact ? 22 : 29, weight: .semibold, design: .rounded).monospacedDigit())
                        .contentTransition(.numericText())
                        .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: value)
                    if displayedValue != nil {
                        Text("ms").font(QuillTheme.caption).foregroundStyle(QuillTheme.detail)
                    }
                }
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: compact ? 76 : 108, alignment: .leading)
                curve
            }
            Text(hovered.map { "样本 \($0 + 1) / \(samples.count)" } ?? caption)
                .font(QuillTheme.caption.monospacedDigit())
                .foregroundStyle(QuillTheme.detail)
                .lineLimit(1)
                .help(caption)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .onChange(of: samples) { hovered = nil }
    }

    private var curve: some View {
        GeometryReader { geometry in
            Canvas { context, size in
                let points = positions(in: size)
                guard let first = points.first, let last = points.last else {
                    var path = Path()
                    path.move(to: CGPoint(x: 0, y: size.height / 2))
                    path.addLine(to: CGPoint(x: size.width, y: size.height / 2))
                    context.stroke(path, with: .color(tint.opacity(0.4)), style: StrokeStyle(dash: [3, 4]))
                    return
                }
                var path = Path()
                path.move(to: first)
                for (from, to) in zip(points, points.dropFirst()) {
                    let midX = (from.x + to.x) / 2
                    path.addCurve(to: to, control1: CGPoint(x: midX, y: from.y), control2: CGPoint(x: midX, y: to.y))
                }
                context.stroke(path, with: .color(tint), lineWidth: 1.7)
                path.addLine(to: CGPoint(x: last.x, y: size.height))
                path.addLine(to: CGPoint(x: first.x, y: size.height))
                let fill = Gradient(colors: [tint.opacity(0.26), tint.opacity(0)])
                let end = CGPoint(x: 0, y: size.height)
                context.fill(path, with: .linearGradient(fill, startPoint: .zero, endPoint: end))
                let dot = points[min(hovered ?? points.count - 1, points.count - 1)]
                let box = CGRect(x: dot.x - 2.5, y: dot.y - 2.5, width: 5, height: 5)
                context.fill(Path(ellipseIn: box.insetBy(dx: -3, dy: -3)), with: .color(tint.opacity(0.18)))
                context.fill(Path(ellipseIn: box), with: .color(tint))
            }
            .onContinuousHover { phase in
                guard case .active(let location) = phase, !samples.isEmpty else {
                    hovered = nil
                    return
                }
                let fraction = (location.x - 6) / max(1, geometry.size.width - 12)
                hovered = Int((min(1, max(0, fraction)) * CGFloat(samples.count - 1)).rounded())
            }
        }
        .frame(height: compact ? 32 : 46)
        .accessibilityHidden(true)
    }

    private func positions(in size: CGSize) -> [CGPoint] {
        guard let high = samples.max(), let low = samples.min() else { return [] }
        return samples.indices.map { index in
            let ratio = high == low ? 0.5 : CGFloat(samples[index] - low) / CGFloat(high - low)
            let position = samples.count < 2 ? 0.5 : CGFloat(index) / CGFloat(samples.count - 1)
            return CGPoint(x: 6 + position * (size.width - 12), y: 6 + (1 - ratio) * (size.height - 12))
        }
    }
}
