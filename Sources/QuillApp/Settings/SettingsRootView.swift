import QuillCore
import SwiftUI

struct SettingsRootView: View {
    @Bindable var vm: SettingsViewModel
    let onShortcutChanged: (ShortcutSpec, ShortcutSpec) -> Void
    let onConfigChanged: () -> Void
    let onPrewarmTapped: () -> Void
    let onRevealApp: () -> Void
    let onOpenAccessibilitySettings: () -> Void
    let onRunDemo: () -> Void
    @State private var selectedTab = 0
    @State private var baseURLDraft: String
    @State private var apiKeyDraft = ""
    @State private var hotwordDraft = ""

    init(
        vm: SettingsViewModel,
        onShortcutChanged: @escaping (ShortcutSpec, ShortcutSpec) -> Void,
        onConfigChanged: @escaping () -> Void,
        onPrewarmTapped: @escaping () -> Void,
        onRevealApp: @escaping () -> Void,
        onOpenAccessibilitySettings: @escaping () -> Void,
        onRunDemo: @escaping () -> Void
    ) {
        self.vm = vm
        self.onShortcutChanged = onShortcutChanged
        self.onConfigChanged = onConfigChanged
        self.onPrewarmTapped = onPrewarmTapped
        self.onRevealApp = onRevealApp
        self.onOpenAccessibilitySettings = onOpenAccessibilitySettings
        self.onRunDemo = onRunDemo
        _baseURLDraft = State(initialValue: vm.config.larkyBaseURL)
    }

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $selectedTab) {
                generalTab
                    .tabItem { Label("通用与快捷键", systemImage: "keyboard") }
                    .tag(0)
                engineTab
                    .tabItem { Label("云端双擎与纠错", systemImage: "waveform") }
                    .tag(1)
                vocabularyTab
                    .tabItem { Label("热词与词典", systemImage: "character.book.closed") }
                    .tag(2)
                historyTab
                    .tabItem { Label("历史", systemImage: "clock.arrow.circlepath") }
                    .tag(3)
            }
            HStack {
                Spacer()
                Text("Quill v\(QuillVersion.current)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.tertiary)
            }
            .padding(.top, 8)
        }
        .padding(16)
        .frame(width: 580, height: 520)
    }

    private var generalTab: some View {
        Form {
            Section("权限状态（授予后自动重挂热键，无需重启）") {
                permissionRow(
                    title: "麦克风权限",
                    isReady: vm.permissions.canCaptureRealAudio,
                    status: vm.permissions.microphone.rawValue,
                    buttonTitle: vm.permissions.microphone == .denied ? "打开系统设置" : "授权"
                ) {
                    vm.handleMicrophoneButton()
                }
                permissionRow(
                    title: "辅助功能与光标注入",
                    isReady: vm.permissions.canInsertAtCursor,
                    status: vm.permissions.canInsertAtCursor ? "已就绪" : "待授权",
                    buttonTitle: "打开辅助功能设置"
                ) {
                    vm.handleAccessibilityButton()
                }
                if !vm.permissions.accessibilityTrusted {
                    HStack(spacing: 8) {
                        Text("若列表未出现 Quill，可定位应用后手动拖入勾选：")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("在 Finder 中显示") { onRevealApp() }
                            .controlSize(.small)
                        Button("直达系统设置") { onOpenAccessibilitySettings() }
                            .controlSize(.small)
                    }
                }
                HStack {
                    Text("全局快捷键后端")
                    Spacer()
                    Text(hotkeyStatusText)
                        .foregroundStyle(vm.permissions.canInterceptGlobalHotkey ? .green : .orange)
                    Button("刷新") { vm.refreshPermissions() }
                        .controlSize(.small)
                }
                LabeledContent("最近一次插入诊断") {
                    Text(vm.lastInsertionDiagnostic)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(2)
                }
            }

            Section("快捷键录入（点击即可录制单修饰键或组合键）") {
                Picker("触发方式", selection: Binding(
                    get: { vm.config.activationMode },
                    set: { vm.applyConfig(key: "activationMode", value: $0.rawValue) }
                )) {
                    Text("按一下开始，再按一下结束（推荐）").tag(ActivationMode.toggle)
                    Text("按住说话，松开结束").tag(ActivationMode.hold)
                }
                HStack {
                    Text("按住说话快捷键")
                    Spacer()
                    ShortcutRecorderButton(spec: vm.config.primaryShortcut) { spec in
                        vm.updatePrimaryShortcut(spec)
                        onShortcutChanged(spec, vm.config.commandShortcut)
                    }
                    Button("恢复 Fn") {
                        vm.updatePrimaryShortcut(.defaultPrimary)
                        onShortcutChanged(.defaultPrimary, vm.config.commandShortcut)
                    }
                    .controlSize(.small)
                }
                HStack {
                    Text("语音指令改写键 (M4)")
                    Spacer()
                    ShortcutRecorderButton(spec: vm.config.commandShortcut) { spec in
                        vm.updateCommandShortcut(spec)
                        onShortcutChanged(vm.config.primaryShortcut, spec)
                    }
                }
                if vm.config.activationMode == .hold {
                    Toggle("短按双击锁定免提", isOn: Binding(
                        get: { vm.config.doubleTapLatchEnabled },
                        set: { vm.applyConfig(key: "doubleTapLatchEnabled", value: $0 ? "true" : "false") }
                    ))
                }
            }

            Section("灵动岛与演示") {
                Picker("显示屏幕", selection: Binding(
                    get: { vm.config.islandDisplayMode },
                    set: { vm.applyConfig(key: "islandDisplayMode", value: $0.rawValue) }
                )) {
                    Text("跟随当前焦点屏幕").tag(IslandDisplayMode.followFocusedScreen)
                    Text("固定主屏幕").tag(IslandDisplayMode.primaryScreen)
                }
                Toggle("说话时展示实时流式草稿", isOn: Binding(
                    get: { vm.config.showLiveTranscript },
                    set: { vm.applyConfig(key: "showLiveTranscript", value: $0 ? "true" : "false") }
                ))
                TextField("演示插入短语", text: Binding(
                    get: { vm.config.demoPhrase },
                    set: { vm.applyConfig(key: "demoPhrase", value: $0) }
                ))
                Button("立即预览灵动岛演示") { onRunDemo() }
                if let statusMessage = vm.statusMessage {
                    Text(statusMessage).foregroundStyle(.red).font(.caption)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var engineTab: some View {
        Form {
            Section("识别引擎模式 (M3)") {
                Picker("当前模式", selection: Binding(
                    get: { vm.config.engineMode },
                    set: {
                        vm.applyConfig(key: "engineMode", value: $0.rawValue)
                        onConfigChanged()
                    }
                )) {
                    Text("本地演示 (M1 离线)").tag(EngineMode.demo)
                    Text("实时流式 MAI-2-RT").tag(EngineMode.rtOnly)
                    Text("纯批处理 MAI-2.5（无中间词）").tag(EngineMode.batchOnly)
                    Text("双擎混合 RT + Batch 2.5").tag(EngineMode.hybrid)
                }
                if vm.config.engineMode == .hybrid {
                    Picker("双路融合策略", selection: Binding(
                        get: { vm.config.hybridMergeStrategy },
                        set: {
                            vm.applyConfig(key: "hybridMergeStrategy", value: $0.rawValue)
                            onConfigChanged()
                        }
                    )) {
                        Text("LLM 融合纠错 (推荐)").tag(HybridMergeStrategy.llmMerge)
                        Text("Decision 模型逐句优选 (gemini-decision-2)").tag(HybridMergeStrategy.decisionSelect)
                        Text("优先 Batch 2.5").tag(HybridMergeStrategy.preferBatch)
                    }
                }
                if vm.config.engineMode == .batchOnly || vm.config.engineMode == .hybrid {
                    Picker("快速模型", selection: Binding(
                        get: { vm.config.llmModel },
                        set: { vm.applyConfig(key: "llmModel", value: $0) }
                    )) {
                        Text("group/fast（实测 ~0.25–0.35s）").tag("group/fast")
                        Text("group/steering（同速备选）").tag("group/steering")
                        Text("auto/glm-5.3-flash（~1.0s）").tag("auto/glm-5.3-flash")
                        Text("auto/minimax-m3.1-flash（~1.1s）").tag("auto/minimax-m3.1-flash")
                        Text("auto/deepseek-v4-pro（~1.2s）").tag("auto/deepseek-v4-pro")
                        Text("group/coding（较慢）").tag("group/coding")
                    }
                    LabeledContent("Magpie 常驻引擎", value: "已绑定 · \(vm.config.llmModel) + gemini-decision-2")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Larky 网关与 API Key（仅存钥匙串或 ~/.config/larky/keys/quill.env）") {
                HStack {
                    TextField("网关地址", text: $baseURLDraft)
                    Button("保存地址") {
                        vm.applyConfig(key: "larkyBaseURL", value: baseURLDraft)
                        onConfigChanged()
                    }
                    .controlSize(.small)
                }
                LabeledContent("当前 Key 状态", value: vm.larkyKeyStatus)
                HStack {
                    SecureField("输入 Larky API Key（lky_...）", text: $apiKeyDraft)
                    Button("保存到钥匙串") {
                        vm.saveLarkyAPIKey(apiKeyDraft)
                        apiKeyDraft = ""
                        onConfigChanged()
                    }
                    .controlSize(.small)
                    Button("清除") {
                        vm.deleteLarkyAPIKey()
                        onConfigChanged()
                    }
                    .controlSize(.small)
                }
                if let feedback = vm.keyFeedbackMessage {
                    Text(feedback).font(.caption).foregroundStyle(.secondary)
                }
                if let statusMessage = vm.statusMessage {
                    Text(statusMessage).font(.caption).foregroundStyle(.red)
                }
            }

            Section("连通性自检与热连接") {
                LabeledContent("长连接状态", value: vm.warmStatusText)
                LabeledContent("最近识别耗时") {
                    Text(vm.lastLatencySummary)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Button(vm.isProbing ? "正在探测…" : "测试连接") {
                        Task { await vm.runRealtimeProbe() }
                    }
                    .disabled(vm.isProbing)
                    Button("立即预热连接") {
                        onPrewarmTapped()
                    }
                    .controlSize(.small)
                    Spacer()
                    Text("快速 LLM: \(vm.config.llmModel)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let report = vm.probeReport {
                    probeSummaryView(report)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var vocabularyTab: some View {
        hotwordManagerSection
    }

    private var historyTab: some View {
        Form {
            Section("本地历史策略") {
                Stepper(
                    value: Binding(
                        get: { vm.config.historyLimit },
                        set: { vm.applyConfig(key: "historyLimit", value: "\($0)") }
                    ),
                    in: 0...200,
                    step: 10
                ) {
                    Text("保留最近 \(vm.config.historyLimit) 条（0 为无痕内存模式）")
                }
                Text("Milestone 2 不落盘识别历史；将在 Milestone 3 开启环形记录列表。")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private extension SettingsRootView {
    var hotwordManagerSection: some View {
        Form {
            Section("自动提取热词（\(vm.hotwords.count) / \(HotwordVocabulary.maxTerms)）") {
                Text("每次听写结束后由 group/fast 整理并提词（中英均支持），再经 gemini-decision-2 判定入库；即刻上屏亦后台透明完成。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(vm.hotwordStatusText)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                HStack {
                    TextField("手动添加热词（如 Larky、SwiftPM）", text: $hotwordDraft)
                        .onSubmit { submitHotword() }
                    Button("添加") { submitHotword() }
                        .controlSize(.small)
                    if !vm.hotwords.isEmpty {
                        Button("清空", role: .destructive) { vm.clearHotwords() }
                            .controlSize(.small)
                    }
                }
                if vm.hotwords.isEmpty {
                    Text("暂无保存热词 · 完成一次语音输入后自动沉淀")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(vm.hotwords, id: \.self) { term in
                        HStack {
                            Text(term).font(.system(.callout, design: .monospaced))
                            Spacer()
                            Button { vm.removeHotword(term) } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    func submitHotword() {
        let trimmed = hotwordDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        vm.addHotword(trimmed)
        hotwordDraft = ""
    }

    func probeSummaryView(_ report: LarkyProbeReport) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            let rtLabel = report.isRealtimeOK
                ? "OK · \(report.maiRealtime.latencyMs ?? 0) ms"
                : "失败 · \(report.maiRealtime.errorCode ?? "error")"
            LabeledContent("MAI-Transcribe-2-RT", value: rtLabel)
                .foregroundStyle(report.isRealtimeOK ? .green : .red)
            if report.maiRealtime.errorCode == "ip_not_allowed" {
                Text("网关返回 403 ip_not_allowed：请确认 Larky 白名单包含当前 IPv4 与 IPv6 /64 前缀。")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            LabeledContent("MAI-Transcribe-2.5", value: "已接入 (\(report.maiBatch25.status))")
                .foregroundStyle(.secondary)
            LabeledContent("Magpie 快速 LLM", value: "已接入 (\(report.fastLlm.status))")
                .foregroundStyle(.secondary)
        }
        .font(.callout)
    }

    var hotkeyStatusText: String {
        switch vm.permissions.hotkeyBackend {
        case .hidTap: "HID 拦截已就绪"
        case .sessionTapFallback: "Session 拦截已就绪"
        case .unavailable: "等待辅助功能授权"
        }
    }

    func permissionRow(
        title: String,
        isReady: Bool,
        status: String,
        buttonTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack {
            Image(systemName: isReady ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(isReady ? .green : .orange)
            Text(title)
            Spacer()
            Text(status).foregroundStyle(.secondary)
            if !isReady {
                Button(buttonTitle, action: action)
                    .controlSize(.small)
            }
        }
    }
}
