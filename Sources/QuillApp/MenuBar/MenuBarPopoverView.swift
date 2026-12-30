import QuillCore
import SwiftUI

enum MenuBarAction: Equatable {
    case toggleDictation
    case settings(SettingsTab)
    case modeChanged
    case quit
}

struct MenuBarPopoverView: View {
    static let width: CGFloat = 396
    let vm: SettingsViewModel
    let island: IslandViewModel
    let perform: (MenuBarAction) -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var presented = false

    private var readiness: String {
        if island.phase.isListening { return "正在录音" }
        if island.phase == .refining { return "正在定稿" }
        if vm.permissions.needsRestartForInsertion { return "建议重启生效" }
        if !vm.permissions.isFullyReady { return "权限待设置" }
        if !vm.isCredentialConfigured { return "待配置 API Key" }
        if vm.config.llmEnabled && vm.magpieReachable == false { return "Magpie 未连接" }
        return "听写就绪"
    }

    var body: some View {
        ViewThatFits(in: .vertical) {
            content.fixedSize(horizontal: false, vertical: true)
            ScrollView { content }
        }
        .frame(width: Self.width)
        .background {
            if reduceTransparency {
                QuillTheme.canvas
            } else {
                WindowMaterial(material: .underWindowBackground, radius: 28, alwaysActive: true)
                QuillTheme.canvas.opacity(0.46)
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(QuillTheme.edge.opacity(0.8), lineWidth: 0.8)
        }
        .clipShape(.rect(cornerRadius: 28, style: .continuous))
        .tint(QuillTheme.accent)
        .scaleEffect(presented || reduceMotion ? 1 : 0.97, anchor: .topTrailing)
        .opacity(presented || reduceMotion ? 1 : 0)
        .onAppear {
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.16)) { presented = true }
        }
    }

    private var content: some View {
        VStack(spacing: 13) {
            HStack(spacing: 10) {
                BrandLogoView(size: 28)
                Text("Quill").font(.system(size: 18, weight: .bold))
                Text(readiness).font(QuillTheme.caption).foregroundStyle(QuillTheme.detail).lineLimit(1)
                Spacer(minLength: 4)
                HStack(spacing: 8) {
                    ToolbarAction(title: "热词词典", symbol: "character.book.closed") {
                        perform(.settings(.vocabulary))
                    }
                    ToolbarAction(title: "历史记录", symbol: "clock.arrow.circlepath") {
                        perform(.settings(.history))
                    }
                    ToolbarAction(title: "偏好设置", symbol: "gearshape") {
                        perform(.settings(.overview))
                    }
                    .keyboardShortcut(",")
                }
            }
            .padding(.horizontal, 4)
            DictationButton(vm: vm, island: island) { perform(.toggleDictation) }
            VStack(spacing: 9) {
                providerSwitcherRow
                microphoneSwitcherRow
            }
            if let message = vm.statusMessage {
                Text(message).font(QuillTheme.caption).foregroundStyle(QuillTheme.danger)
            }
            LatencyTrends(vm: vm, compact: true)
                .padding(.horizontal, 6)
                .padding(.top, 3)
            Divider()
            details
            Divider()
            HStack(spacing: 12) {
                Button { perform(.settings(.about)) } label: { Label("关于 Quill", systemImage: "info.circle") }
                    .foregroundStyle(QuillTheme.accent)
                    .buttonStyle(PressFeedback())
                Spacer()
                QuillVersionBadge(compact: true)
                Button { perform(.quit) } label: { Label("退出", systemImage: "power") }
                    .foregroundStyle(QuillTheme.accent)
                    .buttonStyle(PressFeedback())
                    .keyboardShortcut("q")
            }
            .font(QuillTheme.label)
            .padding(.horizontal, 6)
        }
        .padding(14)
        .padding(.bottom, 3)
    }

    private var providerSwitcherRow: some View {
        let options = vm.registeredProviders.map { ($0.id, $0.shortName) }
        return HStack(spacing: 8) {
            Label("语音服务", systemImage: "waveform.badge.mic")
                .font(QuillTheme.caption)
                .foregroundStyle(QuillTheme.detail)
            Spacer(minLength: 4)
            if !options.isEmpty {
                QuillSegmentedPicker(
                    options: options,
                    selection: Binding(
                        get: { vm.config.speechProvider },
                        set: { providerID in
                            vm.switchSpeechProvider(providerID)
                            perform(.modeChanged)
                        }
                    )
                )
                .frame(width: 172)
            }
        }
        .padding(.horizontal, 6)
    }

    private var microphoneSwitcherRow: some View {
        let items = MicrophoneQuickMenuBuilder.buildItems(
            mode: vm.config.microphoneMode,
            selectedUID: vm.config.selectedMicrophoneUID,
            devices: vm.availableMicrophones
        )
        let current = MicrophoneQuickMenuBuilder.currentSelection(
            mode: vm.config.microphoneMode,
            selectedUID: vm.config.selectedMicrophoneUID,
            devices: vm.availableMicrophones
        )
        return HStack(spacing: 8) {
            Label("麦克风", systemImage: "mic")
                .font(QuillTheme.caption)
                .foregroundStyle(QuillTheme.detail)
                .lineLimit(1)
            Spacer(minLength: 4)
            if vm.permissions.canCaptureRealAudio {
                QuillSelectMenu(
                    title: "麦克风",
                    options: items.map { ($0.option, $0.title) },
                    selection: Binding(
                        get: { current },
                        set: { option in
                            vm.selectMicrophoneOption(option)
                            perform(.modeChanged)
                        }
                    ),
                    width: 224,
                    controlHeight: 32,
                    fontSize: 12.5
                )
            } else {
                Button {
                    perform(.settings(.system))
                } label: {
                    HStack(spacing: 4) {
                        Text("待授权 · 前往设置")
                            .font(.system(size: 12, weight: .medium))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .foregroundStyle(QuillTheme.caution)
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(QuillTheme.caution.opacity(0.12), in: Capsule())
                }
                .buttonStyle(PressFeedback())
            }
        }
        .padding(.horizontal, 6)
    }

    private var accessibilityMenuValue: String {
        if vm.permissions.needsRestartForInsertion { return "建议重启" }
        return vm.permissions.canInsertAtCursor ? "已就绪" : "待授权"
    }

    private var accessibilityMenuColor: Color {
        if vm.permissions.needsRestartForInsertion { return QuillTheme.caution }
        return vm.permissions.canInsertAtCursor ? QuillTheme.success : QuillTheme.caution
    }

    private var details: some View {
        VStack(spacing: 1) {
            MenuDetail(
                symbol: vm.config.engineMode.symbol,
                name: "识别模式",
                value: vm.config.engineMode.title,
                color: QuillTheme.detail
            ) { perform(.settings(.overview)) }
            MenuDetail(
                symbol: "accessibility",
                name: "辅助功能与文字插入",
                value: accessibilityMenuValue,
                color: accessibilityMenuColor
            ) { perform(.settings(.system)) }
            MenuDetail(
                symbol: "bolt.horizontal",
                name: "\(vm.activeProviderShortName) 长连接",
                value: vm.warmStatusState.title,
                color: vm.warmStatusState.color
            ) { perform(.settings(.cloud)) }
            MenuDetail(
                symbol: "globe",
                name: "输出语言",
                value: vm.config.outputLanguage.title,
                color: vm.config.outputLanguage == .auto ? QuillTheme.detail : QuillTheme.accent
            ) { perform(.settings(.cloud)) }
            MenuDetail(
                symbol: "character.book.closed",
                name: "热词词典",
                value: "\(vm.hotwords.count) 条",
                color: QuillTheme.detail
            ) { perform(.settings(.vocabulary)) }
        }
    }
}

private struct MenuDetail: View {
    let symbol: String
    let name: String
    let value: String
    let color: Color
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol).frame(width: 18).foregroundStyle(QuillTheme.detail)
                Text(name)
                Spacer()
                Text(value).monospacedDigit().foregroundStyle(color)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
            }
            .font(QuillTheme.label)
            .padding(.horizontal, 8)
            .frame(height: 32)
            .background(QuillTheme.accent.opacity(hovered ? 0.1 : 0), in: .rect(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

private struct DictationButton: View {
    let vm: SettingsViewModel
    let island: IslandViewModel
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    private var canSkip: Bool { island.phase == .refining && !island.preview.isEmpty }

    private var title: String {
        if island.phase.isListening { return "停止并上屏" }
        if island.phase == .refining { return canSkip ? "立即上屏" : "正在定稿…" }
        return "开始语音听写"
    }

    private var symbol: String {
        if island.phase.isListening { return "stop.fill" }
        if island.phase == .refining { return canSkip ? "return" : "ellipsis" }
        return "mic.fill"
    }

    private var detail: String {
        if island.phase.isListening {
            if let remaining = island.remainingRecordingSeconds {
                return String(format: "剩余 %d:%02d  ·  Esc 取消", remaining / 60, remaining % 60)
            }
            return String(format: "%d:%02d  ·  Esc 取消", island.elapsedSeconds / 60, island.elapsedSeconds % 60)
        }
        if canSkip { return "使用实时草稿" }
        return "\(vm.config.primaryShortcut.displayName)  ·  \(vm.config.llmModel)"
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 13) {
                ZStack {
                    Circle().fill(island.phase.isListening ? Color.red.gradient : Color.white.gradient)
                    if island.phase.isListening {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(.white)
                            .frame(width: 15, height: 15)
                    } else {
                        Image(systemName: symbol)
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(QuillTheme.action)
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                .frame(width: 46, height: 46)
                .shadow(color: .cyan.opacity(hovered ? 0.38 : 0.16), radius: 10, y: 3)
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.system(size: 18, weight: .semibold))
                    Text(detail)
                        .font(QuillTheme.caption.monospacedDigit())
                        .foregroundStyle(
                            island.borderAlert == .critical
                                ? IslandPalette.criticalRed
                                : (island.isRecordingLimitWarning ? IslandPalette.warningTop : .white.opacity(0.86))
                        )
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(detail)
                }
                .frame(maxWidth: 164, alignment: .leading)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 19)
            .frame(height: 95)
            .background { VoiceField(island: island, compact: true, hovered: hovered) }
            .clipShape(.rect(cornerRadius: 18, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressFeedback())
        .disabled(island.phase == .refining && !canSkip)
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: symbol)
        .keyboardShortcut(.return, modifiers: [])
    }
}
