import QuillCore
import SwiftUI

struct SettingsEnginePage: View {
    let vm: SettingsViewModel
    let onConfigChanged: () -> Void
    let onPrewarmTapped: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let models: [(value: String, title: String)] = [
        ("group/fast", "group/fast · 约 0.3 s"),
        ("group/steering", "group/steering · 约 0.3 s"),
        ("auto/glm-5.3-flash", "glm-5.3-flash · 约 1.0 s"),
        ("auto/minimax-m3.1-flash", "minimax-m3.1 · 约 1.1 s"),
        ("auto/deepseek-v4-pro", "deepseek-v4-pro · 约 1.2 s"),
        ("group/coding", "group/coding · 较慢")
    ]

    private var modelOptions: [(value: String, title: String)] {
        if models.contains(where: { $0.value == vm.config.llmModel }) {
            return models
        }
        return [(vm.config.llmModel, vm.config.llmModel)] + models
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader("双擎与纠错") {
                Label(vm.warmStatusState.title, systemImage: "bolt.horizontal.fill")
                    .font(QuillTheme.label)
                    .foregroundStyle(vm.warmStatusState.color)
                    .help("Larky 实时连接")
                ToolbarAction(
                    title: "预热实时连接",
                    symbol: "bolt",
                    tint: vm.warmStatusState == .connecting ? QuillTheme.caution : nil,
                    feedback: { prewarmToolbarFeedback(for: vm) },
                    action: onPrewarmTapped
                )
            }
            VStack(alignment: .leading, spacing: 10) {
                EngineSelector(vm: vm, onChange: onConfigChanged)
                Text(modeDetail)
                    .font(QuillTheme.caption)
                    .foregroundStyle(QuillTheme.detail)
                    .padding(.leading, 5)
            }
            processing
            microphone
            if !vm.isCredentialConfigured || (vm.config.llmEnabled && vm.magpieReachable == false) {
                SetupGuideCard(vm: vm, showConfigureButton: false)
            }
            GatewaySettings(vm: vm, onConfigChanged: onConfigChanged)
            connection
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: vm.config.engineMode)
        .onAppear { vm.refreshMicrophones() }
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

    private var microphone: some View {
        PreferenceGroup("麦克风") {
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
                .frame(width: 298)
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
    }

    private var modeDetail: String {
        switch vm.config.engineMode {
        case .rtOnly: "MAI-2-RT 在说话时实时转写，停止后输出精校结果。"
        case .batchOnly: "录音结束后，MAI-2.5 一次性转写整段语音。"
        case .hybrid: "MAI-2-RT 提供实时草稿，MAI-2.5 在录音结束后转写整段语音。"
        }
    }

    private var strategyDetail: String {
        switch vm.config.hybridMergeStrategy {
        case .llmMerge: "结合两份转写稿，修正错字与口误"
        case .decisionSelect: "由 gemini-decision-2 逐句选择"
        case .preferBatch: "优先使用高精度的 MAI-2.5 结果"
        }
    }

    private var outputLanguageDetail: String {
        switch vm.config.outputLanguage {
        case .auto: "说什么出什么；口述“输出为英文”会交由 LLM 处理"
        case .english: "默认输出英文；立即上屏时保留实时原文不翻译"
        case .chinese: "默认输出简体中文；立即上屏时保留实时原文不翻译"
        }
    }

    private var processing: some View {
        PreferenceGroup("本机精校") {
            if vm.config.engineMode == .hybrid {
                PreferenceRow("融合策略", detail: strategyDetail, symbol: "arrow.triangle.merge") {
                    QuillSegmentedPicker(
                        options: HybridMergeStrategy.allCases.map { ($0, $0.title) },
                        selection: Binding(
                            get: { vm.config.hybridMergeStrategy },
                            set: { strategy in
                                vm.applyConfig(key: "hybridMergeStrategy", value: strategy.rawValue)
                                onConfigChanged()
                            }
                        )
                    )
                    .frame(width: 298)
                }
                Divider()
            }
            PreferenceRow("输出语言", detail: outputLanguageDetail, symbol: "globe") {
                QuillSegmentedPicker(
                    options: OutputLanguage.allCases.map { ($0, $0.title) },
                    selection: Binding(
                        get: { vm.config.outputLanguage },
                        set: { vm.applyConfig(key: "outputLanguage", value: $0.rawValue) }
                    )
                )
                .frame(width: 222)
            }
            Divider()
            PreferenceRow("Magpie 快速模型", detail: modelDetail, symbol: "sparkles") {
                QuillSelectMenu(
                    title: "Magpie 快速模型",
                    options: modelOptions,
                    selection: Binding(
                        get: { vm.config.llmModel },
                        set: { vm.applyConfig(key: "llmModel", value: $0) }
                    ),
                    width: 256
                )
                .help(vm.config.llmModel)
            }
        }
    }

    private var modelDetail: String {
        let seconds = Double(vm.config.llmTimeoutMs) / 1_000
        return vm.config.llmEnabled ? "热词筛选由 gemini-decision-2 完成 · 超时 \(seconds.formatted()) s" : "已停用精校"
    }

    private var connection: some View {
        PreferenceGroup("连接诊断") {
            PreferenceRow("Larky 实时转写", detail: vm.warmStatusText, symbol: "waveform") {
                HStack(spacing: 10) {
                    Button("立即预热", action: onPrewarmTapped)
                        .buttonStyle(QuillButtonStyle(role: .secondary, compact: true))
                    ProbeButton(vm: vm)
                }
            }
            if let report = vm.probeReport {
                Divider()
                probeSummary(report)
            }
            Divider()
            VStack(alignment: .leading, spacing: 5) {
                Text("最近一次听写").font(QuillTheme.label)
                Text(vm.lastLatencySummary)
                    .font(QuillTheme.caption.monospacedDigit())
                    .foregroundStyle(QuillTheme.detail)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 13)
        }
    }

    private func probeSummary(_ report: LarkyProbeReport) -> some View {
        let result = report.maiRealtime
        let latency = result.latencyMs.map { " · \($0) ms" } ?? ""
        let message = report.isRealtimeOK ? "连接成功" + latency : "连接失败 · \(result.errorCode ?? "error")"
        return VStack(alignment: .leading, spacing: 7) {
            Label(message, systemImage: report.isRealtimeOK ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(QuillTheme.label)
                .foregroundStyle(report.isRealtimeOK ? QuillTheme.success : QuillTheme.danger)
            if result.errorCode == "ip_not_allowed" {
                Text("403 ip_not_allowed · 请检查 Larky 白名单是否包含当前 IPv4 和 IPv6 /64 前缀。")
                    .foregroundStyle(QuillTheme.caution)
            }
            Text("MAI-Transcribe-2.5 · \(report.maiBatch25.status)    Magpie · \(report.fastLlm.status)")
                .foregroundStyle(QuillTheme.detail)
        }
        .font(QuillTheme.caption)
        .textSelection(.enabled)
        .padding(.vertical, 13)
    }
}

private struct GatewaySettings: View {
    let vm: SettingsViewModel
    let onConfigChanged: () -> Void
    @State private var address = ""
    @State private var apiKey = ""
    @FocusState private var addressFocused: Bool
    @FocusState private var keyFocused: Bool

    private var editedURL: String { address.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var addressChanged: Bool { editedURL != vm.config.larkyBaseURL }

    var body: some View {
        PreferenceGroup("Larky 网关") {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Text("网关地址").frame(width: 68, alignment: .leading)
                    TextField("网关地址", text: $address)
                        .focused($addressFocused)
                        .quillField(focused: addressFocused)
                        .onChange(of: vm.config.larkyBaseURL, initial: true) { previous, saved in
                            if previous == saved || editedURL == previous { address = saved }
                            if previous != saved { apiKey = "" }
                        }
                        .onSubmit(saveAddress)
                    Button("保存地址", action: saveAddress)
                        .buttonStyle(QuillButtonStyle(role: .secondary))
                        .disabled(!addressChanged)
                }
                HStack(spacing: 12) {
                    Text("API Key").frame(width: 68, alignment: .leading)
                    SecureField("输入 Larky API Key", text: $apiKey)
                        .focused($keyFocused)
                        .quillField(focused: keyFocused)
                        .onSubmit(saveKey)
                    Button("存入钥匙串", action: saveKey)
                        .buttonStyle(QuillButtonStyle(role: .primary))
                        .disabled(apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("清除") {
                        vm.deleteLarkyAPIKey()
                        apiKey = ""
                        onConfigChanged()
                    }
                    .buttonStyle(QuillButtonStyle(role: .destructive))
                    .help("清除当前网关保存在钥匙串中的密钥")
                }
                .disabled(addressChanged)
                credentialStatus
            }
            .font(QuillTheme.label)
            .padding(.vertical, 14)
        }
    }

    private var credentialStatus: some View {
        HStack(spacing: 12) {
            Label("\(vm.gatewayHost) · \(vm.larkyKeyStatus)", systemImage: "key.horizontal")
                .lineLimit(1)
                .help("读取顺序：钥匙串 com.nocoo.quill → 环境变量 LARKY_API_KEY → 0600 文件 ~/.config/larky/keys/quill.env")
            Spacer(minLength: 8)
            if addressChanged {
                Text("先保存网关地址，再管理对应的 API Key。")
                    .foregroundStyle(QuillTheme.caution)
                    .lineLimit(1)
            } else if let message = vm.keyFeedbackMessage {
                Text(message)
                    .lineLimit(1)
            }
        }
        .font(QuillTheme.caption)
        .foregroundStyle(QuillTheme.detail)
        .frame(height: 18)
    }

    private func saveAddress() {
        guard addressChanged else { return }
        vm.applyConfig(key: "larkyBaseURL", value: editedURL)
        guard vm.statusMessage == nil else { return }
        address = vm.config.larkyBaseURL
        onConfigChanged()
    }

    private func saveKey() {
        guard !addressChanged else { return }
        vm.saveLarkyAPIKey(apiKey)
        apiKey = ""
        onConfigChanged()
    }
}
