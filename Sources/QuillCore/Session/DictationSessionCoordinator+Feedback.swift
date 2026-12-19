import Foundation

extension DictationSessionCoordinator {
    func presentInsertionFeedback(outcome: InsertionOutcome, text: String, partialWarning: Bool) {
        lastTranscript = text
        switch outcome {
        case .insertedAX, .pastedHID:
            lastInsertedText = text
            if partialWarning {
                _ = islandVM.showFeedback(
                    message: "连接超时 · 已保留已确认片段",
                    tone: .warning,
                    geometry: geometryProvider()
                )
            } else {
                _ = islandVM.beginCollapse()
            }
        default:
            let detail = Self.denialFeedback(for: outcome)
            _ = islandVM.showFeedback(
                message: detail.message,
                tone: detail.tone,
                geometry: geometryProvider(),
                copyableText: text
            )
        }
    }

    private static func denialFeedback(for outcome: InsertionOutcome) -> (message: String, tone: FeedbackTone) {
        switch outcome {
        case .deniedNoWrite(.securityBlocked):
            return ("安全输入已锁定 · 未自动写入", .warning)
        case .deniedNoWrite(.targetFocusChanged), .deniedNoWrite(.targetSnapshotDrifted):
            return ("焦点已切换 · 点击复制识别结果", .info)
        case .deniedNoWrite(.permissionMissing):
            return ("缺少辅助功能/发键权限 · 可直接复制", .warning)
        case .deniedNoWrite(.unknownTarget):
            return ("未检测到活跃输入框 · 可直接复制", .warning)
        case .abortedModifiersHeld:
            return ("修饰键未松开 · 可直接复制", .warning)
        case .heldOnClipboardUnverified:
            return ("输入框未确认写入 · 可直接复制", .info)
        default:
            return ("未能自动写入 · 可直接复制", .warning)
        }
    }

    public static func formatRealtimeError(_ raw: String, apiKey: String = "") -> String {
        if raw.contains("ip_not_allowed") {
            return "网关拦截 (403) · 请检查 IP/IPv6 白名单"
        }
        if raw.contains("401") || raw.contains("unauthorized") {
            return "API Key 无效 (401) · 请重新保存"
        }
        if raw.contains("missingAPIKey") || raw.contains("missing_api_key") || raw.contains("Missing") {
            return "未配置 Larky API Key"
        }
        if raw.contains("handshakeTimeout") || raw.contains("Timed out") {
            return "Larky 握手超时 · 请检查网络"
        }
        return "实时识别失败 · \(ErrorSanitizer.redact(raw, apiKey: apiKey).prefix(40))"
    }
}
