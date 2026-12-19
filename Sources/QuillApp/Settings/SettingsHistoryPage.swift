import QuillCore
import SwiftUI

struct SettingsHistoryPage: View {
    let vm: SettingsViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader("历史记录") {
                Label("仅在本机", systemImage: "lock")
                    .font(QuillTheme.label)
                    .foregroundStyle(QuillTheme.detail)
            }
            PreferenceGroup("保留策略") {
                PreferenceRow("本地保留上限", detail: policy, symbol: "clock.arrow.circlepath") {
                    QuillStepper(value: vm.config.historyLimit, range: 0...500, step: 10) { next in
                        vm.applyConfig(key: "historyLimit", value: String(next))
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
}
