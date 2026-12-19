import QuillCore
import SwiftUI

struct EngineSelector: View {
    let vm: SettingsViewModel
    var compact = false
    let onChange: () -> Void
    @Namespace private var selection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 2) {
            ForEach(EngineMode.allCases, id: \.self) { mode in
                option(mode)
            }
        }
        .padding(4)
        .background(QuillTheme.inset.opacity(0.76), in: .capsule)
        .overlay {
            Capsule(style: .continuous).strokeBorder(QuillTheme.edge, lineWidth: 0.7)
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.25, bounce: 0.12), value: vm.config.engineMode)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("识别模式")
    }

    private func option(_ mode: EngineMode) -> some View {
        let selected = vm.config.engineMode == mode
        return Button {
            guard !selected else { return }
            vm.applyConfig(key: "engineMode", value: mode.rawValue)
            if vm.config.engineMode == mode { onChange() }
        } label: {
            HStack(spacing: compact ? 5 : 7) {
                Image(systemName: mode.symbol)
                    .font(.system(size: compact ? 12 : 14, weight: .medium))
                Text(compact ? mode.shortName : mode.title)
                    .font(.system(size: compact ? 12.5 : 13.5, weight: selected ? .semibold : .medium))
            }
            .lineLimit(1)
            .foregroundStyle(selected ? QuillTheme.accent : QuillTheme.detail)
            .frame(maxWidth: .infinity, minHeight: compact ? 32 : 38)
            .background {
                if selected {
                    Capsule()
                        .fill(QuillTheme.surface)
                        .shadow(color: .black.opacity(0.1), radius: 3, y: 1)
                        .matchedGeometryEffect(id: "engine", in: selection)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(PressFeedback())
        .accessibilityLabel(mode.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
