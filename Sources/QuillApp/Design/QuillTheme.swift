import AppKit
import QuillCore
import SwiftUI

enum QuillTheme {
    static let canvas = color(0xF3F5FA, 0x14161F)
    static let surface = color(0xFFFFFF, 0x242836)
    static let inset = color(0xE2E7F3, 0x32374A)
    static let sidebar = color(0xDFE7F7, 0x191D2C)
    static let switchOff = color(0xC5CCD9, 0x4A5168)
    static let edge = color(0xFFFFFF, 0xFFFFFF, lightAlpha: 0.55, darkAlpha: 0.11)
    static let detail = color(0x4E5970, 0xBAC3D6)
    static let accent = color(0x364CD1, 0xA4B9FF)
    static let accentNSColor = dynamicNSColor(0x364CD1, 0xA4B9FF)
    static let violet = color(0x7940C5, 0xC7A4FF)
    static let success = color(0x007456, 0x58DDB8)
    static let caution = color(0x975006, 0xFFBD69)
    static let danger = color(0xBF2945, 0xFF8598)
    static let action = Color(red: 0.25, green: 0.33, blue: 0.88)
    static let actionNSColor = NSColor(srgbRed: 0.25, green: 0.33, blue: 0.88, alpha: 1)
    static let title = Font.system(size: 26, weight: .bold)
    static let heading = Font.system(size: 15.5, weight: .semibold)
    static let label = Font.system(size: 13.5, weight: .medium)
    static let caption = Font.system(size: 12.5)
    static let radius: CGFloat = 20
    static let controlHeight: CGFloat = 38
    static let compactControlHeight: CGFloat = 34

    private static func dynamicNSColor(
        _ light: UInt32,
        _ dark: UInt32,
        lightAlpha: CGFloat = 1,
        darkAlpha: CGFloat = 1
    ) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let value = isDark ? dark : light
            let alpha = isDark ? darkAlpha : lightAlpha
            return NSColor(
                srgbRed: CGFloat(value >> 16) / 255,
                green: CGFloat((value >> 8) & 255) / 255,
                blue: CGFloat(value & 255) / 255,
                alpha: alpha
            )
        }
    }

    private static func color(
        _ light: UInt32,
        _ dark: UInt32,
        lightAlpha: CGFloat = 1,
        darkAlpha: CGFloat = 1
    ) -> Color {
        Color(nsColor: dynamicNSColor(light, dark, lightAlpha: lightAlpha, darkAlpha: darkAlpha))
    }
}

struct QuillVersionBadge: View {
    var compact = true
    var alwaysCapsule = false

    var body: some View {
        let isDev = QuillVersion.isLocalDevLaunch
        if isDev || alwaysCapsule {
            Text(QuillVersion.displayVersionText)
                .font(
                    isDev
                        ? .system(size: compact ? 10 : 11, weight: .semibold, design: .rounded)
                        : QuillTheme.label.monospacedDigit()
                )
                .foregroundStyle(QuillTheme.detail)
                .padding(.horizontal, isDev ? (compact ? 7 : 10) : 12)
                .frame(height: isDev ? (compact ? 19 : 26) : 30)
                .background(QuillTheme.inset.opacity(0.85), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(QuillTheme.edge, lineWidth: 0.6)
                }
        } else {
            Text(QuillVersion.displayVersionText)
                .font(QuillTheme.caption.monospacedDigit())
                .foregroundStyle(QuillTheme.detail)
        }
    }
}

@MainActor
enum BrandLogo {
    static let small: NSImage = load("quill-logo-128")
    static let large: NSImage = load("quill-logo-256")

    private static func load(_ name: String) -> NSImage {
        if let url = Bundle.main.url(forResource: name, withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            return image
        }
        return NSApp.applicationIconImage
    }
}

struct BrandLogoView: View {
    let size: CGFloat
    var large = false

    var body: some View {
        let radius = size * 0.225
        Image(nsImage: large ? BrandLogo.large : BrandLogo.small)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: size, height: size)
            .clipShape(.rect(cornerRadius: radius, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: max(2, size * 0.08), y: max(1, size * 0.04))
            .accessibilityHidden(true)
    }
}

struct WindowMaterial: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    var radius: CGFloat = 0
    var alwaysActive = false

    func makeNSView(context: Context) -> NSVisualEffectView {
        let effect = NSVisualEffectView()
        effect.blendingMode = .behindWindow
        effect.wantsLayer = true
        effect.layer?.cornerCurve = .continuous
        effect.layer?.masksToBounds = true
        return effect
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.state = (alwaysActive || material == .popover || material == .hudWindow)
            ? .active
            : .followsWindowActiveState
        view.material = material
        view.layer?.cornerRadius = radius
    }
}

struct PressFeedback: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let pressed = enabled && configuration.isPressed
        configuration.label
            .brightness(pressed ? -0.07 : (enabled && hovered ? 0.025 : 0))
            .opacity(enabled ? 1 : 0.5)
            .scaleEffect(pressed && !reduceMotion ? 0.975 : 1)
            .animation(reduceMotion ? nil : .smooth(duration: 0.14), value: pressed)
            .onHover { hovered = $0 }
    }
}

struct ToolbarFeedback: Equatable {
    let symbol: String
    let color: Color
    var spins = false
}

struct ToolbarAction: View {
    let title: String
    let symbol: String
    var fill: Color = QuillTheme.surface.opacity(0.76)
    var tint: Color?
    var feedback: (() -> ToolbarFeedback)?
    let action: () -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var activeFeedback: ToolbarFeedback?
    @State private var spinDegrees = 0.0
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        let currentSymbol = activeFeedback?.symbol ?? symbol
        let currentColor = activeFeedback?.color ?? tint ?? QuillTheme.detail
        let ringColor = activeFeedback.map { $0.color.opacity(0.55) } ?? QuillTheme.edge
        Button {
            action()
            triggerFeedback()
        } label: {
            Label(title, systemImage: currentSymbol)
                .labelStyle(.iconOnly)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(currentColor)
                .rotationEffect(.degrees(spinDegrees))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 36, height: 36)
                .background {
                    Group {
                        Circle().fill(reduceTransparency ? QuillTheme.surface : fill)
                        #if compiler(>=6.2)
                        if #available(macOS 26, *), !reduceTransparency {
                            Color.clear.glassEffect(.regular.interactive(!reduceMotion), in: .circle)
                        }
                        #endif
                    }
                    .allowsHitTesting(false)
                }
                .overlay {
                    Circle()
                        .strokeBorder(ringColor, lineWidth: activeFeedback == nil ? 0.7 : 1.0)
                        .allowsHitTesting(false)
                }
                .contentShape(Circle())
        }
        .buttonStyle(PressFeedback())
        .help(title)
        .onDisappear { resetTask?.cancel() }
    }

    private func triggerFeedback() {
        guard let next = feedback?() else { return }
        resetTask?.cancel()
        if next.spins && !reduceMotion {
            withAnimation(.easeInOut(duration: 0.42)) { spinDegrees += 360 }
        }
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.16)) {
            activeFeedback = next
        }
        resetTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.2)) {
                activeFeedback = nil
            }
        }
    }
}

extension EngineMode {
    var shortName: String {
        switch self {
        case .rtOnly: "实时"
        case .batchOnly: "批量"
        case .hybrid: "双擎"
        }
    }

    var title: String {
        switch self {
        case .rtOnly: "实时听写"
        case .batchOnly: "批量转写"
        case .hybrid: "双擎听写"
        }
    }

    var symbol: String {
        switch self {
        case .rtOnly: "waveform"
        case .batchOnly: "doc.text"
        case .hybrid: "square.2.layers.3d"
        }
    }
}

extension HybridMergeStrategy {
    var title: String {
        switch self {
        case .llmMerge: "LLM 融合"
        case .decisionSelect: "逐句优选"
        case .preferBatch: "优先 Batch"
        }
    }
}

extension WarmConnectionStatus {
    var title: String {
        switch self {
        case .ready: "已预热"
        case .connecting: "预热中…"
        case .reused: "已复用"
        case .cold: "待机"
        }
    }

    var color: Color {
        switch self {
        case .ready, .reused: QuillTheme.success
        case .connecting: QuillTheme.caution
        case .cold: QuillTheme.detail
        }
    }
}

extension IslandPhase {
    var isListening: Bool {
        self == .listeningCompact || self == .listeningExpanded
    }
}
