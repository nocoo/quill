import QuillCore
import SwiftUI

struct PageHeader<Actions: View>: View {
    let title: String
    let actions: Actions

    init(_ title: String, @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.actions = actions()
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(title)
                .font(QuillTheme.title)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            actions
        }
        .frame(minHeight: 36)
    }
}

struct PreferenceGroup<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title)
                .font(QuillTheme.heading)
                .padding(.leading, 4)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 0) {
                content
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .preferenceSurface()
        }
    }
}

struct PreferenceRow<Control: View>: View {
    let title: String
    let detail: String?
    let symbol: String?
    let control: Control

    init(_ title: String, detail: String? = nil, symbol: String? = nil, @ViewBuilder control: () -> Control) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 12) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(QuillTheme.accent)
                    .frame(width: 22)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(QuillTheme.label)
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(QuillTheme.caption)
                        .foregroundStyle(QuillTheme.detail)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            control
        }
        .frame(minHeight: 46)
        .padding(.vertical, 13)
        .accessibilityElement(children: .contain)
    }
}

struct ProbeButton: View {
    let vm: SettingsViewModel

    var body: some View {
        Button {
            Task { await vm.runRealtimeProbe() }
        } label: {
            HStack(spacing: 6) {
                if vm.isProbing {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                }
                Text(vm.isProbing ? "正在测试…" : "测试连接")
            }
            .frame(minWidth: 84)
        }
        .buttonStyle(QuillButtonStyle(role: .secondary, compact: true, horizontalPadding: 14))
        .disabled(vm.isProbing)
        .help("测试 \(vm.activeProviderShortName) 实时语音连通性")
    }
}

@MainActor
func refreshToolbarFeedback(for vm: SettingsViewModel) -> ToolbarFeedback {
    ToolbarFeedback(
        symbol: "arrow.clockwise",
        color: vm.permissions.isFullyReady ? QuillTheme.success : QuillTheme.caution,
        spins: true
    )
}

@MainActor
func prewarmToolbarFeedback(for vm: SettingsViewModel) -> ToolbarFeedback {
    if vm.config.engineMode == .batchOnly {
        return ToolbarFeedback(symbol: "bolt.slash", color: QuillTheme.detail)
    }
    if !vm.isCredentialConfigured {
        return ToolbarFeedback(symbol: "key.horizontal", color: QuillTheme.caution)
    }
    if vm.warmStatusState == .ready || vm.warmStatusState == .reused {
        return ToolbarFeedback(symbol: "checkmark", color: QuillTheme.success)
    }
    return ToolbarFeedback(symbol: "bolt.fill", color: QuillTheme.caution)
}

extension View {
    func preferenceSurface() -> some View {
        modifier(PreferenceSurface())
    }
}

private struct PreferenceSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        content.background {
            RoundedRectangle(cornerRadius: QuillTheme.radius, style: .continuous)
                .fill(QuillTheme.surface.opacity(reduceTransparency ? 1 : 0.72))
                .overlay {
                    RoundedRectangle(cornerRadius: QuillTheme.radius, style: .continuous)
                        .strokeBorder(QuillTheme.edge, lineWidth: 0.8)
                }
                .shadow(color: .black.opacity(0.055), radius: 10, y: 4)
        }
    }
}
