import QuillCore
import SwiftUI

struct SettingsCloudPage: View {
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
            PageHeader("云端与模型") {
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
            if !vm.isCredentialConfigured || (vm.config.llmEnabled && vm.magpieReachable == false) {
                SetupGuideCard(vm: vm, showConfigureButton: false)
            }
            GatewaySettings(vm: vm, onConfigChanged: onConfigChanged)
            connection
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: vm.config.engineMode)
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
            Divider()
            PreferenceRow("Decision 接口", detail: decisionRouteDetail, symbol: "waveform.badge.magnifyingglass") {
                QuillSegmentedPicker(
                    options: DecisionRoute.allCases.map { ($0, $0.title) },
                    selection: Binding(
                        get: { vm.config.decisionRoute },
                        set: { route in
                            vm.applyConfig(key: "decisionRoute", value: route.rawValue)
                            onConfigChanged()
                        }
                    )
                )
                .frame(width: 222)
            }
        }
    }

    private var modelDetail: String {
        let seconds = Double(vm.config.llmTimeoutMs) / 1_000
        return vm.config.llmEnabled ? "热词筛选由 gemini-decision-2 完成 · 超时 \(seconds.formatted()) s" : "已停用精校"
    }

    private var decisionRouteDetail: String {
        switch vm.config.decisionRoute {
        case .googleNative:
            if vm.isGoogleDecisionKeyConfigured {
                return "直连 Google 附带 16 kHz 录音（读取 Magpie 密钥：\(vm.googleDecisionKeyStatus)）"
            }
            return "未在 Magpie 中读取到 Google Key，将自动回退 Magpie 文本裁决"
        case .magpieProxy:
            return "经本机 Magpie /v1/decisions 纯文本裁决（不发送录音）"
        }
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

    private func probeSummary(_ report: SpeechProbeReport) -> some View {
        let result = report.realtime
        let latency = result.latencyMs.map { " · \($0) ms" } ?? ""
        let message = report.isRealtimeOK ? "连接成功" + latency : "连接失败 · \(result.errorCode ?? "error")"
        return VStack(alignment: .leading, spacing: 7) {
            Label(message, systemImage: report.isRealtimeOK ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(QuillTheme.label)
                .foregroundStyle(report.isRealtimeOK ? QuillTheme.success : QuillTheme.danger)
            if let guidance = report.userGuidance, !report.isRealtimeOK {
                Text(guidance)
                    .foregroundStyle(QuillTheme.caution)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Batch · \(report.batch.status)    Magpie · \(report.fastLlm.status)")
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
                    Button("保存密钥", action: saveKey)
                        .buttonStyle(QuillButtonStyle(role: .primary))
                        .disabled(apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("清除") {
                        vm.deleteAPIKey()
                        apiKey = ""
                        onConfigChanged()
                    }
                    .buttonStyle(QuillButtonStyle(role: .destructive))
                    .help("清除 ~/.config/larky/keys/quill.env 中保存的密钥")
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
            Label("\(vm.gatewayHost) · \(vm.activeProviderCredentialStatus)", systemImage: "key.horizontal")
                .lineLimit(1)
                .help("读取顺序：0600 文件 ~/.config/larky/keys/quill.env → 环境变量 LARKY_API_KEY")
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
        vm.saveAPIKey(apiKey)
        apiKey = ""
        onConfigChanged()
    }
}
