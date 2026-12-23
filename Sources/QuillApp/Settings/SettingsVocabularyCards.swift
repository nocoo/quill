import AppKit
import QuillCore
import SwiftUI

enum VocabularyHeatStyle {
    static func overlayColor(for level: HotwordHeatLevel) -> Color {
        switch level {
        case .cold: .clear
        case .warm: dynamic(0x9BE9A8, 0x0E4429, lightAlpha: 0.24, darkAlpha: 0.48)
        case .active: dynamic(0x40C463, 0x006D32, lightAlpha: 0.20, darkAlpha: 0.44)
        case .hot: dynamic(0x30A14E, 0x26A641, lightAlpha: 0.24, darkAlpha: 0.34)
        case .blazing: dynamic(0x216E39, 0x39D353, lightAlpha: 0.26, darkAlpha: 0.32)
        }
    }

    static func swatchColor(for level: HotwordHeatLevel) -> Color {
        switch level {
        case .cold: dynamic(0xEBEDF0, 0x2D3343)
        case .warm: dynamic(0x9BE9A8, 0x0E4429)
        case .active: dynamic(0x40C463, 0x006D32)
        case .hot: dynamic(0x30A14E, 0x26A641)
        case .blazing: dynamic(0x216E39, 0x39D353)
        }
    }

    static func borderColor(for level: HotwordHeatLevel) -> Color {
        switch level {
        case .cold: QuillTheme.edge
        case .warm: dynamic(0x40C463, 0x196C2E, lightAlpha: 0.40, darkAlpha: 0.72)
        case .active: dynamic(0x30A14E, 0x2EA043, lightAlpha: 0.48, darkAlpha: 0.68)
        case .hot: dynamic(0x216E39, 0x39D353, lightAlpha: 0.52, darkAlpha: 0.68)
        case .blazing: dynamic(0x196C2E, 0x56D364, lightAlpha: 0.68, darkAlpha: 0.82)
        }
    }

    static func badgeFill(for level: HotwordHeatLevel) -> Color {
        switch level {
        case .cold: QuillTheme.inset
        case .warm: dynamic(0x40C463, 0x0E4429, lightAlpha: 0.18, darkAlpha: 0.90)
        case .active: dynamic(0x30A14E, 0x006D32, lightAlpha: 0.20, darkAlpha: 0.85)
        case .hot: dynamic(0x216E39, 0x26A641, lightAlpha: 0.20, darkAlpha: 0.35)
        case .blazing: dynamic(0x1A7F37, 0x39D353, lightAlpha: 0.24, darkAlpha: 0.32)
        }
    }

    static func badgeTextColor(for level: HotwordHeatLevel) -> Color {
        switch level {
        case .cold: QuillTheme.detail
        case .warm, .active: dynamic(0x1A7F37, 0x7EE787)
        case .hot: dynamic(0x116329, 0x56D364)
        case .blazing: dynamic(0x0E4429, 0x7EE787)
        }
    }

    private static func dynamic(
        _ light: UInt32,
        _ dark: UInt32,
        lightAlpha: CGFloat = 1,
        darkAlpha: CGFloat = 1
    ) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let value = isDark ? dark : light
            let alpha = isDark ? darkAlpha : lightAlpha
            return NSColor(
                srgbRed: CGFloat(value >> 16) / 255,
                green: CGFloat((value >> 8) & 255) / 255,
                blue: CGFloat(value & 255) / 255,
                alpha: alpha
            )
        })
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
