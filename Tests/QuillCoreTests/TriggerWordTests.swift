import Foundation
@testable import QuillCore
@testable import QuillPlatform
import Testing

private final class TriggerMockBackend: TextInsertionBackend, @unchecked Sendable {
    let snapshot: TargetIdentitySnapshot
    var events: [String] = []

    init(snapshot: TargetIdentitySnapshot) {
        self.snapshot = snapshot
    }

    func currentGeneration() -> UInt64 { snapshot.capturedGeneration }
    func liveSnapshot() -> TargetIdentitySnapshot { snapshot }
    func performAXReplace(text: String, originalUnits: [UInt16], range: CheckedRange) -> AXWriteOutcome {
        events.append("ax:\(text)")
        return .inserted
    }
    func waitForModifiersClear(timeoutMs: Int) -> Bool { true }
    func readPasteboard() -> PasteboardSnapshot { PasteboardSnapshot(byteCount: 0, text: nil, changeCount: 1) }
    func writeTransientPasteboard(
        text: String,
        sessionUUID: String,
        expectedOwnership: PasteboardOwnership?
    ) -> PasteboardWriteResult {
        events.append("pb:\(text)")
        return .wrote(changeCount: 2)
    }
    @discardableResult
    func restorePasteboard(
        _ snapshot: PasteboardSnapshot,
        expectedOwnership: PasteboardOwnership?
    ) -> PasteboardRestoreResult { .restored }
    func beforePasteKeyDown() {}
    func postCommandDown() -> Bool { true }
    func postVKeyPress() -> Bool { events.append("vPress"); return true }
    func postCommandUp() {}
    func holdFallbackText(_ text: String, reason: String) { events.append("held:\(reason)") }
}

private struct TriggerRTStub: RealtimeDictationClient {
    let text: String
    func start() async throws {}
    func appendPCM(_ data: Data) async {}
    func commitSegment() async {}
    func finish() async -> RealtimeTranscriptResult { .usable(text: text, completeness: .complete) }
    func abort() async {}
}

private struct TriggerCredsStub: LarkyCredentialProviding {
    func resolve(preferredBaseURL: String) -> ResolvedLarkyCredentials {
        ResolvedLarkyCredentials(baseURL: preferredBaseURL, apiKey: "lky_trig", source: .envFile)
    }
    func saveKey(_ apiKey: String, forOrigin origin: String) throws {}
    func deleteKey(forOrigin origin: String) throws {}
}

private actor TriggerMockExecutor: TriggerCommandExecuting {
    var calls: [(TriggerWordRule, String)] = []
    var result = TriggerCommandResult(succeeded: true, exitCode: 0, detail: "ok")

    func setResult(_ value: TriggerCommandResult) {
        result = value
    }

    func execute(rule: TriggerWordRule, payload: String) async -> TriggerCommandResult {
        calls.append((rule, payload))
        return result
    }
}

@Suite("TriggerWord")
struct TriggerWordTests {
    @Test("matcher honors longest phrase, ASCII word boundaries, separators, CJK, and enabled flag")
    func matcherRules() {
        let orca = TriggerWordRule(id: "1", phrase: "orca", executable: "orca", arguments: ["--text={text}"])
        let orcaBot = TriggerWordRule(id: "2", phrase: "orca bot", executable: "orca", arguments: [])
        let cjk = TriggerWordRule(id: "3", phrase: "发给助理", executable: "echo", arguments: ["{text}"])
        let off = TriggerWordRule(id: "4", phrase: "muted", executable: "echo", enabled: false)
        let rules = [orca, orcaBot, cjk, off]

        #expect(TriggerWordMatcher.match(transcript: "Orca，帮我查一下今天的日志", rules: rules)
            == TriggerMatch(rule: orca, payload: "帮我查一下今天的日志"))
        #expect(TriggerWordMatcher.match(transcript: "orca bot: hello", rules: rules)
            == TriggerMatch(rule: orcaBot, payload: "hello"))
        #expect(TriggerWordMatcher.match(transcript: "orcastrate this", rules: rules) == nil)
        #expect(TriggerWordMatcher.match(transcript: "Orca", rules: rules) == nil)
        #expect(TriggerWordMatcher.match(transcript: "Orca,   ", rules: rules) == nil)
        #expect(TriggerWordMatcher.match(transcript: "发给助理：记得开会", rules: rules)
            == TriggerMatch(rule: cjk, payload: "记得开会"))
        #expect(TriggerWordMatcher.match(transcript: "muted hello", rules: rules) == nil)

        let vocab = TriggerWordMatcher.effectiveVocabulary(base: ["Swift", "ORCA"], triggerWords: rules)
        #expect(vocab == ["orca", "orca bot", "发给助理", "Swift"])
    }

    @Test("argument builder replaces placeholders safely without splitting spaces and round-trips quotes")
    func argumentBuilderAndValidation() throws {
        let rule = TriggerWordRule(
            phrase: "orca",
            executable: "orca",
            arguments: ["agent", "send", "orca_session_id:abc", "--text={text}", "--json"]
        )
        let built = TriggerArgumentBuilder.buildArguments(rule: rule, payload: "hello $(rm -rf /); 'world'")
        #expect(built == ["agent", "send", "orca_session_id:abc", "--text=hello $(rm -rf /); 'world'", "--json"])

        let parsed = TriggerArgumentBuilder.parseArgumentsLine(#"agent send "my bot" '--text={text}' a\ b"#)
        #expect(parsed == ["agent", "send", "my bot", "--text={text}", "a b"])
        #expect(TriggerArgumentBuilder.parseArgumentsLine(#"agent "unclosed"#) == nil)
        #expect(TriggerArgumentBuilder.parseArgumentsLine(#"trailing\"#) == nil)
        let formatted = TriggerArgumentBuilder.formatArgumentsLine(["send", "my bot", "a'b"])
        #expect(formatted == "send 'my bot' 'a'\\''b'")

        try rule.validate()
        let badExec = TriggerWordRule(phrase: "x", executable: "echo\nbad")
        #expect(throws: ConfigError.self) { try badExec.validate() }
        let badTimeout = TriggerWordRule(phrase: "x", executable: "echo", timeoutMs: 100)
        #expect(throws: ConfigError.self) { try badTimeout.validate() }
        let badPhrase = TriggerWordRule(phrase: " ", executable: "echo")
        #expect(throws: ConfigError.self) { try badPhrase.validate() }
        #expect(TriggerStdinMode.none.title == "{text} 参数" && TriggerStdinMode.transcript.title == "标准输入 stdin")
    }

    @Test("runner executes direct binaries safely, passes stdin, strips API key, and times out")
    func commandRunnerExecution() async {
        let env = TriggerCommandRunner.sanitizedEnvironment(from: [
            "LARKY_API_KEY": "secret",
            "PATH": "/custom/bin"
        ])
        #expect(env["LARKY_API_KEY"] == nil && env["QUILL"] == "1")
        #expect(env["PATH"]?.contains("/usr/local/bin") == true)
        #expect(TriggerCommandRunner.resolveExecutable("sh", environment: ["PATH": "/bin"])?.path == "/bin/sh")
        #expect(TriggerCommandRunner.resolveExecutable("/nonexistent/quill-bin") == nil)
        #expect(TriggerCommandRunner.resolveExecutable("bad name") == nil)

        let runner = TriggerCommandRunner()
        let echoRule = TriggerWordRule(phrase: "e", executable: "/bin/echo", arguments: ["msg:{text}"])
        let echoRes = await runner.execute(rule: echoRule, payload: "hello world")
        #expect(echoRes.succeeded && echoRes.detail == "msg:hello world")

        let stdinRule = TriggerWordRule(phrase: "c", executable: "/bin/cat", stdinMode: .transcript)
        let stdinRes = await runner.execute(rule: stdinRule, payload: "来自 stdin 的消息")
        #expect(stdinRes.succeeded && stdinRes.detail == "来自 stdin 的消息")

        let missingRule = TriggerWordRule(phrase: "m", executable: "/nonexistent/quill-bin")
        let missingRes = await runner.execute(rule: missingRule, payload: "hi")
        #expect(!missingRes.succeeded && missingRes.launchFailed)

        let slowRule = TriggerWordRule(phrase: "s", executable: "/bin/sleep", arguments: ["5"], timeoutMs: 1_000)
        let slowRes = await runner.execute(rule: slowRule, payload: "")
        #expect(!slowRes.succeeded && slowRes.timedOut)

        let failRule = TriggerWordRule(phrase: "f", executable: "/usr/bin/false")
        let failRes = await runner.execute(rule: failRule, payload: "hi")
        #expect(!failRes.succeeded && failRes.exitCode == 1)
    }

    @Test("SettingsViewModel manages trigger word CRUD and persists validation")
    @MainActor
    func settingsVMTriggerCRUD() {
        let rule = TriggerWordRule(id: "orca-1", phrase: "orca", executable: "orca", arguments: ["--text={text}"])
        let store = InMemoryConfigStore()
        let vm = SettingsViewModel(
            store: store,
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
            openSettings: { _ in }
        )
        vm.upsertTriggerWord(rule)
        #expect(vm.config.triggerWords == [rule])
        vm.toggleTriggerWord(id: rule.id, enabled: false)
        #expect(vm.config.triggerWords.first?.enabled == false)
        vm.toggleTriggerWord(id: rule.id, enabled: true)
        var updated = rule
        updated.arguments = ["send", "{text}"]
        vm.upsertTriggerWord(updated)
        #expect(vm.config.triggerWords.first?.arguments == ["send", "{text}"])
        vm.removeTriggerWord(id: rule.id)
        #expect(vm.config.triggerWords.isEmpty)
        #expect(vm.config.soundEffectsEnabled)
        vm.applyConfig(key: "soundEffectsEnabled", value: "false")
        #expect(!vm.config.soundEffectsEnabled)
    }

    @Test("coordinator dispatches trigger word without cursor insertion and surfaces success or failure")
    @MainActor
    func coordinatorTriggerDispatch() async {
        let rule = TriggerWordRule(id: "orca-1", phrase: "orca", executable: "orca", arguments: ["send", "{text}"])
        let cfg = QuillConfig(engineMode: .rtOnly, llmEnabled: false, triggerWords: [rule])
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
        let backend = TriggerMockBackend(snapshot: snap)
        let executor = TriggerMockExecutor()
        var completed = 0
        let coord = makeTriggerCoordinator(backend: backend, cfg: cfg, executor: executor, rtText: "Orca，测试一下")
        coord.onTriggerCompleted = { completed += 1 }
        coord.handleShortcutEvent(.uiStartTap)
        coord.handleShortcutEvent(.uiStopTap)
        _ = await coord.finishActiveSession(passesSpeechGate: true, pcmByteCount: 16_000)
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(backend.events.isEmpty && completed == 1)
        #expect(await executor.calls.first?.1 == "测试一下")
        #expect(coord.islandVM.pendingCopyText == "测试一下")

        await executor.setResult(TriggerCommandResult(succeeded: false, exitCode: 1, detail: "boom"))
        let failCoord = makeTriggerCoordinator(backend: backend, cfg: cfg, executor: executor, rtText: "Orca，失败路径")
        failCoord.handleShortcutEvent(.uiStartTap)
        failCoord.handleShortcutEvent(.uiStopTap)
        _ = await failCoord.finishActiveSession(passesSpeechGate: true, pcmByteCount: 16_000)
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(failCoord.islandVM.pendingCopyText == "失败路径")
        if case .feedback(let msg, .error) = failCoord.islandVM.phase {
            #expect(msg.contains("boom"))
        } else {
            Issue.record("Expected error feedback toast")
        }
    }

    @MainActor
    private func makeTriggerCoordinator(
        backend: TriggerMockBackend,
        cfg: QuillConfig,
        executor: TriggerMockExecutor,
        rtText: String
    ) -> DictationSessionCoordinator {
        DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { cfg },
            snapshotProvider: { backend.snapshot },
            geometryProvider: { nil },
            realtimeClientFactory: { _, _ in TriggerRTStub(text: rtText) },
            triggerCommandExecutor: executor,
            credentialProvider: TriggerCredsStub()
        )
    }
}
