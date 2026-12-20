import QuillCore
import SwiftUI

struct SettingsTriggersPage: View {
    let vm: SettingsViewModel
    @State private var editingID: String?
    @State private var phrase = ""
    @State private var executable = ""
    @State private var argumentsLine = ""
    @State private var stdinMode: TriggerStdinMode = .none
    @FocusState private var focusedField: Field?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Field: Hashable {
        case phrase
        case executable
        case arguments
    }

    private var parsedArguments: [String]? {
        TriggerArgumentBuilder.parseArgumentsLine(argumentsLine)
    }

    private var canSave: Bool {
        !phrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !executable.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && parsedArguments != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader("触发词") {
                Text("\(vm.config.triggerWords.count) / \(TriggerWordRule.maxRules)")
                    .font(QuillTheme.label.monospacedDigit())
                    .foregroundStyle(QuillTheme.detail)
                    .contentTransition(.numericText())
            }
            editorCard
            rulesList
        }
    }

    private var editorCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                Label(editingID == nil ? "新增规则" : "编辑规则", systemImage: "terminal")
                    .font(QuillTheme.heading)
                    .foregroundStyle(QuillTheme.accent)
                Spacer()
                if editingID != nil {
                    Button("取消编辑", action: clearForm)
                        .buttonStyle(QuillButtonStyle(role: .secondary, compact: true))
                }
            }
            .frame(height: QuillTheme.compactControlHeight)
            Text(
                "听写开头命中启用的触发词时，会剥离触发词并直接调用程序（不经过 shell），"
                    + "触发词自动作为热词注入识别。用 {text} 占位传递文本，或选择标准输入 stdin。"
            )
                .font(.system(size: 13.5))
                .foregroundStyle(QuillTheme.detail)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                TextField("触发词（例如 orca）", text: $phrase)
                    .focused($focusedField, equals: .phrase)
                    .quillField(height: 40, focused: focusedField == .phrase)
                    .frame(width: 210)
                TextField("命令或路径（例如 orca）", text: $executable)
                    .focused($focusedField, equals: .executable)
                    .quillField(height: 40, focused: focusedField == .executable)
            }
            TextField("参数模板（例如 agent send orca_session_id:... --text={text} --json）", text: $argumentsLine)
                .focused($focusedField, equals: .arguments)
                .quillField(height: 40, focused: focusedField == .arguments)
                .onSubmit(save)
            HStack(spacing: 12) {
                QuillSegmentedPicker(
                    options: TriggerStdinMode.allCases.map { ($0, $0.title) },
                    selection: $stdinMode
                )
                .frame(width: 244)
                Spacer()
                if parsedArguments == nil {
                    Text("参数引号未闭合")
                        .font(QuillTheme.caption)
                        .foregroundStyle(QuillTheme.danger)
                }
                Button(editingID == nil ? "添加规则" : "保存修改", action: save)
                    .buttonStyle(QuillButtonStyle(role: .primary, horizontalPadding: 20))
                    .frame(minHeight: 38)
                    .disabled(!canSave)
            }
        }
        .padding(20)
        .preferenceSurface()
    }

    @ViewBuilder
    private var rulesList: some View {
        if vm.config.triggerWords.isEmpty {
            ContentUnavailableView(
                "还没有触发词",
                systemImage: "terminal",
                description: Text("添加触发词后，说「orca，帮我总结今天进度」即可直接调用 CLI 发送。")
            )
            .frame(minHeight: 220)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text("已配置")
                    .font(QuillTheme.heading)
                    .padding(.leading, 4)
                    .accessibilityAddTraits(.isHeader)
                ForEach(vm.config.triggerWords) { rule in
                    ruleRow(rule)
                }
            }
        }
    }

    private func ruleRow(_ rule: TriggerWordRule) -> some View {
        let preview = ([rule.executable] + rule.arguments).joined(separator: " ")
        return HStack(spacing: 14) {
            ruleSummary(rule, preview: preview)
            Spacer(minLength: 8)
            Toggle(
                "启用 \(rule.phrase)",
                isOn: Binding(
                    get: { rule.enabled },
                    set: { vm.toggleTriggerWord(id: rule.id, enabled: $0) }
                )
            )
            .labelsHidden()
            .toggleStyle(QuillToggleStyle())
            Button("编辑") { load(rule) }
                .buttonStyle(QuillButtonStyle(role: .secondary, compact: true))
            Button {
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.18)) {
                    vm.removeTriggerWord(id: rule.id)
                    if editingID == rule.id { clearForm() }
                }
            } label: {
                Image(systemName: "trash")
                    .foregroundStyle(QuillTheme.danger)
                    .frame(width: 28, height: 28)
                    .contentShape(Circle())
            }
            .buttonStyle(PressFeedback())
            .accessibilityLabel("删除触发词 \(rule.phrase)")
            .help("删除触发词")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .preferenceSurface()
    }

    private func ruleSummary(_ rule: TriggerWordRule, preview: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(rule.phrase)
                    .font(QuillTheme.heading)
                if rule.stdinMode == .transcript {
                    Text("stdin")
                        .font(QuillTheme.caption)
                        .foregroundStyle(QuillTheme.detail)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(QuillTheme.accent.opacity(0.08), in: .capsule)
                }
            }
            Text(preview)
                .font(QuillTheme.caption.monospaced())
                .foregroundStyle(QuillTheme.detail)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(preview)
        }
    }

    private func load(_ rule: TriggerWordRule) {
        editingID = rule.id
        phrase = rule.phrase
        executable = rule.executable
        argumentsLine = TriggerArgumentBuilder.formatArgumentsLine(rule.arguments)
        stdinMode = rule.stdinMode
        focusedField = .arguments
    }

    private func save() {
        guard canSave, let args = parsedArguments else { return }
        let rule = TriggerWordRule(
            id: editingID ?? UUID().uuidString,
            phrase: phrase,
            executable: executable,
            arguments: args,
            stdinMode: stdinMode,
            enabled: editingID.flatMap { id in
                vm.config.triggerWords.first { $0.id == id }?.enabled
            } ?? true
        )
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.2)) {
            vm.upsertTriggerWord(rule)
        }
        if vm.statusMessage == nil {
            clearForm()
        }
    }

    private func clearForm() {
        editingID = nil
        phrase = ""
        executable = ""
        argumentsLine = ""
        stdinMode = .none
    }
}
