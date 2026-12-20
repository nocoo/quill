import Foundation
import Testing
@testable import QuillCore

private actor DiagnosticMockHTTP: BatchHTTPTransport {
    var status = 200
    var body = #"{"choices":[{"message":{"content":"{\"text\":\"こんにちは\",\"terms\":[]}"}}]}"#

    func setReply(_ content: String, status: Int = 200) {
        self.status = status
        let obj: [String: Any] = ["choices": [["message": ["content": content]]]]
        let data = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data()
        self.body = String(data: data, encoding: .utf8) ?? "{}"
    }

    func setRawBody(_ raw: String, status: Int = 200) {
        self.status = status
        self.body = raw
    }

    func post(
        url: URL,
        headers: [String: String],
        body: Data,
        timeoutSeconds: TimeInterval
    ) async throws -> (statusCode: Int, body: Data) {
        (status, Data(self.body.utf8))
    }
}

private struct DiagnosticCreds: LarkyCredentialProviding {
    func resolve(preferredBaseURL: String) -> ResolvedLarkyCredentials {
        ResolvedLarkyCredentials(baseURL: preferredBaseURL, apiKey: "lky_diag", source: .envFile)
    }
    func saveKey(_ apiKey: String, forOrigin origin: String) throws {}
    func deleteKey(forOrigin origin: String) throws {}
}

private final class DiagnosticRT: RealtimeDictationClient, @unchecked Sendable {
    let text: String
    init(text: String) { self.text = text }
    func start() async throws {}
    func appendPCM(_ data: Data) async {}
    func commitSegment() async {}
    func finish() async -> RealtimeTranscriptResult { .usable(text: text, completeness: .complete) }
    func abort() async {}
}

private final class DiagnosticBackend: TextInsertionBackend, @unchecked Sendable {
    var snapshot: TargetIdentitySnapshot
    var selectedText: String?
    var events: [String] = []
    private var changeCount = 1
    private var pbSnap = PasteboardSnapshot(byteCount: 0, text: nil, changeCount: 1, sessionUUID: nil)

    init(snapshot: TargetIdentitySnapshot, selectedText: String?) {
        self.snapshot = snapshot
        self.selectedText = selectedText
    }

    func currentGeneration() -> UInt64 { snapshot.capturedGeneration }
    func liveSnapshot() -> TargetIdentitySnapshot { snapshot }
    func performAXReplace(text: String, originalUnits: [UInt16], range: CheckedRange) -> AXWriteOutcome { .notInserted }
    func waitForModifiersClear(timeoutMs: Int) -> Bool { true }
    func hasPostEventAccess() -> Bool { snapshot.postEventAccess }
    func readSelectedText() -> String? { selectedText }
    func readPasteboardOwnership() -> PasteboardOwnership {
        PasteboardOwnership(changeCount: changeCount, sessionUUID: pbSnap.sessionUUID)
    }
    func readPasteboard() -> PasteboardSnapshot { pbSnap }
    func writeTransientPasteboard(
        text: String,
        sessionUUID: String,
        expectedOwnership: PasteboardOwnership?
    ) -> PasteboardWriteResult {
        changeCount += 1
        pbSnap = PasteboardSnapshot(
            byteCount: text.utf8.count,
            text: text,
            changeCount: changeCount,
            sessionUUID: sessionUUID
        )
        return .wrote(changeCount: changeCount)
    }
    func restorePasteboard(
        _ snapshot: PasteboardSnapshot,
        expectedOwnership: PasteboardOwnership?
    ) -> PasteboardRestoreResult { .restored }
    func beforePasteKeyDown() {}
    func postCommandDown() -> Bool { true }
    func postVKeyPress() -> Bool {
        events.append("vPress")
        return true
    }
    func postCommandUp() {}
    func holdFallbackText(_ text: String, reason: String) {}
}

@Suite("Command Diagnostics and Paste Priority Tests")
struct CommandDiagnosticsTests {
    @Test("executeCommand surfaces exact failure reasons")
    func commandFailureReasons() async {
        let http = DiagnosticMockHTTP()
        let proc = MagpieCleanupClient(transport: http)
        let cfg = QuillConfig(llmEnabled: true)
        let input = CommandCleanupInput(instructionRT: nil, instructionBatch: "翻译", selectedText: "你好")

        await http.setRawBody("{}", status: 200)
        let parseErr = await proc.executeCommand(input, config: cfg)
        #expect(parseErr.outcome == .rawFallback && parseErr.failureReason == "响应解析失败")

        await http.setReply(#"{"text":"好的，你好","terms":[]}"#, status: 200)
        let guardErr = await proc.executeCommand(input, config: cfg)
        #expect(guardErr.outcome == .rawFallback && guardErr.failureReason == "安全守卫拦截")

        await http.setReply(#"{"text":"   ","terms":[]}"#, status: 200)
        let emptyErr = await proc.executeCommand(input, config: cfg)
        #expect(emptyErr.outcome == .rawFallback && emptyErr.failureReason == "结果为空")

        let badURL = await proc.executeCommand(input, config: QuillConfig(llmEnabled: true, llmBaseURL: " "))
        #expect(badURL.outcome == .rawFallback && badURL.failureReason == "精校地址无效")
    }

    @Test("verified paste wins over AX flag and keeps live non-AX compatibility")
    @MainActor
    func verifiedPastePriority() async {
        let units = Array("你好".utf16)
        let range = CheckedRange(location: 0, length: 2)
        let axSnap = makeSnap(units: units, range: range, directAX: true)
        let liveSnap = makeSnap(units: units, range: range, directAX: false)
        let http = DiagnosticMockHTTP()
        let backend = DiagnosticBackend(snapshot: liveSnap, selectedText: "你好")
        let coord = makeCoordinator(backend: backend, http: http)
        let dualProbe = CommandSelectionProbe(
            snapshot: .verifiedEditable(fullUnits: units, text: "你好", checkedRange: range),
            capturedSnapshot: axSnap,
            isEditablePasteCandidate: true
        )
        coord.setPendingCommandProbe(dualProbe)
        coord.handleShortcutEvent(.commandShortcutDown(hasReadableSelection: true, nowMs: 0))
        coord.handleShortcutEvent(.commandShortcutDown(hasReadableSelection: true, nowMs: 250))
        let dualOut = await coord.finishActiveSession(passesSpeechGate: true, pcmByteCount: 16_000)
        #expect(dualOut == .pastedHID && backend.events.contains("vPress"))
    }

    @Test("command feedback surfaces HTTP failure and unprovable replacement reasons")
    @MainActor
    func commandFailureFeedback() async {
        let units = Array("你好".utf16)
        let range = CheckedRange(location: 0, length: 2)
        let axSnap = makeSnap(units: units, range: range, directAX: true)
        let liveSnap = makeSnap(units: units, range: range, directAX: false)
        let http = DiagnosticMockHTTP()
        let backend = DiagnosticBackend(snapshot: liveSnap, selectedText: "你好")
        let coord = makeCoordinator(backend: backend, http: http)

        await http.setRawBody("{}", status: 500)
        let failProbe = CommandSelectionProbe(snapshot: .verifiedReadOnly(text: "你好"), capturedSnapshot: axSnap)
        coord.setPendingCommandProbe(failProbe)
        coord.handleShortcutEvent(.commandShortcutDown(hasReadableSelection: true, nowMs: 0))
        coord.handleShortcutEvent(.commandShortcutDown(hasReadableSelection: true, nowMs: 250))
        let failOut = await coord.finishActiveSession(passesSpeechGate: true, pcmByteCount: 16_000)
        #expect(failOut == .deniedNoWrite(.cancelled))
        if case .feedback(let msg, .error) = coord.islandVM.phase {
            #expect(msg.contains("HTTP 500"))
        } else {
            Issue.record("expected error feedback containing HTTP 500")
        }

        await http.setReply(#"{"text":"こんにちは","terms":[]}"#, status: 200)
        let axCoord = makeCoordinator(backend: backend, http: http)
        let axOnlyProbe = CommandSelectionProbe(
            snapshot: .verifiedEditable(fullUnits: units, text: "你好", checkedRange: range),
            capturedSnapshot: axSnap,
            isEditablePasteCandidate: false
        )
        axCoord.setPendingCommandProbe(axOnlyProbe)
        axCoord.handleShortcutEvent(.commandShortcutDown(hasReadableSelection: true, nowMs: 0))
        axCoord.handleShortcutEvent(.commandShortcutDown(hasReadableSelection: true, nowMs: 250))
        let unprovableOut = await axCoord.finishActiveSession(passesSpeechGate: true, pcmByteCount: 16_000)
        #expect(unprovableOut == .deniedNoWrite(.commandReplacementUnprovable))
        if case .feedback(let msg, .warning) = axCoord.islandVM.phase {
            #expect(msg.contains("未能验证原选区"))
        } else {
            Issue.record("expected warning feedback for unprovable replacement")
        }
    }

    @Test("auto selection-aware refining ignores skip-wait so raw instruction never overwrites selection")
    @MainActor
    func autoSelectionBlocksSkipWait() async {
        let snap = makeSnap(units: Array("今天天气真好".utf16), range: CheckedRange(location: 0, length: 6), directAX: false)
        let http = DiagnosticMockHTTP()
        await http.setReply(#"{"text":"Hoy hace buen tiempo.","terms":[]}"#, status: 200)
        let backend = DiagnosticBackend(snapshot: snap, selectedText: "今天天气真好")
        let coord = makeCoordinator(backend: backend, http: http)
        coord.setPendingCommandProbe(CommandSelectionProbe(
            snapshot: .verifiedReadOnly(text: "今天天气真好"),
            capturedSnapshot: snap,
            isEditablePasteCandidate: true,
            isExplicitCommand: false
        ))
        coord.handleShortcutEvent(.uiStartTap)
        coord.islandVM.preview = RealtimeTranscriptPreview(confirmed: "改成西班牙语")
        coord.handleShortcutEvent(.uiStopTap)
        let skipAction = coord.handleShortcutEvent(.modifierPrimaryDown(nowMs: 500))
        #expect(skipAction == .none)
        let out = await coord.finishActiveSession(passesSpeechGate: true, pcmByteCount: 16_000)
        #expect(out == .pastedHID && coord.lastTranscript == "Hoy hace buen tiempo.")
    }

    @Test("SpeechEndMonitor arms after real speech, fires once after silence, and resets cleanly")
    func speechEndMonitorAndConfig() throws {
        var monitor = SpeechEndMonitor()
        let initialQuiet = monitor.ingest(rms: 0.001, durationSeconds: 0.25, thresholdSeconds: 3.0)
        #expect(!initialQuiet && !monitor.hadSpeech)
        let shortBurst = monitor.ingest(rms: 0.03, durationSeconds: 0.1, thresholdSeconds: 3.0)
        let shortGap = monitor.ingest(rms: 0.001, durationSeconds: 0.1, thresholdSeconds: 3.0)
        #expect(!shortBurst && !shortGap && !monitor.hadSpeech)
        let armed = monitor.ingest(rms: 0.03, durationSeconds: 0.25, thresholdSeconds: 3.0)
        #expect(!armed && monitor.hadSpeech)
        for _ in 0..<11 {
            let waiting = monitor.ingest(rms: 0.001, durationSeconds: 0.25, thresholdSeconds: 3.0)
            #expect(!waiting)
        }
        let fired = monitor.ingest(rms: 0.001, durationSeconds: 0.25, thresholdSeconds: 3.0)
        let repeatFire = monitor.ingest(rms: 0.001, durationSeconds: 0.25, thresholdSeconds: 3.0)
        #expect(fired && monitor.didTriggerStop && !repeatFire)
        monitor.reset()
        let disabled = monitor.ingest(rms: 0.03, durationSeconds: 0.25, thresholdSeconds: 0)
        #expect(!monitor.hadSpeech && !monitor.didTriggerStop && !disabled)

        var cfg = QuillConfig()
        #expect(cfg.autoStopSilenceSeconds == 3.0)
        try cfg.apply(key: "autoStopSilenceSeconds", value: "1.5")
        #expect(cfg.autoStopSilenceSeconds == 1.5)
        try cfg.apply(key: "autoStopSilenceSeconds", value: "0")
        #expect(cfg.autoStopSilenceSeconds == 0)
        #expect(throws: ConfigError.self) { try cfg.apply(key: "autoStopSilenceSeconds", value: "0.5") }
        #expect(throws: ConfigError.self) { try cfg.apply(key: "autoStopSilenceSeconds", value: "abc") }
        let decoded = try JSONDecoder().decode(QuillConfig.self, from: Data("{}".utf8))
        #expect(decoded.autoStopSilenceSeconds == 3.0)

        var noisy = SpeechEndMonitor()
        for _ in 0..<40 {
            _ = noisy.ingest(rms: 0.007, durationSeconds: 0.1, thresholdSeconds: 3.0)
        }
        let noisyArmed = noisy.ingest(rms: 0.08, durationSeconds: 0.25, thresholdSeconds: 3.0)
        #expect(!noisyArmed && noisy.hadSpeech && noisy.noiseFloorRMS > 0.005)
        var noisyStopped = false
        for _ in 0..<12 {
            noisyStopped = noisyStopped || noisy.ingest(rms: 0.011, durationSeconds: 0.25, thresholdSeconds: 3.0)
        }
        #expect(noisyStopped)
    }

    private func makeSnap(units: [UInt16], range: CheckedRange, directAX: Bool) -> TargetIdentitySnapshot {
        TargetIdentitySnapshot(
            capturedGeneration: 1,
            pid: 99,
            windowToken: "w1",
            elementToken: "e1",
            securityBlocked: false,
            accessibilityTrusted: true,
            postEventAccess: true,
            axObservation: .observedText(fullUnits: units, checkedRange: range, supportsDirectAXWrite: directAX)
        )
    }

    @MainActor
    private func makeCoordinator(backend: DiagnosticBackend, http: DiagnosticMockHTTP) -> DictationSessionCoordinator {
        DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { QuillConfig(engineMode: .rtOnly, llmEnabled: true, activationMode: .toggle) },
            snapshotProvider: { backend.snapshot },
            geometryProvider: { nil },
            realtimeClientFactory: { _, _ in DiagnosticRT(text: "翻译成日文") },
            postProcessor: MagpieCleanupClient(transport: http),
            credentialProvider: DiagnosticCreds()
        )
    }
}
