import QuillCore
import SwiftUI

struct SettingsVocabularyPage: View {
    let vm: SettingsViewModel
    @State private var draft = ""
    @State private var query = ""
    @State private var confirmClear = false
    @FocusState private var draftFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var trimmedDraft: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var matches: [String] { SettingsTelemetrySummary.filterHotwords(vm.hotwords, query: query) }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader("热词词典") {
                Text("\(vm.hotwords.count) / \(HotwordVocabulary.maxTerms)")
                    .font(QuillTheme.label.monospacedDigit())
                    .foregroundStyle(QuillTheme.detail)
                    .contentTransition(.numericText())
                if !vm.hotwords.isEmpty || !vm.vocabularyMappings.isEmpty {
                    Button("清空") { confirmClear = true }
                        .buttonStyle(QuillButtonStyle(role: .destructive, compact: true))
                        .confirmationDialog("清空全部热词？", isPresented: $confirmClear, titleVisibility: .visible) {
                            Button("清空全部热词", role: .destructive) { vm.clearHotwords() }
                            Button("取消", role: .cancel) {}
                        }
                }
            }
            editor
            dictionary
        }
        .onChange(of: vm.hotwords.isEmpty) { if vm.hotwords.isEmpty { query = "" } }
    }

    private var isDraftTooLong: Bool {
        HotwordVocabulary.parseMapping(trimmedDraft) == nil
            && trimmedDraft.count > HotwordVocabulary.maxTermLength
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Label("自动提取", systemImage: "sparkles")
                    .font(QuillTheme.heading)
                    .foregroundStyle(QuillTheme.accent)
                Spacer()
                Text(isDraftTooLong ? "单个热词最多 \(HotwordVocabulary.maxTermLength) 个字符" : vm.hotwordStatusText)
                    .font(QuillTheme.caption)
                    .foregroundStyle(isDraftTooLong ? QuillTheme.caution : QuillTheme.detail)
                    .lineLimit(1)
            }
            Text("听写结束后，\(vm.config.llmModel) 提取中英文候选词，gemini-decision-2 筛选入库。也支持用 错词 -> 正确词 添加显式纠错规则。")
                .font(.system(size: 13.5))
                .foregroundStyle(QuillTheme.detail)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                TextField("输入人名、术语，或 错词 -> 正确词", text: $draft)
                    .focused($draftFocused)
                    .quillField(height: 40, focused: draftFocused)
                    .onSubmit(add)
                Button(action: add) {
                    Label("添加", systemImage: "plus")
                }
                .buttonStyle(QuillButtonStyle(role: .primary, horizontalPadding: 20))
                .frame(minHeight: 40)
                .disabled(isAddDisabled)
            }
        }
        .padding(20)
        .preferenceSurface()
    }

    private var isAddDisabled: Bool {
        guard !trimmedDraft.isEmpty else { return true }
        if HotwordVocabulary.parseMapping(trimmedDraft) != nil { return false }
        return trimmedDraft.count > HotwordVocabulary.maxTermLength
    }

    @ViewBuilder
    private var dictionary: some View {
        if !vm.vocabularyMappings.isEmpty {
            HStack {
                Text("纠错映射").font(QuillTheme.heading).accessibilityAddTraits(.isHeader)
                Spacer()
                Text("\(vm.vocabularyMappings.count) 条")
                    .font(QuillTheme.caption.monospacedDigit())
                    .foregroundStyle(QuillTheme.detail)
            }
            .padding(.leading, 4)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 10)], spacing: 10) {
                ForEach(vm.vocabularyMappings, id: \.wrong) { rule in
                    mappingRow(rule)
                }
            }
        }
        if vm.hotwords.isEmpty && vm.vocabularyMappings.isEmpty {
            QuillEmptyState(
                symbol: "character.book.closed",
                title: "还没有热词",
                description: "在上方添加常用人名或术语，或完成一次听写以自动提取。"
            )
        } else if !vm.hotwords.isEmpty {
            hotwordHeader
            if matches.isEmpty {
                QuillEmptyState(
                    symbol: "magnifyingglass",
                    title: "未找到匹配的热词",
                    description: "尝试更换关键词，或清空筛选条件查看全部热词。",
                    minHeight: 180
                )
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 178), spacing: 10)], spacing: 10) {
                    ForEach(matches, id: \.self) { term in
                        termRow(term)
                    }
                }
            }
        }
    }

    private var hotwordHeader: some View {
        HStack {
            Text("已保存").font(QuillTheme.heading).accessibilityAddTraits(.isHeader)
            Spacer()
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(QuillTheme.detail)
                TextField("筛选热词", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .onExitCommand { query = "" }
                if !query.isEmpty {
                    Button("清除筛选", systemImage: "xmark.circle.fill") { query = "" }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .foregroundStyle(QuillTheme.detail)
                }
            }
            .padding(.horizontal, 13)
            .frame(width: 224, height: 36)
            .background(QuillTheme.surface.opacity(0.8), in: .capsule)
            .overlay {
                Capsule().strokeBorder(QuillTheme.edge, lineWidth: 0.7)
            }
        }
        .padding(.leading, 4)
    }

    private func termRow(_ term: String) -> some View {
        HStack(spacing: 7) {
            Text(term)
                .font(QuillTheme.label)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(term)
            Spacer(minLength: 0)
            Button {
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.18)) { vm.removeHotword(term) }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(QuillTheme.detail)
                    .frame(width: 28, height: 28)
                    .contentShape(Circle())
            }
            .buttonStyle(PressFeedback())
            .accessibilityLabel("移除热词 \(term)")
            .help("移除热词")
        }
        .padding(.leading, 14)
        .padding(.trailing, 7)
        .frame(height: 44)
        .background(QuillTheme.surface.opacity(0.76), in: .rect(cornerRadius: 13))
        .overlay {
            RoundedRectangle(cornerRadius: 13).strokeBorder(QuillTheme.edge, lineWidth: 0.6)
        }
    }

    private func mappingRow(_ rule: VocabularyMapping) -> some View {
        HStack(spacing: 7) {
            Text(rule.displayText)
                .font(QuillTheme.label)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(rule.displayText)
            Spacer(minLength: 0)
            Button {
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.18)) { vm.removeMapping(wrong: rule.wrong) }
            } label: {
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

    private func add() {
        let raw = trimmedDraft
        guard !raw.isEmpty else { return }
        if let mapping = HotwordVocabulary.parseMapping(raw) {
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.2)) { vm.addHotword(raw) }
            if vm.vocabularyMappings.contains(where: { $0.wrong.lowercased() == mapping.wrong.lowercased() }) {
                draft = ""
                query = ""
            }
            return
        }
        guard raw.count <= HotwordVocabulary.maxTermLength else { return }
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.2)) { vm.addHotword(raw) }
        if vm.hotwords.contains(where: { $0.lowercased() == raw.lowercased() }) {
            draft = ""
            query = ""
        }
    }
}
