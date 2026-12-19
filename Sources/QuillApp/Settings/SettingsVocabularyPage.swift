import QuillCore
import SwiftUI

struct SettingsVocabularyPage: View {
    @Bindable var vm: SettingsViewModel
    @State private var hotwordDraft = ""
    @State private var searchQuery = ""

    private var visibleTerms: [String] {
        SettingsTelemetrySummary.filterHotwords(vm.hotwords, query: searchQuery)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsTheme.gridGap) {
            pageHeader
            summaryBanner
            inputCard
            termsCard
        }
    }

    private var pageHeader: some View {
        HStack {
            Text("热词与词典")
                .font(SettingsType.pageTitle)
                .foregroundStyle(SettingsTheme.ink)
            Spacer()
            TagChip(
                text: "\(vm.hotwords.count) / \(HotwordVocabulary.maxTerms)",
                tint: SettingsTheme.accent,
                background: SettingsTheme.accentSoft
            )
            if !vm.hotwords.isEmpty {
                Button("清空") { vm.clearHotwords() }
                    .font(SettingsType.badge)
                    .foregroundStyle(SettingsTheme.danger)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(SettingsTheme.dangerSoft))
                    .contentShape(Capsule())
                    .buttonStyle(.plain)
            }
        }
        .padding(.bottom, 2)
    }

    private var summaryBanner: some View {
        SurfaceCard(blushRight: true) {
            VStack(alignment: .leading, spacing: 8) {
                Text("每次听写结束后由 group/fast 提词（支持中英文），再经 gemini-decision-2 判定入库；即刻上屏亦在后台透明完成。")
                    .font(SettingsType.body)
                    .foregroundStyle(SettingsTheme.inkMuted)
                Text(vm.hotwordStatusText)
                    .font(SettingsType.mono)
                    .foregroundStyle(SettingsTheme.ink)
            }
        }
    }

    private var inputCard: some View {
        SurfaceCard(padding: 16) {
            HStack(spacing: 10) {
                TextField("手动添加热词（如 Larky、SwiftPM、灵动岛）", text: $hotwordDraft)
                    .textFieldStyle(.plain)
                    .font(SettingsType.body)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: SettingsTheme.innerRadius, style: .continuous)
                            .fill(SettingsTheme.wellBg)
                    )
                    .onSubmit { submitHotword() }
                Button("添加") { submitHotword() }
                    .font(SettingsType.control)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(Capsule().fill(SettingsTheme.accent))
                    .contentShape(Capsule())
                    .buttonStyle(.plain)
                if !vm.hotwords.isEmpty {
                    TextField("筛选…", text: $searchQuery)
                        .textFieldStyle(.plain)
                        .font(SettingsType.body)
                        .frame(width: 140)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: SettingsTheme.innerRadius, style: .continuous)
                                .fill(SettingsTheme.wellBg)
                        )
                }
            }
        }
    }

    private var termsCard: some View {
        SurfaceCard {
            if vm.hotwords.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "character.book.closed")
                        .font(.system(size: 30))
                        .foregroundStyle(SettingsTheme.inkSubtle)
                    Text("暂无保存热词")
                        .font(SettingsType.rowTitle)
                        .foregroundStyle(SettingsTheme.ink)
                    Text("完成一次语音输入后自动沉淀，或在上方手动添加。")
                        .font(SettingsType.meta)
                        .foregroundStyle(SettingsTheme.inkSubtle)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 38)
            } else if visibleTerms.isEmpty {
                Text("未找到匹配「\(searchQuery)」的热词")
                    .font(SettingsType.body)
                    .foregroundStyle(SettingsTheme.inkSubtle)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
            } else {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 132), spacing: 10)],
                    alignment: .leading,
                    spacing: 10
                ) {
                    ForEach(visibleTerms, id: \.self) { term in
                        HStack(spacing: 6) {
                            Text(term)
                                .font(SettingsType.control)
                                .foregroundStyle(SettingsTheme.ink)
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            Button {
                                vm.removeHotword(term)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 13.5))
                                    .foregroundStyle(SettingsTheme.inkSubtle)
                                    .frame(width: 20, height: 20)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8.5)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(SettingsTheme.wellBg)
                        )
                    }
                }
            }
        }
    }

    private func submitHotword() {
        let trimmed = hotwordDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        vm.addHotword(trimmed)
        hotwordDraft = ""
    }
}

struct SettingsHistoryPage: View {
    @Bindable var vm: SettingsViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsTheme.gridGap) {
            Text("历史")
                .font(SettingsType.pageTitle)
                .foregroundStyle(SettingsTheme.ink)
                .padding(.bottom, 2)
            SurfaceCard {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("本地保留上限")
                            .font(SettingsType.rowTitle)
                            .foregroundStyle(SettingsTheme.ink)
                        Text(vm.config.historyLimit == 0
                             ? "当前为无痕内存模式（不落盘）"
                             : "保留最近 \(vm.config.historyLimit) 条记录上限策略")
                            .font(SettingsType.meta)
                            .foregroundStyle(SettingsTheme.inkSubtle)
                    }
                    Spacer()
                    HStack(spacing: 12) {
                        stepButton(symbol: "minus") {
                            let next = max(0, vm.config.historyLimit - 10)
                            vm.applyConfig(key: "historyLimit", value: "\(next)")
                        }
                        Text("\(vm.config.historyLimit)")
                            .font(.system(size: 20, weight: .bold).monospacedDigit())
                            .foregroundStyle(SettingsTheme.ink)
                            .frame(minWidth: 42)
                        stepButton(symbol: "plus") {
                            let next = min(500, vm.config.historyLimit + 10)
                            vm.applyConfig(key: "historyLimit", value: "\(next)")
                        }
                    }
                }
            }
            SurfaceCard(padding: 32) {
                VStack(spacing: 10) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 30))
                        .foregroundStyle(SettingsTheme.inkSubtle)
                    Text("历史记录列表尚未启用")
                        .font(SettingsType.rowTitle)
                        .foregroundStyle(SettingsTheme.ink)
                    Text("当前版本暂不落盘识别正文；环形历史列表 UI 计划于后续版本提供。")
                        .font(SettingsType.meta)
                        .foregroundStyle(SettingsTheme.inkSubtle)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 22)
            }
        }
    }

    private func stepButton(symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(SettingsTheme.ink)
                .frame(width: 32, height: 32)
                .background(Circle().fill(SettingsTheme.wellBg))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }
}
