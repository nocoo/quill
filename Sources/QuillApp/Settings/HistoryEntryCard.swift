import AppKit
import QuillCore
import SwiftUI

struct HistoryEntryCard: View {
    let entry: DictationHistoryEntry
    let activeProviderShortName: String
    let providerNameResolver: (SpeechProviderID) -> String
    let isPlaying: Bool
    let isRetrying: Bool
    let isRetryDisabled: Bool
    let onTogglePlay: () -> Void
    let onRetry: () -> Void
    let onDelete: () -> Void
    @State private var expanded = false
    @State private var copiedKey: String?
    @State private var resetTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerRow
            if entry.finalText.isEmpty {
                Text("转写失败 · 可播放原始录音核对，或点击「重跑」使用 Batch 模型重新识别")
                    .font(.system(size: 13.5))
                    .foregroundStyle(QuillTheme.detail)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(entry.finalText)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            summaryStrip
            if expanded {
                pipelineBreakdown
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(16)
        .preferenceSurface()
        .onDisappear { resetTask?.cancel() }
    }

    private var headerRow: some View {
        HStack(spacing: 8) {
            Text(Self.formatTimestamp(entry.createdAt))
                .font(QuillTheme.caption.monospacedDigit())
                .foregroundStyle(QuillTheme.detail)
            badge(entry.strategyLabel, color: QuillTheme.accent)
            badge(
                entry.insertionStatus,
                color: entry.insertionSucceeded ? QuillTheme.success : QuillTheme.caution
            )
            Spacer(minLength: 8)
            if entry.audioFileName != nil {
                HistoryAudioControls(
                    durationSeconds: entry.audioDurationSeconds,
                    activeProviderShortName: activeProviderShortName,
                    isPlaying: isPlaying,
                    isRetrying: isRetrying,
                    isRetryDisabled: isRetryDisabled,
                    onTogglePlay: onTogglePlay,
                    onRetry: onRetry
                )
            }
            copyButton(id: "final", text: entry.finalText, title: "复制", primary: true)
                .disabled(entry.finalText.isEmpty)
            Button {
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.2)) {
                    expanded.toggle()
                }
            } label: {
                Label(
                    expanded ? "收起" : "详情",
                    systemImage: expanded ? "chevron.up" : "chevron.down"
                )
            }
            .buttonStyle(QuillButtonStyle(role: .secondary, compact: true, horizontalPadding: 10))
            deleteButton
        }
    }

    private var deleteButton: some View {
        Button(action: onDelete) {
            Image(systemName: "trash")
                .font(.system(size: 13))
                .foregroundStyle(QuillTheme.detail)
                .frame(width: 28, height: 28)
                .contentShape(Circle())
        }
        .buttonStyle(PressFeedback())
        .help("删除此条记录及对应录音")
        .accessibilityLabel("删除历史记录")
    }

    private var summaryStrip: some View {
        Button {
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.2)) {
                expanded.toggle()
            }
        } label: {
            HStack(spacing: 12) {
                summaryChip(symbol: "waveform", text: asrSummary)
                summaryChip(symbol: "sparkles", text: llmSummary, tint: llmChipTint)
                summaryChip(symbol: "checkmark.seal", text: decisionSummary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(QuillTheme.inset.opacity(0.45), in: .rect(cornerRadius: 10, style: .continuous))
            .contentShape(.rect(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var pipelineBreakdown: some View {
        VStack(alignment: .leading, spacing: 10) {
            asrSection
            llmSection
            decisionSection
        }
        .padding(.top, 2)
    }

    private var asrSection: some View {
        let rtProvider = providerNameResolver(entry.realtimeProvider ?? .mai)
        let batchProvider = providerNameResolver(entry.batchProvider ?? .mai)
        return stageBox(title: "语音输入", symbol: "waveform", subtitle: entry.engineMode.title) {
            if let selected = entry.selectedSourceText, !selected.isEmpty {
                labeledTextRow(id: "selected", label: "原选区", text: selected)
            }
            if let rt = entry.realtimeText, !rt.isEmpty {
                labeledTextRow(id: "rt", label: "实时识别 (\(rtProvider))", text: rt)
            }
            if let batch = entry.batchText, !batch.isEmpty {
                labeledTextRow(id: "batch", label: "批量转写 (\(batchProvider))", text: batch)
            }
            if entry.realtimeText == nil && entry.batchText == nil {
                mutedLine("本次未记录原始语音转写文本。")
            }
        }
    }

    private var llmSection: some View {
        let modelTitle = entry.llmTrace?.model ?? "未调用大模型"
        let outcomeTitle = Self.llmOutcomeLabel(entry.llmTrace?.outcome)
        let reasonText = entry.llmTrace?.failureReason.map { " · \($0)" } ?? ""
        let latencyText = entry.llmTrace?.latencyMs.map { " · \($0)ms" } ?? ""
        return stageBox(
            title: "大模型清理",
            symbol: "sparkles",
            subtitle: "\(modelTitle) · \(outcomeTitle)\(reasonText)\(latencyText)"
        ) {
            if let cleaned = entry.llmTrace?.cleanedText, !cleaned.isEmpty {
                labeledTextRow(id: "llm", label: "清理输出", text: cleaned)
            } else {
                mutedLine(llmFallbackExplanation)
            }
        }
    }

    private var decisionSection: some View {
        let trace = entry.decisionTrace
        let status = trace?.statusSummary ?? "未启用"
        return stageBox(title: "Decision 模型", symbol: "checkmark.seal", subtitle: status) {
            if let merged = trace?.mergeResultText, !merged.isEmpty {
                labeledTextRow(id: "decision-merge", label: "双擎选句结果", text: merged)
            }
            if let trace, !trace.hotwordCandidates.isEmpty || !trace.keptHotwords.isEmpty {
                hotwordDecisionChips(candidates: trace.hotwordCandidates, kept: trace.keptHotwords)
            } else if trace?.mergeResultText == nil {
                mutedLine(status)
            }
        }
    }

    private func stageBox<Content: View>(
        title: String,
        symbol: String,
        subtitle: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Label(title, systemImage: symbol)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(QuillTheme.accent)
                Spacer(minLength: 8)
                Text(subtitle)
                    .font(QuillTheme.caption)
                    .foregroundStyle(QuillTheme.detail)
                    .lineLimit(1)
            }
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(QuillTheme.inset.opacity(0.38), in: .rect(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(QuillTheme.edge, lineWidth: 0.6)
        }
    }

    private func labeledTextRow(id: String, label: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(QuillTheme.detail)
                Spacer()
                copyButton(id: id, text: text, title: "复制", primary: false)
            }
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(.primary)
                .lineSpacing(3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func hotwordDecisionChips(candidates: [String], kept: [String]) -> some View {
        let keptSet = Set(kept.map { $0.lowercased() })
        return VStack(alignment: .leading, spacing: 6) {
            if !kept.isEmpty {
                chipRow(label: "保留入库", terms: kept, color: QuillTheme.success)
            }
            let dropped = candidates.filter { !keptSet.contains($0.lowercased()) }
            if !dropped.isEmpty {
                chipRow(label: "候选未保留", terms: dropped, color: QuillTheme.detail)
            }
        }
    }

    private func chipRow(label: String, terms: [String], color: Color) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(QuillTheme.detail)
                .padding(.top, 3)
            FlowChips(terms: terms, color: color)
        }
    }

    private func copyButton(id: String, text: String, title: String, primary: Bool) -> some View {
        let isCopied = copiedKey == id
        return Button {
            copyToPasteboard(text, key: id)
        } label: {
            Label(
                isCopied ? "已复制" : title,
                systemImage: isCopied ? "checkmark" : "doc.on.doc"
            )
        }
        .buttonStyle(
            QuillButtonStyle(
                role: primary ? .primary : .secondary,
                compact: true,
                horizontalPadding: primary ? 11 : 9
            )
        )
    }

    private func copyToPasteboard(_ text: String, key: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        resetTask?.cancel()
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.16)) {
            copiedKey = key
        }
        resetTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1_100))
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.16)) {
                if copiedKey == key { copiedKey = nil }
            }
        }
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.12), in: Capsule(style: .continuous))
            .lineLimit(1)
    }

    private func summaryChip(symbol: String, text: String, tint: Color = QuillTheme.detail) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(tint)
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(tint)
                .lineLimit(1)
        }
    }

    private func mutedLine(_ text: String) -> some View {
        Text(text)
            .font(QuillTheme.caption)
            .foregroundStyle(QuillTheme.detail)
    }
}

private extension HistoryEntryCard {
    var asrSummary: String {
        switch (entry.realtimeText != nil, entry.batchText != nil) {
        case (true, true): "语音: 实时 + 批量"
        case (true, false): "语音: 实时识别"
        case (false, true): "语音: 批量转写"
        case (false, false): "语音: \(entry.engineMode.shortName)"
        }
    }

    var llmSummary: String {
        guard let trace = entry.llmTrace else { return "大模型: 未调用" }
        if trace.outcome == CleanupOutcome.rawFallback.rawValue,
           let reason = trace.failureReason, !reason.isEmpty {
            return "大模型: 回退(\(reason))"
        }
        return "大模型: \(Self.llmOutcomeLabel(trace.outcome))"
    }

    var llmChipTint: Color {
        entry.llmTrace?.outcome == CleanupOutcome.rawFallback.rawValue ? QuillTheme.caution : QuillTheme.detail
    }

    var decisionSummary: String {
        let summary = entry.decisionTrace?.statusSummary ?? "未启用"
        return "Decision: \(summary)"
    }

    var llmFallbackExplanation: String {
        switch entry.llmTrace?.outcome {
        case CleanupOutcome.skipped.rawValue:
            return "本次跳过了大模型精校（未启用、立即上屏或未触发）。"
        case CleanupOutcome.rawFallback.rawValue:
            if let reason = entry.llmTrace?.failureReason, !reason.isEmpty {
                return "精校失败（\(reason)），已自动回退到语音识别结果。"
            }
            return "大模型精校超时或不可用，已自动回退到语音识别结果。"
        case CleanupOutcome.decisionSelected.rawValue:
            return "已由 Decision 模型直接完成逐句优选，无需额外清理。"
        default:
            return "本次未产生大模型清理输出。"
        }
    }

    static func llmOutcomeLabel(_ outcome: String?) -> String {
        switch outcome {
        case CleanupOutcome.cleaned.rawValue: "已清理"
        case CleanupOutcome.decisionSelected.rawValue: "逐句优选"
        case CleanupOutcome.rawFallback.rawValue: "回退原文"
        case CleanupOutcome.skipped.rawValue: "已跳过"
        default: "未调用"
        }
    }

    static let sameDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    static let fullFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()

    static func formatTimestamp(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) {
            return sameDayFormatter.string(from: date)
        }
        return fullFormatter.string(from: date)
    }
}

private struct HistoryAudioControls: View {
    let durationSeconds: Double?
    let activeProviderShortName: String
    let isPlaying: Bool
    let isRetrying: Bool
    let isRetryDisabled: Bool
    let onTogglePlay: () -> Void
    let onRetry: () -> Void

    private var durationLabel: String {
        guard let seconds = durationSeconds, seconds > 0 else { return "回放" }
        let total = max(1, Int(seconds.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    var body: some View {
        HStack(spacing: 6) {
            Button(action: onTogglePlay) {
                Label(
                    isPlaying ? "停止" : durationLabel,
                    systemImage: isPlaying ? "stop.fill" : "play.fill"
                )
                .monospacedDigit()
            }
            .buttonStyle(QuillButtonStyle(role: .secondary, compact: true, horizontalPadding: 10))
            .help(isPlaying ? "停止播放原始录音" : "播放本条原始录音")
            Button(action: onRetry) {
                HStack(spacing: 5) {
                    if isRetrying {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                    Text(isRetrying ? "重跑中" : "重跑")
                }
            }
            .buttonStyle(QuillButtonStyle(role: .secondary, compact: true, horizontalPadding: 10))
            .disabled(isRetryDisabled)
            .help(
                !isRetrying && isRetryDisabled
                    ? "已有 \(SettingsViewModel.maxConcurrentRetries) 条录音正在重跑，请稍候"
                    : "使用当前服务商（\(activeProviderShortName)）批量模型与大模型重新转写本条录音"
            )
        }
    }
}

private struct FlowChips: View {
    let terms: [String]
    let color: Color

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(terms, id: \.self) { term in
                    Text(term)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(color)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(color.opacity(0.12), in: Capsule(style: .continuous))
                }
            }
        }
    }
}
