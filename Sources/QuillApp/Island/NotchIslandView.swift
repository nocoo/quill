import QuillCore
import SwiftUI

enum IslandAction {
    case stop
    case insertPreview
    case copy
}

extension IslandViewModel {
    var islandAction: IslandAction? {
        switch phase {
        case .listeningCompact, .listeningExpanded: isLatched ? .stop : nil
        case .refining: (preview.isEmpty || isCommandMode) ? nil : .insertPreview
        case .feedback: pendingCopyText == nil ? nil : .copy
        case .hidden, .committed: nil
        }
    }

    var isWarningAlert: Bool {
        if case .feedback(_, .warning) = phase {
            return isPersistentFeedback
        }
        return false
    }
}

struct NotchIslandView: View {
    let vm: IslandViewModel
    let onStopTapped: () -> Void
    let onCopyTapped: () -> Void
    let onDismissTapped: () -> Void
    var onHitPathChange: (Path?) -> Void = { _ in }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var bounds = CGRect.zero

    private var open: Bool { vm.phase != .hidden && vm.phase != .committed }
    private var notched: Bool { vm.geometry?.isNotched ?? true }
    private var notchWidth: CGFloat { vm.geometry?.notchWidth ?? 186 }
    private var notchHeight: CGFloat { vm.geometry?.notchHeight ?? 36 }
    private var shoulder: CGFloat { notched ? vm.geometry?.topShoulderRadius ?? 10 : 0 }
    private var withPreview: Bool { vm.phase == .listeningExpanded || vm.islandAction == .insertPreview }
    private var compact: Bool { vm.phase == .listeningCompact || (vm.phase == .refining && !withPreview) }

    private var width: CGFloat {
        if !open { return notchWidth + 2 * shoulder }
        if compact { return notched ? notchWidth + 208 : 348 }
        if vm.islandAction == .copy {
            return min(536, max(464, notchWidth + 300))
        }
        if withPreview {
            return min(520, max(448, notchWidth + 284))
        }
        return max(392, notchWidth + 224)
    }

    private var headerHeight: CGFloat {
        if !open { return notchHeight }
        if notched { return max(32, notchHeight) }
        return compact ? 46 : 40
    }

    private var outline: NotchIslandShape {
        NotchIslandShape(topRadius: shoulder, bottomRadius: open ? 24 : 11)
    }

    private var hitPath: Path? {
        guard open, vm.islandAction != nil, !bounds.isEmpty else { return nil }
        return outline.path(in: bounds)
    }

    private var motion: Animation? {
        if reduceMotion { return nil }
        return open ? .spring(duration: 0.32, bounce: 0.14) : .smooth(duration: 0.16)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .frame(height: headerHeight)
            if open {
                tray
                    .transition(.opacity.combined(with: .offset(y: reduceMotion ? 0 : -4)))
            }
            if let notice = vm.transientNotice {
                Text(notice)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.orange)
                    .padding(.vertical, 5)
                    .padding(.horizontal, 10)
                    .background(Capsule().fill(Color.black.opacity(0.65)))
                    .padding(.bottom, 6)
            }
        }
        .padding(.horizontal, shoulder + 17)
        .frame(width: width)
        .clipShape(outline)
        .background { IslandSurface(vm: vm, outline: outline, open: open) }
        .opacity(open || notched ? 1 : 0)
        .overlay {
            if vm.islandAction == .insertPreview {
                Color.clear
                    .contentShape(outline)
                    .onTapGesture { onStopTapped() }
            }
        }
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named("islandCanvas"))
        } action: { newBounds in
            bounds = newBounds
        }
        .onChange(of: hitPath, initial: true) { _, path in onHitPathChange(path) }
        .animation(motion, value: open)
        .animation(motion, value: vm.phase)
        .frame(
            width: NotchGeometryResolver.panelWidth,
            height: NotchGeometryResolver.panelHeight,
            alignment: .top
        )
        .coordinateSpace(name: "islandCanvas")
        .environment(\.colorScheme, .dark)
    }

    private var header: some View {
        HStack(spacing: 8) {
            if open {
                leadingWing
                Spacer(minLength: 0)
                trailingWing
            }
        }
        .frame(maxWidth: .infinity)
        .overlay {
            if open && compact && !notched {
                IslandPrompt(vm: vm)
                    .padding(.horizontal, 72)
                    .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder
    private var leadingWing: some View {
        if case .feedback(_, let tone) = vm.phase {
            let title = vm.isWarningAlert ? "未能上屏" : tone.title
            let fg = vm.isWarningAlert ? IslandPalette.warningInk : tone.color
            Label(title, systemImage: tone.symbol)
                .font(.system(size: 12.5, weight: vm.isWarningAlert ? .bold : .semibold))
                .foregroundStyle(fg)
        } else {
            IslandSpectrum(vm: vm)
            if withPreview, let count = vm.selectedTextCount {
                Text("已选 \(count) 字")
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(IslandPalette.ice)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(IslandPalette.ice.opacity(0.18), in: Capsule())
            } else if let badge = vm.outputLanguageBadge, withPreview || !notched {
                Text(badge)
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(IslandPalette.ice)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(IslandPalette.ice.opacity(0.18), in: Capsule())
            }
            if vm.islandAction == .insertPreview {
                Text("定稿中")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(IslandPalette.ice)
            }
        }
    }

    @ViewBuilder
    private var trailingWing: some View {
        switch vm.islandAction {
        case .copy:
            HStack(spacing: 6) {
                IslandCopyButton(
                    label: vm.isPersistentFeedback ? "一键复制" : "复制",
                    warningStyle: vm.isWarningAlert,
                    action: onCopyTapped
                )
                .id(vm.toastGeneration)
                if vm.isPersistentFeedback {
                    Button(action: onDismissTapped) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .frame(width: 24, height: 24)
                            .islandControl(style: vm.isWarningAlert ? .warningSecondary : .normal)
                    }
                    .buttonStyle(.plain)
                    .help("关闭悬浮提示 (Esc)")
                    .accessibilityLabel("关闭悬浮提示")
                }
            }
        case .insertPreview:
            Label("立即上屏", systemImage: "return")
                .font(.system(size: 11.5, weight: .semibold))
                .padding(.horizontal, 10)
                .frame(height: 24)
                .islandControl()
                .help("点击灵动岛或再按一次快捷键，立即插入实时文本")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { onStopTapped() }
        case .stop, nil:
            Text(String(format: "%d:%02d", vm.elapsedSeconds / 60, vm.elapsedSeconds % 60))
                .font(.system(size: 12.5, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundStyle(.white.opacity(0.86))
                .contentTransition(.numericText())
                .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: vm.elapsedSeconds)
                .accessibilityLabel("已录制 \(vm.elapsedSeconds) 秒")
            if vm.islandAction == .stop {
                Button(action: onStopTapped) {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 9, weight: .bold))
                        .frame(width: 24, height: 24)
                        .islandControl(stop: true)
                }
                .buttonStyle(.plain)
                .help("结束听写并插入光标")
                .accessibilityLabel("结束听写并插入光标")
            }
        }
    }

    @ViewBuilder
    private var tray: some View {
        if withPreview {
            IslandTranscript(preview: vm.preview)
                .padding(.top, 5)
                .padding(.bottom, 17)
        } else if case .feedback(let message, _) = vm.phase {
            feedbackTray(message: message)
        } else if notched {
            IslandPrompt(vm: vm)
                .frame(height: 22)
                .padding(.bottom, 13)
        }
    }

    private func feedbackTray(message: String) -> some View {
        let isWarn = vm.isWarningAlert
        let primaryFG: Color = isWarn ? IslandPalette.warningInk : .white
        let secondaryFG: Color = isWarn ? IslandPalette.warningInk.opacity(0.92) : .white.opacity(0.88)
        let cardBG: Color = isWarn ? IslandPalette.warningInk.opacity(0.10) : Color.white.opacity(0.08)
        let cardStroke: Color = isWarn ? IslandPalette.warningInk.opacity(0.18) : Color.white.opacity(0.12)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(message)
                    .font(.system(size: 13.5, weight: isWarn ? .semibold : .medium))
                    .foregroundStyle(primaryFG)
                if vm.isPersistentFeedback {
                    Spacer(minLength: 4)
                    Text("Esc 关闭")
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(isWarn ? IslandPalette.warningInk.opacity(0.76) : .white.opacity(0.65))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            isWarn ? IslandPalette.warningInk.opacity(0.12) : Color.white.opacity(0.10),
                            in: Capsule()
                        )
                }
            }
            if let copyText = vm.pendingCopyText {
                Text(copyText)
                    .font(.system(size: 13, weight: isWarn ? .medium : .regular))
                    .foregroundStyle(secondaryFG)
                    .lineLimit(vm.isPersistentFeedback ? 4 : 2)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(cardBG, in: .rect(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(cardStroke, lineWidth: 0.75)
                    }
            }
        }
        .lineSpacing(3)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 4)
        .padding(.bottom, 16)
    }
}
