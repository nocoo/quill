import QuillCore
import SwiftUI

struct RemoteControlSection: View {
    let vm: SettingsViewModel
    let onConfigChanged: () -> Void

    private var voiceTargetOptions: [(value: String, title: String)] {
        RemoteVoiceKeyTarget.allCases.map { ($0.rawValue, $0.title) }
    }

    private var connectionDetail: String {
        vm.remoteStatus.summaryText(
            enabled: vm.config.remoteControlEnabled,
            mappingLabel: vm.resolvedRemoteVoiceMapping?.displayLabel
        )
    }

    private var voiceTargetDetail: String {
        guard let resolved = vm.resolvedRemoteVoiceMapping else {
            return "启用后仅修改该遥控器，不影响 Mac 键盘原 F5"
        }
        if resolved.directTriggerKeyCode != nil {
            return "实际映射：F19（仅触发 Quill，不占用系统 Fn）"
        }
        return "实际映射：\(resolved.displayLabel)（仅作用于该遥控器，不影响 Mac 键盘）"
    }

    private var captureDetail: String {
        if let last = vm.remoteStatus.lastCapturedEvent {
            let phaseText = last.phase == .down ? "按下" : "松开"
            return "已监听全部 13 键 · 最近捕获：\(last.button.title)（\(phaseText)）"
        }
        if vm.remoteStatus.isCapturingAllButtons {
            return "已监听全部 13 键，为方向键/功能键自定义动作预留"
        }
        if vm.remoteStatus.inputMonitoringGranted {
            return "已授权输入监控，连接遥控器后自动捕获全部按键"
        }
        return "可选权限，不影响右上角语音键；授权后可捕获全部 13 键"
    }

    private var isUsingBLEMic: Bool {
        vm.config.microphoneMode == .specific
            && vm.config.selectedMicrophoneUID == AudioInputDeviceInfo.xiaomiRemoteBLEUID
    }

    private var audioDetail: String {
        vm.remoteStatus.audioSummaryText(enabled: vm.config.remoteControlEnabled)
    }

    var body: some View {
        PreferenceGroup("蓝牙遥控器") {
            PreferenceRow("小米蓝牙语音遥控器 2 Pro", detail: connectionDetail, symbol: "appletvremote.gen4") {
                Toggle(
                    "小米蓝牙语音遥控器 2 Pro",
                    isOn: Binding(
                        get: { vm.config.remoteControlEnabled },
                        set: { enabled in
                            vm.applyConfig(key: "remoteControlEnabled", value: String(enabled))
                            onConfigChanged()
                        }
                    )
                )
                .toggleStyle(QuillToggleStyle())
                .labelsHidden()
            }
            if vm.config.remoteControlEnabled {
                Divider()
                PreferenceRow("右上角语音键", detail: voiceTargetDetail, symbol: "mic.badge.plus") {
                    QuillSelectMenu(
                        title: "右上角语音键",
                        options: voiceTargetOptions,
                        selection: Binding(
                            get: { vm.config.remoteVoiceKeyTarget.rawValue },
                            set: { raw in
                                vm.applyConfig(key: "remoteVoiceKeyTarget", value: raw)
                                onConfigChanged()
                            }
                        ),
                        width: 214
                    )
                }
                Divider()
                PreferenceRow("蓝牙语音麦克风", detail: audioDetail, symbol: "mic.and.signal.meter") {
                    audioTrailingControl
                }
                Divider()
                PreferenceRow("其他按键捕获", detail: captureDetail, symbol: "gamecontroller") {
                    if vm.remoteStatus.inputMonitoringGranted {
                        Label("已就绪", systemImage: "checkmark.circle.fill")
                            .font(QuillTheme.label)
                            .foregroundStyle(QuillTheme.success)
                    } else {
                        Button("允许输入监控") { vm.requestRemoteInputMonitoring() }
                            .buttonStyle(QuillButtonStyle(role: .secondary, compact: true))
                    }
                }
            }
        }
        .onAppear { vm.refreshRemoteStatus() }
    }

    @ViewBuilder
    private var audioTrailingControl: some View {
        if vm.remoteStatus.isAudioReady {
            if isUsingBLEMic {
                Label("使用中", systemImage: "checkmark.circle.fill")
                    .font(QuillTheme.label)
                    .foregroundStyle(QuillTheme.success)
            } else {
                Button("设为当前麦") {
                    vm.applyConfig(key: "microphoneMode", value: MicrophoneMode.specific.rawValue)
                    vm.applyConfig(key: "selectedMicrophoneUID", value: AudioInputDeviceInfo.xiaomiRemoteBLEUID)
                    onConfigChanged()
                }
                .buttonStyle(QuillButtonStyle(role: .primary, compact: true))
            }
        } else if vm.remoteStatus.audioLinkState == .unauthorized {
            Button("打开蓝牙设置") { vm.requestRemoteAudioReconnect() }
                .buttonStyle(QuillButtonStyle(role: .secondary, compact: true))
        } else {
            Button("重新连接") { vm.requestRemoteAudioReconnect() }
                .buttonStyle(QuillButtonStyle(role: .secondary, compact: true))
        }
    }
}
