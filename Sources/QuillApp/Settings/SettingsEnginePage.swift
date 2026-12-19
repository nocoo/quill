import QuillCore
import SwiftUI

struct SettingsEnginePage: View {
    @Bindable var vm: SettingsViewModel
    let onConfigChanged: () -> Void
    let onPrewarmTapped: () -> Void
    @State private var baseURLDraft: String
    @State private var apiKeyDraft = ""

    private let fastModels: [(id: String, label: String)] = [
        ("group/fast", "group/fast · ~0.3s"),
        ("group/steering", "group/steering · 同速"),
        ("auto/glm-5.3-flash", "glm-5.3-flash · ~1.0s"),
        ("auto/minimax-m3.1-flash", "minimax-m3.1 · ~1.1s"),
        ("auto/deepseek-v4-pro", "deepseek-v4-pro · ~1.2s"),
        ("group/coding", "group/coding · 较慢")
    ]

    init(
        vm: SettingsViewModel,
        onConfigChanged: @escaping () -> Void,
        onPrewarmTapped: @escaping () -> Void
    ) {
        self.vm = vm
        self.onConfigChanged = onConfigChanged
        self.onPrewarmTapped = onPrewarmTapped
        _baseURLDraft = State(initialValue: vm.config.larkyBaseURL)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            pageHeader
            EngineSegmentedBar(selectedMode: vm.config.engineMode) { mode in
                vm.applyConfig(key: "engineMode", value: mode.rawValue)
                onConfigChanged()
            }
            if vm.config.engineMode == .hybrid {
                hybridStrategyCard
            }
            if vm.config.engineMode == .batchOnly || vm.config.engineMode == .hybrid {
                magpieModelCard
            }
            larkyCredentialsCard
            probeCard
        }
    }

    private var pageHeader: some View {
        HStack {
            Text("云端双擎与纠错")
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(SettingsTheme.ink)
            Spacer()
            TagChip(
                text: "Magpie 常驻",
                tint: SettingsTheme.accent,
                background: SettingsTheme.accentSoft
            )
        }
        .padding(.bottom, 2)
    }

    private var hybridStrategyCard: some View {
        SurfaceCard(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                Label("双路融合策略", systemImage: "arrow.triangle.merge")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(SettingsTheme.inkMuted)
                HStack(spacing: 10) {
                    strategyCard(
                        strategy: .llmMerge,
                        title: "LLM 融合纠错",
                        subtitle: "推荐 · 去口糊与提词"
                    )
                    strategyCard(
                        strategy: .decisionSelect,
                        title: "Decision 逐句优选",
                        subtitle: "gemini-decision-2"
                    )
                    strategyCard(
                        strategy: .preferBatch,
                        title: "优先 Batch 2.5",
                        subtitle: "直出高精定稿"
                    )
                }
            }
        }
    }

    private var magpieModelCard: some View {
        SurfaceCard(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("本机 Magpie 快速模型", systemImage: "sparkles")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(SettingsTheme.inkMuted)
                    Spacer()
                    Text("\(vm.config.llmModel) + gemini-decision-2")
                        .font(.system(size: 11, weight: .semibold).monospaced())
                        .foregroundStyle(SettingsTheme.inkSubtle)
                }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(fastModels, id: \.id) { model in
                        let selected = vm.config.llmModel == model.id
                        Button {
                            withAnimation(SettingsTheme.spring) {
                                vm.applyConfig(key: "llmModel", value: model.id)
                            }
                        } label: {
                            HStack {
                                Circle()
                                    .fill(selected ? .white : SettingsTheme.inkSubtle.opacity(0.45))
                                    .frame(width: 6, height: 6)
                                Text(model.label)
                                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                                Spacer()
                            }
                            .foregroundStyle(selected ? .white : SettingsTheme.ink)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(
                                RoundedRectangle(cornerRadius: SettingsTheme.innerRadius, style: .continuous)
                                    .fill(selected ? SettingsTheme.accent : SettingsTheme.wellBg)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var larkyCredentialsCard: some View {
        SurfaceCard(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("Larky 网关与 API Key", systemImage: "key.horizontal")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(SettingsTheme.inkMuted)
                    Spacer()
                    StatusPill(
                        text: vm.isCredentialConfigured ? vm.larkyKeyStatus : "未配置",
                        color: vm.isCredentialConfigured ? SettingsTheme.emerald : SettingsTheme.amber,
                        filled: false
                    )
                }
                HStack(spacing: 8) {
                    TextField("网关地址", text: $baseURLDraft)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5, design: .monospaced))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(SettingsTheme.wellBg)
                        )
                    actionPill("保存地址") {
                        vm.applyConfig(key: "larkyBaseURL", value: baseURLDraft)
                        onConfigChanged()
                    }
                }
                HStack(spacing: 8) {
                    SecureField("输入 Larky API Key（lky_...）", text: $apiKeyDraft)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5, design: .monospaced))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(SettingsTheme.wellBg)
                        )
                    primaryPill("存钥匙串") {
                        vm.saveLarkyAPIKey(apiKeyDraft)
                        apiKeyDraft = ""
                        onConfigChanged()
                    }
                    actionPill("清除") {
                        vm.deleteLarkyAPIKey()
                        onConfigChanged()
                    }
                }
                if let feedback = vm.keyFeedbackMessage {
                    Text(feedback)
                        .font(.system(size: 11.5))
                        .foregroundStyle(SettingsTheme.inkMuted)
                }
                if let statusMessage = vm.statusMessage {
                    Text(statusMessage)
                        .font(.system(size: 11.5))
                        .foregroundStyle(SettingsTheme.danger)
                }
                Text("仅存 macOS 钥匙串（com.nocoo.quill）或 0600 文件 ~/.config/larky/keys/quill.env。")
                    .font(.system(size: 11))
                    .foregroundStyle(SettingsTheme.inkSubtle)
            }
        }
    }

    private var probeCard: some View {
        SurfaceCard(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("连通性自检与热连接", systemImage: "antenna.radiowaves.left.and.right")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(SettingsTheme.inkMuted)
                    Spacer()
                    StatusPill(
                        text: vm.warmStatusText,
                        color: warmColor,
                        filled: false
                    )
                }
                Text(vm.lastLatencySummary)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(SettingsTheme.inkMuted)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: SettingsTheme.innerRadius, style: .continuous)
                            .fill(SettingsTheme.wellBg)
                    )
                HStack(spacing: 8) {
                    primaryPill(vm.isProbing ? "正在探测…" : "测试连接") {
                        Task { await vm.runRealtimeProbe() }
                    }
                    .disabled(vm.isProbing)
                    actionPill("立即预热连接", action: onPrewarmTapped)
                    Spacer()
                    Text("超时 \(vm.config.llmTimeoutMs / 1000)s")
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(SettingsTheme.inkSubtle)
                }
                if let report = vm.probeReport {
                    probeSummary(report)
                }
            }
        }
    }

    private func probeSummary(_ report: LarkyProbeReport) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("MAI-Transcribe-2-RT")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Text(report.isRealtimeOK
                     ? "OK · \(report.maiRealtime.latencyMs ?? 0) ms"
                     : "失败 · \(report.maiRealtime.errorCode ?? "error")")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(report.isRealtimeOK ? SettingsTheme.emerald : SettingsTheme.danger)
            }
            if report.maiRealtime.errorCode == "ip_not_allowed" {
                Text("网关返回 403 ip_not_allowed：请确认 Larky 白名单包含当前 IPv4 与 IPv6 /64 前缀。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(SettingsTheme.amber)
            }
            HStack {
                Text("MAI-Transcribe-2.5 · \(report.maiBatch25.status)")
                Spacer()
                Text("Magpie · \(report.fastLlm.status)")
            }
            .font(.system(size: 11))
            .foregroundStyle(SettingsTheme.inkSubtle)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: SettingsTheme.innerRadius, style: .continuous)
                .fill(SettingsTheme.wellBg)
        )
    }

    private func strategyCard(strategy: HybridMergeStrategy, title: String, subtitle: String) -> some View {
        let selected = vm.config.hybridMergeStrategy == strategy
        return Button {
            withAnimation(SettingsTheme.spring) {
                vm.applyConfig(key: "hybridMergeStrategy", value: strategy.rawValue)
                onConfigChanged()
            }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(selected ? .white : SettingsTheme.ink)
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(selected ? .white.opacity(0.84) : SettingsTheme.inkSubtle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: SettingsTheme.innerRadius, style: .continuous)
                    .fill(selected ? SettingsTheme.accent : SettingsTheme.wellBg)
            )
        }
        .buttonStyle(.plain)
    }

    private func primaryPill(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 13)
            .padding(.vertical, 7)
            .background(Capsule().fill(SettingsTheme.accent))
            .buttonStyle(.plain)
    }

    private func actionPill(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(SettingsTheme.ink)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Capsule().fill(SettingsTheme.wellBg))
            .buttonStyle(.plain)
    }

    private var warmColor: Color {
        switch vm.warmStatusState {
        case .ready, .reused: SettingsTheme.emerald
        case .connecting: SettingsTheme.amber
        case .cold: SettingsTheme.inkMuted
        }
    }
}
