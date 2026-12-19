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
        VStack(alignment: .leading, spacing: SettingsTheme.gridGap) {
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
                .font(SettingsType.pageTitle)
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
        SurfaceCard {
            VStack(alignment: .leading, spacing: 12) {
                Label("双路融合策略", systemImage: "arrow.triangle.merge")
                    .font(SettingsType.sectionTitle)
                    .foregroundStyle(SettingsTheme.inkMuted)
                    .frame(minHeight: SettingsTheme.cardHeaderHeight)
                HStack(spacing: 12) {
                    strategyCard(strategy: .llmMerge, title: "LLM 融合纠错", subtitle: "推荐 · 去口糊与提词")
                    strategyCard(strategy: .decisionSelect, title: "Decision 逐句优选", subtitle: "gemini-decision-2")
                    strategyCard(strategy: .preferBatch, title: "优先 Batch 2.5", subtitle: "直出高精定稿")
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var magpieModelCard: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("本机 Magpie 快速模型", systemImage: "sparkles")
                        .font(SettingsType.sectionTitle)
                        .foregroundStyle(SettingsTheme.inkMuted)
                    Spacer()
                    Text("\(vm.config.llmModel) + gemini-decision-2")
                        .font(SettingsType.mono)
                        .foregroundStyle(SettingsTheme.inkSubtle)
                }
                .frame(minHeight: SettingsTheme.cardHeaderHeight)
                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                    spacing: 10
                ) {
                    ForEach(fastModels, id: \.id) { model in
                        let selected = vm.config.llmModel == model.id
                        Button {
                            withAnimation(SettingsTheme.spring) {
                                vm.applyConfig(key: "llmModel", value: model.id)
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(selected ? .white : SettingsTheme.inkSubtle.opacity(0.45))
                                    .frame(width: 7, height: 7)
                                Text(model.label)
                                    .font(SettingsType.control)
                                Spacer()
                            }
                            .foregroundStyle(selected ? .white : SettingsTheme.ink)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(
                                RoundedRectangle(cornerRadius: SettingsTheme.innerRadius, style: .continuous)
                                    .fill(selected ? SettingsTheme.accent : SettingsTheme.wellBg)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: SettingsTheme.innerRadius, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var larkyCredentialsCard: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("Larky 网关与 API Key", systemImage: "key.horizontal")
                        .font(SettingsType.sectionTitle)
                        .foregroundStyle(SettingsTheme.inkMuted)
                    Spacer()
                    StatusPill(
                        text: vm.isCredentialConfigured ? vm.larkyKeyStatus : "未配置",
                        color: vm.isCredentialConfigured ? SettingsTheme.emerald : SettingsTheme.amber,
                        filled: false
                    )
                }
                .frame(minHeight: SettingsTheme.cardHeaderHeight)
                HStack(spacing: 10) {
                    TextField("网关地址", text: $baseURLDraft)
                        .textFieldStyle(.plain)
                        .font(SettingsType.mono)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: SettingsTheme.innerRadius, style: .continuous)
                                .fill(SettingsTheme.wellBg)
                        )
                    actionPill("保存地址") {
                        vm.applyConfig(key: "larkyBaseURL", value: baseURLDraft)
                        onConfigChanged()
                    }
                }
                HStack(spacing: 10) {
                    SecureField("输入 Larky API Key（lky_...）", text: $apiKeyDraft)
                        .textFieldStyle(.plain)
                        .font(SettingsType.mono)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: SettingsTheme.innerRadius, style: .continuous)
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
                        .font(SettingsType.meta)
                        .foregroundStyle(SettingsTheme.inkMuted)
                }
                if let statusMessage = vm.statusMessage {
                    Text(statusMessage)
                        .font(SettingsType.meta)
                        .foregroundStyle(SettingsTheme.danger)
                }
                Text("仅存 macOS 钥匙串（com.nocoo.quill）或 0600 文件 ~/.config/larky/keys/quill.env。")
                    .font(SettingsType.badge)
                    .foregroundStyle(SettingsTheme.inkSubtle)
            }
        }
    }

    private var probeCard: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("连通性自检与热连接", systemImage: "antenna.radiowaves.left.and.right")
                        .font(SettingsType.sectionTitle)
                        .foregroundStyle(SettingsTheme.inkMuted)
                    Spacer()
                    StatusPill(text: vm.warmStatusText, color: warmColor, filled: false)
                }
                .frame(minHeight: SettingsTheme.cardHeaderHeight)
                Text(vm.lastLatencySummary)
                    .font(SettingsType.mono)
                    .foregroundStyle(SettingsTheme.inkMuted)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: SettingsTheme.innerRadius, style: .continuous)
                            .fill(SettingsTheme.wellBg)
                    )
                HStack(spacing: 10) {
                    primaryPill(vm.isProbing ? "正在探测…" : "测试连接") {
                        Task { await vm.runRealtimeProbe() }
                    }
                    .disabled(vm.isProbing)
                    actionPill("立即预热连接", action: onPrewarmTapped)
                    Spacer()
                    Text("超时 \(vm.config.llmTimeoutMs / 1000)s")
                        .font(SettingsType.metaDigits)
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
                    .font(SettingsType.control)
                Spacer()
                Text(report.isRealtimeOK
                     ? "OK · \(report.maiRealtime.latencyMs ?? 0) ms"
                     : "失败 · \(report.maiRealtime.errorCode ?? "error")")
                    .font(SettingsType.metaDigits)
                    .foregroundStyle(report.isRealtimeOK ? SettingsTheme.emerald : SettingsTheme.danger)
            }
            if report.maiRealtime.errorCode == "ip_not_allowed" {
                Text("网关返回 403 ip_not_allowed：请确认 Larky 白名单包含当前 IPv4 与 IPv6 /64 前缀。")
                    .font(SettingsType.meta)
                    .foregroundStyle(SettingsTheme.amber)
            }
            HStack {
                Text("MAI-Transcribe-2.5 · \(report.maiBatch25.status)")
                Spacer()
                Text("Magpie · \(report.fastLlm.status)")
            }
            .font(SettingsType.badge)
            .foregroundStyle(SettingsTheme.inkSubtle)
        }
        .padding(12)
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
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(SettingsType.rowTitle)
                    .foregroundStyle(selected ? .white : SettingsTheme.ink)
                Text(subtitle)
                    .font(SettingsType.meta)
                    .foregroundStyle(selected ? .white.opacity(0.86) : SettingsTheme.inkSubtle)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: SettingsTheme.innerRadius, style: .continuous)
                    .fill(selected ? SettingsTheme.accent : SettingsTheme.wellBg)
            )
            .contentShape(RoundedRectangle(cornerRadius: SettingsTheme.innerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func primaryPill(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(SettingsType.control)
            .foregroundStyle(.white)
            .padding(.horizontal, 15)
            .padding(.vertical, 8.5)
            .background(Capsule().fill(SettingsTheme.accent))
            .contentShape(Capsule())
            .buttonStyle(.plain)
    }

    private func actionPill(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(SettingsType.control)
            .foregroundStyle(SettingsTheme.ink)
            .padding(.horizontal, 14)
            .padding(.vertical, 8.5)
            .background(Capsule().fill(SettingsTheme.wellBg))
            .contentShape(Capsule())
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
