import Foundation

public enum SpeechRecoveryAction: Sendable, Equatable {
    case openCloudSettings
    case switchProvider(SpeechProviderID)
    case retry
}

public struct UserFacingSpeechAlert: Sendable, Equatable {
    public let islandMessage: String?
    public let detailGuidance: String
    public let suggestedAction: SpeechRecoveryAction?
    public let tone: FeedbackTone

    public init(
        islandMessage: String?,
        detailGuidance: String,
        suggestedAction: SpeechRecoveryAction?,
        tone: FeedbackTone
    ) {
        self.islandMessage = islandMessage
        self.detailGuidance = detailGuidance
        self.suggestedAction = suggestedAction
        self.tone = tone
    }
}

public struct SpeechErrorPresentationContext: Sendable, Equatable {
    public let providerName: String
    public let alternateProviderID: SpeechProviderID?
    public let alternateProviderName: String?
    public let alternateConfigured: Bool

    public init(
        providerName: String,
        alternateProviderID: SpeechProviderID? = nil,
        alternateProviderName: String? = nil,
        alternateConfigured: Bool = false
    ) {
        self.providerName = providerName
        self.alternateProviderID = alternateProviderID
        self.alternateProviderName = alternateProviderName
        self.alternateConfigured = alternateConfigured
    }
}

public enum SpeechErrorPresenter {
    private static let priorityTable: [SpeechFailureKind: Int] = [
        .quotaOrRateLimited: 100,
        .accessDeniedIP: 90,
        .invalidCredentials: 85,
        .missingCredentials: 80,
        .unknownProvider: 75,
        .invalidEndpoint: 70,
        .upstreamServerError: 60,
        .networkUnavailable: 55,
        .handshakeTimeout: 50,
        .requestTimeout: 50,
        .connectionInterrupted: 45,
        .invalidResponse: 40,
        .invalidAudio: 35,
        .unknown: 20,
        .cancelled: 0
    ]

    public static func priority(for kind: SpeechFailureKind) -> Int {
        priorityTable[kind] ?? 0
    }

    public static func highestPriorityFailure(in failures: [SpeechFailure]) -> SpeechFailure? {
        failures
            .filter { $0.kind != .cancelled }
            .max { priority(for: $0.kind) < priority(for: $1.kind) }
    }

    public static func present(
        failure: SpeechFailure,
        context: SpeechErrorPresentationContext
    ) -> UserFacingSpeechAlert {
        switch failure.kind {
        case .missingCredentials:
            return missingCredentialsAlert(provider: failure.provider, name: context.providerName)
        case .invalidCredentials:
            return invalidCredentialsAlert(provider: failure.provider, name: context.providerName)
        case .accessDeniedIP:
            return UserFacingSpeechAlert(
                islandMessage: "当前网络未获授权，请在设置查看解决方法",
                detailGuidance: "当前网络的 IPv4 或 IPv6 前缀不在网关白名单中，请更新白名单或切换其他语音服务。",
                suggestedAction: .openCloudSettings,
                tone: .error
            )
        case .quotaOrRateLimited:
            return quotaAlert(context: context)
        case .invalidEndpoint:
            return UserFacingSpeechAlert(
                islandMessage: "语音服务地址无效，请在设置中检查",
                detailGuidance: "当前网关地址格式或安全校验未通过，请恢复默认地址或重新核对。",
                suggestedAction: .openCloudSettings,
                tone: .error
            )
        case .handshakeTimeout, .requestTimeout:
            return UserFacingSpeechAlert(
                islandMessage: "连接 \(context.providerName) 超时，请检查网络",
                detailGuidance: "未在规定时间内收到服务响应，请检查网络或代理状态后重试。",
                suggestedAction: .retry,
                tone: .error
            )
        case .networkUnavailable:
            return UserFacingSpeechAlert(
                islandMessage: "无法连接 \(context.providerName)，请检查网络",
                detailGuidance: "当前网络无法访问语音服务，请检查网络连接后重试。",
                suggestedAction: .retry,
                tone: .error
            )
        default:
            return presentGeneralFailure(kind: failure.kind, providerName: context.providerName)
        }
    }

    private static func missingCredentialsAlert(
        provider: SpeechProviderID,
        name: String
    ) -> UserFacingSpeechAlert {
        if provider.rawValue == "google" {
            return UserFacingSpeechAlert(
                islandMessage: "未找到 Google 密钥，请在 Magpie 添加",
                detailGuidance: "未在 Magpie 配置文件或 GEMINI_API_KEY 中读取到密钥，请在 Magpie 添加 Google 服务商或切回 MAI 语音。",
                suggestedAction: .openCloudSettings,
                tone: .warning
            )
        }
        return UserFacingSpeechAlert(
            islandMessage: "尚未配置 \(name) 密钥，请在云端设置中填写",
            detailGuidance: "请在「云端与模型」填写密钥，或切换至已就绪的其他语音服务。",
            suggestedAction: .openCloudSettings,
            tone: .warning
        )
    }

    private static func invalidCredentialsAlert(
        provider: SpeechProviderID,
        name: String
    ) -> UserFacingSpeechAlert {
        let guidance = provider.rawValue == "google"
            ? "Google 拒绝了当前密钥，请在 Magpie 中检查更新 Google API Key，或切回 MAI 语音。"
            : "服务拒绝了当前密钥，请在「云端与模型」重新保存密钥，或切换其他语音服务。"
        return UserFacingSpeechAlert(
            islandMessage: "\(name) 密钥无效，请更新后再试",
            detailGuidance: guidance,
            suggestedAction: .openCloudSettings,
            tone: .error
        )
    }

    private static func quotaAlert(context: SpeechErrorPresentationContext) -> UserFacingSpeechAlert {
        if context.alternateConfigured,
           let altID = context.alternateProviderID,
           let altName = context.alternateProviderName {
            return UserFacingSpeechAlert(
                islandMessage: "\(context.providerName) 额度受限，可在菜单栏切至 \(altName)",
                detailGuidance: "\(context.providerName) 达到速率或额度上限。点击菜单栏或设置中的「\(altName)」可一键切换继续使用。",
                suggestedAction: .switchProvider(altID),
                tone: .warning
            )
        }
        return UserFacingSpeechAlert(
            islandMessage: "\(context.providerName) 额度受限，请稍后重试",
            detailGuidance: "\(context.providerName) 达到速率或额度上限。请稍后重试，或配置另一家语音服务后切换。",
            suggestedAction: .retry,
            tone: .warning
        )
    }

    private static func presentGeneralFailure(
        kind: SpeechFailureKind,
        providerName: String
    ) -> UserFacingSpeechAlert {
        switch kind {
        case .upstreamServerError:
            return alert("\(providerName) 服务暂时异常，请稍后重试", "语音服务暂时不可用，请稍后重试或切换其他语音服务。", .retry, .error)
        case .connectionInterrupted:
            return alert("实时连接中断，请重试本次听写", "实时语音连接中途断开，可重新听写或切换批量模式。", .retry, .warning)
        case .invalidAudio:
            return alert("录音内容异常，请重试本次听写", "本次录音为空或超出长度限制，请缩短单次录音后重试。", .retry, .warning)
        case .invalidResponse:
            return alert("语音服务返回异常，请重试", "收到无法识别的服务响应，请重试；若反复出现请查看诊断日志。", .retry, .error)
        case .unknownProvider:
            return alert("所选语音服务不可用，请重新选择", "当前配置的语音服务商未注册，请在「云端与模型」重新选择可用服务商。", .openCloudSettings, .warning)
        case .cancelled:
            return UserFacingSpeechAlert(
                islandMessage: nil, detailGuidance: "用户已取消本次听写。", suggestedAction: nil, tone: .info
            )
        default:
            return alert("语音识别失败，请重试或查看诊断日志", "发生未预期错误，请重试并在「云端与模型」复制诊断日志排查。", .retry, .error)
        }
    }

    private static func alert(
        _ island: String,
        _ detail: String,
        _ action: SpeechRecoveryAction?,
        _ tone: FeedbackTone
    ) -> UserFacingSpeechAlert {
        UserFacingSpeechAlert(
            islandMessage: island,
            detailGuidance: detail,
            suggestedAction: action,
            tone: tone
        )
    }
}
