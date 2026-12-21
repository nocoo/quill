import QuillCore
import SwiftUI

struct SettingsDevicesPage: View {
    let vm: SettingsViewModel
    let sessionActive: Bool
    let onConfigChanged: () -> Void
    let onPreviewCue: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader("音频与外设") {
                ToolbarAction(
                    title: "刷新音频与蓝牙外设",
                    symbol: "arrow.clockwise",
                    feedback: {
                        ToolbarFeedback(symbol: "arrow.clockwise", color: QuillTheme.accent, spins: true)
                    },
                    action: {
                        vm.refreshMicrophones()
                        vm.refreshRemoteStatus()
                    }
                )
            }
            audioGroup
            RemoteControlSection(vm: vm, onConfigChanged: onConfigChanged)
                .disabled(sessionActive)
        }
        .onAppear {
            vm.refreshMicrophones()
            vm.refreshRemoteStatus()
        }
    }

    private var audioGroup: some View {
        PreferenceGroup("麦克风与声音") {
            microphoneRows
            Divider()
            soundRows
        }
    }

    @ViewBuilder
    private var microphoneRows: some View {
        PreferenceRow("输入策略", detail: microphoneDetail, symbol: "mic") {
            QuillSegmentedPicker(
                options: MicrophoneMode.allCases.map { ($0, $0.title) },
                selection: Binding(
                    get: { vm.config.microphoneMode },
                    set: { mode in
                        vm.applyConfig(key: "microphoneMode", value: mode.rawValue)
                        if mode == .specific,
                           vm.config.selectedMicrophoneUID == nil,
                           let first = vm.resolvedMicrophone.device?.uid {
                            vm.applyConfig(key: "selectedMicrophoneUID", value: first)
                        }
                        onConfigChanged()
                    }
                )
            )
            .frame(width: 348)
        }
        if vm.config.microphoneMode == .specific {
            Divider()
            PreferenceRow("输入设备", detail: specificDeviceDetail, symbol: "headphones") {
                QuillSelectMenu(
                    title: "输入设备",
                    options: microphoneOptions.isEmpty ? [("", "未检测到设备")] : microphoneOptions,
                    selection: Binding(
                        get: { vm.config.selectedMicrophoneUID ?? vm.resolvedMicrophone.device?.uid ?? "" },
                        set: { uid in
                            vm.applyConfig(key: "selectedMicrophoneUID", value: uid)
                            onConfigChanged()
                        }
                    ),
                    width: 256
                )
            }
        }
    }

    @ViewBuilder
    private var soundRows: some View {
        PreferenceRow("录音静音外放", detail: "开始听写时自动静音系统外放，结束即恢复", symbol: "speaker.slash") {
            Toggle("录音静音外放", isOn: Binding(
                get: { vm.config.muteBackgroundAudio },
                set: { vm.applyConfig(key: "muteBackgroundAudio", value: String($0)) }
            ))
            .toggleStyle(QuillToggleStyle())
            .labelsHidden()
        }
        Divider()
        PreferenceRow("提示音", detail: "开始、结束及上屏失败时播放轻柔提示音，取消保持静音", symbol: "waveform") {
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

    private var microphoneOptions: [(value: String, title: String)] {
        var options = vm.availableMicrophones.map { device -> (String, String) in
            var tags: [String] = []
            if device.isRemoteBLE {
                tags.append(device.isAlive ? "BLE" : "未连接")
            } else {
                if device.isBuiltIn { tags.append("内建") }
                if device.isDefault { tags.append("默认") }
            }
            let suffix = tags.isEmpty ? "" : " · \(tags.joined(separator: "/"))"
            return (device.uid, "\(device.name)\(suffix)")
        }
        if let saved = vm.config.selectedMicrophoneUID,
           !saved.isEmpty,
           !options.contains(where: { $0.0 == saved }) {
            options.insert((saved, "未连接 · \(saved.prefix(16))"), at: 0)
        }
        return options
    }

    private var specificDeviceDetail: String {
        if vm.config.selectedMicrophoneUID == AudioInputDeviceInfo.xiaomiRemoteBLEUID {
            return "小米蓝牙语音遥控器 2 Pro · 断开时自动回退内建或系统默认"
        }
        return "断开时自动回退内建或系统默认"
    }

    private var microphoneDetail: String {
        let resolved = vm.resolvedMicrophone
        let current = resolved.device?.name ?? "未检测到输入设备"
        if resolved.didFallback {
            return "指定设备未连接 · 暂用 \(current)"
        }
        switch vm.config.microphoneMode {
        case .autoBuiltIn: return "当前：\(current)（防蓝牙抢麦与音质下降）"
        case .systemDefault: return "当前：\(current)（跟随系统默认输入）"
        case .specific:
            if resolved.device?.isRemoteBLE == true {
                return "当前：\(current)（BLE 直连 · 单次录音上限约 60 秒）"
            }
            return "当前：\(current)（按设备 UID 锁定）"
        }
    }
}
