import AppKit
import QuillCore
import SwiftUI

struct DiagnosticLogSection: View {
    let vm: SettingsViewModel
    @State private var expanded = false
    @State private var copied = false
    @State private var resetTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        PreferenceGroup("诊断日志") {
            VStack(alignment: .leading, spacing: 0) {
                headerRow
                if expanded {
                    Divider()
                    eventsBody
                }
            }
        }
        .onAppear { vm.refreshDiagnostics() }
        .onDisappear { resetTask?.cancel() }
    }

    private var headerRow: some View {
        HStack(spacing: 10) {
            Button {
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.18)) {
                    expanded.toggle()
                    if expanded { vm.refreshDiagnostics() }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(QuillTheme.detail)
                        .frame(width: 14)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("最近语音事件（\(vm.recentDiagnosticEvents.count) 条）")
                            .font(QuillTheme.label)
                        Text(summarySubtitle)
                            .font(QuillTheme.caption)
                            .foregroundStyle(QuillTheme.detail)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Spacer(minLength: 8)
            Button("刷新") { vm.refreshDiagnostics() }
                .buttonStyle(QuillButtonStyle(role: .secondary, compact: true))
            Button {
                copyLog()
            } label: {
                Label(copied ? "已复制" : "复制日志", systemImage: copied ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(QuillButtonStyle(role: .secondary, compact: true))
        }
        .padding(.vertical, 13)
    }

    private var summarySubtitle: String {
        if vm.droppedDiagnosticWrites > 0 {
            return "已自动脱敏，不含密钥与听写正文 · 队列丢弃 \(vm.droppedDiagnosticWrites) 条"
        }
        return "已自动脱敏，不含密钥、录音与听写正文"
    }

    @ViewBuilder
    private var eventsBody: some View {
        if vm.recentDiagnosticEvents.isEmpty {
            Text("暂无诊断事件，执行听写或点击「测试连接」后自动记录。")
                .font(QuillTheme.caption)
                .foregroundStyle(QuillTheme.detail)
                .padding(.vertical, 12)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(vm.recentDiagnosticEvents.reversed()) { event in
                        eventRow(event)
                    }
                }
                .padding(.vertical, 10)
            }
            .frame(maxHeight: 210)
        }
    }

    private func eventRow(_ event: SpeechDiagnosticEvent) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle()
                .fill(severityColor(event.severity))
                .frame(width: 6, height: 6)
            Text(Self.timeFormatter.string(from: event.timestamp))
                .foregroundStyle(QuillTheme.detail)
            Text("\(event.provider.rawValue)/\(event.stage.rawValue)")
                .foregroundStyle(.primary)
            Text(event.kind.rawValue)
                .foregroundStyle(severityColor(event.severity))
            if event.reason != .none {
                Text("(\(event.reason.rawValue))")
                    .foregroundStyle(QuillTheme.detail)
            }
            if let ms = event.latencyMs {
                Text("\(ms)ms")
                    .foregroundStyle(QuillTheme.detail)
            }
            if let http = event.httpStatus {
                Text("HTTP \(http)")
                    .foregroundStyle(QuillTheme.detail)
            }
            if let ws = event.wsCloseCode {
                Text("WS \(ws)")
                    .foregroundStyle(QuillTheme.detail)
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 11.5, design: .monospaced))
        .lineLimit(1)
        .textSelection(.enabled)
    }

    private func severityColor(_ severity: DiagnosticSeverity) -> Color {
        switch severity {
        case .info: QuillTheme.detail
        case .warning: QuillTheme.caution
        case .error: QuillTheme.danger
        }
    }

    private func copyLog() {
        vm.refreshDiagnostics()
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(vm.formattedDiagnosticsLog(), forType: .string)
        resetTask?.cancel()
        copied = true
        resetTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1_200))
            guard !Task.isCancelled else { return }
            copied = false
        }
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()
}
