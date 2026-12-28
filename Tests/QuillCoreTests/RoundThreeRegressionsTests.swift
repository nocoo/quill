import Foundation
@testable import QuillCore
import Testing

private final class FailingRestorePB: TextInsertionBackend, @unchecked Sendable {
    var pb = PasteboardSnapshot(byteCount: 3, text: "OLD", changeCount: 1)
    func currentGeneration() -> UInt64 { 1 }
    func liveSnapshot() -> TargetIdentitySnapshot {
        TargetIdentitySnapshot(
            capturedGeneration: 1,
            pid: 1,
            windowToken: "w",
            elementToken: "e",
            securityBlocked: false,
            accessibilityTrusted: true,
            postEventAccess: true,
            axObservation: .opaqueUnsupported
        )
    }
    func performAXReplace(text: String, originalUnits: [UInt16], range: CheckedRange) -> AXWriteOutcome {
        .notInserted
    }
    func waitForModifiersClear(timeoutMs: Int) -> Bool { true }
    func readPasteboard() -> PasteboardSnapshot { pb }
    func writeTransientPasteboard(
        text: String,
        sessionUUID: String,
        expectedOwnership: PasteboardOwnership?
    ) -> PasteboardWriteResult {
        pb = PasteboardSnapshot(byteCount: text.utf8.count, text: text, changeCount: 2, sessionUUID: sessionUUID)
        return .wrote(changeCount: 2)
    }
    @discardableResult
    func restorePasteboard(
        _ snapshot: PasteboardSnapshot,
        expectedOwnership: PasteboardOwnership?
    ) -> PasteboardRestoreResult { .failedBeforeClear }
    func beforePasteKeyDown() {}
    func postCommandDown() -> Bool { true }
    func postVKeyPress() -> Bool { true }
    func postCommandUp() {}
    func holdFallbackText(_ text: String, reason: String) {}
}

@Suite("RoundThreeRegressions")
struct RoundThreeRegressionsTests {
    private final class RetryRestoreBackend: TextInsertionBackend, @unchecked Sendable {
        var pb = PasteboardSnapshot(byteCount: 3, text: "OLD", changeCount: 1, sessionUUID: nil)
        var failNextRestoreAfterClear = false
        var failWriteBeforeClear = false
        var failRestoreBeforeClear = false
        var restoreCalls = 0
        func currentGeneration() -> UInt64 { 1 }
        func liveSnapshot() -> TargetIdentitySnapshot {
            TargetIdentitySnapshot(
                capturedGeneration: 1,
                pid: 1,
                windowToken: "w",
                elementToken: "e",
                securityBlocked: false,
                accessibilityTrusted: true,
                postEventAccess: true,
                axObservation: .opaqueUnsupported
            )
        }
        func performAXReplace(text: String, originalUnits: [UInt16], range: CheckedRange) -> AXWriteOutcome {
            .notInserted
        }
        func waitForModifiersClear(timeoutMs: Int) -> Bool { true }
        func readPasteboard() -> PasteboardSnapshot { pb }
        func writeTransientPasteboard(
            text: String,
            sessionUUID: String,
            expectedOwnership: PasteboardOwnership?
        ) -> PasteboardWriteResult {
            if failWriteBeforeClear { return .failedBeforeClear }
            if let expected = expectedOwnership,
               pb.changeCount != expected.changeCount || pb.sessionUUID != expected.sessionUUID {
                return .failedBeforeClear
            }
            pb = PasteboardSnapshot(byteCount: 0, text: nil, changeCount: pb.changeCount + 1)
            return .failedAfterClear(changeCount: pb.changeCount)
        }
        @discardableResult
        func restorePasteboard(
            _ snapshot: PasteboardSnapshot,
            expectedOwnership: PasteboardOwnership?
        ) -> PasteboardRestoreResult {
            restoreCalls += 1
            if let expected = expectedOwnership,
               pb.changeCount != expected.changeCount || pb.sessionUUID != expected.sessionUUID {
                return .skippedExternalChange
            }
            if failRestoreBeforeClear {
                failRestoreBeforeClear = false
                return .failedBeforeClear
            }
            if failNextRestoreAfterClear {
                failNextRestoreAfterClear = false
                pb = PasteboardSnapshot(byteCount: 0, text: nil, changeCount: pb.changeCount + 1)
                return .failedAfterClear(changeCount: pb.changeCount)
            }
            pb = snapshot
            return .restored
        }
        func beforePasteKeyDown() {}
        func postCommandDown() -> Bool { true }
        func postVKeyPress() -> Bool { true }
        func postCommandUp() {}
        func holdFallbackText(_ text: String, reason: String) {}
    }

    private struct InstantRT: RealtimeDictationClient {
        func start() async throws {}
        func appendPCM(_ data: Data) async {}
        func commitSegment() async {}
        func finish() async -> RealtimeTranscriptResult {
            .usable(text: "Hi", completeness: .complete)
        }
        func abort() async {}
    }

    private struct Creds: LarkyCredentialProviding {
        func resolve(preferredBaseURL: String) -> ResolvedLarkyCredentials {
            ResolvedLarkyCredentials(baseURL: preferredBaseURL, apiKey: "lky_ok", source: .envFile)
        }
        func saveKey(_ apiKey: String, forOrigin origin: String) throws {}
        func deleteKey(forOrigin origin: String) throws {}
    }

    @Test("pasteboard retry preserves backup after clear failure and avoids external overwrite")
    func pasteboardRetryAndTakeover() {
        let pbBackend = RetryRestoreBackend()
        let pbCoord = PasteboardTransactionCoordinator()
        pbBackend.failNextRestoreAfterClear = true
        let failedBegin = pbCoord.begin(text: "TMP", sessionUUID: "s1", backend: pbBackend)
        #expect(!failedBegin.accepted && pbBackend.pb.changeCount == 3 && pbBackend.pb.text == nil)
        #expect(pbCoord.restoreIfStillOwned(expectedChangeCount: 2, sessionUUID: "s1", backend: pbBackend))
        #expect(pbBackend.pb.text == "OLD")

        pbBackend.failRestoreBeforeClear = true
        _ = pbCoord.begin(text: "TMP2", sessionUUID: "s2", backend: pbBackend)
        pbBackend.failRestoreBeforeClear = true
        #expect(!pbCoord.restoreIfStillOwned(expectedChangeCount: 2, sessionUUID: "s2", backend: pbBackend))
        #expect(pbCoord.restoreIfStillOwned(expectedChangeCount: 2, sessionUUID: "s2", backend: pbBackend))
        #expect(pbBackend.pb.text == "OLD")

        pbBackend.failNextRestoreAfterClear = true
        _ = pbCoord.begin(text: "TMP3", sessionUUID: "s3", backend: pbBackend)
        pbBackend.pb = PasteboardSnapshot(byteCount: 4, text: "USER", changeCount: 99, sessionUUID: nil)
        #expect(pbCoord.restoreIfStillOwned(expectedChangeCount: 99, sessionUUID: "s3", backend: pbBackend))
        #expect(pbBackend.pb.text == "USER")

        pbBackend.failWriteBeforeClear = true
        let preClear = pbCoord.begin(text: "TMP4", sessionUUID: "s4", backend: pbBackend)
        #expect(!preClear.accepted && pbBackend.pb.text == "USER")

        #expect(pbBackend.postVKeyDown())
        #expect(pbBackend.postVKeyUp())
    }

    private struct SlowHybridRT: RealtimeDictationClient {
        let started: AsyncGate
        let gate: AsyncGate
        func start() async throws {}
        func appendPCM(_ data: Data) async {}
        func commitSegment() async {}
        func finish() async -> RealtimeTranscriptResult {
            await started.open()
            await gate.wait()
            return .usable(text: "Hello hybrid", completeness: .complete)
        }
        func abort() async {}
    }

    private actor AsyncGate {
        private var isOpen = false
        private var waiters: [CheckedContinuation<Void, Never>] = []
        func wait() async {
            if isOpen { return }
            await withCheckedContinuation { waiters.append($0) }
        }
        func open() {
            guard !isOpen else { return }
            isOpen = true
            let pending = waiters
            waiters.removeAll()
            for waiter in pending { waiter.resume() }
        }
    }

    private actor FastCounter: TranscriptPostProcessor {
        private(set) var calls = 0
        func cleanup(
            rtText: String?,
            batchText: String?,
            config: QuillConfig,
            vocabulary: [String],
            mappings: [VocabularyMapping]
        ) async -> CleanupResult {
            calls += 1
            return CleanupResult(text: rtText ?? batchText ?? "", outcome: .cleaned, model: "group/fast")
        }
        func selectWithDecision(
            rtText: String,
            batchText: String,
            config: QuillConfig,
            vocabulary: [String]
        ) async -> CleanupResult {
            CleanupResult(text: batchText, outcome: .decisionSelected)
        }
    }

    @Test("hybrid skip-wait prevents a second Fast pass when delayed pair resolves")
    @MainActor
    func hybridSkipWaitSingleFast() async {
        let started = AsyncGate()
        let gate = AsyncGate()
        let counter = FastCounter()
        let backend = RetryRestoreBackend()
        let snap = backend.liveSnapshot()
        let coord = DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: {
                QuillConfig(engineMode: .hybrid, llmEnabled: true, activationMode: .toggle)
            },
            snapshotProvider: { snap },
            geometryProvider: { nil },
            realtimeClientFactory: { _, _ in
                SlowHybridRT(started: started, gate: gate)
            },
            postProcessor: counter,
            credentialProvider: Creds()
        )
        coord.onHotwordsExtracted = { _ in }
        coord.handleShortcutEvent(.uiStartTap)
        coord.islandVM.preview = RealtimeTranscriptPreview(confirmed: "Hello", hypothesis: "")
        coord.handleShortcutEvent(.uiStopTap)
        let finishTask = Task {
            await coord.finishActiveSession(tailPCM: nil, wavData: nil, passesSpeechGate: true, pcmByteCount: 16_000)
        }
        await started.wait()
        #expect(coord.handleShortcutEvent(.uiStopTap) == .commitStreamingNow(generation: coord.currentGeneration))
        _ = await coord.commitStreamingPreviewNow()
        await gate.open()
        #expect(await finishTask.value == .deniedNoWrite(.cancelled))
        for _ in 0..<50 where await counter.calls == 0 { try? await Task.sleep(nanoseconds: 5_000_000) }
        try? await Task.sleep(nanoseconds: 20_000_000)
        #expect(await counter.calls == 1)
    }

    @Test("stale skip-wait commit is ignored and pasteboard restore retries are bounded")
    @MainActor
    func staleSkipWaitAndBoundedRetry() async {
        let pbBackend = RetryRestoreBackend()
        let snap = pbBackend.liveSnapshot()
        let coord = DictationSessionCoordinator(
            insertionBackend: pbBackend,
            configProvider: { QuillConfig(engineMode: .rtOnly, llmEnabled: false, activationMode: .toggle) },
            snapshotProvider: { snap },
            geometryProvider: { nil },
            realtimeClientFactory: { _, _ in InstantRT() },
            credentialProvider: Creds()
        )
        coord.beginPendingInsertion()
        #expect(coord.activeInsertionCount == 1)
        coord.endPendingInsertion()
        #expect(coord.activeInsertionCount == 0)
        let stalePending = DictationSessionCoordinator.PendingSkipWaitCommit(
            token: 999,
            text: "Stale",
            captured: snap,
            rtMetrics: nil,
            ownsFast: false,
            insertID: 999,
            audioData: nil
        )
        #expect(await coord.executeSkipWaitCommit(stalePending) == .deniedNoWrite(.cancelled))

        final class ScheduleLog: @unchecked Sendable {
            private let lock = NSLock()
            var count = 0
            func bump() { lock.withLock { count += 1 } }
        }
        let log = ScheduleLog()
        let out = await TextInsertionEngine().insertAsync(
            text: "Retry",
            captured: snap,
            mode: .dictation,
            backend: FailingRestorePB(),
            settleDelay: {},
            scheduleRestore: { work in
                log.bump()
                work()
            }
        )
        #expect(out == .pastedHID && log.count == 4)
    }

    @Test("begin clear failure schedules bounded restore retry automatically")
    @MainActor
    func beginClearFailureSchedulesRetry() async {
        final class ScheduleLog: @unchecked Sendable {
            private let lock = NSLock()
            var count = 0
            func bump() { lock.withLock { count += 1 } }
        }
        let clearFailPB = RetryRestoreBackend()
        clearFailPB.failNextRestoreAfterClear = true
        let clearLog = ScheduleLog()
        let clearOut = await TextInsertionEngine().insertAsync(
            text: "ClearFail",
            captured: clearFailPB.liveSnapshot(),
            mode: .dictation,
            backend: clearFailPB,
            settleDelay: {},
            scheduleRestore: { work in
                clearLog.bump()
                work()
            }
        )
        #expect(clearOut == .heldHistoryOversizedClipboard && clearLog.count == 1 && clearFailPB.pb.text == "OLD")
    }

    @Test("probe scrubs exact key error code, handshake preserves error, and skip-wait honors pre-claim")
    @MainActor
    func probeHandshakeAndSkipWait() async throws {
        let keyProbe = ScriptedRealtimeTransport()
        keyProbe.connectError = TransportError.connectionClosed(code: nil, reason: "rejected")
        keyProbe.diagResponse = (403, Data(#"{"error":{"code":"lky_secret_123"}}"#.utf8))
        let creds = ResolvedLarkyCredentials(baseURL: "https://larky.hexly.ai", apiKey: "lky_secret_123", source: .envFile)
        let probeReport = await LarkyProbeService.probeRealtime(credentials: creds, transport: keyProbe)
        #expect(probeReport.maiRealtime.errorCode == "http_403")

        let rejWS = ScriptedRealtimeSession(incoming: [
            #"{"type":"error","error":{"code":"bad_auth","message":"denied"}}"#
        ])
        let rejTransport = ScriptedRealtimeTransport()
        rejTransport.session = rejWS
        let rtClient = MaiRealtimeStreamClient(
            config: MaiRealtimeConfig(baseURL: "https://larky.hexly.ai/mai", apiKey: "lky_x", drainMaxMs: 200),
            transport: rejTransport
        )
        try await rtClient.start()
        try? await Task.sleep(nanoseconds: 25_000_000)
        let rejRes = await rtClient.finish()
        if case .failed(let msg) = rejRes {
            #expect(msg.contains("bad_auth"))
        } else {
            Issue.record("Expected handshake error, got \(rejRes)")
        }

        let pbBackend = RetryRestoreBackend()
        let snap = pbBackend.liveSnapshot()
        let coord = DictationSessionCoordinator(
            insertionBackend: pbBackend,
            configProvider: { QuillConfig(engineMode: .rtOnly, llmEnabled: false, activationMode: .toggle) },
            snapshotProvider: { snap },
            geometryProvider: { nil },
            realtimeClientFactory: { _, _ in InstantRT() },
            credentialProvider: Creds()
        )
        coord.handleShortcutEvent(.uiStartTap)
        coord.islandVM.preview = RealtimeTranscriptPreview(confirmed: "Hi", hypothesis: "")
        coord.handleShortcutEvent(.uiStopTap)
        _ = coord.claimToken(&coord.claimedInsertTokens, coord.currentRealtimeSessionToken)
        let blockedSkip = coord.handleShortcutEvent(.uiStopTap)
        #expect(blockedSkip == .none)
        #expect(coord.currentShortcutState == .refining(isCommand: false))
    }
}
