import AppKit
import QuillCore
import SwiftUI

struct SettingsShortcutsPage: View {
    let vm: SettingsViewModel
    let sessionActive: Bool
    let onRevealApp: () -> Void
    let onOpenAccessibilitySettings: () -> Void
    let onRunDemo: () -> Void
    let onRecordingChanged: (Bool) -> Void

    @State private var recorder = ShortcutRecorder()
    @State private var demoPhraseDraft = ""
    @FocusState private var editingPhrase: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader("快捷键与权限") {
                ToolbarAction(title: "刷新权限", symbol: "arrow.clockwise") { vm.refreshPermissions() }
            }
            shortcuts
                .disabled(sessionActive)
            permissions
            island
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            recorder.stop()
        }
        .onChange(of: sessionActive) { if sessionActive { recorder.stop() } }
        .onDisappear {
            recorder.stop()
            if editingPhrase { commitDemoPhrase() }
        }
    }

    private var shortcuts: some View {
        PreferenceGroup("听写") {
            PreferenceRow("听写快捷键", detail: "支持单个修饰键或组合键", symbol: "keyboard") {
                Button("恢复 Fn") {
                    recorder.stop()
                    saveShortcut(.primary, spec: .defaultPrimary)
                }
                .buttonStyle(.bordered)
                .disabled(vm.config.primaryShortcut == .defaultPrimary && recorder.target != .primary)
                keycap(.primary, title: "听写快捷键", spec: vm.config.primaryShortcut)
            }
            Divider()
            PreferenceRow("触发方式", detail: activationDetail, symbol: "hand.tap") {
                Picker("触发方式", selection: Binding(
                    get: { vm.config.activationMode },
                    set: { vm.applyConfig(key: "activationMode", value: $0.rawValue) }
                )) {
                    Text("按一下切换").tag(ActivationMode.toggle)
                    Text("按住说话").tag(ActivationMode.hold)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 188)
            }
            if vm.config.activationMode == .hold {
                Divider()
                PreferenceRow("双击锁定免提", detail: "快速按两次快捷键，松手后继续听写", symbol: "hand.raised") {
                    Toggle("双击锁定免提", isOn: Binding(
                        get: { vm.config.doubleTapLatchEnabled },
                        set: { vm.applyConfig(key: "doubleTapLatchEnabled", value: String($0)) }
                    ))
                    .toggleStyle(.switch)
                    .labelsHidden()
                }
            }
            Divider()
            PreferenceRow("指令快捷键", detail: "为选区翻译与改写预留", symbol: "text.cursor") {
                keycap(.command, title: "指令快捷键", spec: vm.config.commandShortcut)
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: vm.config.activationMode)
    }

    private var activationDetail: String {
        vm.config.activationMode == .toggle ? "再按一次结束并输入文字" : "松开快捷键结束并输入文字"
    }

    private func keycap(_ target: ShortcutRecorder.Target, title: String, spec: ShortcutSpec) -> some View {
        ShortcutRecorderButton(title: title, spec: spec, isRecording: recorder.target == target) {
            editingPhrase = false
            recorder.toggle(target, onRecordingChanged: onRecordingChanged, onRecorded: saveShortcut)
        }
    }

    private func saveShortcut(_ target: ShortcutRecorder.Target, spec: ShortcutSpec) {
        switch target {
        case .primary: vm.updatePrimaryShortcut(spec)
        case .command: vm.updateCommandShortcut(spec)
        }
    }

    private var permissions: some View {
        PreferenceGroup("系统权限") {
            PreferenceRow("麦克风", detail: micDetail, symbol: "mic") {
                if vm.permissions.canCaptureRealAudio {
                    readyLabel("已授权")
                } else {
                    Button(vm.permissions.microphone == .notDetermined ? "允许访问" : "打开系统设置") {
                        vm.handleMicrophoneButton()
                    }
                    .buttonStyle(.bordered)
                }
            }
            Divider()
            PreferenceRow("辅助功能", detail: accessibilityDetail, symbol: "accessibility") {
                if vm.permissions.canInsertAtCursor {
                    readyLabel("已授权")
                } else if vm.permissions.accessibilityTrusted {
                    Button("打开系统设置", action: onOpenAccessibilitySettings)
                        .buttonStyle(.bordered)
                } else {
                    Button("请求授权") { vm.handleAccessibilityButton() }
                        .buttonStyle(.bordered)
                }
            }
            if !vm.permissions.accessibilityTrusted { manualAuthorization }
            Divider()
            PreferenceRow("全局快捷键", detail: hotkeyDetail, symbol: "globe") {
                if vm.permissions.canInterceptGlobalHotkey {
                    readyLabel("已就绪")
                } else {
                    Button("刷新") { vm.refreshPermissions() }
                        .buttonStyle(.bordered)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Text("最近一次插入诊断").font(QuillTheme.label)
                Text(vm.lastInsertionDiagnostic)
                    .font(QuillTheme.caption.monospaced())
                    .foregroundStyle(QuillTheme.detail)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 12)
        }
    }

    private var manualAuthorization: some View {
        HStack(spacing: 8) {
            Text("找不到 Quill 时，将应用从 Finder 拖入辅助功能列表。")
                .font(QuillTheme.caption)
                .foregroundStyle(QuillTheme.detail)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("在 Finder 中显示", action: onRevealApp)
            Button("打开系统设置", action: onOpenAccessibilitySettings)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .padding(.bottom, 12)
    }

    private func readyLabel(_ text: String) -> some View {
        Label(text, systemImage: "checkmark.circle.fill")
            .font(QuillTheme.label)
            .foregroundStyle(QuillTheme.success)
    }

    private var micDetail: String {
        switch vm.permissions.microphone {
        case .authorized: "听写时采集语音"
        case .notDetermined: "允许 Quill 在听写时采集语音"
        case .denied: "请在系统设置中允许访问麦克风"
        case .restricted: "系统限制了麦克风访问权限"
        }
    }

    private var accessibilityDetail: String {
        if vm.permissions.canInsertAtCursor { return "将听写结果输入到光标位置" }
        if vm.permissions.accessibilityTrusted { return "请检查 Quill 的键盘事件发送权限" }
        return "用于监听快捷键和向当前应用输入文字"
    }

    private var hotkeyDetail: String {
        switch vm.permissions.hotkeyBackend {
        case .hidTap: "通过 HID 监听按键"
        case .sessionTapFallback: "通过当前会话监听按键"
        case .unavailable: "授予辅助功能权限后会自动重连"
        }
    }

    private var island: some View {
        PreferenceGroup("灵动岛") {
            PreferenceRow("显示位置", symbol: "display") {
                Picker("显示位置", selection: Binding(
                    get: { vm.config.islandDisplayMode },
                    set: { vm.applyConfig(key: "islandDisplayMode", value: $0.rawValue) }
                )) {
                    Text("跟随焦点屏幕").tag(IslandDisplayMode.followFocusedScreen)
                    Text("固定主屏幕").tag(IslandDisplayMode.primaryScreen)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 188)
            }
            Divider()
            PreferenceRow("显示实时草稿", detail: "说话时展开识别文字", symbol: "text.bubble") {
                Toggle("显示实时草稿", isOn: Binding(
                    get: { vm.config.showLiveTranscript },
                    set: { vm.applyConfig(key: "showLiveTranscript", value: String($0)) }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
            }
            Divider()
            PreferenceRow("演示短语", symbol: "play.circle") {
                demoField
                Button("预览灵动岛", systemImage: "play.fill") {
                    recorder.stop()
                    commitDemoPhrase()
                    onRunDemo()
                }
                .buttonStyle(.borderedProminent)
                .disabled(sessionActive)
            }
        }
    }

    private var demoField: some View {
        TextField("演示短语", text: $demoPhraseDraft)
            .textFieldStyle(.roundedBorder)
            .frame(width: 266)
            .focused($editingPhrase)
            .onSubmit { commitDemoPhrase() }
            .onChange(of: editingPhrase) { _, focused in
                if focused { recorder.stop() } else { commitDemoPhrase() }
            }
            .onChange(of: vm.config.demoPhrase, initial: true) { _, phrase in
                if !editingPhrase { demoPhraseDraft = phrase }
            }
    }

    private func commitDemoPhrase() {
        let trimmed = demoPhraseDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, trimmed != vm.config.demoPhrase {
            vm.applyConfig(key: "demoPhrase", value: trimmed)
        }
        if trimmed.isEmpty || vm.config.demoPhrase == trimmed {
            demoPhraseDraft = vm.config.demoPhrase
        }
    }
}
