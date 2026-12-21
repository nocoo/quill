import QuillCore
import SwiftUI

struct SettingsOverviewPage: View {
    let vm: SettingsViewModel
    let island: IslandViewModel
    let onConfigChanged: () -> Void
    let onPrewarmTapped: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PageHeader("概览") {
                ToolbarAction(
                    title: "刷新系统权限",
                    symbol: "arrow.clockwise",
                    feedback: { refreshToolbarFeedback(for: vm) },
                    action: { vm.refreshPermissions() }
                )
                ToolbarAction(
                    title: "预热实时连接",
                    symbol: "bolt",
                    tint: vm.warmStatusState == .connecting ? QuillTheme.caution : nil,
                    feedback: { prewarmToolbarFeedback(for: vm) },
                    action: onPrewarmTapped
                )
            }
            ListeningSummary(vm: vm, island: island, onPrewarmTapped: onPrewarmTapped)
            if !vm.isCredentialConfigured || (vm.config.llmEnabled && vm.magpieReachable == false) {
                SetupGuideCard(vm: vm)
            }
            EngineSelector(vm: vm, onChange: onConfigChanged)
            quickSettings
            LatencyTrends(vm: vm)
                .padding(.horizontal, 21)
                .padding(.vertical, 16)
                .preferenceSurface()
            OverviewServices(vm: vm)
        }
    }

    private var quickSettings: some View {
        VStack(spacing: 0) {
            HStack(spacing: 22) {
                quickSetting("显示实时草稿", symbol: "text.bubble", isOn: Binding(
                    get: { vm.config.showLiveTranscript },
                    set: { vm.applyConfig(key: "showLiveTranscript", value: String($0)) }
                ))
                Divider().frame(height: 28)
                quickSetting("点按切换听写", symbol: "hand.tap", isOn: Binding(
                    get: { vm.config.activationMode == .toggle },
                    set: { vm.applyConfig(key: "activationMode", value: $0 ? "toggle" : "hold") }
                ))
            }
            Divider()
            HStack(spacing: 22) {
                quickSetting("录音静音外放", symbol: "speaker.slash", isOn: Binding(
                    get: { vm.config.muteBackgroundAudio },
                    set: { vm.applyConfig(key: "muteBackgroundAudio", value: String($0)) }
                ))
                Divider().frame(height: 28)
                HStack(spacing: 10) {
                    Label {
                        Text("输出语言")
                    } icon: {
                        Image(systemName: "globe").foregroundStyle(QuillTheme.accent)
                    }
                    .font(QuillTheme.label)
                    Spacer(minLength: 8)
                    QuillSegmentedPicker(
                        options: OutputLanguage.allCases.map { ($0, $0.title) },
                        selection: Binding(
                            get: { vm.config.outputLanguage },
                            set: { vm.applyConfig(key: "outputLanguage", value: $0.rawValue) }
                        ),
                        minHeight: 30
                    )
                    .frame(width: 186)
                }
                .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
            }
        }
        .padding(.horizontal, 21)
        .preferenceSurface()
    }

    private func quickSetting(_ title: String, symbol: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 0) {
            Label {
                Text(title)
            } icon: {
                Image(systemName: symbol).foregroundStyle(QuillTheme.accent)
            }
            .font(QuillTheme.label)
            .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { isOn.wrappedValue.toggle() }
            .accessibilityHidden(true)
            Toggle(title, isOn: isOn)
                .toggleStyle(QuillToggleStyle())
                .labelsHidden()
        }
    }
}

private struct ListeningSummary: View {
    let vm: SettingsViewModel
    let island: IslandViewModel
    let onPrewarmTapped: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    private var sessionActive: Bool { island.phase.isListening || island.phase == .refining }
    private var needsKey: Bool { !vm.isCredentialConfigured }

    private var status: String {
        if island.phase == .refining { return "正在定稿" }
        if island.phase.isListening {
            if let remaining = island.remainingRecordingSeconds {
                return String(format: "录音中 · 剩 %d:%02d", remaining / 60, remaining % 60)
            }
            return String(format: "录音中 %d:%02d", island.elapsedSeconds / 60, island.elapsedSeconds % 60)
        }
        if needsKey { return "待配置 API Key" }
        return vm.permissions.isFullyReady ? "已就绪" : "权限待设置"
    }

    private var hint: String {
        let key = vm.config.primaryShortcut.displayName
        return vm.config.activationMode == .toggle ? "按一下 \(key) 开始，再按一次结束" : "按住 \(key) 说话，松开后输入"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                Text(vm.config.engineMode.title)
                    .font(.system(size: 26, weight: .bold))
                    .contentTransition(.opacity)
                HStack(spacing: 6) {
                    Circle()
                        .fill(indicator)
                        .frame(width: 7, height: 7)
                        .shadow(color: indicator.opacity(0.65), radius: 4, y: 1)
                    Text(status).font(QuillTheme.caption.monospacedDigit())
                }
            }
            Text(hint)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.86))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 320, alignment: .leading)
                .help(hint)
            HStack(spacing: 16) {
                Button {
                    if needsKey {
                        vm.selectedTab = .engine
                    } else {
                        onPrewarmTapped()
                    }
                } label: {
                    Label(needsKey ? "配置网关" : "预热连接", systemImage: needsKey ? "key.fill" : "bolt.fill")
                        .font(.system(size: 13.5, weight: .semibold))
                        .padding(.horizontal, 17)
                        .frame(height: 36)
                        .background(.white.gradient, in: Capsule())
                        .foregroundStyle(Color(red: 0.08, green: 0.14, blue: 0.33))
                        .contentShape(Capsule())
                }
                .buttonStyle(PressFeedback())
                .disabled(sessionActive)
                Button {
                    vm.selectedTab = .general
                } label: {
                    HStack(spacing: 5) {
                        Text("通用与权限")
                        Image(systemName: "chevron.right").font(.system(size: 10.5, weight: .semibold))
                    }
                    .font(QuillTheme.label)
                    .frame(height: 36)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressFeedback())
            }
            .padding(.top, 10)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24)
        .padding(.vertical, 22)
        .background { VoiceField(island: island, compact: false, hovered: hovered) }
        .clipShape(.rect(cornerRadius: 24, style: .continuous))
        .shadow(color: .indigo.opacity(0.16), radius: 12, y: 5)
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: vm.config.engineMode)
    }

    private var indicator: Color {
        if island.borderAlert == .critical { return IslandPalette.criticalRed }
        if island.isRecordingLimitWarning { return IslandPalette.warningTop }
        if sessionActive { return IslandPalette.ice }
        return needsKey || !vm.permissions.isFullyReady ? IslandPalette.amber : IslandPalette.mint
    }
}
