import QuillCore
import SwiftUI

struct SettingsRootView: View {
    @Bindable var vm: SettingsViewModel
    let onShortcutChanged: (ShortcutSpec, ShortcutSpec) -> Void
    let onConfigChanged: () -> Void
    let onPrewarmTapped: () -> Void
    let onRevealApp: () -> Void
    let onOpenAccessibilitySettings: () -> Void
    let onRunDemo: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            canvas
        }
        .frame(minWidth: 880, minHeight: 640)
        .background(SettingsTheme.canvasBg)
        .ignoresSafeArea(.container, edges: .top)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "waveform")
                    .font(.system(size: 14.5, weight: .bold))
                    .foregroundStyle(SettingsTheme.accent)
                Text("Quill")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(SettingsTheme.ink)
                Spacer()
                Text("v\(QuillVersion.current)")
                    .font(SettingsType.badgeDigits)
                    .foregroundStyle(SettingsTheme.inkSubtle)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 14)

            ForEach(SettingsTab.allCases) { tab in
                SidebarNavItem(
                    tab: tab,
                    isSelected: vm.selectedTab == tab
                ) {
                    vm.selectedTab = tab
                }
            }

            Spacer()

            HStack(spacing: 8) {
                Circle()
                    .fill(vm.permissions.isFullyReady ? SettingsTheme.emerald : SettingsTheme.amber)
                    .frame(width: 7.5, height: 7.5)
                Text(vm.permissions.isFullyReady ? "系统权限已就绪" : "存在待授权权限")
                    .font(SettingsType.badge)
                    .foregroundStyle(SettingsTheme.inkMuted)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(SettingsTheme.activeRow.opacity(0.6))
            )
        }
        .padding(.top, 50)
        .padding(.horizontal, 12)
        .padding(.bottom, 16)
        .frame(width: SettingsTheme.sidebarWidth)
        .frame(maxHeight: .infinity)
        .background(SettingsTheme.sidebarBg)
    }

    private var canvas: some View {
        ScrollView {
            pageContent
                .padding(.horizontal, SettingsTheme.canvasPaddingH)
                .padding(.top, SettingsTheme.canvasPaddingV + 10)
                .padding(.bottom, SettingsTheme.canvasPaddingV)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SettingsTheme.canvasBg)
    }

    @ViewBuilder
    private var pageContent: some View {
        switch vm.selectedTab {
        case .overview:
            SettingsOverviewPage(
                vm: vm,
                onConfigChanged: onConfigChanged,
                onPrewarmTapped: onPrewarmTapped,
                onRunDemo: onRunDemo
            )
        case .shortcuts:
            SettingsShortcutsPage(
                vm: vm,
                onShortcutChanged: onShortcutChanged,
                onRevealApp: onRevealApp,
                onOpenAccessibilitySettings: onOpenAccessibilitySettings,
                onRunDemo: onRunDemo
            )
        case .engine:
            SettingsEnginePage(
                vm: vm,
                onConfigChanged: onConfigChanged,
                onPrewarmTapped: onPrewarmTapped
            )
        case .vocabulary:
            SettingsVocabularyPage(vm: vm)
        case .history:
            SettingsHistoryPage(vm: vm)
        }
    }
}
