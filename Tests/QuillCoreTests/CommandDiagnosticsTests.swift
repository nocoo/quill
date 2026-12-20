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

    @Test("SpeechEndpointDetector calibrates voice from streaming text, ignores fan noise, and waits for quiet text")
    func speechEndpointDetectorAndConfig() throws {
        var detector = SpeechEndpointDetector()
        let fan = AudioSpectrumFrame(bands: [0.65, 0.28, 0.16, 0.12, 0.10, 0.18, 0.55], level: 0.65, isAudioAlive: true)
        let voice = AudioSpectrumFrame(
            bands: [0.22, 0.58, 0.78, 0.72, 0.55, 0.30, 0.10],
            level: 0.78,
            isAudioAlive: true
        )
        for idx in 0..<20 {
            let stop = detector.ingest(frame: fan, at: Double(idx) * 0.1, isStreamingMode: true, thresholdSeconds: 3.0)
            #expect(!stop)
        }
        for idx in 20..<30 {
            let stop = detector.ingest(
                frame: voice,
                at: Double(idx) * 0.1,
                isStreamingMode: true,
                thresholdSeconds: 3.0
            )
            #expect(!stop)
        }
        detector.recordStreamingText("你好世界", at: 3.2)
        #expect(detector.hasCalibratedVoice && detector.hasStreamingText)
        let tooSoon = detector.ingest(frame: fan, at: 5.0, isStreamingMode: true, thresholdSeconds: 3.0)
        #expect(!tooSoon)
        let lateStop = detector.ingest(frame: fan, at: 6.0, isStreamingMode: true, thresholdSeconds: 3.0)
        #expect(lateStop && detector.didTriggerStop)

        var delayed = SpeechEndpointDetector()
        delayed.recordStreamingText("第一句", at: 1.0)
        delayed.recordStreamingText("第一句第二句", at: 3.4)
        let blockedByText = delayed.checkTimeout(at: 4.5, isStreamingMode: true, thresholdSeconds: 3.0)
        #expect(!blockedByText)
        let waitingVoice = delayed.checkTimeout(at: 5.7, isStreamingMode: true, thresholdSeconds: 3.0)
        #expect(!waitingVoice)
        let allowedAfterText = delayed.checkTimeout(at: 6.2, isStreamingMode: true, thresholdSeconds: 3.0)
        #expect(allowedAfterText)

        var batch = SpeechEndpointDetector()
        for idx in 0..<8 {
            _ = batch.ingest(frame: voice, at: Double(idx) * 0.1, isStreamingMode: false, thresholdSeconds: 2.0)
        }
        let batchFired = batch.ingest(frame: fan, at: 3.0, isStreamingMode: false, thresholdSeconds: 2.0)
        #expect(batchFired)
        batch.reset()
        #expect(!batch.hasCalibratedVoice && !batch.didTriggerStop)
    }

    @Test("QuillConfig validates autoStopSilenceSeconds and defaults missing key to 3.0")
    func autoStopSilenceConfigValidation() throws {
        var cfg = QuillConfig()
        #expect(cfg.autoStopSilenceSeconds == 3.0)
        try cfg.apply(key: "autoStopSilenceSeconds", value: "1.5")
        try cfg.apply(key: "autoStopSilenceSeconds", value: "0")
        #expect(throws: ConfigError.self) { try cfg.apply(key: "autoStopSilenceSeconds", value: "0.5") }
        #expect(throws: ConfigError.self) { try cfg.apply(key: "autoStopSilenceSeconds", value: "abc") }
        let decoded = try JSONDecoder().decode(QuillConfig.self, from: Data("{}".utf8))
        #expect(decoded.autoStopSilenceSeconds == 3.0)
    }

    @Test("coordinator triggers auto-stop on silence after voice and streaming text quiesce")
    @MainActor
    func coordinatorEndpointAutoStop() {
        let snap = makeSnap(units: Array("hi".utf16), range: CheckedRange(location: 0, length: 2), directAX: false)
        let backend = DiagnosticBackend(snapshot: snap, selectedText: nil)
        let coord = makeCoordinator(backend: backend, http: DiagnosticMockHTTP())
        var triggered = 0
        coord.onAutoStopTriggered = { triggered += 1 }
        coord.handleShortcutEvent(.uiStartTap)
        let voice = AudioSpectrumFrame(
            bands: [0.20, 0.58, 0.78, 0.72, 0.55, 0.30, 0.10],
            level: 0.78,
            isAudioAlive: true
        )
        for idx in 0..<50 {
            coord.updateSpectrum(voice, at: Double(idx) * 0.05)
        }
        coord.endpointDetector.recordStreamingText("你好", at: 2.6)
        for idx in 52..<58 {
            coord.updateSpectrum(voice, at: Double(idx) * 0.05)
        }
        coord.endpointDetector.recordStreamingText("你好世界", at: 3.0)
        coord.checkEndpointSilence(at: 6.5)
        #expect(triggered == 1 && coord.endpointDetector.hasCalibratedVoice)
    }

    @Test("SettingsViewModel wires permissions refresher, launch at login, and Magpie check")
    @MainActor
    func settingsSystemHooksAndMagpieStatus() async throws {
        final class HookState: @unchecked Sendable {
            var refreshedCount = 0
            var loginState = LaunchAtLoginStatus.disabled
            var failNextSet = false
        }
        let store = InMemoryConfigStore()
        let state = HookState()
        let vm = SettingsViewModel(
            store: store,
            permissionsReader: {
                PermissionsSnapshot(
                    microphone: .authorized,
                    accessibilityTrusted: false,
                    postEventAccess: false,
                    hotkeyBackend: .unavailable
                )
            },
            micRequester: {},
            axPrompter: {},
            openSettings: { _ in }
        )
        #expect(vm.launchAtLoginStatus == .disabled && !LaunchAtLoginStatus.disabled.isEnabled)
        #expect(LaunchAtLoginStatus.requiresApproval.isEnabled)
        vm.permissionsRefresher = { state.refreshedCount += 1 }
        vm.refreshPermissions()
        #expect(state.refreshedCount == 1)

        vm.launchAtLoginReader = { state.loginState }
        vm.launchAtLoginSetter = { enabled in
            if state.failNextSet { throw ConfigError.invalidValue(key: "login", value: "denied") }
            state.loginState = enabled ? .enabled : .disabled
            return state.loginState
        }
        vm.setLaunchAtLogin(true)
        #expect(vm.launchAtLoginStatus == .enabled && vm.statusMessage == nil)
        state.failNextSet = true
        vm.setLaunchAtLogin(false)
        #expect(vm.launchAtLoginStatus == .enabled && vm.statusMessage != nil)

        vm.magpieChecker = { _ in false }
        vm.refreshMagpieStatus()
        try await Task.sleep(for: .milliseconds(40))
        #expect(vm.magpieReachable == false && !vm.isCheckingMagpie)
        vm.applyConfig(key: "llmBaseURL", value: "http://127.0.0.1:4321/v1")
        #expect(vm.magpieReachable == nil)
    }

    @Test("MicrophoneSelectionResolver filters offline devices and ranks fallbacks")
    func microphoneSmartFallbackAndOrdering() {
        let devices = [
            AudioInputDeviceInfo(uid: "dead", name: "Dead Mic", isBuiltIn: true, isDefault: false, isAlive: false),
            AudioInputDeviceInfo(
                uid: "bt",
                name: "AirPods",
                isBuiltIn: false,
                isDefault: true,
                transport: .bluetooth
            ),
            AudioInputDeviceInfo(
                uid: "virt",
                name: "BlackHole",
                isBuiltIn: false,
                isDefault: false,
                transport: .virtual
            ),
            AudioInputDeviceInfo(
                uid: "usb-hog",
                name: "Hogged USB",
                isBuiltIn: false,
                isDefault: false,
                transport: .wired,
                isHoggedByOther: true
            ),
            AudioInputDeviceInfo(
                uid: "usb",
                name: "Studio USB",
                isBuiltIn: false,
                isDefault: false,
                transport: .wired
            )
        ]
        // Mac mini/Studio (no alive built-in): prefer non-hogged wired mic over Bluetooth default and virtual drivers.
        let auto = MicrophoneSelectionResolver.orderedCandidates(mode: .autoBuiltIn, selectedUID: nil, devices: devices)
        #expect(auto.candidates.map(\.uid) == ["usb", "bt", "virt", "usb-hog"])
        #expect(!auto.primaryMissed)

        let sys = MicrophoneSelectionResolver.resolve(mode: .systemDefault, selectedUID: nil, devices: devices)
        #expect(sys.device?.uid == "bt" && sys.device?.isBluetooth == true)

        let missing = MicrophoneSelectionResolver.orderedCandidates(
            mode: .specific,
            selectedUID: "dead",
            devices: devices
        )
        #expect(missing.primaryMissed && missing.candidates.first?.uid == "usb")

        let allDead = MicrophoneSelectionResolver.orderedCandidates(
            mode: .specific,
            selectedUID: "usb",
            devices: [devices[0]]
        )
        #expect(allDead.candidates.isEmpty && allDead.primaryMissed)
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
