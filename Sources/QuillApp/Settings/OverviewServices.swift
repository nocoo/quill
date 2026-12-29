import QuillCore
import SwiftUI

struct OverviewServices: View {
    let vm: SettingsViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("听写服务").font(QuillTheme.heading)
                Spacer()
                ProbeButton(vm: vm)
            }
            .padding(.top, 14)
            Button {
                vm.selectedTab = .cloud
            } label: {
                services
                    .padding(.vertical, 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressFeedback())
            .help("查看云端与模型设置与诊断")
            Divider()
            link(to: .cloud, title: "网关与凭据", detail: gatewayDetail, symbol: "key.horizontal") {
                Text(vm.gatewayHost)
                    .font(QuillTheme.label)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(vm.gatewayHost)
            }
            Divider()
            link(to: .vocabulary, title: "热词词典", detail: vm.hotwordStatusText, symbol: "character.book.closed") {
                if !vm.hotwords.isEmpty {
                    let preview = vm.hotwords.prefix(4).joined(separator: " · ")
                    Text(preview)
                        .font(QuillTheme.caption)
                        .foregroundStyle(QuillTheme.detail)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(preview)
                }
                Text("\(vm.hotwords.count) 条")
                    .font(QuillTheme.label.monospacedDigit())
                    .fixedSize()
                    .layoutPriority(1)
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 2)
        .preferenceSurface()
    }

    private var services: some View {
        HStack(spacing: 12) {
            service("\(vm.activeProviderShortName) 流式", detail: realtime, color: realtimeColor)
            service(
                "\(vm.activeProviderShortName) 批量",
                detail: vm.telemetry.latestBatchMs.map { "\($0) ms" } ?? (vm.isCredentialConfigured ? "已配置" : "待配置"),
                color: vm.isCredentialConfigured ? QuillTheme.success : QuillTheme.caution
            )
            service(
                "Magpie",
                detail: magpieDetail,
                color: magpieColor
            )
            service(
                "Decision",
                detail: "gemini-decision-2",
                color: magpieColor
            )
        }
    }

    private var magpieDetail: String {
        guard vm.config.llmEnabled else { return "已停用" }
        return vm.magpieReachable == false ? "未连接" : vm.config.llmModel
    }

    private var magpieColor: Color {
        guard vm.config.llmEnabled else { return QuillTheme.detail }
        return switch vm.magpieReachable {
        case true: QuillTheme.success
        case false: QuillTheme.caution
        case nil: QuillTheme.detail
        }
    }

    private func service(_ name: String, detail: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 6, height: 6)
                Text(name).font(QuillTheme.label)
            }
            Text(detail)
                .font(QuillTheme.caption.monospacedDigit())
                .foregroundStyle(QuillTheme.detail)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(detail)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func link<Trailing: View>(
        to tab: SettingsTab,
        title: String,
        detail: String,
        symbol: String,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        Button {
            vm.selectedTab = tab
        } label: {
            PreferenceRow(title, detail: detail, symbol: symbol) {
                trailing()
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(QuillTheme.detail)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressFeedback())
    }

    private var realtime: String {
        guard let report = vm.probeReport else { return vm.warmStatusState.title }
        guard report.isRealtimeOK else { return report.realtime.errorCode ?? "连接失败" }
        return report.realtime.latencyMs.map { "\($0) ms" } ?? "可用"
    }

    private var realtimeColor: Color {
        guard let report = vm.probeReport else { return vm.warmStatusState.color }
        return report.isRealtimeOK ? QuillTheme.success : QuillTheme.danger
    }

    private var gatewayDetail: String {
        let timeout = Double(vm.config.llmTimeoutMs) / 1_000
        return "\(vm.activeProviderShortName) · \(vm.activeProviderCredentialStatus)"
            + " · \(vm.config.hybridMergeStrategy.title) · 超时 \(timeout.formatted()) s"
    }
}
