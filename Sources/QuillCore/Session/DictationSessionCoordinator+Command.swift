import Foundation

extension DictationSessionCoordinator {
    public var isCommandModeActive: Bool {
        activeCommandContext != nil
    }

    public func setPendingCommandProbe(_ probe: CommandSelectionProbe?) {
        pendingCommandProbe = probe
    }

    func promotePendingCommandProbeIfPresent() {
        guard let probe = pendingCommandProbe else { return }
        pendingCommandProbe = nil
        guard let text = probe.selectedText, !text.isEmpty else { return }
        activeCommandContext = CommandTargetContext(
            selectedText: text,
            isDirectAXWritable: probe.isDirectAXWritable,
            allowsVerifiedPasteReplace: probe.isEditablePasteCandidate,
            isExplicitCommand: probe.isExplicitCommand,
            capturedSnapshot: probe.capturedSnapshot
        )
        capturedSnapshot = probe.capturedSnapshot
    }

    func applyCommandPresentationIfNeeded() {
        guard let ctx = activeCommandContext else { return }
        islandVM.isCommandMode = true
        islandVM.selectedTextCount = ctx.selectedText.count
    }

    func finishCommandSession(
        rtText: String?,
        batchText: String?,
        batchMs: Int?,
        startedAt: Date,
        token: UInt64
    ) async -> InsertionOutcome {
        guard let ctx = activeCommandContext else {
            return .deniedNoWrite(.cancelled)
        }
        let snap = snapshot(forToken: token)
        let config = snap?.config ?? configProvider()
        let rtClean = rtText.map(TextNormalizer.cleanRealtimeOutput) ?? ""
        let batchClean = batchText.map(TextNormalizer.cleanRealtimeOutput) ?? ""
        guard !rtClean.isEmpty || !batchClean.isEmpty else {
            if let alert = arbitrateSessionWarning(forToken: token, allowMinorFailures: true),
               let msg = alert.islandMessage {
                let res = cancelCommandFeedback(msg, tone: alert.tone)
                onSpeechAlert?(alert)
                return res
            }
            return cancelCommandFeedback("未检测到清晰指令", tone: .info)
        }
        guard config.llmEnabled, let postProcessor else {
            return cancelCommandFeedback("指令模式需要启用本机精校", tone: .warning)
        }
        let input = CommandCleanupInput(
            instructionRT: rtClean.isEmpty ? nil : rtClean,
            instructionBatch: batchClean.isEmpty ? nil : batchClean,
            selectedText: ctx.selectedText,
            vocabulary: snap?.effectiveVocabulary ?? (vocabularyProvider?() ?? []),
            mappings: snap?.vocabularyMappings ?? (vocabularyMappingsProvider?() ?? []),
            isExplicitCommand: ctx.isExplicitCommand
        )
        let res = await postProcessor.executeCommand(input, config: config)
        guard token == realtimeSessionToken, !Task.isCancelled else {
            return .deniedNoWrite(.cancelled)
        }
        let label = ctx.isExplicitCommand ? "选区指令" : "选区感知"
        recordCommandMetrics(startedAt: startedAt, batchMs: batchMs, llmMs: res.latencyMs, label: label)
        guard res.outcome == .cleaned, !res.text.isEmpty else {
            let msg = res.failureReason.map { "指令执行失败（\($0)）· 已保留原选区" } ?? "指令执行失败 · 已保留原选区"
            return cancelCommandFeedback(msg, tone: .error)
        }
        let providerID = snap?.providerID ?? config.speechProvider
        let trace = SessionHistoryTrace(
            engineMode: activeEngineMode ?? config.engineMode,
            realtimeProvider: rtClean.isEmpty ? nil : providerID,
            batchProvider: batchClean.isEmpty ? nil : providerID,
            kind: .command,
            strategyLabel: label,
            realtimeText: rtClean.isEmpty ? nil : rtClean,
            batchText: batchClean.isEmpty ? nil : batchClean,
            selectedSourceText: ctx.selectedText,
            llmTrace: DualEnginePostProcessor.makeLLMTrace(from: res, fallbackModel: config.llmModel)
        )
        return await deliverCommandResult(res.text, context: ctx, token: token, trace: trace)
    }

    private func cancelCommandFeedback(_ message: String, tone: FeedbackTone) -> InsertionOutcome {
        resetActiveSessionState(reason: .cancelled)
        _ = islandVM.showFeedback(message: message, tone: tone, geometry: geometryProvider())
        return .deniedNoWrite(.cancelled)
    }

    private func recordCommandMetrics(startedAt: Date, batchMs: Int?, llmMs: Int?, label: String) {
        let finishMs = max(0, Int(Date().timeIntervalSince(startedAt) * 1_000.0))
        recordLatencyMetrics(RealtimeLatencyMetrics(
            connectMs: pendingRealtimeMetrics?.connectMs ?? 0,
            firstTextMs: pendingRealtimeMetrics?.firstTextMs,
            finishMs: finishMs,
            reusedConnection: pendingRealtimeMetrics?.reusedConnection ?? false,
            batchMs: batchMs,
            llmMs: llmMs,
            strategyLabel: label
        ))
    }

    private func deliverCommandResult(
        _ resultText: String,
        context: CommandTargetContext,
        token: UInt64,
        trace: SessionHistoryTrace
    ) async -> InsertionOutcome {
        let mode: InsertionMode
        if context.allowsVerifiedPasteReplace {
            mode = .commandVerifiedSelectionPaste(expectedSelectedText: context.selectedText)
        } else if context.isDirectAXWritable {
            mode = .command(expectedSelectedText: context.selectedText)
        } else {
            let audioData = takeSessionAudio(forToken: token)
            resetActiveSessionState()
            lastTranscript = resultText
            recordSessionHistory(
                finalText: resultText,
                outcome: .heldClipboardCommandPreview,
                trace: trace,
                audioData: audioData
            )
            _ = islandVM.showFeedback(
                message: "只读选区已生成 · 点击复制",
                tone: .info,
                geometry: geometryProvider(),
                copyableText: resultText,
                persistent: true
            )
            return .heldClipboardCommandPreview
        }
        guard claimToken(&claimedInsertTokens, token) else {
            return .deniedNoWrite(.cancelled)
        }
        let myInsertID = activeInsertID
        let captured = context.capturedSnapshot.withGeneration(currentGeneration)
        let outcome = await performInsertion(
            text: resultText,
            capturedOverride: captured,
            ownerInsertID: myInsertID,
            mode: mode
        )
        guard token == realtimeSessionToken, myInsertID == activeInsertID, !Task.isCancelled else {
            return .deniedNoWrite(.cancelled)
        }
        let audioData = takeSessionAudio(forToken: token)
        let alert = arbitrateSessionWarning(forToken: token, allowMinorFailures: false)
        resetActiveSessionState()
        recordSessionHistory(finalText: resultText, outcome: outcome, trace: trace, audioData: audioData)
        presentInsertionFeedback(outcome: outcome, text: resultText, partialWarning: false, nonBlockingAlert: alert)
        return outcome
    }
}
