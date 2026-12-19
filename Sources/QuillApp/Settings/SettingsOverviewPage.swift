import QuillCore
import SwiftUI

struct SettingsOverviewPage: View {
    @Bindable var vm: SettingsViewModel
    let onConfigChanged: () -> Void
    let onPrewarmTapped: () -> Void
    let onRunDemo: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsTheme.gridGap) {
            pageHeader
            heroStatusCard
            latencyMetricsRow
            EngineSegmentedBar(selectedMode: vm.config.engineMode) { mode in
                vm.applyConfig(key: "engineMode", value: mode.rawValue)
                onConfigChanged()
            }
            quickTogglesRow
            HStack(spacing: SettingsTheme.gridGap) {
                OverviewShortcutCard(vm: vm)
                OverviewServicesCard(vm: vm)
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: SettingsTheme.gridGap) {
                OverviewGatewayCard(vm: vm)
                OverviewVocabularyCard(vm: vm)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var pageHeader: some View {
        HStack(alignment: .center) {
            Text("概览")
                .font(SettingsType.pageTitle)
                .foregroundStyle(SettingsTheme.ink)
            Spacer()
            HStack(spacing: 10) {
                CircleActionButton(
                    symbolName: vm.permissions.isFullyReady ? "checkmark" : "exclamationmark",
                    tooltip: vm.permissions.isFullyReady ? "权限全部就绪（点击刷新）" : "存在待授权项（点击刷新）",
                    background: vm.permissions.isFullyReady ? SettingsTheme.emerald : SettingsTheme.amber,
                    foreground: .white
                ) {
                    vm.refreshPermissions()
                }
                CircleActionButton(
                    symbolName: "bolt.fill",
                    tooltip: "立即预热云端连接"
                ) {
                    onPrewarmTapped()
                }
            }
        }
        .padding(.bottom, 2)
    }

    private var heroStatusCard: some View {
        SurfaceCard(padding: 22, blushRight: true) {
            HStack(alignment: .center, spacing: 20) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        Label("状态", systemImage: "waveform.path.ecg")
                            .font(SettingsType.sectionTitle)
                            .foregroundStyle(SettingsTheme.inkMuted)
                        StatusPill(text: heroStatusLabel, color: heroStatusColor)
                    }
                    HStack(spacing: 14) {
                        ZStack {
                            Circle()
                                .fill(SettingsTheme.accentSoft)
                                .frame(width: 48, height: 48)
                            Image(systemName: modeSymbol(vm.config.engineMode))
                                .font(.system(size: 20, weight: .bold))
                                .foregroundStyle(SettingsTheme.accent)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text(modeHeadline(vm.config.engineMode))
                                .font(SettingsType.heroTitle)
                                .foregroundStyle(SettingsTheme.ink)
                            HStack(spacing: 8) {
                                TagChip(text: vm.config.llmModel)
                                TagChip(
                                    text: vm.config.activationMode == .toggle ? "按一下触发" : "按住说话",
                                    tint: SettingsTheme.amber,
                                    background: SettingsTheme.amberSoft
                                )
                            }
                        }
                    }
                    HStack(spacing: 32) {
                        heroMeta(label: "版本", value: "v\(QuillVersion.current)")
                        heroMeta(label: "长连接", value: vm.warmStatusText)
                        heroMeta(label: "已存热词", value: "\(vm.hotwords.count) 条")
                    }
                }
                Spacer(minLength: 12)
                ScallopedSealButton(symbolName: "play.fill", tooltip: "立即预览灵动岛演示") {
                    onRunDemo()
                }
            }
        }
    }

    private var latencyMetricsRow: some View {
        HStack(spacing: SettingsTheme.gridGap) {
            MetricTile(
                symbolName: "arrow.up",
                title: "收尾耗时",
                valueText: vm.telemetry.latestPrimaryMs.map { "\($0)" } ?? "—",
                unit: vm.telemetry.latestPrimaryMs == nil ? "" : "ms",
                subtitle: primarySubtitle,
                peakText: vm.telemetry.peakPrimaryMs.map { "峰值 \($0) ms" } ?? "暂无样本",
                samples: vm.telemetry.primarySamples
            )
            MetricTile(
                symbolName: "arrow.down",
                title: "Batch / 精校",
                valueText: vm.telemetry.latestSecondaryMs.map { "\($0)" } ?? "—",
                unit: vm.telemetry.latestSecondaryMs == nil ? "" : "ms",
                subtitle: secondarySubtitle,
                peakText: vm.telemetry.peakSecondaryMs.map { "峰值 \($0) ms" } ?? "暂无样本",
                samples: vm.telemetry.secondarySamples
            )
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var quickTogglesRow: some View {
        HStack(spacing: SettingsTheme.gridGap) {
            QuickToggleTile(
                symbolName: "text.bubble.fill",
                title: "实时流式草稿",
                subtitle: vm.config.showLiveTranscript ? "说话时展开文字" : "仅显示波形",
                isOn: vm.config.showLiveTranscript
            ) {
                vm.applyConfig(
                    key: "showLiveTranscript",
                    value: vm.config.showLiveTranscript ? "false" : "true"
                )
            }
            QuickToggleTile(
                symbolName: "hand.tap.fill",
                title: "按一下切换模式",
                subtitle: vm.config.activationMode == .toggle ? "再按一次结束并上屏" : "当前为按住说话",
                isOn: vm.config.activationMode == .toggle
            ) {
                let next: ActivationMode = vm.config.activationMode == .toggle ? .hold : .toggle
                vm.applyConfig(key: "activationMode", value: next.rawValue)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func heroMeta(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(SettingsType.badge)
                .foregroundStyle(SettingsTheme.inkSubtle)
            Text(value)
                .font(SettingsType.rowTitle.monospacedDigit())
                .foregroundStyle(SettingsTheme.ink)
        }
    }

    private var heroStatusLabel: String {
        if vm.config.engineMode == .demo { return "演示就绪" }
        if !vm.permissions.isFullyReady { return "待授权" }
        return vm.isCredentialConfigured ? "运行中" : "缺 Key"
    }

    private var heroStatusColor: Color {
        if vm.config.engineMode == .demo { return SettingsTheme.emerald }
        if !vm.permissions.isFullyReady || !vm.isCredentialConfigured { return SettingsTheme.amber }
        return SettingsTheme.emerald
    }

    private var primarySubtitle: String {
        if let first = vm.telemetry.latestFirstTextMs {
            let conn = vm.telemetry.latestReused ? "复用" : "建连"
            return "\(conn) · 首字 \(first) ms"
        }
        return "完成一次语音听写后记录"
    }

    private var secondarySubtitle: String {
        let batch = vm.telemetry.latestBatchMs.map { "Batch \($0) ms" }
        let llm = vm.telemetry.latestLLMMs.map { "LLM \($0) ms" }
        let parts = [batch, llm].compactMap { $0 }
        return parts.isEmpty ? "双擎 / 批处理后更新" : parts.joined(separator: " · ")
    }

    private func modeHeadline(_ mode: EngineMode) -> String {
        switch mode {
        case .demo: "本地演示模式"
        case .rtOnly: "MAI-2-RT 实时"
        case .batchOnly: "MAI-2.5 批处理"
        case .hybrid: "双擎混合 · RT + 2.5"
        }
    }

    private func modeSymbol(_ mode: EngineMode) -> String {
        switch mode {
        case .demo: "sparkles"
        case .rtOnly: "waveform"
        case .batchOnly: "doc.text.fill"
        case .hybrid: "bolt.horizontal.fill"
        }
    }
}
