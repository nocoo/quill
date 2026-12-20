import AppKit
import QuillCore
import SwiftUI

struct SettingsShortcutsPage: View {
    let vm: SettingsViewModel
    let sessionActive: Bool
    let onRevealApp: () -> Void
    let onOpenAccessibilitySettings: () -> Void
    let onPreviewCue: () -> Void
    let onRecordingChanged: (Bool) -> Void

    @State private var recorder = ShortcutRecorder()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader("快捷键与权限") {
                ToolbarAction(
                    title: "刷新权限",
                    symbol: "arrow.clockwise",
                    feedback: { refreshToolbarFeedback(for: vm) },
                    action: { vm.refreshPermissions() }
                )
            }
            shortcuts
                .disabled(sessionActive)
            permissions
            startup
            island
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            recorder.stop()
        }
        .onChange(of: sessionActive) { if sessionActive { recorder.stop() } }
        .onDisappear { recorder.stop() }
    }

    private var shortcuts: some View {
        PreferenceGroup("听写") {
            PreferenceRow("听写快捷键", detail: "支持单个修饰键或组合键", symbol: "keyboard") {
                HStack(spacing: 10) {
                    Button("恢复 Fn") {
                        recorder.stop()
                        saveShortcut(.primary, spec: .defaultPrimary)
                    }
                    .buttonStyle(QuillButtonStyle(role: .secondary, compact: true))
                    .disabled(vm.config.primaryShortcut == .defaultPrimary && recorder.target != .primary)
                    keycap(.primary, title: "听写快捷键", spec: vm.config.primaryShortcut)
                }
            }
            Divider()
            PreferenceRow("触发方式", detail: activationDetail, symbol: "hand.tap") {
                QuillSegmentedPicker(
                    options: [
                        (ActivationMode.toggle, "按一下切换"),
                        (ActivationMode.hold, "按住说话")
                    ],
                    selection: Binding(
                        get: { vm.config.activationMode },
                        set: { vm.applyConfig(key: "activationMode", value: $0.rawValue) }
                    )
                )
                .frame(width: 214)
            }
            if vm.config.activationMode == .hold {
                Divider()
                PreferenceRow("双击锁定免提", detail: "快速按两次快捷键，松手后继续听写", symbol: "hand.raised") {
                    Toggle("双击锁定免提", isOn: Binding(
                        get: { vm.config.doubleTapLatchEnabled },
                        set: { vm.applyConfig(key: "doubleTapLatchEnabled", value: String($0)) }
                    ))
                    .toggleStyle(QuillToggleStyle())
                    .labelsHidden()
                }
            }
            Divider()
            PreferenceRow("静音自动结束", detail: autoStopDetail, symbol: "timer") {
                QuillSegmentedPicker(
                    options: [
                        (0.0, "关闭"),
                        (1.5, "1.5s"),
                        (2.0, "2s"),
                        (3.0, "3s"),
                        (5.0, "5s")
                    ],
                    selection: Binding(
                        get: { vm.config.autoStopSilenceSeconds },
                        set: { value in
                            vm.applyConfig(key: "autoStopSilenceSeconds", value: String(value))
                        }
                    )
                )
                .frame(width: 298)
            }
            Divider()
            PreferenceRow("指令快捷键", detail: "选中文字后翻译、改写或总结", symbol: "text.cursor") {
                keycap(.command, title: "指令快捷键", spec: vm.config.commandShortcut)
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: vm.config.activationMode)
    }

    private var autoStopDetail: String {
        let secs = vm.config.autoStopSilenceSeconds
        guard secs > 0 else { return "仅通过快捷键或停止按钮结束" }
        let label = secs == secs.rounded() ? "\(Int(secs))s" : String(format: "%.1fs", secs)
        return "综合人声频谱与实时文字静默 \(label) 自动结束"
    }

    private var activationDetail: String {
        vm.config.activationMode == .toggle ? "再按一次结束并输入文字" : "松开快捷键结束并输入文字"
    }

    private func keycap(_ target: ShortcutRecorder.Target, title: String, spec: ShortcutSpec) -> some View {
        ShortcutRecorderButton(title: title, spec: spec, isRecording: recorder.target == target) {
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
                    .buttonStyle(QuillButtonStyle(role: .primary, compact: true))
                }
            }
            Divider()
            PreferenceRow("辅助功能", detail: accessibilityDetail, symbol: "accessibility") {
                if vm.permissions.canInsertAtCursor {
                    readyLabel("已授权")
                } else if vm.permissions.accessibilityTrusted {
                    Button("打开系统设置", action: onOpenAccessibilitySettings)
                        .buttonStyle(QuillButtonStyle(role: .secondary, compact: true))
                } else {
                    Button("请求授权") { vm.handleAccessibilityButton() }
                        .buttonStyle(QuillButtonStyle(role: .primary, compact: true))
                }
            }
            if !vm.permissions.accessibilityTrusted { manualAuthorization }
            Divider()
            PreferenceRow("全局快捷键", detail: hotkeyDetail, symbol: "globe") {
                if vm.permissions.canInterceptGlobalHotkey {
                    readyLabel("已就绪")
                } else {
                    Button("刷新") { vm.refreshPermissions() }
                        .buttonStyle(QuillButtonStyle(role: .secondary, compact: true))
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
            .padding(.vertical, 13)
        }
    }

    private var manualAuthorization: some View {
        HStack(spacing: 10) {
            Text("找不到 Quill 时，将应用从 Finder 拖入辅助功能列表。")
                .font(QuillTheme.caption)
                .foregroundStyle(QuillTheme.detail)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("在 Finder 中显示", action: onRevealApp)
                .buttonStyle(QuillButtonStyle(role: .secondary, compact: true))
            Button("打开系统设置", action: onOpenAccessibilitySettings)
                .buttonStyle(QuillButtonStyle(role: .secondary, compact: true))
        }
        .padding(.bottom, 13)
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

    private var startup: some View {
        PreferenceGroup("启动") {
            PreferenceRow("开机自动启动", detail: launchAtLoginDetail, symbol: "power") {
                HStack(spacing: 10) {
                    if vm.launchAtLoginStatus == .requiresApproval {
                        Button("打开登录项设置") { LaunchAtLoginAdapter.openLoginItemsSettings() }
                            .buttonStyle(QuillButtonStyle(role: .secondary, compact: true))
                    }
                    Toggle(
                        "开机自动启动",
                        isOn: Binding(
                            get: { vm.launchAtLoginStatus.isEnabled },
                            set: { vm.setLaunchAtLogin($0) }
                        )
                    )
                    .toggleStyle(QuillToggleStyle())
                    .labelsHidden()
                    .disabled(vm.launchAtLoginStatus == .unavailable)
                }
            }
        }
    }

    private var launchAtLoginDetail: String {
        switch vm.launchAtLoginStatus {
        case .disabled: "默认关闭，登录 macOS 后不会自动启动"
        case .enabled: "登录 macOS 后在菜单栏静默就绪"
        case .requiresApproval: "需在「系统设置 → 通用 → 登录项」允许 Quill"
        case .unavailable: "请先将 Quill.app 移入应用程序目录后重试"
        }
    }

    private var island: some View {
        PreferenceGroup("灵动岛") {
            PreferenceRow("显示位置", symbol: "display") {
                QuillSegmentedPicker(
                    options: [
                        (IslandDisplayMode.followFocusedScreen, "跟随焦点屏幕"),
                        (IslandDisplayMode.primaryScreen, "固定主屏幕")
                    ],
                    selection: Binding(
                        get: { vm.config.islandDisplayMode },
                        set: { vm.applyConfig(key: "islandDisplayMode", value: $0.rawValue) }
                    )
                )
                .frame(width: 238)
            }
            Divider()
            PreferenceRow("显示实时草稿", detail: "说话时展开识别文字", symbol: "text.bubble") {
                Toggle("显示实时草稿", isOn: Binding(
                    get: { vm.config.showLiveTranscript },
                    set: { vm.applyConfig(key: "showLiveTranscript", value: String($0)) }
                ))
                .toggleStyle(QuillToggleStyle())
                .labelsHidden()
            }
            Divider()
            PreferenceRow("提示音", detail: "开始与结束时播放轻柔短音，取消保持静音", symbol: "waveform") {
                HStack(spacing: 12) {
                    Button("试听", action: onPreviewCue)
                        .buttonStyle(QuillButtonStyle(role: .secondary, compact: true))
                    Toggle("提示音", isOn: Binding(
                        get: { vm.config.soundEffectsEnabled },
                        set: { vm.applyConfig(key: "soundEffectsEnabled", value: String($0)) }
                    ))
                    .toggleStyle(QuillToggleStyle())
                    .labelsHidden()
                }
            }
        }
    }
}
