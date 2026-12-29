import QuillCore
import SwiftUI

struct ProviderCredentialsCard: View {
    let vm: SettingsViewModel
    let onConfigChanged: () -> Void

    var body: some View {
        if vm.isActiveProviderEditable {
            EditableGatewayCard(vm: vm, onConfigChanged: onConfigChanged)
        } else if let descriptor = vm.activeProviderDescriptor {
            ReadOnlyProviderCard(vm: vm, descriptor: descriptor, onConfigChanged: onConfigChanged)
        } else {
            UnknownProviderCard(vm: vm, onConfigChanged: onConfigChanged)
        }
    }
}

private struct EditableGatewayCard: View {
    let vm: SettingsViewModel
    let onConfigChanged: () -> Void
    @State private var address = ""
    @State private var apiKey = ""
    @FocusState private var addressFocused: Bool
    @FocusState private var keyFocused: Bool

    private var editedURL: String { address.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var addressChanged: Bool { editedURL != vm.config.larkyBaseURL }

    var body: some View {
        PreferenceGroup("\(vm.activeProviderShortName) 网关与凭据") {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Text("网关地址").frame(width: 68, alignment: .leading)
                    TextField("网关地址", text: $address)
                        .focused($addressFocused)
                        .quillField(focused: addressFocused)
                        .onChange(of: vm.config.larkyBaseURL, initial: true) { previous, saved in
                            if previous == saved || editedURL == previous { address = saved }
                            if previous != saved { apiKey = "" }
                        }
                        .onSubmit(saveAddress)
                    Button("保存地址", action: saveAddress)
                        .buttonStyle(QuillButtonStyle(role: .secondary))
                        .disabled(!addressChanged)
                }
                HStack(spacing: 12) {
                    Text("API Key").frame(width: 68, alignment: .leading)
                    SecureField("输入 \(vm.activeProviderShortName) API Key", text: $apiKey)
                        .focused($keyFocused)
                        .quillField(focused: keyFocused)
                        .onSubmit(saveKey)
                    Button("保存密钥", action: saveKey)
                        .buttonStyle(QuillButtonStyle(role: .primary))
                        .disabled(apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("清除") {
                        vm.deleteAPIKey()
                        apiKey = ""
                        onConfigChanged()
                    }
                    .buttonStyle(QuillButtonStyle(role: .destructive))
                    .help("清除本地保存的密钥文件")
                }
                .disabled(addressChanged)
                credentialStatus
            }
            .font(QuillTheme.label)
            .padding(.vertical, 14)
        }
    }

    private var credentialStatus: some View {
        HStack(spacing: 12) {
            Label("\(vm.gatewayHost) · \(vm.activeProviderCredentialStatus)", systemImage: "key.horizontal")
                .lineLimit(1)
                .help(vm.activeProviderDescriptor?.credentialSourceHint ?? "")
            Spacer(minLength: 8)
            if addressChanged {
                Text("先保存网关地址，再管理对应的 API Key。")
                    .foregroundStyle(QuillTheme.caution)
                    .lineLimit(1)
            } else if let message = vm.keyFeedbackMessage {
                Text(message).lineLimit(1)
            }
        }
        .font(QuillTheme.caption)
        .foregroundStyle(QuillTheme.detail)
        .frame(height: 18)
    }

    private func saveAddress() {
        guard addressChanged else { return }
        vm.applyConfig(key: "larkyBaseURL", value: editedURL)
        guard vm.statusMessage == nil else { return }
        address = vm.config.larkyBaseURL
        onConfigChanged()
    }

    private func saveKey() {
        guard !addressChanged else { return }
        vm.saveAPIKey(apiKey)
        apiKey = ""
        onConfigChanged()
    }
}

private struct ReadOnlyProviderCard: View {
    let vm: SettingsViewModel
    let descriptor: SpeechProviderDescriptor
    let onConfigChanged: () -> Void

    var body: some View {
        PreferenceGroup("\(descriptor.displayName) 凭据（只读）") {
            PreferenceRow(
                "凭据状态",
                detail: descriptor.credentialSourceHint,
                symbol: vm.isCredentialConfigured ? "checkmark.seal.fill" : "key.horizontal"
            ) {
                HStack(spacing: 10) {
                    Text(vm.activeProviderCredentialStatus)
                        .font(QuillTheme.label)
                        .foregroundStyle(vm.isCredentialConfigured ? QuillTheme.success : QuillTheme.caution)
                    Button("重新读取") {
                        vm.refreshCredentialStatus()
                        onConfigChanged()
                    }
                    .buttonStyle(QuillButtonStyle(role: .secondary, compact: true))
                }
            }
            Divider()
            PreferenceRow(
                "官方服务地址",
                detail: "固定连接官方安全端点（v1beta），不支持自定义转发地址",
                symbol: "lock.shield"
            ) {
                Text(vm.gatewayHost)
                    .font(QuillTheme.caption)
                    .foregroundStyle(QuillTheme.detail)
                    .lineLimit(1)
            }
        }
    }
}

private struct UnknownProviderCard: View {
    let vm: SettingsViewModel
    let onConfigChanged: () -> Void

    var body: some View {
        PreferenceGroup("语音服务未注册") {
            PreferenceRow(
                "当前配置的服务商不可用",
                detail: "配置值「\(vm.config.speechProvider.rawValue)」未注册，已阻止网络请求。请切换回可用服务商。",
                symbol: "exclamationmark.triangle.fill"
            ) {
                Button("恢复默认 MAI") {
                    vm.switchSpeechProvider(.mai)
                    onConfigChanged()
                }
                .buttonStyle(QuillButtonStyle(role: .primary, compact: true))
            }
        }
    }
}
