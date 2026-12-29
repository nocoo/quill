import QuillCore
import SwiftUI

struct SettingsHistoryPage: View {
    let vm: SettingsViewModel
    @State private var query = ""
    @State private var confirmClear = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var matches: [DictationHistoryEntry] {
        DictationHistoryArchive.filter(vm.historyEntries, query: query)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader("历史记录") {
                Text("\(vm.historyEntries.count) / \(vm.config.historyLimit)")
                    .font(QuillTheme.label.monospacedDigit())
                    .foregroundStyle(QuillTheme.detail)
                    .contentTransition(.numericText())
                ToolbarAction(title: "打开录音目录", symbol: "folder") {
                    vm.openRecordingsFolder()
                }
                if !vm.historyEntries.isEmpty {
                    Button("清空") { confirmClear = true }
                        .buttonStyle(QuillButtonStyle(role: .destructive, compact: true))
                        .confirmationDialog(
                            "清空全部历史记录与本地录音？",
                            isPresented: $confirmClear,
                            titleVisibility: .visible
                        ) {
                            Button("清空全部记录与录音", role: .destructive) { vm.clearHistory() }
                            Button("取消", role: .cancel) {}
                        }
                }
            }
            PreferenceGroup("保留策略") {
                PreferenceRow("本地保留上限", detail: policy, symbol: "clock.arrow.circlepath") {
                    QuillStepper(value: vm.config.historyLimit, range: 0...500, step: 10) { next in
                        vm.applyConfig(key: "historyLimit", value: String(next))
                    }
                }
            }
            historyContent
        }
        .onAppear { vm.ensureHistoryLoaded() }
        .onChange(of: vm.historyEntries.isEmpty) { if vm.historyEntries.isEmpty { query = "" } }
        .onDisappear { vm.stopHistoryPlayback() }
    }

    @ViewBuilder
    private var historyContent: some View {
        if vm.config.historyLimit == 0 {
            QuillEmptyState(
                symbol: "eye.slash",
                title: "已开启无痕模式",
                description: "保留上限为 0 时，听写正文、模型记录与原始录音均不落盘；调高上方保留上限即可恢复记录。"
            )
        } else if vm.historyEntries.isEmpty {
            QuillEmptyState(
                symbol: "clock.arrow.circlepath",
                title: "还没有听写记录",
                description: "完成一次听写后，这里会保存文本、原始录音与模型轨迹，支持回放、批量重跑与一键复制。"
            )
        } else {
            listHeader
            if matches.isEmpty {
                QuillEmptyState(
                    symbol: "magnifyingglass",
                    title: "未找到匹配的历史记录",
                    description: "尝试更换搜索关键词，或清空筛选条件查看全部记录。",
                    minHeight: 180
                )
            } else {
                LazyVStack(spacing: 12) {
                    ForEach(matches) { entry in
                        HistoryEntryCard(
                            entry: entry,
                            activeProviderShortName: vm.activeProviderShortName,
                            providerNameResolver: { id in
                                vm.registeredProviders.first { $0.id == id }?.shortName ?? id.rawValue.uppercased()
                            },
                            isPlaying: vm.playingHistoryEntryID == entry.id,
                            isRetrying: vm.retryingHistoryEntryIDs.contains(entry.id),
                            isRetryDisabled: vm.retryingHistoryEntryIDs.contains(entry.id) || vm.isRetryCapacityFull,
                            onTogglePlay: { vm.toggleHistoryPlayback(for: entry) },
                            onRetry: { vm.retranscribeHistoryEntry(entry) },
                            onDelete: {
                                withAnimation(reduceMotion ? nil : .smooth(duration: 0.18)) {
                                    vm.removeHistoryEntry(id: entry.id)
                                }
                            }
                        )
                    }
                }
            }
        }
    }

    private var listHeader: some View {
        HStack {
            Text("最近记录")
                .font(QuillTheme.heading)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(QuillTheme.detail)
                TextField("搜索文本、模型或热词", text: $query)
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
            .frame(width: 248, height: 36)
            .background(QuillTheme.surface.opacity(0.8), in: .capsule)
            .overlay {
                Capsule().strokeBorder(QuillTheme.edge, lineWidth: 0.7)
            }
        }
        .padding(.leading, 4)
    }

    private var policy: String {
        vm.config.historyLimit == 0
            ? "无痕模式（仅在内存处理，文本与录音均不落盘）"
            : "保留最近 \(vm.config.historyLimit) 条，原始录音同步存于 ~/Documents/Quill/Recordings 并在超出上限时自动清理"
    }
}
