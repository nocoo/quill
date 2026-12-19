import QuillCore
import SwiftUI

struct SettingsHistoryPage: View {
    let vm: SettingsViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader("历史记录") {
                Label("仅在本机", systemImage: "lock")
                    .font(QuillTheme.label)
                    .foregroundStyle(QuillTheme.detail)
            }
            PreferenceGroup("保留策略") {
                PreferenceRow("本地保留上限", detail: policy, symbol: "clock.arrow.circlepath") {
                    HStack(spacing: 12) {
                        stepButton("减少 10 条", symbol: "minus", by: -10)
                        Text("\(vm.config.historyLimit)")
                            .font(.system(size: 18, weight: .semibold, design: .rounded).monospacedDigit())
                            .frame(minWidth: 38)
                            .contentTransition(.numericText())
                            .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: vm.config.historyLimit)
                        stepButton("增加 10 条", symbol: "plus", by: 10)
                    }
                }
            }
            ContentUnavailableView(
                "历史列表尚未启用",
                systemImage: "clock.badge.questionmark",
                description: Text("当前版本只保存保留策略，听写正文不会写入磁盘。")
            )
            .frame(minHeight: 280)
        }
    }

    private var policy: String {
        vm.config.historyLimit == 0 ? "无痕模式" : "预设保留最近 \(vm.config.historyLimit) 条，设为 0 可切换到无痕模式"
    }

    private func stepButton(_ title: String, symbol: String, by delta: Int) -> some View {
        let next = min(500, max(0, vm.config.historyLimit + delta))
        return ToolbarAction(title: title, symbol: symbol, fill: QuillTheme.inset) {
            vm.applyConfig(key: "historyLimit", value: String(next))
        }
        .disabled(next == vm.config.historyLimit)
    }
}
