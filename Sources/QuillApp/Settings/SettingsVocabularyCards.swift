import QuillCore
import SwiftUI

enum VocabularyHeatStyle {
    static func overlayColor(for level: HotwordHeatLevel) -> Color {
        switch level {
        case .cold: .clear
        case .warm: QuillTheme.caution.opacity(0.08)
        case .active: QuillTheme.caution.opacity(0.15)
        case .hot: Color.orange.opacity(0.20)
        case .blazing: QuillTheme.danger.opacity(0.20)
        }
    }

    static func swatchColor(for level: HotwordHeatLevel) -> Color {
        switch level {
        case .cold: QuillTheme.inset
        case .warm: QuillTheme.caution.opacity(0.28)
        case .active: QuillTheme.caution.opacity(0.50)
        case .hot: Color.orange.opacity(0.72)
        case .blazing: QuillTheme.danger.opacity(0.85)
        }
    }

    static func borderColor(for level: HotwordHeatLevel) -> Color {
        switch level {
        case .cold: QuillTheme.edge
        case .warm: QuillTheme.caution.opacity(0.26)
        case .active: QuillTheme.caution.opacity(0.42)
        case .hot: Color.orange.opacity(0.52)
        case .blazing: QuillTheme.danger.opacity(0.58)
        }
    }

    static func badgeFill(for level: HotwordHeatLevel) -> Color {
        switch level {
        case .cold: QuillTheme.inset
        case .warm: QuillTheme.caution.opacity(0.16)
        case .active: QuillTheme.caution.opacity(0.24)
        case .hot: Color.orange.opacity(0.28)
        case .blazing: QuillTheme.danger.opacity(0.26)
        }
    }

    static func badgeTextColor(for level: HotwordHeatLevel) -> Color {
        switch level {
        case .cold: QuillTheme.detail
        case .warm, .active: QuillTheme.caution
        case .hot: Color.orange
        case .blazing: QuillTheme.danger
        }
    }
}

struct HotwordEntryCard: View {
    let entry: HotwordEntry
    let onToggleLock: () -> Void
    let onRemove: () -> Void

    var body: some View {
        let level = entry.heatLevel
        HStack(spacing: 6) {
            Text(entry.term)
                .font(QuillTheme.label)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(tooltip)
            Spacer(minLength: 2)
            if entry.hitCount > 0 {
                Text("\(entry.hitCount)")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(VocabularyHeatStyle.badgeTextColor(for: level))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(VocabularyHeatStyle.badgeFill(for: level), in: .capsule)
                    .help("累计命中 \(entry.hitCount) 次")
            }
            lockButton
            removeButton
        }
        .padding(.leading, 13)
        .padding(.trailing, 7)
        .frame(height: 44)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 13).fill(QuillTheme.surface.opacity(0.82))
                RoundedRectangle(cornerRadius: 13).fill(VocabularyHeatStyle.overlayColor(for: level))
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 13)
                .strokeBorder(VocabularyHeatStyle.borderColor(for: level), lineWidth: level >= .active ? 0.9 : 0.6)
        }
    }

    private var lockButton: some View {
        Button(action: onToggleLock) {
            Image(systemName: entry.isLocked ? "lock.fill" : "lock.open")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(entry.isLocked ? QuillTheme.accent : QuillTheme.detail.opacity(0.55))
                .frame(width: 24, height: 28)
                .contentShape(Circle())
        }
        .buttonStyle(PressFeedback())
        .accessibilityLabel(entry.isLocked ? "解锁热词 \(entry.term)" : "锁定热词 \(entry.term)")
        .help(entry.isLocked ? "已锁定（免疫自动淘汰）· 点击解锁" : "点击锁定，防止自动修改或淘汰")
    }

    private var removeButton: some View {
        Button(action: onRemove) {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(QuillTheme.detail.opacity(0.75))
                .frame(width: 24, height: 28)
                .contentShape(Circle())
        }
        .buttonStyle(PressFeedback())
        .accessibilityLabel("移除热词 \(entry.term)")
        .help("移除热词")
    }

    private var tooltip: String {
        let lockState = entry.isLocked ? "已锁定" : "未锁定"
        return "\(entry.term) · 命中 \(entry.hitCount) 次 · \(entry.source.label) · \(lockState)"
    }
}

struct RetiredHotwordCard: View {
    let item: RetiredHotwordEntry
    let onRescue: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.term)
                    .font(QuillTheme.label)
                    .foregroundStyle(.primary.opacity(0.84))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(QuillTheme.detail)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button(action: onRescue) {
                Label("捞回", systemImage: "arrow.uturn.backward")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(QuillTheme.accent)
                    .padding(.horizontal, 9)
                    .frame(height: 28)
                    .background(QuillTheme.accent.opacity(0.12), in: .capsule)
            }
            .buttonStyle(PressFeedback())
            .help("恢复至活跃热词并自动锁定")
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(QuillTheme.detail.opacity(0.7))
                    .frame(width: 24, height: 28)
                    .contentShape(Circle())
            }
            .buttonStyle(PressFeedback())
            .accessibilityLabel("彻底移除淘汰词 \(item.term)")
            .help("从淘汰列表中移除")
        }
        .padding(.leading, 13)
        .padding(.trailing, 7)
        .frame(height: 50)
        .background(QuillTheme.surface.opacity(0.6), in: .rect(cornerRadius: 13))
        .overlay {
            RoundedRectangle(cornerRadius: 13).strokeBorder(QuillTheme.edge, lineWidth: 0.6)
        }
    }

    private var subtitle: String {
        item.hitCount > 0 ? "\(item.reasonSummary) · 曾命中 \(item.hitCount) 次" : item.reasonSummary
    }
}

struct VocabularyMappingCard: View {
    let rule: VocabularyMapping
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 7) {
            Text(rule.displayText)
                .font(QuillTheme.label)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(rule.displayText)
            Spacer(minLength: 0)
            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(QuillTheme.detail)
                    .frame(width: 28, height: 28)
                    .contentShape(Circle())
            }
            .buttonStyle(PressFeedback())
            .accessibilityLabel("移除映射 \(rule.displayText)")
            .help("移除映射")
        }
        .padding(.leading, 14)
        .padding(.trailing, 7)
        .frame(height: 44)
        .background(QuillTheme.surface.opacity(0.76), in: .rect(cornerRadius: 13))
        .overlay {
            RoundedRectangle(cornerRadius: 13).strokeBorder(QuillTheme.edge, lineWidth: 0.6)
        }
    }
}
