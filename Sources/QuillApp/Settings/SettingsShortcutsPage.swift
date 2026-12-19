import QuillCore
import SwiftUI

struct SettingsShortcutsPage: View {
    @Bindable var vm: SettingsViewModel
    let onShortcutChanged: (ShortcutSpec, ShortcutSpec) -> Void
    let onRevealApp: () -> Void
    let onOpenAccessibilitySettings: () -> Void
    let onRunDemo: () -> Void
    @State private var activeRecorderID: String?
    @State private var demoPhraseDraft: String
    @FocusState private var isDemoPhraseFocused: Bool

    init(
        vm: SettingsViewModel,
        onShortcutChanged: @escaping (ShortcutSpec, ShortcutSpec) -> Void,
        onRevealApp: @escaping () -> Void,
        onOpenAccessibilitySettings: @escaping () -> Void,
        onRunDemo: @escaping () -> Void
    ) {
        self.vm = vm
        self.onShortcutChanged = onShortcutChanged
        self.onRevealApp = onRevealApp
        self.onOpenAccessibilitySettings = onOpenAccessibilitySettings
        self.onRunDemo = onRunDemo
        _demoPhraseDraft = State(initialValue: vm.config.demoPhrase)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsTheme.gridGap) {
            pageHeader
            permissionsCard
            shortcutsCard
            islandDemoCard
        }
    }

    private var pageHeader: some View {
        HStack {
            Text("快捷键与权限")
                .font(SettingsType.pageTitle)
                .foregroundStyle(SettingsTheme.ink)
            Spacer()
            CircleActionButton(
                symbolName: "arrow.clockwise",
                tooltip: "刷新权限状态"
            ) {
                vm.refreshPermissions()
            }
        }
        .padding(.bottom, 2)
    }

    private var permissionsCard: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("系统权限（授予后自动重挂热键，无需重启）", systemImage: "lock.shield")
                        .font(SettingsType.sectionTitle)
                        .foregroundStyle(SettingsTheme.inkMuted)
                    Spacer()
                    StatusPill(
                        text: vm.permissions.isFullyReady ? "全部就绪" : "待授权",
                        color: vm.permissions.isFullyReady ? SettingsTheme.emerald : SettingsTheme.amber
                    )
                }
                .frame(minHeight: SettingsTheme.cardHeaderHeight)
                permissionRow(
                    PermissionRowSpec(
                        symbol: "mic.fill",
                        title: "麦克风权限",
                        subtitle: vm.permissions.microphone.rawValue,
                        isReady: vm.permissions.canCaptureRealAudio,
                        buttonTitle: vm.permissions.microphone == .denied ? "系统设置" : "授权"
                    )
                ) {
                    vm.handleMicrophoneButton()
                }
                permissionRow(
                    PermissionRowSpec(
                        symbol: "hand.raised.fill",
                        title: "辅助功能与光标注入",
                        subtitle: vm.permissions.canInsertAtCursor ? "可读取目标并安全注入" : "用于监听热键与回贴文字",
                        isReady: vm.permissions.canInsertAtCursor,
                        buttonTitle: "打开设置"
                    )
                ) {
                    vm.handleAccessibilityButton()
                }
                if !vm.permissions.accessibilityTrusted {
                    HStack(spacing: 8) {
                        Text("若列表未出现 Quill，可定位应用后手动拖入勾选：")
                            .font(SettingsType.meta)
                            .foregroundStyle(SettingsTheme.inkSubtle)
                        Spacer()
                        smallPillButton("在 Finder 中显示", action: onRevealApp)
                        smallPillButton("直达系统设置", action: onOpenAccessibilitySettings)
                    }
                    .padding(.horizontal, 4)
                }
                permissionRow(
                    PermissionRowSpec(
                        symbol: "command.square.fill",
                        title: "全局快捷键后端",
                        subtitle: hotkeyStatusText,
                        isReady: vm.permissions.canInterceptGlobalHotkey,
                        buttonTitle: "刷新"
                    )
                ) {
                    vm.refreshPermissions()
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text("最近一次插入诊断")
                        .font(SettingsType.badge)
                        .foregroundStyle(SettingsTheme.inkSubtle)
                    Text(vm.lastInsertionDiagnostic)
                        .font(SettingsType.mono)
                        .foregroundStyle(SettingsTheme.inkMuted)
                        .textSelection(.enabled)
                        .lineLimit(2)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: SettingsTheme.innerRadius, style: .continuous)
                        .fill(SettingsTheme.wellBg)
                )
            }
        }
    }

    private var shortcutsCard: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 14) {
                Label("快捷键录入（支持单修饰键或组合键）", systemImage: "keyboard")
                    .font(SettingsType.sectionTitle)
                    .foregroundStyle(SettingsTheme.inkMuted)
                    .frame(minHeight: SettingsTheme.cardHeaderHeight)
                HStack(spacing: 10) {
                    modeOptionButton(
                        title: "按一下开始 / 再按结束",
                        isSelected: vm.config.activationMode == .toggle
                    ) {
                        vm.applyConfig(key: "activationMode", value: ActivationMode.toggle.rawValue)
                    }
                    modeOptionButton(
                        title: "按住说话 / 松开结束",
                        isSelected: vm.config.activationMode == .hold
                    ) {
                        vm.applyConfig(key: "activationMode", value: ActivationMode.hold.rawValue)
                    }
                }
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("听写快捷键")
                            .font(SettingsType.rowTitle)
                            .foregroundStyle(SettingsTheme.ink)
                        Text("点击右侧键帽开始录制")
                            .font(SettingsType.meta)
                            .foregroundStyle(SettingsTheme.inkSubtle)
                    }
                    Spacer()
                    ShortcutRecorderButton(
                        recorderID: "primary",
                        activeRecorderID: $activeRecorderID,
                        spec: vm.config.primaryShortcut
                    ) { spec in
                        vm.updatePrimaryShortcut(spec)
                        onShortcutChanged(spec, vm.config.commandShortcut)
                    }
                    smallPillButton("恢复 Fn") {
                        vm.updatePrimaryShortcut(.defaultPrimary)
                        onShortcutChanged(.defaultPrimary, vm.config.commandShortcut)
                    }
                }
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("语音指令改写键 (M4)")
                            .font(SettingsType.rowTitle)
                            .foregroundStyle(SettingsTheme.ink)
                        Text("预留用于选区翻译与改写")
                            .font(SettingsType.meta)
                            .foregroundStyle(SettingsTheme.inkSubtle)
                    }
                    Spacer()
                    ShortcutRecorderButton(
                        recorderID: "command",
                        activeRecorderID: $activeRecorderID,
                        spec: vm.config.commandShortcut
                    ) { spec in
                        vm.updateCommandShortcut(spec)
                        onShortcutChanged(vm.config.primaryShortcut, spec)
                    }
                }
                if vm.config.activationMode == .hold {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("短按双击锁定免提")
                                .font(SettingsType.rowTitle)
                                .foregroundStyle(SettingsTheme.ink)
                            Text("按住模式下双击进入免提长听")
                                .font(SettingsType.meta)
                                .foregroundStyle(SettingsTheme.inkSubtle)
                        }
                        Spacer()
                        WarmToggle(label: "短按双击锁定免提", isOn: vm.config.doubleTapLatchEnabled) {
                            vm.applyConfig(
                                key: "doubleTapLatchEnabled",
                                value: vm.config.doubleTapLatchEnabled ? "false" : "true"
                            )
                        }
                    }
                }
            }
        }
    }

    private var islandDemoCard: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 14) {
                Label("灵动岛与演示", systemImage: "macwindow")
                    .font(SettingsType.sectionTitle)
                    .foregroundStyle(SettingsTheme.inkMuted)
                    .frame(minHeight: SettingsTheme.cardHeaderHeight)
                HStack(spacing: 10) {
                    modeOptionButton(
                        title: "跟随当前焦点屏幕",
                        isSelected: vm.config.islandDisplayMode == .followFocusedScreen
                    ) {
                        vm.applyConfig(key: "islandDisplayMode", value: IslandDisplayMode.followFocusedScreen.rawValue)
                    }
                    modeOptionButton(
                        title: "固定主屏幕",
                        isSelected: vm.config.islandDisplayMode == .primaryScreen
                    ) {
                        vm.applyConfig(key: "islandDisplayMode", value: IslandDisplayMode.primaryScreen.rawValue)
                    }
                }
                HStack {
                    Text("说话时展示实时流式草稿")
                        .font(SettingsType.rowTitle)
                        .foregroundStyle(SettingsTheme.ink)
                    Spacer()
                    WarmToggle(label: "说话时展示实时流式草稿", isOn: vm.config.showLiveTranscript) {
                        vm.applyConfig(
                            key: "showLiveTranscript",
                            value: vm.config.showLiveTranscript ? "false" : "true"
                        )
                    }
                }
                HStack(spacing: 10) {
                    TextField("演示插入短语", text: $demoPhraseDraft)
                        .textFieldStyle(.plain)
                        .font(SettingsType.body)
                        .focused($isDemoPhraseFocused)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: SettingsTheme.innerRadius, style: .continuous)
                                .fill(SettingsTheme.wellBg)
                        )
                        .onSubmit { commitDemoPhrase() }
                        .onChange(of: isDemoPhraseFocused) { _, focused in
                            if !focused { commitDemoPhrase() }
                        }
                        .onChange(of: vm.config.demoPhrase) { _, next in
                            if !isDemoPhraseFocused && demoPhraseDraft != next {
                                demoPhraseDraft = next
                            }
                        }
                    Button {
                        commitDemoPhrase()
                        onRunDemo()
                    } label: {
                        Label("预览灵动岛", systemImage: "play.fill")
                            .font(SettingsType.control)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .background(Capsule().fill(SettingsTheme.accent))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                if let statusMessage = vm.statusMessage {
                    Text(statusMessage)
                        .font(SettingsType.meta)
                        .foregroundStyle(SettingsTheme.danger)
                }
            }
        }
    }
}

private extension SettingsShortcutsPage {
    struct PermissionRowSpec {
        let symbol: String
        let title: String
        let subtitle: String
        let isReady: Bool
        let buttonTitle: String
    }

    func permissionRow(_ spec: PermissionRowSpec, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(spec.isReady ? SettingsTheme.emeraldSoft : SettingsTheme.amberSoft)
                    .frame(width: 36, height: 36)
                Image(systemName: spec.symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(spec.isReady ? SettingsTheme.emerald : SettingsTheme.amber)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(spec.title)
                    .font(SettingsType.rowTitle)
                    .foregroundStyle(SettingsTheme.ink)
                Text(spec.subtitle)
                    .font(SettingsType.meta)
                    .foregroundStyle(SettingsTheme.inkSubtle)
            }
            Spacer()
            if spec.isReady {
                StatusPill(text: "已就绪", color: SettingsTheme.emerald, filled: false)
            } else {
                Button(spec.buttonTitle, action: action)
                    .font(SettingsType.badge)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(SettingsTheme.accent))
                    .contentShape(Capsule())
                    .buttonStyle(.plain)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: SettingsTheme.innerRadius, style: .continuous)
                .fill(SettingsTheme.wellBg)
        )
    }

    func modeOptionButton(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(SettingsTheme.spring) { action() }
        } label: {
            Text(title)
                .font(SettingsType.control)
                .foregroundStyle(isSelected ? .white : SettingsTheme.ink)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9.5)
                .background(
                    Capsule().fill(isSelected ? SettingsTheme.accent : SettingsTheme.wellBg)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    func smallPillButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(SettingsType.badge)
            .foregroundStyle(SettingsTheme.ink)
            .padding(.horizontal, 12)
            .padding(.vertical, 6.5)
            .background(Capsule().fill(SettingsTheme.wellBg))
            .contentShape(Capsule())
            .buttonStyle(.plain)
    }

    func commitDemoPhrase() {
        let trimmed = demoPhraseDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != vm.config.demoPhrase else { return }
        vm.applyConfig(key: "demoPhrase", value: trimmed)
    }

    var hotkeyStatusText: String {
        switch vm.permissions.hotkeyBackend {
        case .hidTap: "HID 拦截已就绪"
        case .sessionTapFallback: "Session 拦截已就绪"
        case .unavailable: "等待辅助功能授权"
        }
    }
}
