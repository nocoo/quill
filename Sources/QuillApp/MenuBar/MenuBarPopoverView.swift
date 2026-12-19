import QuillCore
import SwiftUI

struct MenuBarPopoverActions {
    let onToggleDictation: () -> Void
    let onCopyLastResult: () -> Void
    let onRunDemo: () -> Void
    let onOpenSettings: (SettingsTab) -> Void
    let onConfigChanged: () -> Void
    let onQuit: () -> Void
}

struct MenuBarPopoverView: View {
    @Bindable var vm: SettingsViewModel
    let isSessionActive: Bool
    let hasLastResult: Bool
    let actions: MenuBarPopoverActions

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            heroHeader
            metricsRow
            modeStrip
            primaryActionsRow
            statusListCard
            footerBar
        }
        .padding(14)
        .frame(width: 384)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(SettingsTheme.canvasBg)
        )
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var heroHeader: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: heroSymbol)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(heroTint)
                Text(heroHeadline)
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(SettingsTheme.ink)
                Text(heroSubtitle)
                    .font(SettingsType.sectionTitle)
                    .foregroundStyle(SettingsTheme.inkMuted)
                Spacer()
                Button {
                    actions.onOpenSettings(.overview)
                } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(SettingsTheme.inkMuted)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(SettingsTheme.cardBg))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("打开偏好设置")
            }
            HStack(spacing: 6) {
                TagChip(text: modeLabel, tint: SettingsTheme.ink, background: SettingsTheme.wellBg)
                TagChip(text: vm.config.llmModel, tint: SettingsTheme.inkMuted, background: SettingsTheme.wellBg)
                TagChip(text: vm.config.primaryShortcut.displayName, tint: SettingsTheme.inkMuted)
                Spacer(minLength: 0)
                TagChip(text: "v\(QuillVersion.current)", tint: SettingsTheme.inkSubtle)
            }
        }
        .padding(.horizontal, 2)
        .padding(.bottom, 2)
    }

    private var metricsRow: some View {
        HStack(spacing: 10) {
            popoverMetricCard(
                PopoverMetricSpec(
                    symbol: "arrow.up",
                    title: "收尾",
                    pill: vm.telemetry.peakPrimaryMs.map { "峰值 \($0) ms" } ?? "待测",
                    value: vm.telemetry.latestPrimaryMs.map { "\($0)" } ?? "—",
                    unit: vm.telemetry.latestPrimaryMs == nil ? "" : "ms",
                    caption: primaryCaption,
                    samples: vm.telemetry.primarySamples
                )
            )
            popoverMetricCard(
                PopoverMetricSpec(
                    symbol: "arrow.down",
                    title: "精校",
                    pill: strategyShort,
                    value: vm.telemetry.latestSecondaryMs.map { "\($0)" } ?? "—",
                    unit: vm.telemetry.latestSecondaryMs == nil ? "" : "ms",
                    caption: secondaryCaption,
                    samples: vm.telemetry.secondarySamples
                )
            )
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var modeStrip: some View {
        HStack(spacing: 5) {
            modePill(.demo, title: "演示")
            modePill(.rtOnly, title: "RT")
            modePill(.batchOnly, title: "Batch")
            modePill(.hybrid, title: "双擎")
        }
        .padding(4)
        .background(
            Capsule().fill(SettingsTheme.cardBg)
        )
    }

    private var primaryActionsRow: some View {
        HStack(spacing: 10) {
            Button(action: actions.onToggleDictation) {
                HStack(spacing: 8) {
                    Image(systemName: isSessionActive ? "stop.fill" : "mic.fill")
                        .font(.system(size: 13.5, weight: .bold))
                    Text(isSessionActive ? "停止并上屏" : "开始语音听写")
                        .font(SettingsType.control)
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(isSessionActive ? SettingsTheme.danger : SettingsTheme.accent)
                )
                .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            }
            .buttonStyle(.plain)

            Button(action: actions.onCopyLastResult) {
                HStack(spacing: 6) {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 13, weight: .semibold))
                    Text("复制上次")
                        .font(SettingsType.control)
                }
                .foregroundStyle(hasLastResult ? SettingsTheme.ink : SettingsTheme.inkSubtle)
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(SettingsTheme.cardBg)
                )
                .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(!hasLastResult)
        }
    }

    private var statusListCard: some View {
        VStack(spacing: 0) {
            statusRow(
                symbol: "mic.fill",
                title: "麦克风",
                value: vm.permissions.canCaptureRealAudio ? "已就绪" : "待授权",
                dot: vm.permissions.canCaptureRealAudio ? SettingsTheme.emerald : SettingsTheme.amber
            )
            rowDivider
            statusRow(
                symbol: "accessibility",
                title: "辅助功能与注入",
                value: vm.permissions.canInsertAtCursor ? "已就绪" : "待授权",
                dot: vm.permissions.canInsertAtCursor ? SettingsTheme.emerald : SettingsTheme.amber
            )
            rowDivider
            statusRow(
                symbol: "bolt.horizontal.fill",
                title: "Larky 长连接",
                value: warmShort,
                dot: warmColor
            )
            rowDivider
            Button {
                actions.onOpenSettings(.vocabulary)
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: "character.book.closed")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(SettingsTheme.inkMuted)
                        .frame(width: 16)
                    Text("热词词典")
                        .font(SettingsType.meta)
                        .foregroundStyle(SettingsTheme.ink)
                    Spacer()
                    Text("\(vm.hotwords.count) 条")
                        .font(SettingsType.metaDigits)
                        .foregroundStyle(SettingsTheme.inkMuted)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(SettingsTheme.inkSubtle)
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 9.5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(SettingsTheme.cardBg)
        )
    }

    private var footerBar: some View {
        HStack(spacing: 6) {
            footerButton(symbol: "play.fill", title: "演示自检", action: actions.onRunDemo)
            Spacer()
            footerButton(symbol: "slider.horizontal.3", title: "偏好设置") {
                actions.onOpenSettings(.overview)
            }
            Spacer()
            footerButton(symbol: "power", title: "退出", tint: SettingsTheme.inkMuted, action: actions.onQuit)
        }
        .padding(.horizontal, 6)
        .padding(.top, 2)
    }
}

private extension MenuBarPopoverView {
    struct PopoverMetricSpec {
        let symbol: String
        let title: String
        let pill: String
        let value: String
        let unit: String
        let caption: String
        let samples: [Int]
    }

    func popoverMetricCard(_ spec: PopoverMetricSpec) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: spec.symbol)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(SettingsTheme.inkMuted)
                    Text(spec.title)
                        .font(SettingsType.badge)
                        .foregroundStyle(SettingsTheme.inkMuted)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    Text(spec.pill)
                        .font(SettingsType.badgeDigits)
                        .foregroundStyle(SettingsTheme.inkSubtle)
                        .lineLimit(1)
                        .layoutPriority(1)
                }
                .frame(height: 20)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(spec.value)
                        .font(.system(size: 27, weight: .bold).monospacedDigit())
                        .foregroundStyle(SettingsTheme.ink)
                        .lineLimit(1)
                    if !spec.unit.isEmpty {
                        Text(spec.unit)
                            .font(SettingsType.badge)
                            .foregroundStyle(SettingsTheme.inkMuted)
                            .lineLimit(1)
                    }
                }
                .frame(height: 32, alignment: .leading)
            }
            .padding([.horizontal, .top], 14)
            SparklineChart(samples: spec.samples, height: 28, horizontalInset: 14)
                .padding(.top, 6)
            Text(spec.caption)
                .font(SettingsType.badgeDigits)
                .foregroundStyle(SettingsTheme.inkSubtle)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .padding(.top, 4)
                .padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(SettingsTheme.cardBg)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    func modePill(_ mode: EngineMode, title: String) -> some View {
        let selected = vm.config.engineMode == mode
        return Button {
            withAnimation(SettingsTheme.spring) {
                vm.applyConfig(key: "engineMode", value: mode.rawValue)
                actions.onConfigChanged()
            }
        } label: {
            Text(title)
                .font(SettingsType.badge)
                .foregroundStyle(selected ? .white : SettingsTheme.ink)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6.5)
                .background(
                    Capsule().fill(selected ? SettingsTheme.accent : SettingsTheme.wellBg)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    func statusRow(symbol: String, title: String, value: String, dot: Color) -> some View {
        HStack(spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(SettingsTheme.inkMuted)
                .frame(width: 16)
            Text(title)
                .font(SettingsType.meta)
                .foregroundStyle(SettingsTheme.ink)
            Spacer()
            Circle().fill(dot).frame(width: 7, height: 7)
            Text(value)
                .font(SettingsType.metaDigits)
                .foregroundStyle(SettingsTheme.inkMuted)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
    }

    var rowDivider: some View {
        Rectangle()
            .fill(SettingsTheme.canvasBg)
            .frame(height: 1)
            .padding(.leading, 38)
    }

    func footerButton(
        symbol: String,
        title: String,
        tint: Color = SettingsTheme.ink,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 11.5, weight: .semibold))
                Text(title)
                    .font(SettingsType.badge)
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    var heroSymbol: String {
        if isSessionActive { return "waveform.circle.fill" }
        if !vm.permissions.isFullyReady { return "exclamationmark.circle.fill" }
        return "checkmark.circle.fill"
    }

    var heroTint: Color {
        if isSessionActive { return SettingsTheme.accent }
        if !vm.permissions.isFullyReady { return SettingsTheme.amber }
        return SettingsTheme.emerald
    }

    var heroHeadline: String {
        if isSessionActive { return "录音中" }
        if vm.config.engineMode == .demo { return "演示" }
        return vm.permissions.isFullyReady ? "就绪" : "待授权"
    }

    var heroSubtitle: String {
        if isSessionActive { return "点击停止" }
        return vm.isCredentialConfigured || vm.config.engineMode == .demo ? "运行正常" : "缺 Key"
    }

    var modeLabel: String {
        switch vm.config.engineMode {
        case .demo: "演示"
        case .rtOnly: "RT 流式"
        case .batchOnly: "Batch"
        case .hybrid: "双擎"
        }
    }

    var strategyShort: String {
        switch vm.config.hybridMergeStrategy {
        case .llmMerge: "LLM"
        case .decisionSelect: "Decision"
        case .preferBatch: "Batch"
        }
    }

    var primaryCaption: String {
        if let first = vm.telemetry.latestFirstTextMs {
            return "\(vm.telemetry.latestReused ? "复用" : "新建") · 首字 \(first) ms"
        }
        return "听写后记录"
    }

    var secondaryCaption: String {
        if vm.telemetry.latestLLMMs != nil { return vm.config.llmModel }
        if vm.telemetry.latestBatchMs != nil { return "MAI-2.5 Batch" }
        return "双擎后更新"
    }

    var warmShort: String {
        switch vm.warmStatusState {
        case .ready: "已预热"
        case .reused: "已复用"
        case .connecting: "预热中"
        case .cold: "待机"
        }
    }

    var warmColor: Color {
        switch vm.warmStatusState {
        case .ready, .reused: SettingsTheme.emerald
        case .connecting: SettingsTheme.amber
        case .cold: SettingsTheme.inkSubtle
        }
    }
}
