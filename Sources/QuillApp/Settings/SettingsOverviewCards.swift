import QuillCore
import SwiftUI

struct OverviewShortcutCard: View {
    @Bindable var vm: SettingsViewModel

    var body: some View {
        let canInsert = vm.permissions.canInsertAtCursor
        SurfaceCard {
            VStack(alignment: .leading, spacing: 14) {
                cardHeader(title: "听写快捷键", symbol: "keyboard") { vm.selectedTab = .shortcuts }
                Text(vm.config.primaryShortcut.displayName)
                    .font(SettingsType.keycapTitle)
                    .foregroundStyle(SettingsTheme.ink)
                Spacer(minLength: 4)
                HStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(canInsert ? SettingsTheme.emeraldSoft : SettingsTheme.amberSoft)
                            .frame(width: 34, height: 34)
                        Image(systemName: canInsert ? "checkmark.shield.fill" : "shield.slash")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(canInsert ? SettingsTheme.emerald : SettingsTheme.amber)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("辅助功能与注入")
                            .font(SettingsType.control)
                            .foregroundStyle(SettingsTheme.ink)
                            .lineLimit(1)
                        Text(canInsert ? "已授权 · 光标直写" : "待授权 · 点击配置")
                            .font(SettingsType.meta)
                            .foregroundStyle(SettingsTheme.inkSubtle)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button(canInsert ? "调整" : "授权") {
                        withAnimation(SettingsTheme.spring) { vm.selectedTab = .shortcuts }
                    }
                    .font(SettingsType.badge)
                    .foregroundStyle(SettingsTheme.accent)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(SettingsTheme.accentSoft))
                    .contentShape(Capsule())
                    .buttonStyle(.plain)
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: SettingsTheme.innerRadius, style: .continuous)
                        .fill(SettingsTheme.wellBg)
                )
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

struct OverviewServicesCard: View {
    @Bindable var vm: SettingsViewModel

    var body: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Label("服务状态", systemImage: "antenna.radiowaves.left.and.right")
                        .font(SettingsType.sectionTitle)
                        .foregroundStyle(SettingsTheme.inkMuted)
                    Spacer()
                    StatusPill(text: servicesPillText, color: servicesPillColor)
                    Button {
                        Task { await vm.runRealtimeProbe() }
                    } label: {
                        Image(systemName: vm.isProbing ? "hourglass" : "bolt")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(SettingsTheme.inkMuted)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(vm.isProbing)
                    .help("探测 Larky RT 连通性")
                    chevronButton { vm.selectedTab = .engine }
                }
                .frame(minHeight: SettingsTheme.cardHeaderHeight)
                Spacer(minLength: 0)
                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                    spacing: 10
                ) {
                    MiniStatusTile(symbolName: "waveform", label: "RT 流式", valueText: rtText, dotColor: rtColor)
                    MiniStatusTile(
                        symbolName: "doc.text",
                        label: "Batch 2.5",
                        valueText: vm.telemetry.latestBatchMs.map { "\($0) ms" } ?? "已接入",
                        dotColor: vm.isCredentialConfigured ? SettingsTheme.emerald : SettingsTheme.amber
                    )
                    MiniStatusTile(
                        symbolName: "sparkles",
                        label: "Magpie",
                        valueText: vm.telemetry.latestLLMMs.map { "\($0) ms" } ?? vm.config.llmModel,
                        dotColor: vm.config.llmEnabled ? SettingsTheme.emerald : SettingsTheme.inkSubtle
                    )
                    MiniStatusTile(
                        symbolName: "checkmark.seal",
                        label: "Decision",
                        valueText: vm.config.llmEnabled ? "已绑定" : "已停用",
                        dotColor: vm.config.llmEnabled ? SettingsTheme.emerald : SettingsTheme.inkSubtle
                    )
                }
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var servicesPillText: String {
        if let report = vm.probeReport {
            return report.isRealtimeOK ? "RT 可用" : "连接异常"
        }
        return vm.isCredentialConfigured ? "已配置" : "待配置"
    }

    private var servicesPillColor: Color {
        if let report = vm.probeReport {
            return report.isRealtimeOK ? SettingsTheme.emerald : SettingsTheme.danger
        }
        return vm.isCredentialConfigured ? SettingsTheme.emerald : SettingsTheme.amber
    }

    private var rtText: String {
        if let report = vm.probeReport, let ms = report.maiRealtime.latencyMs {
            return "\(ms) ms"
        }
        if vm.warmStatusState == .ready || vm.warmStatusState == .reused { return "已预热" }
        return vm.warmStatusState == .connecting ? "连接中" : "待机"
    }

    private var rtColor: Color {
        if let report = vm.probeReport {
            return report.isRealtimeOK ? SettingsTheme.emerald : SettingsTheme.danger
        }
        if vm.warmStatusState == .ready || vm.warmStatusState == .reused { return SettingsTheme.emerald }
        return vm.warmStatusState == .connecting ? SettingsTheme.amber : SettingsTheme.inkSubtle
    }
}

struct OverviewGatewayCard: View {
    @Bindable var vm: SettingsViewModel

    var body: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 14) {
                cardHeader(title: "网关与凭据", symbol: "key.horizontal") { vm.selectedTab = .engine }
                VStack(alignment: .leading, spacing: 4) {
                    Text(vm.gatewayHost)
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(SettingsTheme.ink)
                        .lineLimit(1)
                    Text(vm.isCredentialConfigured ? vm.larkyKeyStatus : "尚未配置 API Key")
                        .font(SettingsType.meta)
                        .foregroundStyle(SettingsTheme.inkSubtle)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                HStack(spacing: 16) {
                    miniStat(value: vm.config.engineMode.rawValue, label: "模式")
                    miniStat(value: shortStrategyLabel, label: "融合")
                    miniStat(value: "\(vm.config.llmTimeoutMs / 1000)s", label: "超时")
                }
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var shortStrategyLabel: String {
        switch vm.config.hybridMergeStrategy {
        case .llmMerge: "LLM"
        case .decisionSelect: "Decision"
        case .preferBatch: "Batch"
        }
    }

    private func miniStat(value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(SettingsType.rowTitle.monospacedDigit())
                .foregroundStyle(SettingsTheme.ink)
                .lineLimit(1)
            Text(label)
                .font(SettingsType.badge)
                .foregroundStyle(SettingsTheme.inkSubtle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct OverviewVocabularyCard: View {
    @Bindable var vm: SettingsViewModel

    var body: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 14) {
                cardHeader(title: "热词词典", symbol: "character.book.closed") { vm.selectedTab = .vocabulary }
                HStack(alignment: .center, spacing: 12) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text("\(vm.hotwords.count)")
                            .font(SettingsType.displayNumber)
                            .foregroundStyle(SettingsTheme.ink)
                        Text("个")
                            .font(SettingsType.sectionTitle)
                            .foregroundStyle(SettingsTheme.inkMuted)
                    }
                    Spacer(minLength: 4)
                    monograms
                }
                Spacer(minLength: 4)
                Text(vm.hotwordStatusText)
                    .font(SettingsType.meta)
                    .foregroundStyle(SettingsTheme.inkSubtle)
                    .lineLimit(1)
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var monograms: some View {
        let preview = Array(vm.hotwords.prefix(4))
        let overflow = max(0, vm.hotwords.count - preview.count)
        return HStack(spacing: 6) {
            if preview.isEmpty {
                TagChip(text: "待自动提取")
            } else {
                ForEach(preview, id: \.self) { term in
                    Text(String(term.prefix(1)).uppercased())
                        .font(SettingsType.control)
                        .foregroundStyle(SettingsTheme.ink)
                        .frame(width: 30, height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(SettingsTheme.wellBg)
                        )
                        .help(term)
                }
                if overflow > 0 {
                    Text("+\(overflow)")
                        .font(SettingsType.badgeDigits)
                        .foregroundStyle(SettingsTheme.inkMuted)
                        .padding(.horizontal, 8)
                        .frame(height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(SettingsTheme.wellBg)
                        )
                }
            }
        }
    }
}

@MainActor
private func cardHeader(title: String, symbol: String, action: @escaping () -> Void) -> some View {
    HStack {
        Label(title, systemImage: symbol)
            .font(SettingsType.sectionTitle)
            .foregroundStyle(SettingsTheme.inkMuted)
            .lineLimit(1)
        Spacer()
        chevronButton(action: action)
    }
    .frame(minHeight: SettingsTheme.cardHeaderHeight)
}

@MainActor
private func chevronButton(action: @escaping () -> Void) -> some View {
    Button {
        withAnimation(SettingsTheme.spring) { action() }
    } label: {
        Image(systemName: "chevron.right")
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(SettingsTheme.inkSubtle)
            .frame(width: 22, height: 22)
            .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
}
