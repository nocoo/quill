import Foundation

public extension DictationSessionCoordinator {
    struct PendingSkipWaitCommit: Sendable {
        public let token: UInt64
        public let providerID: SpeechProviderID
        public let text: String
        public let captured: TargetIdentitySnapshot
        public let rtMetrics: RealtimeLatencyMetrics?
        public let ownsFast: Bool
        public let insertID: UInt64
        public let audioData: Data?
    }
}

struct SessionHistoryTrace: Sendable {
    let engineMode: EngineMode
    let realtimeProvider: SpeechProviderID?
    let batchProvider: SpeechProviderID?
    let kind: HistoryEntryKind
    let strategyLabel: String
    let realtimeText: String?
    let batchText: String?
    let selectedSourceText: String?
    let llmTrace: HistoryLLMTrace?
    let decisionMergeText: String?
    let willRunHotwordDecision: Bool
    let willObservePostEdit: Bool

    init(
        engineMode: EngineMode,
        realtimeProvider: SpeechProviderID? = nil,
        batchProvider: SpeechProviderID? = nil,
        kind: HistoryEntryKind = .dictation,
        strategyLabel: String,
        realtimeText: String? = nil,
        batchText: String? = nil,
        selectedSourceText: String? = nil,
        llmTrace: HistoryLLMTrace? = nil,
        decisionMergeText: String? = nil,
        willRunHotwordDecision: Bool = false,
        willObservePostEdit: Bool = false
    ) {
        self.engineMode = engineMode
        self.realtimeProvider = realtimeProvider
        self.batchProvider = batchProvider
        self.kind = kind
        self.strategyLabel = strategyLabel
        self.realtimeText = realtimeText
        self.batchText = batchText
        self.selectedSourceText = selectedSourceText
        self.llmTrace = llmTrace
        self.decisionMergeText = decisionMergeText
        self.willRunHotwordDecision = willRunHotwordDecision
        self.willObservePostEdit = willObservePostEdit
    }

    func withObservePostEdit(_ observing: Bool) -> SessionHistoryTrace {
        SessionHistoryTrace(
            engineMode: engineMode,
            realtimeProvider: realtimeProvider,
            batchProvider: batchProvider,
            kind: kind,
            strategyLabel: strategyLabel,
            realtimeText: realtimeText,
            batchText: batchText,
            selectedSourceText: selectedSourceText,
            llmTrace: llmTrace,
            decisionMergeText: decisionMergeText,
            willRunHotwordDecision: willRunHotwordDecision,
            willObservePostEdit: observing
        )
    }
}

extension DictationSessionCoordinator {
    public func recordLatencyMetrics(_ metrics: RealtimeLatencyMetrics) {
        lastLatencyMetrics = metrics
        recentLatencyMetrics.append(metrics)
        if recentLatencyMetrics.count > Self.maxRecentLatencySamples {
            recentLatencyMetrics.removeFirst(recentLatencyMetrics.count - Self.maxRecentLatencySamples)
        }
    }

    public func recordRealtimeMetrics(_ metrics: RealtimeLatencyMetrics, forToken token: UInt64) {
        guard let info = activeMetricsSession, info.token == token else { return }
        if info.mode == .hybrid {
            pendingRealtimeMetrics = metrics
            return
        }
        activeMetricsSession = nil
        recordLatencyMetrics(metrics)
    }

    func stashSessionAudio(_ wavData: Data?, forToken token: UInt64) {
        guard let wavData, wavData.count > DictationHistoryEntry.wavHeaderBytes else { return }
        pendingAudioByToken[token] = wavData
        if pendingAudioByToken.count > 4 {
            let oldest = pendingAudioByToken.keys.sorted().dropLast(4)
            for key in oldest { pendingAudioByToken.removeValue(forKey: key) }
        }
    }

    func takeSessionAudio(forToken token: UInt64) -> Data? {
        pendingAudioByToken.removeValue(forKey: token)
    }

    @discardableResult
    func recordSessionHistory(
        finalText: String,
        outcome: InsertionOutcome,
        trace: SessionHistoryTrace,
        audioData: Data? = nil
    ) -> UUID? {
        if case .deniedNoWrite(.securityBlocked) = outcome {
            return nil
        }
        if !finalText.isEmpty {
            onDictationCommitted?(finalText)
        }
        let config = configProvider()
        guard config.historyLimit > 0 else { return nil }
        let statusInfo = Self.insertionHistoryStatus(for: outcome)
        let decisionTrace = makeInitialDecisionTrace(trace: trace, llmEnabled: config.llmEnabled)
        let entryID = UUID()
        let createdAt = Date()
        let hasAudio = audioData.map { $0.count > DictationHistoryEntry.wavHeaderBytes } ?? false
        let entry = DictationHistoryEntry(
            id: entryID,
            createdAt: createdAt,
            engineMode: trace.engineMode,
            realtimeProvider: trace.realtimeProvider,
            batchProvider: trace.batchProvider,
            kind: trace.kind,
            strategyLabel: trace.strategyLabel,
            finalText: finalText,
            realtimeText: trace.realtimeText,
            batchText: trace.batchText,
            selectedSourceText: trace.selectedSourceText,
            llmTrace: trace.llmTrace,
            decisionTrace: decisionTrace,
            insertionStatus: statusInfo.label,
            insertionSucceeded: statusInfo.succeeded,
            latencySummary: lastLatencyMetrics?.summaryText,
            audioFileName: hasAudio ? DictationHistoryEntry.makeAudioFileName(createdAt: createdAt, id: entryID) : nil,
            audioDurationSeconds: audioData.flatMap(DictationHistoryEntry.wavDurationSeconds(for:))
        )
        emitHistoryRecorded(entry, audioData: hasAudio ? audioData : nil)
        return entry.id
    }

    func recordFailedSessionAudioHistory(
        message: String,
        engineMode: EngineMode,
        providerID: SpeechProviderID? = nil,
        audioData: Data?
    ) {
        let config = configProvider()
        guard config.historyLimit > 0,
              let audioData, audioData.count > DictationHistoryEntry.wavHeaderBytes else {
            return
        }
        let entryID = UUID()
        let createdAt = Date()
        let entry = DictationHistoryEntry(
            id: entryID,
            createdAt: createdAt,
            engineMode: engineMode,
            realtimeProvider: engineMode != .batchOnly ? providerID : nil,
            batchProvider: engineMode != .rtOnly ? providerID : nil,
            kind: .dictation,
            strategyLabel: "云端识别失败",
            finalText: "",
            llmTrace: HistoryLLMTrace(model: nil, outcome: CleanupOutcome.skipped.rawValue, cleanedText: nil),
            decisionTrace: HistoryDecisionTrace(statusSummary: "未触发"),
            insertionStatus: "转写失败 · \(message)",
            insertionSucceeded: false,
            latencySummary: lastLatencyMetrics?.summaryText,
            audioFileName: DictationHistoryEntry.makeAudioFileName(createdAt: createdAt, id: entryID),
            audioDurationSeconds: DictationHistoryEntry.wavDurationSeconds(for: audioData)
        )
        emitHistoryRecorded(entry, audioData: audioData)
    }

    func recordTriggerHistory(
        phrase: String,
        payload: String,
        trace: SessionHistoryTrace,
        succeeded: Bool,
        detail: String,
        audioData: Data? = nil
    ) {
        let config = configProvider()
        guard config.historyLimit > 0 else { return }
        let statusLabel = succeeded
            ? "已发送至「\(phrase)」"
            : "触发失败 · \(detail.isEmpty ? "执行异常" : detail)"
        let entryID = UUID()
        let createdAt = Date()
        let hasAudio = audioData.map { $0.count > DictationHistoryEntry.wavHeaderBytes } ?? false
        let entry = DictationHistoryEntry(
            id: entryID,
            createdAt: createdAt,
            engineMode: trace.engineMode,
            realtimeProvider: trace.realtimeProvider,
            batchProvider: trace.batchProvider,
            kind: .trigger,
            strategyLabel: "触发词「\(phrase)」",
            finalText: payload,
            realtimeText: trace.realtimeText,
            batchText: trace.batchText,
            llmTrace: trace.llmTrace,
            decisionTrace: makeInitialDecisionTrace(
                trace: trace,
                llmEnabled: config.llmEnabled,
                allowHotwordDecision: false
            ),
            insertionStatus: statusLabel,
            insertionSucceeded: succeeded,
            latencySummary: lastLatencyMetrics?.summaryText,
            audioFileName: hasAudio ? DictationHistoryEntry.makeAudioFileName(createdAt: createdAt, id: entryID) : nil,
            audioDurationSeconds: audioData.flatMap(DictationHistoryEntry.wavDurationSeconds(for:))
        )
        emitHistoryRecorded(entry, audioData: hasAudio ? audioData : nil)
    }

    private func emitHistoryRecorded(_ entry: DictationHistoryEntry, audioData: Data?) {
        onHistoryRecordedWithAudio?(entry, audioData)
        onHistoryRecorded?(entry)
    }

    private func makeInitialDecisionTrace(
        trace: SessionHistoryTrace,
        llmEnabled: Bool,
        allowHotwordDecision: Bool = true
    ) -> HistoryDecisionTrace {
        let hasDecisionSink = onVocabularyDecisionApplied != nil || onHotwordsExtracted != nil
            || onHotwordsRetired != nil || onVocabularyCorrectionLearned != nil || onHistoryDecisionUpdated != nil
        let canRunHotwordDecision = allowHotwordDecision
            && trace.willRunHotwordDecision
            && llmEnabled
            && postProcessor != nil
            && hasDecisionSink
        let status: String
        if canRunHotwordDecision {
            status = (trace.willObservePostEdit && postInsertHooks != nil) ? "观察编辑中…" : "Decision 筛选中…"
        } else if trace.decisionMergeText != nil {
            status = "已完成双擎选句"
        } else if !llmEnabled {
            status = "未启用"
        } else {
            status = "未触发"
        }
        return HistoryDecisionTrace(
            mergeResultText: trace.decisionMergeText,
            hotwordCandidates: [],
            keptHotwords: [],
            statusSummary: status
        )
    }

    static func insertionHistoryStatus(for outcome: InsertionOutcome) -> (label: String, succeeded: Bool) {
        switch outcome {
        case .insertedAX, .pastedHID:
            return ("已插入", true)
        case .deniedNoWrite(let reason):
            return (denialHistoryLabel(for: reason), false)
        case .abortedModifiersHeld:
            return ("修饰键未松开 · 未插入", false)
        case .heldOnClipboardUnverified:
            return ("输入框未确认写入", false)
        case .heldClipboardCommandPreview:
            return ("只读选区 · 待复制", false)
        case .heldHistoryOversizedClipboard:
            return ("剪贴板过大 · 未插入", false)
        case .abortedClipboardOverwritten:
            return ("剪贴板已变更 · 未插入", false)
        }
    }

    private static func denialHistoryLabel(for reason: WriteDenialReason) -> String {
        switch reason {
        case .securityBlocked:
            return "安全输入已锁定"
        case .targetFocusChanged, .targetSnapshotDrifted:
            return "焦点已切换 · 未插入"
        case .unknownTarget:
            return "未检测到输入框 · 未插入"
        case .permissionMissing:
            return "缺少辅助功能权限 · 未插入"
        case .commandReplacementUnprovable:
            return "未能验证原选区 · 未插入"
        case .cancelled:
            return "已取消"
        }
    }

    func captureSkipWaitCommitSynchronously() -> PendingSkipWaitCommit? {
        guard activeCommandContext == nil else { return nil }
        let text = TextNormalizer.cleanRealtimeOutput(islandVM.preview.combined)
        let token = realtimeSessionToken
        guard !text.isEmpty else {
            resetActiveSessionState(reason: .cancelled)
            _ = islandVM.showFeedback(message: "已跳过等待 · 暂无实时文本", tone: .info, geometry: geometryProvider())
            return nil
        }
        guard claimToken(&claimedInsertTokens, token) else {
            return nil
        }
        let captured = (capturedSnapshot ?? snapshotProvider()).withGeneration(currentGeneration)
        let rtMetrics = pendingRealtimeMetrics
        let ownsFast = claimToken(&fastClaimedTokens, token)
        let audioData = takeSessionAudio(forToken: token)
        let providerID = snapshot(forToken: token)?.providerID ?? configProvider().speechProvider
        teardownSession(reason: .committedPreview, clearSnapshot: true, shortcutDisposition: .finish)
        return PendingSkipWaitCommit(
            token: token,
            providerID: providerID,
            text: text,
            captured: captured,
            rtMetrics: rtMetrics,
            ownsFast: ownsFast,
            insertID: activeInsertID,
            audioData: audioData
        )
    }

    public func executeSkipWaitCommit(_ pending: PendingSkipWaitCommit) async -> InsertionOutcome {
        guard pending.insertID == activeInsertID else { return .deniedNoWrite(.cancelled) }
        let outcome = await performInsertion(
            text: pending.text,
            capturedOverride: pending.captured,
            ownerInsertID: pending.insertID
        )
        let cfg = snapshot(forToken: pending.token)?.config ?? configProvider()
        var historyEntryID: UUID?
        let inserted = outcome == .insertedAX || outcome == .pastedHID
        let observation = inserted
            ? PostInsertObservationRequest(insertedText: pending.text, snapshot: pending.captured)
            : nil
        if pending.insertID == activeInsertID {
            let alert = arbitrateSessionWarning(forToken: pending.token, allowMinorFailures: false)
            historyEntryID = recordSkipWaitHistoryAndFeedback(
                pending: pending,
                outcome: outcome,
                observing: observation != nil,
                cfg: cfg,
                nonBlockingAlert: alert
            )
        }
        if pending.ownsFast && cfg.llmEnabled {
            let seeded = historyEntryID != nil && observation != nil
                && (onHistoryRecorded != nil || onHistoryRecordedWithAudio != nil)
            scheduleHotwordExtraction(
                from: pending.text,
                token: pending.token,
                options: HotwordScheduleOptions(
                    needsFastPass: true,
                    historyEntryID: historyEntryID,
                    observation: observation,
                    rtText: pending.text,
                    audioData: pending.audioData,
                    historyStatusSeeded: seeded
                )
            )
        }
        return outcome
    }

    private func recordSkipWaitHistoryAndFeedback(
        pending: PendingSkipWaitCommit,
        outcome: InsertionOutcome,
        observing: Bool,
        cfg: QuillConfig,
        nonBlockingAlert: UserFacingSpeechAlert?
    ) -> UUID? {
        recordLatencyMetrics(RealtimeLatencyMetrics(
            connectMs: pending.rtMetrics?.connectMs ?? 0,
            firstTextMs: pending.rtMetrics?.firstTextMs,
            finishMs: 0,
            reusedConnection: pending.rtMetrics?.reusedConnection ?? false,
            strategyLabel: "RT即刻上屏"
        ))
        let trace = SessionHistoryTrace(
            engineMode: cfg.engineMode,
            realtimeProvider: pending.providerID,
            kind: .skipWait,
            strategyLabel: "RT即刻上屏",
            realtimeText: pending.text,
            llmTrace: HistoryLLMTrace(model: nil, outcome: CleanupOutcome.skipped.rawValue, cleanedText: nil),
            willRunHotwordDecision: pending.ownsFast && cfg.llmEnabled,
            willObservePostEdit: observing
        )
        let entryID = recordSessionHistory(
            finalText: pending.text,
            outcome: outcome,
            trace: trace,
            audioData: pending.audioData
        )
        presentInsertionFeedback(
            outcome: outcome,
            text: pending.text,
            partialWarning: false,
            nonBlockingAlert: nonBlockingAlert
        )
        return entryID
    }

    public func commitStreamingPreviewNow() async -> InsertionOutcome {
        if let pending = takePendingSkipWaitCommit() {
            return await executeSkipWaitCommit(pending)
        }
        guard let captured = captureSkipWaitCommitSynchronously() else {
            return .deniedNoWrite(.cancelled)
        }
        return await executeSkipWaitCommit(captured)
    }
}
