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
        .frame(minWidth: 820, minHeight: 580)
        .background(SettingsTheme.canvasBg)
        .ignoresSafeArea(.container, edges: .top)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "waveform")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(SettingsTheme.accent)
                Text("Quill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(SettingsTheme.ink)
                Spacer()
                Text("v\(QuillVersion.current)")
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(SettingsTheme.inkSubtle)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 12)

            ForEach(SettingsTab.allCases) { tab in
                SidebarNavItem(
                    tab: tab,
                    isSelected: vm.selectedTab == tab
                ) {
                    vm.selectedTab = tab
                }
            }

            Spacer()

            HStack(spacing: 7) {
                Circle()
                    .fill(vm.permissions.isFullyReady ? SettingsTheme.emerald : SettingsTheme.amber)
                    .frame(width: 7, height: 7)
                Text(vm.permissions.isFullyReady ? "系统权限已就绪" : "存在待授权权限")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(SettingsTheme.inkMuted)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(SettingsTheme.activeRow.opacity(0.55))
            )
        }
        .padding(.top, 46)
        .padding(.horizontal, 10)
        .padding(.bottom, 14)
        .frame(width: SettingsTheme.sidebarWidth)
        .frame(maxHeight: .infinity)
        .background(SettingsTheme.sidebarBg)
    }

    private var canvas: some View {
        ScrollView {
            pageContent
                .padding(.horizontal, 24)
                .padding(.top, 26)
                .padding(.bottom, 24)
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
