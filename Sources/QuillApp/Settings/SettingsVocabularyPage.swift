import QuillCore
import SwiftUI

struct SettingsVocabularyPage: View {
    let vm: SettingsViewModel
    @State private var draft = ""
    @State private var query = ""
    @State private var confirmClear = false
    @State private var confirmClearRetired = false
    @State private var isRetiredExpanded = false
    @FocusState private var draftFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var trimmedDraft: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var matches: [HotwordEntry] {
        HotwordVocabulary.sortAndFilter(vm.hotwordEntries, query: query, order: vm.hotwordSortOrder)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            header
            editor
            dictionary
            retiredSection
        }
        .onChange(of: vm.hotwordEntries.isEmpty) {
            if vm.hotwordEntries.isEmpty { query = "" }
        }
    }

    private var header: some View {
        PageHeader("热词词典") {
            Text("\(vm.hotwordEntries.count) / \(HotwordVocabulary.maxTerms)")
                .font(QuillTheme.label.monospacedDigit())
                .foregroundStyle(QuillTheme.detail)
                .contentTransition(.numericText())
            if !vm.hotwordEntries.isEmpty {
                Button {
                    vm.runVocabularyAuditNow()
                } label: {
                    HStack(spacing: 6) {
                        if vm.isAuditingVocabulary {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "wand.and.stars")
                        }
                        Text(vm.isAuditingVocabulary ? "整理中…" : "立即整理")
                    }
                }
                .buttonStyle(QuillButtonStyle(role: .secondary, compact: true))
                .disabled(!vm.canRunVocabularyAudit)
                .help("调用 Decision 2 审查未锁定热词，低质或冗余词将移入底部淘汰列表")
            }
            if !vm.hotwordEntries.isEmpty || !vm.vocabularyMappings.isEmpty || !vm.retiredHotwords.isEmpty {
                Button("清空") { confirmClear = true }
                    .buttonStyle(QuillButtonStyle(role: .destructive, compact: true))
                    .confirmationDialog("清空全部热词？", isPresented: $confirmClear, titleVisibility: .visible) {
                        Button("清空全部热词与淘汰词", role: .destructive) { vm.clearHotwords() }
                        Button("取消", role: .cancel) {}
                    }
            }
        }
    }

    private var isDraftTooLong: Bool {
        HotwordVocabulary.parseMapping(trimmedDraft) == nil
            && trimmedDraft.count > HotwordVocabulary.maxTermLength
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Label("智能词典", systemImage: "sparkles")
                    .font(QuillTheme.heading)
                    .foregroundStyle(QuillTheme.accent)
                Spacer()
                Text(isDraftTooLong ? "单个热词最多 \(HotwordVocabulary.maxTermLength) 个字符" : vm.hotwordStatusText)
                    .font(QuillTheme.caption)
                    .foregroundStyle(isDraftTooLong ? QuillTheme.caution : QuillTheme.detail)
                    .lineLimit(1)
            }
            Text(
                "手动添加的热词默认锁定保护；每新增 \(HotwordVocabulary.autoAuditThreshold) 个自动词将由"
                    + " Decision 2 后台静默整理，淘汰词移入底部列表可随时捞回。支持 错词 -> 正确词 纠错映射。"
            )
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
                    VocabularyMappingCard(rule: rule) {
                        withAnimation(reduceMotion ? nil : .smooth(duration: 0.18)) {
                            vm.removeMapping(wrong: rule.wrong)
                        }
                    }
                }
            }
        }
        if vm.hotwordEntries.isEmpty && vm.vocabularyMappings.isEmpty && vm.retiredHotwords.isEmpty {
            QuillEmptyState(
                symbol: "character.book.closed",
                title: "还没有热词",
                description: "在上方添加常用人名或术语，或完成一次听写以自动提取。"
            )
        } else if !vm.hotwordEntries.isEmpty {
            hotwordHeader
            if matches.isEmpty {
                QuillEmptyState(
                    symbol: "magnifyingglass",
                    title: "未找到匹配的热词",
                    description: "尝试更换关键词，或清空筛选条件查看全部热词。",
                    minHeight: 180
                )
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 204), spacing: 10)], spacing: 10) {
                    ForEach(matches) { entry in
                        HotwordEntryCard(
                            entry: entry,
                            onToggleLock: {
                                withAnimation(reduceMotion ? nil : .smooth(duration: 0.16)) {
                                    vm.toggleHotwordLock(entry.term)
                                }
                            },
                            onRemove: {
                                withAnimation(reduceMotion ? nil : .smooth(duration: 0.18)) {
                                    vm.removeHotword(entry.term)
                                }
                            }
                        )
                    }
                }
            }
        }
    }

    private var hotwordHeader: some View {
        HStack(spacing: 10) {
            Text("活跃热词").font(QuillTheme.heading).accessibilityAddTraits(.isHeader)
            heatLegend
            Spacer()
            sortMenu
            searchField
        }
        .padding(.leading, 4)
    }

    private var heatLegend: some View {
        HStack(spacing: 3) {
            ForEach(HotwordHeatLevel.allCases, id: \.rawValue) { level in
                RoundedRectangle(cornerRadius: 2.5)
                    .fill(VocabularyHeatStyle.swatchColor(for: level))
                    .overlay {
                        RoundedRectangle(cornerRadius: 2.5)
                            .strokeBorder(VocabularyHeatStyle.borderColor(for: level), lineWidth: 0.5)
                    }
                    .frame(width: 9, height: 9)
            }
        }
        .help("热力色阶：0 / 1–2 / 3–5 / 6–12 / 13+ 次命中")
    }

    private var sortMenu: some View {
        Menu {
            ForEach(HotwordSortOrder.allCases) { order in
                Button {
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.18)) { vm.hotwordSortOrder = order }
                } label: {
                    if vm.hotwordSortOrder == order {
                        Label(order.title, systemImage: "checkmark")
                    } else {
                        Text(order.title)
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.up.arrow.down").font(.system(size: 11.5, weight: .medium))
                Text(vm.hotwordSortOrder.title).font(.system(size: 12.5, weight: .medium))
            }
            .foregroundStyle(QuillTheme.detail)
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(QuillTheme.surface.opacity(0.8), in: .capsule)
            .overlay { Capsule().strokeBorder(QuillTheme.edge, lineWidth: 0.7) }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("排序方式")
    }

    private var searchField: some View {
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
        .frame(width: 196, height: 36)
        .background(QuillTheme.surface.opacity(0.8), in: .capsule)
        .overlay { Capsule().strokeBorder(QuillTheme.edge, lineWidth: 0.7) }
    }

    @ViewBuilder
    private var retiredSection: some View {
        if !vm.retiredHotwords.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                retiredHeader
                if isRetiredExpanded {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 10)], spacing: 10) {
                        ForEach(vm.retiredHotwords) { item in
                            RetiredHotwordCard(
                                item: item,
                                onRescue: {
                                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.18)) {
                                        vm.rescueRetiredHotword(item.term)
                                    }
                                },
                                onRemove: {
                                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.18)) {
                                        vm.removeRetiredHotword(item.term)
                                    }
                                }
                            )
                        }
                    }
                    .transition(.opacity)
                }
            }
            .padding(16)
            .preferenceSurface()
        }
    }

    private var retiredHeader: some View {
        HStack(spacing: 8) {
            Button {
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.2)) { isRetiredExpanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: isRetiredExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(QuillTheme.detail)
                        .frame(width: 14)
                    Text("淘汰词").font(QuillTheme.heading)
                    Text("\(vm.retiredHotwords.count)")
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(QuillTheme.detail)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(QuillTheme.inset.opacity(0.9), in: .capsule)
                    Text("已暂停注入 · 捞回将自动锁定")
                        .font(QuillTheme.caption)
                        .foregroundStyle(QuillTheme.detail)
                        .lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Spacer()
            Button("清空淘汰词") { confirmClearRetired = true }
                .buttonStyle(QuillButtonStyle(role: .secondary, compact: true))
                .confirmationDialog("清空全部淘汰词？", isPresented: $confirmClearRetired, titleVisibility: .visible) {
                    Button("清空淘汰词", role: .destructive) { vm.clearRetiredHotwords() }
                    Button("取消", role: .cancel) {}
                }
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
        if vm.hotwordEntries.contains(where: { $0.id == raw.lowercased() }) {
            draft = ""
            query = ""
        }
    }
}
