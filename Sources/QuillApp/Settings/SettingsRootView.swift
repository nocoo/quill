import QuillCore
import SwiftUI

struct SettingsRootView: View {
    @Bindable var vm: SettingsViewModel
    let onRunDemo: () -> Void
    @State private var selectedTab = 0

    var body: some View {
        TabView(selection: $selectedTab) {
            generalTab
                .tabItem { Label("通用与快捷键", systemImage: "keyboard") }
                .tag(0)
            engineTab
                .tabItem { Label("云端双擎与纠错", systemImage: "waveform") }
                .tag(1)
            vocabularyTab
                .tabItem { Label("热词与词典", systemImage: "character.book.closed") }
                .tag(2)
            historyTab
                .tabItem { Label("历史", systemImage: "clock.arrow.circlepath") }
                .tag(3)
        }
        .padding(16)
        .frame(width: 560, height: 420)
    }

    private var generalTab: some View {
        Form {
            Section("权限状态") {
                permissionRow(
                    title: "麦克风权限",
                    isReady: vm.permissions.canCaptureRealAudio,
                    status: vm.permissions.microphone.rawValue,
                    buttonTitle: vm.permissions.microphone == .denied ? "打开系统设置" : "授权"
                ) {
                    vm.handleMicrophoneButton()
                }
                permissionRow(
                    title: "辅助功能与光标注入",
                    isReady: vm.permissions.canInsertAtCursor,
                    status: vm.permissions.canInsertAtCursor ? "已就绪" : "待授权",
                    buttonTitle: "授权"
                ) {
                    vm.handleAccessibilityButton()
                }
                HStack {
                    Text("全局快捷键后端")
                    Spacer()
                    Text(hotkeyStatusText)
                        .foregroundStyle(.secondary)
                    Button("刷新") { vm.refreshPermissions() }
                }
            }

            Section("快捷键与灵动岛") {
                Picker("按住说话快捷键", selection: Binding(
                    get: { vm.config.primaryShortcut },
                    set: { vm.applyConfig(key: "primaryShortcut", value: $0.rawValue) }
                )) {
                    ForEach(ShortcutBinding.allCases.filter { $0 != .controlOptionSpace }, id: \.self) { binding in
                        Text(binding.displayName).tag(binding)
                    }
                }
                Toggle("短按双击锁定免提", isOn: Binding(
                    get: { vm.config.doubleTapLatchEnabled },
                    set: { vm.applyConfig(key: "doubleTapLatchEnabled", value: $0 ? "true" : "false") }
                ))
                Picker("显示屏幕", selection: Binding(
                    get: { vm.config.islandDisplayMode },
                    set: { vm.applyConfig(key: "islandDisplayMode", value: $0.rawValue) }
                )) {
                    Text("跟随当前焦点屏幕").tag(IslandDisplayMode.followFocusedScreen)
                    Text("固定主屏幕").tag(IslandDisplayMode.primaryScreen)
                }
                Toggle("说话时展示实时流式草稿", isOn: Binding(
                    get: { vm.config.showLiveTranscript },
                    set: { vm.applyConfig(key: "showLiveTranscript", value: $0 ? "true" : "false") }
                ))
            }

            Section("M1 本地演示") {
                TextField("演示插入短语", text: Binding(
                    get: { vm.config.demoPhrase },
                    set: { vm.applyConfig(key: "demoPhrase", value: $0) }
                ))
                Button("立即预览灵动岛演示") { onRunDemo() }
                if let statusMessage = vm.statusMessage {
                    Text(statusMessage).foregroundStyle(.red).font(.caption)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var engineTab: some View {
        Form {
            Section("当前里程碑说明") {
                Text("Milestone 1 运行纯本地 DemoMockEngine，不包含任何云端网络调用。")
                    .foregroundStyle(.secondary)
                LabeledContent("Larky 网关 (M2)", value: vm.config.larkyBaseURL)
                LabeledContent("快速 LLM (M3)", value: "\(vm.config.llmBaseURL) · \(vm.config.llmModel)")
                LabeledContent("默认超时预算", value: "\(vm.config.llmTimeoutMs) ms")
            }
        }
        .formStyle(.grouped)
    }

    private var vocabularyTab: some View {
        Form {
            Section("热词与确定性替换词典 (M3)") {
                Text("将在 Milestone 3 接入 MAI-Transcribe-2.5 phraseList（上限 10,000 词）与 L0 精确替换规则。")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var historyTab: some View {
        Form {
            Section("本地历史策略") {
                Stepper(
                    value: Binding(
                        get: { vm.config.historyLimit },
                        set: { vm.applyConfig(key: "historyLimit", value: "\($0)") }
                    ),
                    in: 0...200,
                    step: 10
                ) {
                    Text("保留最近 \(vm.config.historyLimit) 条（0 为无痕内存模式）")
                }
                Text("Milestone 1 不落盘识别历史；将在 Milestone 3 开启环形记录列表。")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var hotkeyStatusText: String {
        switch vm.permissions.hotkeyBackend {
        case .hidTap: "HID 事件拦截已就绪"
        case .sessionTapFallback: "Session 回退拦截"
        case .unavailable: "未就绪（可从菜单触发）"
        }
    }

    private func permissionRow(
        title: String,
        isReady: Bool,
        status: String,
        buttonTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack {
            Image(systemName: isReady ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(isReady ? .green : .orange)
            Text(title)
            Spacer()
            Text(status).foregroundStyle(.secondary)
            if !isReady {
                Button(buttonTitle, action: action)
            }
        }
    }
}
