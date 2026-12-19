import Foundation
@testable import QuillCore
import Testing

private final class CommandMockBackend: TextInsertionBackend, @unchecked Sendable {
    var snapshot: TargetIdentitySnapshot
    var selectedText: String?
    var axOutcome: AXWriteOutcome = .inserted
    var events: [String] = []
    var pasteboard = PasteboardSnapshot(byteCount: 1, text: "X", changeCount: 1)

    init(snapshot: TargetIdentitySnapshot, selectedText: String?) {
        self.snapshot = snapshot
        self.selectedText = selectedText
    }

    func currentGeneration() -> UInt64 { snapshot.capturedGeneration }
    func liveSnapshot() -> TargetIdentitySnapshot { snapshot }
    func readSelectedText() -> String? { selectedText }
    func performAXReplace(text: String, originalUnits: [UInt16], range: CheckedRange) -> AXWriteOutcome {
        events.append("ax:\(text)")
        return axOutcome
    }
    func waitForModifiersClear(timeoutMs: Int) -> Bool { true }
    func readPasteboard() -> PasteboardSnapshot { pasteboard }
    func writeTransientPasteboard(
        text: String,
        sessionUUID: String,
        expectedOwnership: PasteboardOwnership?
    ) -> PasteboardWriteResult {
        pasteboard = PasteboardSnapshot(
            byteCount: text.utf8.count,
            text: text,
            changeCount: 2,
            sessionUUID: sessionUUID
        )
        events.append("pbWrite:\(text)")
        return .wrote(changeCount: 2)
    }
    @discardableResult
    func restorePasteboard(
        _ snapshot: PasteboardSnapshot,
        expectedOwnership: PasteboardOwnership?
    ) -> PasteboardRestoreResult {
        pasteboard = snapshot
        return .restored
    }
    func beforePasteKeyDown() {}
    func postCommandDown() -> Bool { events.append("cmdDown"); return true }
    func postVKeyPress() -> Bool { events.append("vPress"); return true }
    func postCommandUp() { events.append("cmdUp") }
    func holdFallbackText(_ text: String, reason: String) { events.append("held:\(reason)") }
}

private actor CommandMockHTTP: BatchHTTPTransport {
    var lastBody: Data?
    var replyText: String = "{\"text\":\"こんにちは\",\"terms\":[\"ignore\"]}"
    var statusCode = 200

    func post(url: URL, headers: [String: String], body: Data, timeoutSeconds: TimeInterval) async throws
        -> (statusCode: Int, body: Data) {
        lastBody = body
        return (statusCode: statusCode, body: makeChatResponse(content: replyText))
    }

    func setReply(_ text: String, status: Int = 200) {
        replyText = text
        statusCode = status
    }

    private func makeChatResponse(content: String) -> Data {
        let obj: [String: Any] = ["choices": [["message": ["content": content]]]]
        return (try? JSONSerialization.data(withJSONObject: obj)) ?? Data()
    }
}

private struct CommandCreds: LarkyCredentialProviding {
    func resolve(preferredBaseURL: String) -> ResolvedLarkyCredentials {
        ResolvedLarkyCredentials(baseURL: preferredBaseURL, apiKey: "lky_cmd", source: .envFile)
    }
    func saveKey(_ apiKey: String, forOrigin origin: String) throws {}
    func deleteKey(forOrigin origin: String) throws {}
}

private struct CommandRT: RealtimeDictationClient {
    let text: String
    func start() async throws {}
    func appendPCM(_ data: Data) async {}
    func commitSegment() async {}
    func finish() async -> RealtimeTranscriptResult { .usable(text: text, completeness: .complete) }
    func abort() async {}
}

@Suite("MicAndCommandMode")
struct MicAndCommandModeTests {
    @Test("finish pads 360ms trailing silence before final commit when audio is uncommitted")
    func finishPadsTrailingSilence() async throws {
        let session = ScriptedRealtimeSession(incoming: [#"{"type":"session.updated"}"#])
        let transport = ScriptedRealtimeTransport()
        transport.session = session
        let client = MaiRealtimeStreamClient(
            config: MaiRealtimeConfig(baseURL: "https://larky.hexly.ai/mai", apiKey: "lky_t", drainMaxMs: 500),
            transport: transport
        )
        try await client.start()
        try? await Task.sleep(nanoseconds: 25_000_000)
        await client.appendPCM(Data(repeating: 1, count: 640))
        let finishTask = Task { await client.finish() }
        try? await Task.sleep(nanoseconds: 25_000_000)
        session.push(#"{"type":"input_audio_buffer.committed","item_id":"item-1"}"#)
        session.push(
            #"{"type":"conversation.item.input_audio_transcription.completed","item_id":"item-1","transcript":"你好世界"}"#
        )
        let res = await finishTask.value
        #expect(res == .usable(text: "你好世界", completeness: .complete))
        let appends = session.sent.filter { $0.contains("input_audio_buffer.append") }
        let expectedB64 = Data(count: MaiRealtimeStreamClient.finishTrailingSilenceBytes).base64EncodedString()
        #expect(appends.count == 2 && appends[1].contains(expectedB64))
    }

    @Test("microphone resolver prefers built-in, respects UID, and falls back when disconnected")
    func microphoneResolverAndConfig() throws {
        let builtIn = AudioInputDeviceInfo(uid: "builtin", name: "MacBook Mic", isBuiltIn: true, isDefault: false)
        let airPods = AudioInputDeviceInfo(uid: "airpods", name: "AirPods Pro", isBuiltIn: false, isDefault: true)
        let usb = AudioInputDeviceInfo(uid: "usb-1", name: "Studio USB", isBuiltIn: false, isDefault: false)
        let devices = [builtIn, airPods, usb]

        let auto = MicrophoneSelectionResolver.resolve(mode: .autoBuiltIn, selectedUID: nil, devices: devices)
        #expect(auto.device == builtIn && !auto.didFallback)
        let noBuiltIn = MicrophoneSelectionResolver.resolve(mode: .autoBuiltIn, selectedUID: nil, devices: [airPods])
        #expect(noBuiltIn.device == airPods && !noBuiltIn.didFallback)
        let sys = MicrophoneSelectionResolver.resolve(mode: .systemDefault, selectedUID: nil, devices: devices)
        #expect(sys.device == airPods && !sys.didFallback)
        let picked = MicrophoneSelectionResolver.resolve(mode: .specific, selectedUID: "usb-1", devices: devices)
        #expect(picked.device == usb && !picked.didFallback)
        let missing = MicrophoneSelectionResolver.resolve(mode: .specific, selectedUID: "gone", devices: devices)
        #expect(missing.device == builtIn && missing.didFallback)
        #expect(MicrophoneMode.autoBuiltIn.title == "自动优先内建")

        var cfg = QuillConfig()
        try cfg.apply(key: "microphoneMode", value: "specific")
        try cfg.apply(key: "selectedMicrophoneUID", value: "usb-1")
        #expect(cfg.microphoneMode == .specific && cfg.selectedMicrophoneUID == "usb-1")
        try cfg.apply(key: "selectedMicrophoneUID", value: "  ")
        #expect(cfg.selectedMicrophoneUID == nil)
    }

    @Test("command shortcut supports toggle and hold modes and safety guard validates output")
    func commandShortcutAndPrompt() async throws {
        var toggleCtrl = ShortcutSessionController()
        #expect(toggleCtrl.handle(.commandShortcutDown(hasReadableSelection: true, nowMs: 0), activationMode: .toggle)
            == .latchToHandsFree(generation: 1))
        #expect(toggleCtrl.state == .latchedListening)
        #expect(toggleCtrl.handle(.commandShortcutDown(hasReadableSelection: true, nowMs: 500), activationMode: .toggle)
            == .finishAndTranscribe(isCommand: true, generation: 1))
        #expect(toggleCtrl.state == .refining(isCommand: true))

        var holdCtrl = ShortcutSessionController()
        #expect(holdCtrl.handle(.commandShortcutDown(hasReadableSelection: true, nowMs: 0), activationMode: .hold)
            == .startNetworkSession(isCommand: true, generation: 1))
        #expect(holdCtrl.handle(.commandShortcutUp(nowMs: 400), activationMode: .hold)
            == .finishAndTranscribe(isCommand: true, generation: 1))

        #expect(CommandSelectionLimits.exceedsLimit(String(repeating: "a", count: 8_001)))
        #expect(!CommandSelectionLimits.exceedsLimit("你好"))
        #expect(MagpieCleanupClient.applyCommandSafetyGuard(candidate: "好的，你好", selectedText: "hi") == nil)
        #expect(MagpieCleanupClient.applyCommandSafetyGuard(candidate: "こんにちは", selectedText: "你好") == "こんにちは")

        let http = CommandMockHTTP()
        let proc = MagpieCleanupClient(transport: http)
        let res = await proc.executeCommand(
            CommandCleanupInput(
                instructionRT: "翻译成日文",
                instructionBatch: "把这个翻译成日文。",
                selectedText: "你好",
                vocabulary: ["Quill"],
                mappings: [VocabularyMapping(wrong: "快尔", right: "Quill")]
            ),
            config: QuillConfig(llmEnabled: true)
        )
        #expect(res.outcome == .cleaned && res.text == "こんにちは" && res.candidateTerms.isEmpty)
        let bodyData = await http.lastBody ?? Data()
        let json = try JSONSerialization.jsonObject(with: bodyData) as? [String: Any]
        let msgs = json?["messages"] as? [[String: String]]
        let userContent = msgs?.last?["content"] ?? ""
        #expect(userContent.contains("<selected_text>你好</selected_text>") && userContent.contains("<candidates>"))
    }

    @Test("command mode executes verified paste replacement, read-only preview, and rejects drift")
    @MainActor
    func commandCoordinatorAndVerifiedPaste() async {
        let baseSnap = TargetIdentitySnapshot(
            capturedGeneration: 1,
            pid: 99,
            windowToken: "w1",
            elementToken: "e1",
            securityBlocked: false,
            accessibilityTrusted: true,
            postEventAccess: true,
            axObservation: .opaqueUnsupported
        )
        let backend = CommandMockBackend(snapshot: baseSnap, selectedText: "Hello")
        let engine = TextInsertionEngine()
        let pasted = await engine.insertAsync(
            text: "こんにちは",
            captured: baseSnap,
            mode: .commandVerifiedSelectionPaste(expectedSelectedText: "Hello"),
            backend: backend
        )
        #expect(pasted == .pastedHID && backend.events.contains("vPress"))

        backend.events.removeAll()
        backend.selectedText = "Changed"
        let drifted = await engine.insertAsync(
            text: "こんにちは",
            captured: baseSnap,
            mode: .commandVerifiedSelectionPaste(expectedSelectedText: "Hello"),
            backend: backend
        )
        #expect(drifted == .deniedNoWrite(.targetSnapshotDrifted) && !backend.events.contains("vPress"))

        let http = CommandMockHTTP()
        let proc = MagpieCleanupClient(transport: http)
        let coord = DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { QuillConfig(engineMode: .rtOnly, llmEnabled: true, activationMode: .toggle) },
            snapshotProvider: { baseSnap },
            geometryProvider: { nil },
            realtimeClientFactory: { _, _ in CommandRT(text: "翻译成日文") },
            postProcessor: proc,
            credentialProvider: CommandCreds()
        )
        backend.selectedText = "你好"
        coord.setPendingCommandProbe(CommandSelectionProbe(
            snapshot: .verifiedReadOnly(text: "你好"),
            capturedSnapshot: baseSnap,
            isEditablePasteCandidate: false
        ))
        coord.handleShortcutEvent(.commandShortcutDown(hasReadableSelection: true, nowMs: 0))
        #expect(coord.isCommandModeActive && coord.islandVM.isCommandMode)
        coord.handleShortcutEvent(.commandShortcutDown(hasReadableSelection: true, nowMs: 500))
        let readOnlyOut = await coord.finishActiveSession(passesSpeechGate: true, pcmByteCount: 16_000)
        #expect(readOnlyOut == .heldClipboardCommandPreview && coord.islandVM.pendingCopyText == "こんにちは")
    }

    @Test("command edge cases cover AX write, verified paste coordinator flow, errors, and mic VM")
    @MainActor
    func commandEdgeCasesAndMicVM() async throws {
        #expect(MicrophoneMode.systemDefault.title == "系统默认" && MicrophoneMode.specific.title == "指定设备")
        let builtIn = AudioInputDeviceInfo(uid: "bi", name: "Built-in", isBuiltIn: true, isDefault: true)
        #expect(builtIn.id == "bi")
        let vm = SettingsViewModel(
            store: InMemoryConfigStore(),
            permissionsReader: {
                PermissionsSnapshot(
                    microphone: .authorized,
                    accessibilityTrusted: true,
                    postEventAccess: true,
                    hotkeyBackend: .hidTap
                )
            },
            micRequester: {},
            axPrompter: {},
            openSettings: { _ in },
            microphonesReader: { [] }
        )
        #expect(vm.resolvedMicrophoneName == "未检测到输入设备")
        vm.applyMicrophones([builtIn])
        #expect(vm.resolvedMicrophoneName == "Built-in")

        let http = CommandMockHTTP()
        let proc = MagpieCleanupClient(transport: http)
        let disabled = await proc.executeCommand(
            CommandCleanupInput(instructionRT: "hi", instructionBatch: nil, selectedText: "x"),
            config: QuillConfig(llmEnabled: false)
        )
        #expect(disabled.outcome == .skipped)
        let tooBig = await proc.executeCommand(
            CommandCleanupInput(
                instructionRT: "hi",
                instructionBatch: nil,
                selectedText: String(repeating: "a", count: 8_001)
            ),
            config: QuillConfig(llmEnabled: true)
        )
        #expect(tooBig.outcome == .rawFallback && tooBig.failureReason == "选区超限")
        await http.setReply("{}", status: 500)
        let errRes = await proc.executeCommand(
            CommandCleanupInput(instructionRT: nil, instructionBatch: "翻译", selectedText: "你好"),
            config: QuillConfig(llmEnabled: true)
        )
        #expect(errRes.outcome == .rawFallback && errRes.failureReason == "HTTP 500")
    }

    @Test("command coordinator handles AX replacement, verified paste, and LLM failure")
    @MainActor
    func commandCoordinatorMatrix() async {
        let axSnap = TargetIdentitySnapshot(
            capturedGeneration: 1,
            pid: 99,
            windowToken: "w1",
            elementToken: "e1",
            securityBlocked: false,
            accessibilityTrusted: true,
            postEventAccess: true,
            axObservation: .observedText(
                fullUnits: Array("你好".utf16),
                checkedRange: CheckedRange(location: 0, length: 2),
                supportsDirectAXWrite: true
            )
        )
        let backend = CommandMockBackend(snapshot: axSnap, selectedText: "你好")
        let http = CommandMockHTTP()
        let coord = makeCommandCoordinator(backend: backend, http: http, rtText: "翻译成日文")
        let axProbe = CommandSelectionProbe(
            snapshot: .verifiedEditable(
                fullUnits: Array("你好".utf16),
                text: "你好",
                checkedRange: CheckedRange(location: 0, length: 2)
            ),
            capturedSnapshot: axSnap
        )
        #expect(await runCommandTurn(coord, probe: axProbe, nowMs: 0) == .insertedAX)

        let pasteSnap = TargetIdentitySnapshot(
            capturedGeneration: 1,
            pid: 99,
            windowToken: "w1",
            elementToken: "e1",
            securityBlocked: false,
            accessibilityTrusted: true,
            postEventAccess: true,
            axObservation: .opaqueUnsupported
        )
        let pasteBackend = CommandMockBackend(snapshot: pasteSnap, selectedText: "你好")
        let pasteCoord = makeCommandCoordinator(backend: pasteBackend, http: http, rtText: "翻译成日文")
        let pasteProbe = CommandSelectionProbe(
            snapshot: .verifiedReadOnly(text: "你好"),
            capturedSnapshot: pasteSnap,
            isEditablePasteCandidate: true
        )
        let pasteOut = await runCommandTurn(pasteCoord, probe: pasteProbe, nowMs: 1_000)
        #expect(pasteOut == .pastedHID)

        await http.setReply("{}", status: 500)
        let failCoord = makeCommandCoordinator(backend: pasteBackend, http: http, rtText: "翻译成日文")
        let failProbe = CommandSelectionProbe(snapshot: .verifiedReadOnly(text: "你好"), capturedSnapshot: pasteSnap)
        let failOut = await runCommandTurn(failCoord, probe: failProbe, nowMs: 2_000)
        #expect(failOut == .deniedNoWrite(.cancelled))
    }

    @MainActor
    private func runCommandTurn(
        _ coord: DictationSessionCoordinator,
        probe: CommandSelectionProbe,
        nowMs: Int64
    ) async -> InsertionOutcome {
        coord.setPendingCommandProbe(probe)
        coord.handleShortcutEvent(.commandShortcutDown(hasReadableSelection: true, nowMs: nowMs))
        coord.handleShortcutEvent(.commandShortcutDown(hasReadableSelection: true, nowMs: nowMs + 250))
        return await coord.finishActiveSession(passesSpeechGate: true, pcmByteCount: 16_000)
    }

    @Test("command coordinator rejects empty instruction and disabled LLM without replacing selection")
    @MainActor
    func commandCoordinatorGuards() async {
        let snap = TargetIdentitySnapshot(
            capturedGeneration: 1,
            pid: 99,
            windowToken: "w1",
            elementToken: "e1",
            securityBlocked: false,
            accessibilityTrusted: true,
            postEventAccess: true,
            axObservation: .opaqueUnsupported
        )
        let backend = CommandMockBackend(snapshot: snap, selectedText: "你好")
        let emptyCoord = makeCommandCoordinator(backend: backend, http: CommandMockHTTP(), rtText: "")
        emptyCoord.setPendingCommandProbe(
            CommandSelectionProbe(snapshot: .verifiedReadOnly(text: "你好"), capturedSnapshot: snap)
        )
        emptyCoord.handleShortcutEvent(.commandShortcutDown(hasReadableSelection: true, nowMs: 0))
        emptyCoord.handleShortcutEvent(.commandShortcutDown(hasReadableSelection: true, nowMs: 200))
        let emptyOut = await emptyCoord.finishActiveSession(passesSpeechGate: true, pcmByteCount: 16_000)
        #expect(emptyOut == .deniedNoWrite(.cancelled))

        let offCoord = makeCommandCoordinator(
            backend: backend,
            http: CommandMockHTTP(),
            rtText: "翻译",
            llmEnabled: false
        )
        offCoord.setPendingCommandProbe(
            CommandSelectionProbe(snapshot: .verifiedReadOnly(text: "你好"), capturedSnapshot: snap)
        )
        offCoord.handleShortcutEvent(.commandShortcutDown(hasReadableSelection: true, nowMs: 0))
        offCoord.handleShortcutEvent(.commandShortcutDown(hasReadableSelection: true, nowMs: 200))
        let offOut = await offCoord.finishActiveSession(passesSpeechGate: true, pcmByteCount: 16_000)
        #expect(offOut == .deniedNoWrite(.cancelled))
    }
}

extension MicAndCommandModeTests {
    @Test("auto selection-aware dictation uses selection prompt and badge on primary hotkey")
    @MainActor
    func autoSelectionAwareFlow() async throws {
        let http = CommandMockHTTP()
        await http.setReply(#"{"text":"Hoy hace buen tiempo.","terms":[]}"#)
        let snap = TargetIdentitySnapshot(
            capturedGeneration: 1,
            pid: 99,
            windowToken: "w1",
            elementToken: "e1",
            securityBlocked: false,
            accessibilityTrusted: true,
            postEventAccess: true,
            axObservation: .opaqueUnsupported
        )
        let backend = CommandMockBackend(snapshot: snap, selectedText: "今天天气真好")
        let coord = makeCommandCoordinator(backend: backend, http: http, rtText: "把它改成西班牙语")
        coord.setPendingCommandProbe(CommandSelectionProbe(
            snapshot: .verifiedReadOnly(text: "今天天气真好"),
            capturedSnapshot: snap,
            isEditablePasteCandidate: true,
            isExplicitCommand: false
        ))
        coord.handleShortcutEvent(.uiStartTap)
        #expect(coord.isCommandModeActive && coord.islandVM.outputLanguageBadge == "选区·6字")
        coord.handleShortcutEvent(.uiStopTap)
        let outcome = await coord.finishActiveSession(passesSpeechGate: true, pcmByteCount: 16_000)
        #expect(outcome == .pastedHID)
        let body = await http.lastBody ?? Data()
        let json = try JSONSerialization.jsonObject(with: body) as? [String: Any]
        let sys = (json?["messages"] as? [[String: String]])?.first?["content"] ?? ""
        #expect(sys.contains("selection-aware"))
    }

    @MainActor
    private func makeCommandCoordinator(
        backend: CommandMockBackend,
        http: CommandMockHTTP,
        rtText: String,
        llmEnabled: Bool = true
    ) -> DictationSessionCoordinator {
        DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { QuillConfig(engineMode: .rtOnly, llmEnabled: llmEnabled, activationMode: .toggle) },
            snapshotProvider: { backend.snapshot },
            geometryProvider: { nil },
            realtimeClientFactory: { _, _ in CommandRT(text: rtText) },
            postProcessor: MagpieCleanupClient(transport: http),
            credentialProvider: CommandCreds()
        )
    }
}
