import QuillCore
import SwiftUI

struct SettingsRootView: View {
    let vm: SettingsViewModel
    let island: IslandViewModel
    let onConfigChanged: () -> Void
    let onPrewarmTapped: () -> Void
    let onRevealApp: () -> Void
    let onOpenAccessibilitySettings: () -> Void
    let onRelaunchApp: () -> Void
    let onPreviewCue: () -> Void
    let onRecordingChanged: (Bool) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var sessionActive: Bool {
        island.phase.isListening || island.phase == .refining
    }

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
                    WindowMaterial(material: .underWindowBackground, alwaysActive: false)
                    QuillTheme.canvas.opacity(0.46)
                }
            }
        }
        .tint(QuillTheme.accent)
        .ignoresSafeArea(.container, edges: .top)
    }

    @ViewBuilder
    private var page: some View {
        switch vm.selectedTab.section {
        case .workspace:
            workspacePage
        case .localHardware:
            localHardwarePage
        case .cloudIntelligence:
            cloudIntelligencePage
        case nil:
            SettingsAboutPage()
        }
    }

    @ViewBuilder
    private var workspacePage: some View {
        switch vm.selectedTab {
        case .history:
            SettingsHistoryPage(vm: vm)
        default:
            SettingsOverviewPage(
                vm: vm,
                island: island,
                onConfigChanged: onConfigChanged,
                onPrewarmTapped: onPrewarmTapped
            )
        }
    }

    @ViewBuilder
    private var localHardwarePage: some View {
        switch vm.selectedTab {
        case .devices:
            SettingsDevicesPage(
                vm: vm,
                sessionActive: sessionActive,
                onConfigChanged: onConfigChanged,
                onPreviewCue: onPreviewCue
            )
        case .controls:
            SettingsControlsPage(
                vm: vm,
                sessionActive: sessionActive,
                onRecordingChanged: onRecordingChanged
            )
        default:
            SettingsSystemPage(
                vm: vm,
                onRevealApp: onRevealApp,
                onOpenAccessibilitySettings: onOpenAccessibilitySettings,
                onRelaunchApp: onRelaunchApp
            )
        }
    }

    @ViewBuilder
    private var cloudIntelligencePage: some View {
        switch vm.selectedTab {
        case .vocabulary:
            SettingsVocabularyPage(vm: vm)
        case .triggers:
            SettingsTriggersPage(vm: vm)
        default:
            SettingsCloudPage(
                vm: vm,
                onConfigChanged: onConfigChanged,
                onPrewarmTapped: onPrewarmTapped
            )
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
    @State private var hoveredPermissions = false

    private static let shortcutDigitByTab: [SettingsTab: Character] = Dictionary(
        uniqueKeysWithValues: SettingsTab.primaryTabs.enumerated().map { offset, tab in
            (tab, Character(String(offset + 1)))
        }
    )

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            brandHeader
            ForEach(Array(SettingsSection.allCases.enumerated()), id: \.element) { sectionIndex, section in
                sectionHeader(section.title, isFirst: sectionIndex == 0)
                ForEach(section.tabs) { tab in
                    if let digit = Self.shortcutDigitByTab[tab] {
                        navigationButton(tab)
                            .keyboardShortcut(KeyEquivalent(digit), modifiers: .command)
                    } else {
                        navigationButton(tab)
                    }
                }
            }
            Spacer(minLength: 12)
            Divider()
                .opacity(0.5)
                .padding(.horizontal, 6)
                .padding(.bottom, 4)
            permissionsButton
            aboutButton
        }
        .padding(.horizontal, 14)
        .padding(.top, 56)
        .padding(.bottom, 16)
        .frame(width: 206)
        .frame(maxHeight: .infinity)
        .background {
            if reduceTransparency {
                QuillTheme.sidebar
            } else {
                WindowMaterial(material: .sidebar, alwaysActive: false)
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

    private var brandHeader: some View {
        HStack(spacing: 11) {
            BrandLogoView(size: 42)
            VStack(alignment: .leading, spacing: 3) {
                Text("Quill").font(.system(size: 20, weight: .bold))
                QuillVersionBadge(compact: true)
            }
        }
        .padding(.leading, 6)
        .padding(.bottom, 16)
    }

    private func sectionHeader(_ title: String, isFirst: Bool) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(QuillTheme.detail.opacity(0.75))
            .padding(.leading, 13)
            .padding(.top, isFirst ? 0 : 12)
            .padding(.bottom, 3)
            .accessibilityAddTraits(.isHeader)
    }

    private func navigationButton(_ tab: SettingsTab) -> some View {
        let selected = tab == vm.selectedTab
        return Button {
            vm.selectedTab = tab
        } label: {
            HStack(spacing: 10) {
                Image(systemName: tab.symbolName)
                    .font(.system(size: 14.5, weight: .medium))
                    .frame(width: 19)
                    .foregroundStyle(selected ? Color.white : QuillTheme.detail)
                Text(tab.title)
                    .font(.system(size: 13.5, weight: selected ? .semibold : .medium))
                Spacer()
            }
            .foregroundStyle(selected ? Color.white : Color.primary)
            .padding(.horizontal, 13)
            .frame(height: 36)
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
        let label = if ready {
            "系统权限已就绪"
        } else if vm.permissions.needsRestartForInsertion {
            "重启以启用上屏"
        } else {
            "设置系统权限"
        }
        return Button {
            vm.selectedTab = .system
        } label: {
            HStack(spacing: 8) {
                Image(systemName: ready ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 13))
                    .frame(width: 16)
                    .foregroundStyle(ready ? QuillTheme.success : QuillTheme.caution)
                Text(label)
                    .font(QuillTheme.caption)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(QuillTheme.detail)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background {
                if hoveredPermissions {
                    Capsule().fill(QuillTheme.accent.opacity(0.08))
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(PressFeedback())
        .onHover { hoveredPermissions = $0 }
    }

    private var aboutButton: some View {
        let selected = vm.selectedTab == .about
        return Button {
            vm.selectedTab = .about
        } label: {
            HStack(spacing: 8) {
                Image(systemName: SettingsTab.about.symbolName)
                    .font(.system(size: 13))
                    .frame(width: 16)
                    .foregroundStyle(selected ? QuillTheme.accent : QuillTheme.detail)
                Text("关于 Quill")
                    .font(QuillTheme.caption.weight(selected ? .semibold : .regular))
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(selected ? QuillTheme.accent : QuillTheme.detail)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background {
                if selected {
                    Capsule().fill(QuillTheme.accent.opacity(0.14))
                } else if hovered == .about {
                    Capsule().fill(QuillTheme.accent.opacity(0.08))
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(PressFeedback())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onHover { isInside in
            if isInside { hovered = .about } else if hovered == .about { hovered = nil }
        }
    }
}
