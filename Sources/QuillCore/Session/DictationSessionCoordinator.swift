import Foundation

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
    public enum SessionEndReason: Sendable, Equatable {
        case completed
        case committedPreview
        case cancelled
        case superseded
    }

    public let islandVM: IslandViewModel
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
    private let pasteSettleDelay: @Sendable () async -> Void
    private let restoreScheduler: @Sendable (@escaping @Sendable () -> Void) -> Void

    var capturedSnapshot: TargetIdentitySnapshot?
    var activeRealtimeClient: (any RealtimeDictationClient)?
    var rtOutboundContinuation: AsyncStream<RTOutboundEvent>.Continuation?
    var rtOutboundTask: Task<Void, Never>?
    var realtimeStartError: String?
    var realtimeSessionToken: UInt64 = 0
    var activeSessionAPIKey: String = ""
    var endedReasons: [UInt64: SessionEndReason] = [:]
    var fastClaimedTokens: Set<UInt64> = []
    var shadowOwnerTokens: Set<UInt64> = []
    var claimedInsertTokens: Set<UInt64> = []
    var skipWaitClaimedToken: UInt64?
    var activeInsertID: UInt64 = 0
    public private(set) var activeInsertionCount = 0

    enum RTOutboundEvent: Sendable {
        case append(Data)
        case commitSegment
    }

    public init(
        islandVM: IslandViewModel = IslandViewModel(),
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
        pasteSettleDelay: @escaping @Sendable () async -> Void = {},
        restoreScheduler: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void = { $0() },
        credentialProvider: (any LarkyCredentialProviding)? = nil
    ) {
        self.islandVM = islandVM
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

    public func updateSpectrum(_ frame: AudioSpectrumFrame) {
        if case .listeningCompact = islandVM.phase {
            islandVM.spectrum = frame
        } else if case .listeningExpanded = islandVM.phase {
            islandVM.spectrum = frame
        }
    }

    public func restoreOwnedPasteboardOnTerminate() {
        insertionEngine.pasteboardCoordinator.restoreAllOwned(backend: insertionBackend)
    }

    public func appendRealtimePCM(_ data: Data) {
        guard let continuation = rtOutboundContinuation, !data.isEmpty else { return }
        continuation.yield(.append(data))
    }

    public func commitRealtimeSegment() {
        guard let continuation = rtOutboundContinuation else { return }
        continuation.yield(.commitSegment)
    }
}

extension DictationSessionCoordinator {
    func flushOutboundQueueAndStop() async {
        let cont = rtOutboundContinuation
        let task = rtOutboundTask
        rtOutboundContinuation = nil
        rtOutboundTask = nil
        cont?.finish()
        await task?.value
    }

    func startOutboundQueue(for client: any RealtimeDictationClient) {
        rtOutboundContinuation?.finish()
        rtOutboundTask?.cancel()
        let (stream, continuation) = AsyncStream<RTOutboundEvent>.makeStream()
        rtOutboundContinuation = continuation
        rtOutboundTask = Task {
            for await event in stream {
                if Task.isCancelled { break }
                switch event {
                case .append(let data): await client.appendPCM(data)
                case .commitSegment: await client.commitSegment()
                }
            }
        }
    }
}

extension DictationSessionCoordinator {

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
        case nil:
            return .deniedNoWrite(.cancelled)
        }
    }

    public func cancelActiveSession() {
        teardownSession(reason: .cancelled, clearSnapshot: true, shortcutDisposition: .escape)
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
        let hasPreview = !TextNormalizer.cleanRealtimeOutput(islandVM.preview.combined).isEmpty
        if shouldIgnoreSkipWait(event: effectiveEvent, hasPreview: hasPreview) {
            return .none
        }
        let wasIdle = shortcutController.state == .idle
        let action = shortcutController.handle(
            effectiveEvent,
            activationMode: cfg.activationMode,
            hasCommitablePreview: hasPreview
        )
        if wasIdle && shortcutController.state != .idle {
            activeInsertID &+= 1
        }
        applyShortcutAction(action, config: cfg)
        return action
    }

    private func shouldIgnoreSkipWait(event: ShortcutEvent, hasPreview: Bool) -> Bool {
        guard case .refining(let isCommand) = shortcutController.state,
              !isCommand, hasPreview,
              Self.isSkipWaitEvent(event) else {
            return false
        }
        return claimedInsertTokens.contains(realtimeSessionToken)
    }

    private func applyShortcutAction(_ action: ShortcutAction, config cfg: QuillConfig) {
        switch action {
        case .startLocalBufferOnly:
            capturedSnapshot = snapshotProvider()
            let mode = cfg.engineMode
            _ = islandVM.beginPresentation(phase: .listeningCompact, geometry: geometryProvider())
            islandVM.isLocalOnly = mode == .batchOnly
            islandVM.isConnecting = mode == .rtOnly || mode == .hybrid
        case .startNetworkSession, .promoteToLockedDictationAndConnect:
            beginConfiguredSession(isLatched: false)
        case .latchToHandsFree:
            if activeRealtimeClient == nil && activeEngineMode != .batchOnly {
                beginConfiguredSession(isLatched: true)
            } else {
                islandVM.isLatched = true
            }
        case .commitStreamingNow:
            let token = realtimeSessionToken
            if claimToken(&claimedInsertTokens, token) {
                skipWaitClaimedToken = token
            }
        case .rejectCommandBeforeNetwork:
            teardownSession(reason: .cancelled, clearSnapshot: true, shortcutDisposition: .none)
            let msg = "当前无可读选区 · 请从菜单触发剪贴板指令"
            _ = islandVM.showFeedback(message: msg, tone: .info, geometry: geometryProvider())
        case .abortAsComboKey, .discardAccidentalTap, .cancelImmediately:
            teardownSession(reason: .cancelled, clearSnapshot: true, shortcutDisposition: .none)
            _ = islandVM.beginCollapse()
        default:
            break
        }
    }

    private func beginConfiguredSession(isLatched: Bool) {
        let config = configProvider()
        switch config.engineMode {
        case .rtOnly, .hybrid:
            beginRealtimeSession(config: config, mode: config.engineMode, isLatched: isLatched)
        case .batchOnly:
            beginBatchOnlySession(config: config, isLatched: isLatched)
        }
    }

    private func beginRealtimeSession(config: QuillConfig, mode: EngineMode, isLatched: Bool) {
        teardownSession(reason: .superseded, clearSnapshot: false, shortcutDisposition: .none)
        activeEngineMode = mode
        let base = capturedSnapshot ?? snapshotProvider()
        capturedSnapshot = base.withGeneration(shortcutController.sessionGeneration)
        guard let credentialProvider, let realtimeClientFactory else {
            teardownSession(reason: .cancelled, clearSnapshot: true, shortcutDisposition: .escape)
            realtimeStartError = "实时引擎未配置"
            _ = islandVM.showFeedback(message: "实时引擎未配置", tone: .error, geometry: geometryProvider())
            return
        }
        let creds = credentialProvider.resolve(preferredBaseURL: config.larkyBaseURL)
        guard let apiKey = creds.apiKey, !apiKey.isEmpty else {
            teardownSession(reason: .cancelled, clearSnapshot: true, shortcutDisposition: .escape)
            let msg = "未配置 Larky API Key · 请在偏好设置录入"
            realtimeStartError = msg
            _ = islandVM.showFeedback(message: msg, tone: .warning, geometry: geometryProvider())
            return
        }
        activeSessionAPIKey = apiKey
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
        startOutboundQueue(for: client)
        realtimeStartError = nil
        _ = islandVM.beginPresentation(phase: .listeningCompact, geometry: geometryProvider())
        islandVM.outputLanguageBadge = config.outputLanguage.badge
        islandVM.isLatched = isLatched
        islandVM.isConnecting = true
        onPhaseChanged?()
        launchRealtimeClient(client, token: token)
    }

    func performInsertion(
        text: String,
        capturedOverride: TargetIdentitySnapshot? = nil,
        ownerInsertID: UInt64? = nil
    ) async -> InsertionOutcome {
        let resolvedInsertID = ownerInsertID ?? activeInsertID
        let captured = (capturedOverride ?? capturedSnapshot ?? snapshotProvider())
            .withGeneration(capturedOverride?.capturedGeneration ?? shortcutController.sessionGeneration)
        activeInsertionCount += 1
        defer { activeInsertionCount = max(0, activeInsertionCount - 1) }
        let outcome = await insertionEngine.insertAsync(
            text: text,
            captured: captured,
            mode: .dictation,
            backend: insertionBackend,
            settleDelay: pasteSettleDelay,
            scheduleRestore: restoreScheduler
        )
        if resolvedInsertID == activeInsertID {
            lastOutcome = outcome
        }
        return outcome
    }

    func claimToken(_ set: inout Set<UInt64>, _ token: UInt64, limit: Int = 32) -> Bool {
        guard set.insert(token).inserted else { return false }
        while set.count > limit, let oldest = set.min() {
            set.remove(oldest)
        }
        return true
    }

    private static func isSkipWaitEvent(_ event: ShortcutEvent) -> Bool {
        switch event {
        case .modifierPrimaryDown, .nonModifierPrimaryDown, .uiStopTap:
            return true
        default:
            return false
        }
    }

    enum ShortcutDisposition {
        case none
        case finish
        case escape
    }

    func teardownSession(
        reason: SessionEndReason,
        clearSnapshot: Bool,
        shortcutDisposition: ShortcutDisposition
    ) {
        let endingToken = realtimeSessionToken
        endedReasons[endingToken] = reason
        if endedReasons.count > 16, let oldest = endedReasons.keys.min() {
            endedReasons.removeValue(forKey: oldest)
        }
        realtimeSessionToken &+= 1
        let client = activeRealtimeClient
        activeRealtimeClient = nil
        activeEngineMode = nil
        realtimeStartError = nil
        pendingRealtimeMetrics = nil
        activeMetricsSession = nil
        if clearSnapshot {
            capturedSnapshot = nil
            activeSessionAPIKey = ""
        }
        let outboundCont = rtOutboundContinuation
        let outboundTask = rtOutboundTask
        rtOutboundContinuation = nil
        rtOutboundTask = nil
        outboundCont?.finish()
        if reason != .completed {
            activeInsertID &+= 1
            outboundTask?.cancel()
            if let client {
                Task { await client.abort() }
            }
        }
        switch shortcutDisposition {
        case .none: break
        case .finish: _ = shortcutController.handle(.sessionFinished)
        case .escape: _ = shortcutController.handle(.escapeDown(isAutoRepeat: false))
        }
    }

    func resetActiveSessionState(reason: SessionEndReason = .completed) {
        teardownSession(reason: reason, clearSnapshot: true, shortcutDisposition: .finish)
    }

    func abortToIdle() {
        teardownSession(reason: .cancelled, clearSnapshot: true, shortcutDisposition: .escape)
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
