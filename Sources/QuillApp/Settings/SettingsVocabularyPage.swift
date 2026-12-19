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
        VStack(alignment: .leading, spacing: 14) {
            pageHeader
            summaryBanner
            inputCard
            termsCard
        }
    }

    private var pageHeader: some View {
        HStack {
            Text("热词与词典")
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(SettingsTheme.ink)
            Spacer()
            TagChip(
                text: "\(vm.hotwords.count) / \(HotwordVocabulary.maxTerms)",
                tint: SettingsTheme.accent,
                background: SettingsTheme.accentSoft
            )
            if !vm.hotwords.isEmpty {
                Button("清空") { vm.clearHotwords() }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(SettingsTheme.danger)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(SettingsTheme.dangerSoft))
                    .buttonStyle(.plain)
            }
        }
        .padding(.bottom, 2)
    }

    private var summaryBanner: some View {
        SurfaceCard(padding: 16, blushRight: true) {
            VStack(alignment: .leading, spacing: 6) {
                Text("每次听写结束后由 group/fast 提词（支持中英文），再经 gemini-decision-2 判定入库；即刻上屏亦在后台透明完成。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(SettingsTheme.inkMuted)
                Text(vm.hotwordStatusText)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(SettingsTheme.ink)
            }
        }
    }

    private var inputCard: some View {
        SurfaceCard(padding: 16) {
            HStack(spacing: 10) {
                TextField("手动添加热词（如 Larky、SwiftPM、灵动岛）", text: $hotwordDraft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(SettingsTheme.wellBg)
                    )
                    .onSubmit { submitHotword() }
                Button("添加") { submitHotword() }
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 15)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(SettingsTheme.accent))
                    .buttonStyle(.plain)
                if !vm.hotwords.isEmpty {
                    TextField("筛选…", text: $searchQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .frame(width: 128)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(SettingsTheme.wellBg)
                        )
                }
            }
        }
    }

    private var termsCard: some View {
        SurfaceCard(padding: 18) {
            if vm.hotwords.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "character.book.closed")
                        .font(.system(size: 26))
                        .foregroundStyle(SettingsTheme.inkSubtle)
                    Text("暂无保存热词")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(SettingsTheme.ink)
                    Text("完成一次语音输入后自动沉淀，或在上方手动添加。")
                        .font(.system(size: 12))
                        .foregroundStyle(SettingsTheme.inkSubtle)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 34)
            } else if visibleTerms.isEmpty {
                Text("未找到匹配「\(searchQuery)」的热词")
                    .font(.system(size: 12.5))
                    .foregroundStyle(SettingsTheme.inkSubtle)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
            } else {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 120), spacing: 8)],
                    alignment: .leading,
                    spacing: 8
                ) {
                    ForEach(visibleTerms, id: \.self) { term in
                        HStack(spacing: 6) {
                            Text(term)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(SettingsTheme.ink)
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            Button {
                                vm.removeHotword(term)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(SettingsTheme.inkSubtle)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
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
        VStack(alignment: .leading, spacing: 14) {
            Text("历史")
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(SettingsTheme.ink)
                .padding(.bottom, 2)
            SurfaceCard(padding: 18) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("本地保留上限")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(SettingsTheme.ink)
                        Text(vm.config.historyLimit == 0
                             ? "当前为无痕内存模式（不落盘）"
                             : "保留最近 \(vm.config.historyLimit) 条记录上限策略")
                            .font(.system(size: 12))
                            .foregroundStyle(SettingsTheme.inkSubtle)
                    }
                    Spacer()
                    HStack(spacing: 10) {
                        stepButton(symbol: "minus") {
                            let next = max(0, vm.config.historyLimit - 10)
                            vm.applyConfig(key: "historyLimit", value: "\(next)")
                        }
                        Text("\(vm.config.historyLimit)")
                            .font(.system(size: 18, weight: .bold).monospacedDigit())
                            .foregroundStyle(SettingsTheme.ink)
                            .frame(minWidth: 38)
                        stepButton(symbol: "plus") {
                            let next = min(500, vm.config.historyLimit + 10)
                            vm.applyConfig(key: "historyLimit", value: "\(next)")
                        }
                    }
                }
            }
            SurfaceCard(padding: 28) {
                VStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 26))
                        .foregroundStyle(SettingsTheme.inkSubtle)
                    Text("历史记录列表尚未启用")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(SettingsTheme.ink)
                    Text("当前版本暂不落盘识别正文；环形历史列表 UI 计划于后续版本提供。")
                        .font(.system(size: 12))
                        .foregroundStyle(SettingsTheme.inkSubtle)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
            }
        }
    }

    private func stepButton(symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(SettingsTheme.ink)
                .frame(width: 28, height: 28)
                .background(Circle().fill(SettingsTheme.wellBg))
        }
        .buttonStyle(.plain)
    }
}
