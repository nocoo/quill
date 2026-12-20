import QuillCore
import SwiftUI

struct SettingsRootView: View {
    let vm: SettingsViewModel
    let island: IslandViewModel
    let onConfigChanged: () -> Void
    let onPrewarmTapped: () -> Void
    let onRevealApp: () -> Void
    let onOpenAccessibilitySettings: () -> Void
    let onPreviewCue: () -> Void
    let onRecordingChanged: (Bool) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(vm: vm)
            ScrollView {
                page
                    .padding(.horizontal, 30)
                    .padding(.top, 56)
                    .padding(.bottom, 30)
                    .frame(maxWidth: 940, alignment: .topLeading)
                    .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .id(vm.selectedTab)
            .transition(.opacity)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: vm.selectedTab)
            .safeAreaInset(edge: .bottom, spacing: 0) { errorMessage }
            .background {
                if reduceTransparency {
                    QuillTheme.canvas
                } else {
                    WindowMaterial(material: .underWindowBackground, alwaysActive: true)
                    QuillTheme.canvas.opacity(0.46)
                }
            }
        }
        .tint(QuillTheme.action)
        .ignoresSafeArea(.container, edges: .top)
    }

    @ViewBuilder
    private var page: some View {
        switch vm.selectedTab {
        case .overview:
            SettingsOverviewPage(
                vm: vm,
                island: island,
                onConfigChanged: onConfigChanged,
                onPrewarmTapped: onPrewarmTapped
            )
        case .general:
            SettingsGeneralPage(
                vm: vm,
                onRevealApp: onRevealApp,
                onOpenAccessibilitySettings: onOpenAccessibilitySettings,
                onPreviewCue: onPreviewCue
            )
        case .shortcuts:
            SettingsShortcutsPage(
                vm: vm,
                sessionActive: island.phase.isListening || island.phase == .refining,
                onConfigChanged: onConfigChanged,
                onRecordingChanged: onRecordingChanged
            )
        case .engine:
            SettingsEnginePage(vm: vm, onConfigChanged: onConfigChanged, onPrewarmTapped: onPrewarmTapped)
        case .vocabulary:
            SettingsVocabularyPage(vm: vm)
        case .triggers:
            SettingsTriggersPage(vm: vm)
        case .history:
            SettingsHistoryPage(vm: vm)
        case .about:
            SettingsAboutPage()
        }
    }

    @ViewBuilder
    private var errorMessage: some View {
        if let error = vm.statusMessage {
            HStack(spacing: 10) {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(QuillTheme.danger)
                    .textSelection(.enabled)
                Spacer()
                Button("关闭", systemImage: "xmark.circle.fill") { vm.statusMessage = nil }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
            }
            .font(QuillTheme.label)
            .padding(14)
            .background(.regularMaterial, in: .rect(cornerRadius: 16))
            .padding(.horizontal, 28)
            .padding(.bottom, 16)
        }
    }
}

private struct SettingsSidebar: View {
    let vm: SettingsViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Namespace private var navigation
    @State private var hovered: SettingsTab?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 11) {
                BrandLogoView(size: 42)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Quill").font(.system(size: 20, weight: .bold))
                    Text(QuillVersion.displayVersionText)
                        .font(QuillTheme.caption.monospacedDigit())
                        .foregroundStyle(QuillVersion.isLocalDevLaunch ? QuillTheme.caution : QuillTheme.detail)
                }
            }
            .padding(.leading, 6)
            .padding(.bottom, 22)
            ForEach(Array(SettingsTab.allCases.enumerated()), id: \.element) { offset, tab in
                navigationButton(tab)
                    .keyboardShortcut(KeyEquivalent(Character(String(offset + 1))), modifiers: .command)
            }
            Spacer(minLength: 18)
            permissionsButton
        }
        .padding(.horizontal, 14)
        .padding(.top, 56)
        .padding(.bottom, 18)
        .frame(width: 206)
        .frame(maxHeight: .infinity)
        .background {
            if reduceTransparency {
                QuillTheme.sidebar
            } else {
                WindowMaterial(material: .sidebar, alwaysActive: true)
                LinearGradient(
                    colors: [QuillTheme.sidebar.opacity(0.36), QuillTheme.sidebar.opacity(0.14)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        }
        .overlay(alignment: .trailing) {
            Rectangle().fill(QuillTheme.edge.opacity(0.55)).frame(width: 0.5)
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.25, bounce: 0.1), value: vm.selectedTab)
    }

    private func navigationButton(_ tab: SettingsTab) -> some View {
        let selected = tab == vm.selectedTab
        return Button {
            vm.selectedTab = tab
        } label: {
            HStack(spacing: 11) {
                Image(systemName: tab.symbolName)
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 20)
                    .foregroundStyle(selected ? Color.white : QuillTheme.detail)
                Text(tab.title)
                    .font(.system(size: 14, weight: selected ? .semibold : .medium))
                Spacer()
            }
            .foregroundStyle(selected ? Color.white : Color.primary)
            .padding(.horizontal, 14)
            .frame(height: 41)
            .background {
                if selected {
                    selection.matchedGeometryEffect(id: "currentTab", in: navigation)
                } else if tab == hovered {
                    Capsule().fill(QuillTheme.accent.opacity(0.09))
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(PressFeedback())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onHover { isInside in
            if isInside { hovered = tab } else if tab == hovered { hovered = nil }
        }
    }

    private var selection: some View {
        Capsule()
            .fill(QuillTheme.action.gradient)
            .overlay {
                #if compiler(>=6.2)
                if #available(macOS 26, *), !reduceTransparency {
                    Color.clear.glassEffect(.regular.tint(QuillTheme.action).interactive(!reduceMotion))
                }
                #endif
            }
            .shadow(color: QuillTheme.action.opacity(0.2), radius: 6, y: 3)
    }

    private var permissionsButton: some View {
        let ready = vm.permissions.isFullyReady
        return Button {
            vm.selectedTab = .general
        } label: {
            HStack(spacing: 8) {
                Image(systemName: ready ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(ready ? QuillTheme.success : QuillTheme.caution)
                Text(ready ? "系统权限已就绪" : "设置系统权限").font(QuillTheme.caption)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(QuillTheme.detail)
            .padding(.horizontal, 12)
            .frame(height: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressFeedback())
    }
}
