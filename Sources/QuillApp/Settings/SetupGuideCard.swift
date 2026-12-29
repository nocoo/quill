import AppKit
import QuillCore
import SwiftUI

struct SetupGuideCard: View {
    let vm: SettingsViewModel
    var showConfigureButton = true
    @State private var copiedCommand = false
    @State private var resetTask: Task<Void, Never>?

    private static let docsURL = URL(string: "https://github.com/nocoo/quill#使用")
    private static let envTemplate = """
        mkdir -p ~/.config/larky/keys && cat > ~/.config/larky/keys/quill.env <<'EOF'
        LARKY_BASE_URL=https://larky.hexly.ai/mai
        LARKY_API_KEY=lky_your_key_here
        EOF
        chmod 600 ~/.config/larky/keys/quill.env
        """

    private var needsKey: Bool { !vm.isCredentialConfigured }
    private var needsMagpie: Bool { vm.config.llmEnabled && vm.magpieReachable == false }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            Divider()
            larkyRow
            Divider()
            magpieRow
            Divider()
            footer
        }
        .padding(20)
        .preferenceSurface()
        .onDisappear { resetTask?.cancel() }
    }

    private var header: some View {
        HStack(spacing: 12) {
            BrandLogoView(size: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(headerTitle)
                    .font(QuillTheme.heading)
                Text("Quill 支持云端语音识别（MAI 或 Google Gemini）；本机 Magpie 用于去口糊、双擎融合与自动热词。")
                    .font(QuillTheme.caption)
                    .foregroundStyle(QuillTheme.detail)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
        }
    }

    private var headerTitle: String {
        let name = vm.activeProviderShortName
        if needsKey && needsMagpie { return "完成 \(name) 与 Magpie 接入" }
        if needsKey { return "待配置 \(name) 语音凭据" }
        return "未检测到本机 Magpie 网关"
    }

    private var larkyRow: some View {
        let hint = vm.activeProviderDescriptor?.credentialSourceHint
            ?? "请在「云端与模型」中检查语音服务商与凭据配置"
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: needsKey ? "key.horizontal.fill" : "checkmark.circle.fill")
                .foregroundStyle(needsKey ? QuillTheme.caution : QuillTheme.success)
                .frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 3) {
                Text(needsKey
                    ? "\(vm.activeProviderShortName) API Key · 未配置"
                    : "\(vm.activeProviderShortName) API Key · \(vm.activeProviderCredentialStatus)")
                    .font(QuillTheme.label)
                Text(hint)
                    .font(QuillTheme.caption)
                    .foregroundStyle(QuillTheme.detail)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if needsKey && showConfigureButton {
                Button("去设置") { vm.selectedTab = .cloud }
                    .buttonStyle(QuillButtonStyle(role: .primary, compact: true))
            }
        }
    }

    private var magpieRow: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: magpieSymbol)
                .foregroundStyle(magpieColor)
                .frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 3) {
                Text(magpieTitle)
                    .font(QuillTheme.label)
                Text("默认地址 \(vm.config.llmBaseURL)（无需 API Key）。未启动时仍可纯转写并自动回退原文。")
                    .font(QuillTheme.caption)
                    .foregroundStyle(QuillTheme.detail)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button {
                vm.refreshMagpieStatus(force: true)
            } label: {
                Text(vm.isCheckingMagpie ? "检测中…" : "重新检测")
                    .frame(minWidth: 58)
            }
            .buttonStyle(QuillButtonStyle(role: .secondary, compact: true))
            .disabled(vm.isCheckingMagpie)
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Label("github.com/nocoo/quill", systemImage: "book.closed")
                .font(QuillTheme.caption)
                .foregroundStyle(QuillTheme.detail)
                .lineLimit(1)
            Spacer(minLength: 8)
            if vm.isActiveProviderEditable {
                Button {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(Self.envTemplate, forType: .string)
                    copiedCommand = true
                    resetTask?.cancel()
                    resetTask = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(1_500))
                        guard !Task.isCancelled else { return }
                        copiedCommand = false
                    }
                } label: {
                    Text(copiedCommand ? "已复制命令" : "复制配置命令")
                        .frame(minWidth: 84)
                }
                .buttonStyle(QuillButtonStyle(role: .secondary, compact: true))
            }
            Button("查看设置文档") {
                if let url = Self.docsURL { NSWorkspace.shared.open(url) }
            }
            .buttonStyle(QuillButtonStyle(role: .primary, compact: true))
        }
    }

    private var magpieSymbol: String {
        if !vm.config.llmEnabled { return "minus.circle" }
        return switch vm.magpieReachable {
        case true: "checkmark.circle.fill"
        case false: "exclamationmark.triangle.fill"
        case nil: "ellipsis.circle"
        }
    }

    private var magpieColor: Color {
        if !vm.config.llmEnabled { return QuillTheme.detail }
        return switch vm.magpieReachable {
        case true: QuillTheme.success
        case false: QuillTheme.caution
        case nil: QuillTheme.detail
        }
    }

    private var magpieTitle: String {
        if !vm.config.llmEnabled { return "Magpie 本地网关 · 已停用" }
        return switch vm.magpieReachable {
        case true: "Magpie 本地网关 · 已连接"
        case false: "Magpie 本地网关 · 未连接"
        case nil: vm.isCheckingMagpie ? "Magpie 本地网关 · 检测中…" : "Magpie 本地网关 · 待检测"
        }
    }
}
