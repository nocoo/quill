import Foundation

public protocol NetworkRequestGuard: Sendable {
    var attemptCount: Int { get }
    func rejectOutboundRequest(endpoint: String) throws
}

public struct M1NetworkDisabledError: Error, Sendable, Equatable {
    public let endpoint: String

    public init(endpoint: String) {
        self.endpoint = endpoint
    }
}

public final class RejectingNetworkGuard: NetworkRequestGuard, @unchecked Sendable {
    public private(set) var attemptCount = 0

    public init() {}

    public func rejectOutboundRequest(endpoint: String) throws {
        attemptCount += 1
        throw M1NetworkDisabledError(endpoint: endpoint)
    }
}

public protocol RealtimeDictationClient: Sendable {
    func start() async throws
    func appendPCM(_ data: Data) async
    func commitSegment() async
    func finish() async -> RealtimeTranscriptResult
    func abort() async
}

extension MaiRealtimeStreamClient: RealtimeDictationClient {}

@MainActor
public final class DictationSessionCoordinator {
    public let islandVM: IslandViewModel
    public let networkGuard: any NetworkRequestGuard
    public private(set) var lastTranscript: String?
    public private(set) var lastInsertedText: String?
    public private(set) var lastOutcome: InsertionOutcome?
    public internal(set) var activeEngineMode: EngineMode?
    public static let maxRecentLatencySamples = 20
    public internal(set) var lastLatencyMetrics: RealtimeLatencyMetrics?
    public internal(set) var recentLatencyMetrics: [RealtimeLatencyMetrics] = []
    public var currentRealtimeSessionToken: UInt64 { realtimeSessionToken }
    var pendingRealtimeMetrics: RealtimeLatencyMetrics?
    var activeMetricsSession: (token: UInt64, mode: EngineMode)?
    public var onPhaseChanged: (@MainActor () -> Void)?

    private var shortcutController = ShortcutSessionController()
    private let insertionEngine: TextInsertionEngine
    let configProvider: @Sendable () -> QuillConfig
    let snapshotProvider: @Sendable () -> TargetIdentitySnapshot
    private let insertionBackend: any TextInsertionBackend
    let geometryProvider: @Sendable () -> IslandVisualGeometry?
    let credentialProvider: (any LarkyCredentialProviding)?
    let batchClientFactory: (@Sendable (MaiBatchConfig) -> any BatchTranscriptionClient)?
    let postProcessor: (any TranscriptPostProcessor)?
    let vocabularyProvider: (@Sendable () -> [String])?
    let vocabularyMappingsProvider: (@Sendable () -> [VocabularyMapping])?
    public var onHotwordsExtracted: (@MainActor ([String]) -> Void)?
    public var onHotwordStatus: (@MainActor (String) -> Void)?
    private let realtimeClientFactory: (
        @Sendable (MaiRealtimeConfig, @escaping @Sendable (RealtimeTranscriptPreview) -> Void)
        -> any RealtimeDictationClient
    )?
    private let pasteSettleDelay: @Sendable () -> Void
    private let restoreScheduler: @Sendable (@escaping @Sendable () -> Void) -> Void

    var capturedSnapshot: TargetIdentitySnapshot?
    private var activeDemoEngine: DemoMockEngine?
    var activeRealtimeClient: (any RealtimeDictationClient)?
    var realtimeStartError: String?
    var realtimeSessionToken: UInt64 = 0
    private var demoStepIndex = 0

    public init(
        islandVM: IslandViewModel = IslandViewModel(),
        networkGuard: any NetworkRequestGuard = RejectingNetworkGuard(),
        insertionEngine: TextInsertionEngine = TextInsertionEngine(),
        insertionBackend: any TextInsertionBackend,
        configProvider: @escaping @Sendable () -> QuillConfig,
        snapshotProvider: @escaping @Sendable () -> TargetIdentitySnapshot,
        geometryProvider: @escaping @Sendable () -> IslandVisualGeometry?,
        realtimeClientFactory: (
            @Sendable (MaiRealtimeConfig, @escaping @Sendable (RealtimeTranscriptPreview) -> Void)
            -> any RealtimeDictationClient
        )? = nil,
        batchClientFactory: (@Sendable (MaiBatchConfig) -> any BatchTranscriptionClient)? = nil,
        postProcessor: (any TranscriptPostProcessor)? = nil,
        vocabularyProvider: (@Sendable () -> [String])? = nil,
        vocabularyMappingsProvider: (@Sendable () -> [VocabularyMapping])? = nil,
        pasteSettleDelay: @escaping @Sendable () -> Void = {},
        restoreScheduler: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void = { $0() },
        credentialProvider: (any LarkyCredentialProviding)? = nil
    ) {
        self.islandVM = islandVM
        self.networkGuard = networkGuard
        self.insertionEngine = insertionEngine
        self.configProvider = configProvider
        self.snapshotProvider = snapshotProvider
        self.insertionBackend = insertionBackend
        self.geometryProvider = geometryProvider
        self.credentialProvider = credentialProvider
        self.realtimeClientFactory = realtimeClientFactory
        self.batchClientFactory = batchClientFactory
        self.postProcessor = postProcessor
        self.vocabularyProvider = vocabularyProvider
        self.vocabularyMappingsProvider = vocabularyMappingsProvider
        self.pasteSettleDelay = pasteSettleDelay
        self.restoreScheduler = restoreScheduler
    }

    public var currentShortcutState: ShortcutSessionState { shortcutController.state }
    public var currentGeneration: UInt64 { shortcutController.sessionGeneration }
    public var isRealtimeSessionActive: Bool {
        (activeEngineMode == .rtOnly || activeEngineMode == .hybrid) && activeRealtimeClient != nil
    }
    public var isCloudSessionActive: Bool {
        activeEngineMode == .rtOnly || activeEngineMode == .batchOnly || activeEngineMode == .hybrid
    }

    public func startManualDemo() {
        shortcutController.enterLatchedDemo()
        beginDemoSession(isLatched: true)
    }

    public func advanceDemoPreviewStep() -> Bool {
        guard let engine = activeDemoEngine else { return false }
        let steps = engine.previewSteps()
        guard demoStepIndex < steps.count else { return false }
        let step = steps[demoStepIndex]
        demoStepIndex += 1
        islandVM.preview = step
        if configProvider().showLiveTranscript {
            islandVM.phase = .listeningExpanded
        }
        return true
    }

    public func updateSpectrum(_ frame: AudioSpectrumFrame) {
        if case .listeningCompact = islandVM.phase {
            islandVM.spectrum = frame
        } else if case .listeningExpanded = islandVM.phase {
            islandVM.spectrum = frame
        }
    }

    public func appendRealtimePCM(_ data: Data) {
        guard let client = activeRealtimeClient else { return }
        Task { await client.appendPCM(data) }
    }

    public func commitRealtimeSegment() {
        guard let client = activeRealtimeClient else { return }
        Task { await client.commitSegment() }
    }

    public func finishActiveDemo() -> InsertionOutcome {
        guard let engine = activeDemoEngine else { return .deniedNoWrite(.cancelled) }
        islandVM.phase = .refining
        let text = engine.finalizedText()
        let outcome = performInsertion(text: text)
        resetActiveSessionState()
        presentInsertionFeedback(outcome: outcome, text: text, partialWarning: false)
        return outcome
    }

    public func finishActiveSession(
        tailPCM: Data? = nil,
        wavData: Data? = nil,
        passesSpeechGate: Bool = true,
        pcmByteCount: Int = 0
    ) async -> InsertionOutcome {
        switch activeEngineMode {
        case .rtOnly:
            return await finishRealtimeOnlySession(
                tailPCM: tailPCM,
                passesSpeechGate: passesSpeechGate,
                pcmByteCount: pcmByteCount
            )
        case .batchOnly:
            return await finishBatchOnlySession(
                wavData: wavData,
                passesSpeechGate: passesSpeechGate,
                pcmByteCount: pcmByteCount
            )
        case .hybrid:
            return await finishHybridSession(
                tailPCM: tailPCM,
                wavData: wavData,
                passesSpeechGate: passesSpeechGate,
                pcmByteCount: pcmByteCount
            )
        default:
            return finishActiveDemo()
        }
    }

    public func cancelActiveSession() {
        let client = activeRealtimeClient
        resetActiveSessionState()
        if let client {
            Task { await client.abort() }
        }
        _ = shortcutController.handle(.escapeDown(isAutoRepeat: false))
        _ = islandVM.beginCollapse()
    }

    @discardableResult
    public func handleShortcutEvent(_ event: ShortcutEvent) -> ShortcutAction {
        let cfg = configProvider()
        let effectiveEvent: ShortcutEvent
        if case .primaryUp(let nowMs, let enabled) = event {
            effectiveEvent = .primaryUp(nowMs: nowMs, doubleTapEnabled: enabled && cfg.doubleTapLatchEnabled)
        } else {
            effectiveEvent = event
        }
        let action = shortcutController.handle(effectiveEvent, activationMode: cfg.activationMode)
        switch action {
        case .startLocalBufferOnly:
            capturedSnapshot = snapshotProvider()
            let mode = configProvider().engineMode
            _ = islandVM.beginPresentation(phase: .listeningCompact, geometry: geometryProvider())
            islandVM.isLocalOnly = mode == .demo || mode == .batchOnly
            islandVM.isConnecting = mode == .rtOnly || mode == .hybrid
        case .startNetworkSession, .promoteToLockedDictationAndConnect:
            beginConfiguredSession(isLatched: false)
        case .latchToHandsFree:
            if activeDemoEngine == nil && activeRealtimeClient == nil && activeEngineMode != .batchOnly {
                beginConfiguredSession(isLatched: true)
            } else {
                islandVM.isLatched = true
            }
        case .rejectCommandBeforeNetwork:
            cancelRunningClientOnly()
            let msg = "当前无可读选区 · 请从菜单触发剪贴板指令"
            _ = islandVM.showFeedback(message: msg, tone: .info, geometry: geometryProvider())
        case .abortAsComboKey, .discardAccidentalTap, .cancelImmediately:
            cancelRunningClientOnly()
            _ = islandVM.beginCollapse()
        case .finishAndTranscribe:
            if activeEngineMode == .demo {
                _ = finishActiveDemo()
            }
        default:
            break
        }
        return action
    }

    private func beginConfiguredSession(isLatched: Bool) {
        let config = configProvider()
        switch config.engineMode {
        case .demo:
            beginDemoSession(isLatched: isLatched)
        case .rtOnly, .hybrid:
            beginRealtimeSession(config: config, mode: config.engineMode, isLatched: isLatched)
        case .batchOnly:
            beginBatchOnlySession(config: config, isLatched: isLatched)
        }
    }

    private func beginDemoSession(isLatched: Bool) {
        cancelRunningClientOnly()
        let config = configProvider()
        activeEngineMode = .demo
        activeDemoEngine = DemoMockEngine(phrase: config.demoPhrase)
        demoStepIndex = 0
        let base = capturedSnapshot ?? snapshotProvider()
        capturedSnapshot = base.withGeneration(shortcutController.sessionGeneration)
        _ = islandVM.beginPresentation(phase: .listeningCompact, geometry: geometryProvider())
        islandVM.isLocalOnly = true
        islandVM.isLatched = isLatched
    }

    private func beginRealtimeSession(config: QuillConfig, mode: EngineMode, isLatched: Bool) {
        cancelRunningClientOnly()
        activeEngineMode = mode
        let base = capturedSnapshot ?? snapshotProvider()
        capturedSnapshot = base.withGeneration(shortcutController.sessionGeneration)
        guard let credentialProvider, let realtimeClientFactory else {
            abortToIdle()
            realtimeStartError = "实时引擎未配置"
            _ = islandVM.showFeedback(message: "实时引擎未配置", tone: .error, geometry: geometryProvider())
            return
        }
        let creds = credentialProvider.resolve(preferredBaseURL: config.larkyBaseURL)
        guard let apiKey = creds.apiKey, !apiKey.isEmpty else {
            abortToIdle()
            let msg = "未配置 Larky API Key · 请在偏好设置录入"
            realtimeStartError = msg
            _ = islandVM.showFeedback(message: msg, tone: .warning, geometry: geometryProvider())
            return
        }
        realtimeSessionToken &+= 1
        let token = realtimeSessionToken
        pendingRealtimeMetrics = nil
        activeMetricsSession = (token, mode)
        let rtConfig = MaiRealtimeConfig(baseURL: creds.baseURL, apiKey: apiKey)
        let client = realtimeClientFactory(rtConfig) { [weak self] prev in
            Task { @MainActor in
                guard let self, token == self.realtimeSessionToken else { return }
                guard self.islandVM.phase == .listeningCompact || self.islandVM.phase == .listeningExpanded else {
                    return
                }
                self.islandVM.isConnecting = false
                self.islandVM.preview = prev
                if self.configProvider().showLiveTranscript && !prev.combined.isEmpty {
                    let changed = self.islandVM.phase != .listeningExpanded
                    self.islandVM.phase = .listeningExpanded
                    if changed { self.onPhaseChanged?() }
                }
            }
        }
        activeRealtimeClient = client
        realtimeStartError = nil
        _ = islandVM.beginPresentation(phase: .listeningCompact, geometry: geometryProvider())
        islandVM.outputLanguageBadge = config.outputLanguage.badge
        islandVM.isLatched = isLatched
        islandVM.isConnecting = true
        onPhaseChanged?()
        launchRealtimeClient(client, token: token)
    }

    func performInsertion(text: String) -> InsertionOutcome {
        let captured = (capturedSnapshot ?? snapshotProvider()).withGeneration(shortcutController.sessionGeneration)
        let outcome = insertionEngine.insert(
            text: text,
            captured: captured,
            mode: .dictation,
            backend: insertionBackend,
            settleDelay: pasteSettleDelay,
            scheduleRestore: restoreScheduler
        )
        lastOutcome = outcome
        return outcome
    }

    func resetActiveSessionState() {
        realtimeSessionToken &+= 1
        activeDemoEngine = nil
        activeRealtimeClient = nil
        activeEngineMode = nil
        realtimeStartError = nil
        capturedSnapshot = nil
        _ = shortcutController.handle(.sessionFinished)
    }

    func abortToIdle() {
        cancelRunningClientOnly()
        _ = shortcutController.handle(.escapeDown(isAutoRepeat: false))
    }

    func cancelRunningClientOnly() {
        let client = activeRealtimeClient
        realtimeSessionToken &+= 1
        pendingRealtimeMetrics = nil
        activeMetricsSession = nil
        activeDemoEngine = nil
        activeRealtimeClient = nil
        activeEngineMode = nil
        realtimeStartError = nil
        capturedSnapshot = nil
        if let client {
            Task { await client.abort() }
        }
    }
}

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

    public static func formatRealtimeError(_ raw: String) -> String {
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
        return "实时识别失败 · \(ErrorSanitizer.redact(raw).prefix(40))"
    }
}
