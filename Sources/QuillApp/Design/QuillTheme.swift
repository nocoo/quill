import AppKit
import QuillCore
import SwiftUI

enum QuillTheme {
    static let canvas = color(0xF3F5FA, 0x14161F)
    static let surface = color(0xFFFFFF, 0x222531)
    static let inset = color(0xE8ECF5, 0x303445)
    static let sidebar = color(0xE3EAF9, 0x1A1D2B)
    static let detail = color(0x505B71, 0xB6BFD3)
    static let accent = color(0x394ED0, 0xA2B7FF)
    static let violet = color(0x7940C5, 0xC7A4FF)
    static let success = color(0x007456, 0x58DDB8)
    static let caution = color(0x975006, 0xFFBD69)
    static let danger = color(0xBF2945, 0xFF8598)
    static let action = Color(red: 0.25, green: 0.32, blue: 0.86)
    static let title = Font.system(size: 25, weight: .bold)
    static let heading = Font.system(size: 15, weight: .semibold)
    static let label = Font.system(size: 13, weight: .medium)
    static let caption = Font.system(size: 12)
    static let radius: CGFloat = 20

    private static func color(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: CGFloat(value >> 16) / 255,
                green: CGFloat((value >> 8) & 255) / 255,
                blue: CGFloat(value & 255) / 255,
                alpha: 1
            )
        })
    }
}

struct WindowMaterial: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    var radius: CGFloat = 0

    func makeNSView(context: Context) -> NSVisualEffectView {
        let effect = NSVisualEffectView()
        effect.blendingMode = .behindWindow
        effect.wantsLayer = true
        effect.layer?.cornerCurve = .continuous
        effect.layer?.masksToBounds = true
        return effect
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.state = material == .popover ? .active : .followsWindowActiveState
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
            .brightness(pressed ? -0.08 : (enabled && hovered ? 0.025 : 0))
            .opacity(enabled ? 1 : 0.5)
            .scaleEffect(pressed && !reduceMotion ? 0.975 : 1)
            .animation(reduceMotion ? nil : .smooth(duration: 0.14), value: pressed)
            .onHover { hovered = $0 }
    }
}

struct ToolbarAction: View {
    let title: String
    let symbol: String
    var fill: Color = QuillTheme.surface
    let action: () -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(QuillTheme.detail)
                .frame(width: 33, height: 33)
                .background {
                    Circle().fill(fill)
                    #if compiler(>=6.2)
                    if #available(macOS 26, *), !reduceTransparency {
                        Color.clear.glassEffect(.regular.interactive(!reduceMotion), in: .circle)
                    }
                    #endif
                }
                .contentShape(Circle())
        }
        .buttonStyle(PressFeedback())
        .help(title)
    }
}

extension EngineMode {
    var shortName: String {
        switch self {
        case .demo: "演示"
        case .rtOnly: "实时"
        case .batchOnly: "批量"
        case .hybrid: "双擎"
        }
    }

    var title: String {
        switch self {
        case .demo: "本地演示"
        case .rtOnly: "实时听写"
        case .batchOnly: "批量转写"
        case .hybrid: "双擎听写"
        }
    }

    var symbol: String {
        switch self {
        case .demo: "play.circle"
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
