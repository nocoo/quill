import AppKit
import QuillCore
import SwiftUI

struct SettingsControlsPage: View {
    let vm: SettingsViewModel
    let sessionActive: Bool
    let onRecordingChanged: (Bool) -> Void

    @State private var recorder = ShortcutRecorder()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader("操控与灵动岛") { EmptyView() }
            shortcuts
                .disabled(sessionActive)
            island
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            recorder.stop()
        }
        .onChange(of: sessionActive) { if sessionActive { recorder.stop() } }
        .onDisappear { recorder.stop() }
    }

    private var shortcuts: some View {
        PreferenceGroup("快捷键与听写节奏") {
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
        }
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
}
