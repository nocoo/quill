import Foundation

public protocol RealtimeDictationClient: Sendable {
    func start() async throws
    func waitUntilReady() async throws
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
    public internal(set) var lastTranscript: String?
    public internal(set) var lastInsertedText: String?
    public private(set) var lastOutcome: InsertionOutcome?
    public internal(set) var activeEngineMode: EngineMode?
    public static let maxRecentLatencySamples = 20
    public internal(set) var lastLatencyMetrics: RealtimeLatencyMetrics?
    public internal(set) var recentLatencyMetrics: [RealtimeLatencyMetrics] = []
    public var currentRealtimeSessionToken: UInt64 { realtimeSessionToken }
    var pendingRealtimeMetrics: RealtimeLatencyMetrics?
    var activeMetricsSession: (token: UInt64, mode: EngineMode)?
    public var onPhaseChanged: (@MainActor () -> Void)?
    public var onReadyToSpeak: (@MainActor () -> Void)?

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
    let vocabularySnapshotProvider: (@Sendable () -> HotwordVocabulary)?
    let triggerCommandExecutor: (any TriggerCommandExecuting)?
    public var onDictationCommitted: (@MainActor (String) -> Void)?
    public var onVocabularyDecisionApplied: (@MainActor (PostEditDecisionOutcome) -> Void)?
    public var onHotwordsExtracted: (@MainActor ([String]) -> Void)?
    public var onHotwordsRetired: (@MainActor ([VocabularyRetirementSuggestion]) -> Void)?
    public var onVocabularyCorrectionLearned: (@MainActor (VocabularyMapping) -> Void)?
    public var onHotwordStatus: (@MainActor (String) -> Void)?
    public var onHistoryRecorded: (@MainActor (DictationHistoryEntry) -> Void)?
    public var onHistoryRecordedWithAudio: (@MainActor (DictationHistoryEntry, Data?) -> Void)?
    public var onHistoryDecisionUpdated: (@MainActor (UUID, [String], [String], String) -> Void)?
    public var onTriggerCompleted: (@MainActor () -> Void)?
    public var onAutoStopTriggered: (@MainActor () -> Void)?
    public var postInsertHooks: PostInsertObservationHooks?
    var endpointDetector = SpeechEndpointDetector()
    public private(set) var activeTurnConfig: QuillConfig?
    private let realtimeClientFactory: (
        @Sendable (MaiRealtimeConfig, @escaping @Sendable (RealtimeTranscriptPreview) -> Void)
        -> any RealtimeDictationClient
    )?
    private let pasteSettleDelay: @Sendable () async -> Void
    private let restoreScheduler: @Sendable (@escaping @Sendable () -> Void) -> Void

    var capturedSnapshot: TargetIdentitySnapshot?
    var pendingCommandProbe: CommandSelectionProbe?
    var activeCommandContext: CommandTargetContext?
    var activeRealtimeClient: (any RealtimeDictationClient)?
    var rtOutboundContinuation: AsyncStream<RTOutboundEvent>.Continuation?
    var rtOutboundTask: Task<Void, Never>?
    var realtimeStartError: String?
    var realtimeSessionToken: UInt64 = 0
    var readyNotifiedToken: UInt64 = 0
    var activeSessionAPIKey: String = ""
    var endedReasons: [UInt64: SessionEndReason] = [:]
    var pendingAudioByToken: [UInt64: Data] = [:]
    var fastClaimedTokens: Set<UInt64> = []
    var shadowOwnerTokens: Set<UInt64> = []
    var claimedInsertTokens: Set<UInt64> = []
    var pendingSkipWaitCommit: PendingSkipWaitCommit?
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
        vocabularySnapshotProvider: (@Sendable () -> HotwordVocabulary)? = nil,
        triggerCommandExecutor: (any TriggerCommandExecuting)? = nil,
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
        self.vocabularySnapshotProvider = vocabularySnapshotProvider
        self.triggerCommandExecutor = triggerCommandExecutor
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

    public func updateSpectrum(_ frame: AudioSpectrumFrame, at timestamp: TimeInterval? = nil) {
        if case .listeningCompact = islandVM.phase {
            islandVM.spectrum = frame
        } else if case .listeningExpanded = islandVM.phase {
            islandVM.spectrum = frame
        } else {
            return
        }
        guard let timestamp else { return }
        let isStreaming = isRealtimeSessionActive && !islandVM.isBatchFallback
        let threshold = configProvider().autoStopSilenceSeconds
        if endpointDetector.ingest(
            frame: frame,
            at: timestamp,
            isStreamingMode: isStreaming,
            thresholdSeconds: threshold
        ), shortcutController.state == .latchedListening {
            onAutoStopTriggered?()
        }
    }

    public func checkEndpointSilence(at timestamp: TimeInterval) {
        guard shortcutController.state == .latchedListening,
              islandVM.phase == .listeningCompact || islandVM.phase == .listeningExpanded else { return }
        let isStreaming = isRealtimeSessionActive && !islandVM.isBatchFallback
        let threshold = configProvider().autoStopSilenceSeconds
        if endpointDetector.checkTimeout(
            at: timestamp,
            isStreamingMode: isStreaming,
            thresholdSeconds: threshold
        ) {
            onAutoStopTriggered?()
        }
    }

    @discardableResult
    public func restoreOwnedPasteboardOnTerminate() -> Bool {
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
        let entryToken = realtimeSessionToken
        stashSessionAudio(wavData, forToken: entryToken)
        defer { pendingAudioByToken.removeValue(forKey: entryToken) }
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
        let hasPreview = activeCommandContext == nil
            && !TextNormalizer.cleanRealtimeOutput(islandVM.preview.combined).isEmpty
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
            postInsertHooks?.flush()
        }
        applyShortcutAction(action, config: cfg)
        return action
    }

    private func shouldIgnoreSkipWait(event: ShortcutEvent, hasPreview: Bool) -> Bool {
        guard case .refining(let isCommand) = shortcutController.state,
              Self.isSkipWaitEvent(event) else { return false }
        if activeCommandContext != nil || isCommand { return true }
        return hasPreview && claimedInsertTokens.contains(realtimeSessionToken)
    }

    private func applyShortcutAction(_ action: ShortcutAction, config cfg: QuillConfig) {
        switch action {
        case .startLocalBufferOnly:
            capturedSnapshot = snapshotProvider()
            activeTurnConfig = cfg
            let mode = cfg.engineMode
            _ = islandVM.beginPresentation(phase: .listeningCompact, geometry: geometryProvider())
            islandVM.isLocalOnly = mode == .batchOnly
            islandVM.isConnecting = mode == .rtOnly || mode == .hybrid
        case .startNetworkSession, .promoteToLockedDictationAndConnect:
            if activeTurnConfig == nil { activeTurnConfig = cfg }
            beginConfiguredSession(isLatched: false)
        case .latchToHandsFree:
            if activeRealtimeClient == nil && activeEngineMode != .batchOnly {
                if activeTurnConfig == nil { activeTurnConfig = cfg }
                beginConfiguredSession(isLatched: true)
            } else {
                islandVM.isLatched = true
            }
        case .commitStreamingNow:
            pendingSkipWaitCommit = captureSkipWaitCommitSynchronously()
        case .rejectCommandBeforeNetwork:
            let rejectMsg = pendingCommandProbe?.rejectionMessage
                ?? "当前无可读选区 · 请先选中文字再使用指令快捷键"
            teardownSession(reason: .cancelled, clearSnapshot: true, shortcutDisposition: .none)
            _ = islandVM.showFeedback(message: rejectMsg, tone: .info, geometry: geometryProvider())
        case .abortAsComboKey, .discardAccidentalTap, .cancelImmediately:
            teardownSession(reason: .cancelled, clearSnapshot: true, shortcutDisposition: .none)
            _ = islandVM.beginCollapse()
        default:
            break
        }
    }

    private func beginConfiguredSession(isLatched: Bool) {
        promotePendingCommandProbeIfPresent()
        let config = activeTurnConfig ?? configProvider()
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
                self.notifyReadyToSpeakIfListening(token: token)
                self.islandVM.preview = prev
                self.endpointDetector.recordStreamingText(prev.combined, at: ProcessInfo.processInfo.systemUptime)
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
        applyCommandPresentationIfNeeded()
        islandVM.isLatched = isLatched
        islandVM.isConnecting = true
        onPhaseChanged?()
        launchRealtimeClient(client, token: token)
    }

    public func takePendingSkipWaitCommit() -> PendingSkipWaitCommit? {
        let pending = pendingSkipWaitCommit
        pendingSkipWaitCommit = nil
        return pending
    }

    public func beginPendingInsertion() {
        activeInsertionCount += 1
    }

    public func endPendingInsertion() {
        activeInsertionCount = max(0, activeInsertionCount - 1)
    }

    func performInsertion(
        text: String,
        capturedOverride: TargetIdentitySnapshot? = nil,
        ownerInsertID: UInt64? = nil,
        mode: InsertionMode = .dictation
    ) async -> InsertionOutcome {
        let resolvedInsertID = ownerInsertID ?? activeInsertID
        let captured = (capturedOverride ?? capturedSnapshot ?? snapshotProvider())
            .withGeneration(capturedOverride?.capturedGeneration ?? shortcutController.sessionGeneration)
        activeInsertionCount += 1
        defer { activeInsertionCount = max(0, activeInsertionCount - 1) }
        let outcome = await insertionEngine.insertAsync(
            text: text,
            captured: captured,
            mode: mode,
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
        endpointDetector.reset()
        if clearSnapshot {
            capturedSnapshot = nil
            activeTurnConfig = nil
            pendingCommandProbe = nil
            activeCommandContext = nil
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
