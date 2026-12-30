import Foundation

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
    public var onSpeechAlert: (@MainActor (UserFacingSpeechAlert) -> Void)?

    private var shortcutController = ShortcutSessionController()
    private let insertionEngine: TextInsertionEngine
    let configProvider: @Sendable () -> QuillConfig
    let snapshotProvider: @Sendable () -> TargetIdentitySnapshot
    private let insertionBackend: any TextInsertionBackend
    let geometryProvider: @Sendable () -> IslandVisualGeometry?
    let engineRegistry: SpeechEngineRegistry
    let credentialSources: (any SpeechCredentialSourceAccess)?
    let realtimeTransport: (any RealtimeWebSocketTransport)?
    let batchTransport: (any BatchHTTPTransport)?
    let warmPool: SpeechWarmConnectionPool?
    let diagnostics: (any SpeechDiagnosticsSink)?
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
    var pendingTurnConfig: QuillConfig?
    var activeSessionSnapshot: SpeechSessionSnapshot?
    var snapshotsByToken: [UInt64: SpeechSessionSnapshot] = [:]
    public var activeTurnConfig: QuillConfig? { activeSessionSnapshot?.config ?? pendingTurnConfig }
    private let pasteSettleDelay: @Sendable () async -> Void
    private let restoreScheduler: @Sendable (@escaping @Sendable () -> Void) -> Void

    var capturedSnapshot: TargetIdentitySnapshot?
    var pendingCommandProbe: CommandSelectionProbe?
    var activeCommandContext: CommandTargetContext?
    var activeRealtimeClient: (any RealtimeDictationClient)?
    var rtOutboundPump: SpeechOutboundPump?
    var realtimeSessionToken: UInt64 = 0
    var readyNotifiedToken: UInt64 = 0
    var sessionFailuresByToken: [UInt64: [SpeechFailure]] = [:]
    var emittedWarningTokens: Set<UInt64> = []
    var endedReasons: [UInt64: SessionEndReason] = [:]
    var pendingAudioByToken: [UInt64: Data] = [:]
    var fastClaimedTokens: Set<UInt64> = []
    var shadowOwnerTokens: Set<UInt64> = []
    var claimedInsertTokens: Set<UInt64> = []
    var pendingSkipWaitCommit: PendingSkipWaitCommit?
    var activeInsertID: UInt64 = 0
    public private(set) var activeInsertionCount = 0

    public init(
        islandVM: IslandViewModel = IslandViewModel(),
        insertionEngine: TextInsertionEngine = TextInsertionEngine(),
        insertionBackend: any TextInsertionBackend,
        configProvider: @escaping @Sendable () -> QuillConfig,
        snapshotProvider: @escaping @Sendable () -> TargetIdentitySnapshot,
        geometryProvider: @escaping @Sendable () -> IslandVisualGeometry?,
        engineRegistry: SpeechEngineRegistry = SpeechEngineRegistry.makeValidated([]),
        credentialSources: (any SpeechCredentialSourceAccess)? = nil,
        realtimeTransport: (any RealtimeWebSocketTransport)? = nil,
        batchTransport: (any BatchHTTPTransport)? = nil,
        warmPool: SpeechWarmConnectionPool? = nil,
        diagnostics: (any SpeechDiagnosticsSink)? = nil,
        postProcessor: (any TranscriptPostProcessor)? = nil,
        vocabularyProvider: (@Sendable () -> [String])? = nil,
        vocabularyMappingsProvider: (@Sendable () -> [VocabularyMapping])? = nil,
        vocabularySnapshotProvider: (@Sendable () -> HotwordVocabulary)? = nil,
        triggerCommandExecutor: (any TriggerCommandExecuting)? = nil,
        pasteSettleDelay: @escaping @Sendable () async -> Void = {},
        restoreScheduler: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void = { $0() }
    ) {
        self.islandVM = islandVM
        self.insertionEngine = insertionEngine
        self.configProvider = configProvider
        self.snapshotProvider = snapshotProvider
        self.insertionBackend = insertionBackend
        self.geometryProvider = geometryProvider
        self.engineRegistry = engineRegistry
        self.credentialSources = credentialSources
        self.realtimeTransport = realtimeTransport
        self.batchTransport = batchTransport
        self.warmPool = warmPool
        self.diagnostics = diagnostics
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
    public var hasCommitablePreview: Bool {
        activeCommandContext == nil
            && !TextNormalizer.cleanRealtimeOutput(islandVM.preview.combined).isEmpty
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
        let threshold = (activeTurnConfig ?? configProvider()).autoStopSilenceSeconds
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
        let threshold = (activeTurnConfig ?? configProvider()).autoStopSilenceSeconds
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
        rtOutboundPump?.enqueuePCM(data)
    }

    public func commitRealtimeSegment() {
        rtOutboundPump?.enqueueCommitSegment()
    }
}

extension DictationSessionCoordinator {
    func flushOutboundQueueAndStop() async {
        let pump = rtOutboundPump
        rtOutboundPump = nil
        await pump?.flushAndStop()
    }

    func startOutboundQueue(for client: any RealtimeDictationClient) {
        rtOutboundPump?.cancel()
        rtOutboundPump = SpeechOutboundPump(client: client)
    }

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
        let hasPreview = hasCommitablePreview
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
            pendingTurnConfig = cfg
            let mode = cfg.engineMode
            _ = islandVM.beginPresentation(phase: .listeningCompact, geometry: geometryProvider())
            islandVM.isLocalOnly = mode == .batchOnly
            islandVM.isConnecting = mode == .rtOnly || mode == .hybrid
        case .startNetworkSession, .promoteToLockedDictationAndConnect:
            if pendingTurnConfig == nil { pendingTurnConfig = cfg }
            beginConfiguredSession(isLatched: false)
        case .latchToHandsFree:
            if activeRealtimeClient == nil && activeEngineMode != .batchOnly {
                if pendingTurnConfig == nil { pendingTurnConfig = cfg }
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
        let config = pendingTurnConfig ?? configProvider()
        switch config.engineMode {
        case .rtOnly, .hybrid:
            beginRealtimeSession(config: config, mode: config.engineMode, isLatched: isLatched)
        case .batchOnly:
            beginBatchOnlySession(config: config, isLatched: isLatched)
        }
    }

    public func takePendingSkipWaitCommit() -> PendingSkipWaitCommit? {
        let pending = pendingSkipWaitCommit
        pendingSkipWaitCommit = nil
        return pending
    }

    public func beginPendingInsertion() { activeInsertionCount += 1 }
    public func endPendingInsertion() { activeInsertionCount = max(0, activeInsertionCount - 1) }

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
        pendingRealtimeMetrics = nil
        activeMetricsSession = nil
        endpointDetector.reset()
        if clearSnapshot {
            capturedSnapshot = nil
            pendingTurnConfig = nil
            activeSessionSnapshot = nil
            pendingCommandProbe = nil
            activeCommandContext = nil
        }
        let pump = rtOutboundPump
        rtOutboundPump = nil
        if reason != .completed {
            activeInsertID &+= 1
            pump?.cancel()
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
