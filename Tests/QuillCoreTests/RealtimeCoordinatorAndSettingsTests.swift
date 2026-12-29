import Foundation
import QuillCore
import Testing

private final class FakeRealtimeClient: RealtimeDictationClient, @unchecked Sendable {
    private let lock = NSLock()
    var startError: Error?
    var finishResult: RealtimeTranscriptResult = .usable(text: "“你好  Quill ！”", completeness: .complete)
    var emitPreviewDuringFinish: RealtimeTranscriptPreview?
    private var storage: [String] = []
    var onPreview: (@Sendable (RealtimeTranscriptPreview) -> Void)?

    var events: [String] { lock.withLock { storage } }

    private func record(_ event: String) { lock.withLock { storage.append(event) } }

    func start() async throws {
        record("start")
        if let startError { throw startError }
        onPreview?(RealtimeTranscriptPreview(confirmed: "你好", hypothesis: "Quill"))
    }

    func appendPCM(_ data: Data) async { record("append:\(data.count)") }
    func commitSegment() async { record("commit") }

    func finish() async -> RealtimeTranscriptResult {
        record("finish")
        if let late = emitPreviewDuringFinish {
            onPreview?(late)
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return finishResult
    }

    func abort() async { record("abort") }
}

private final class InMemoryHotwordStore: HotwordStoreProviding, @unchecked Sendable {
    var vocab = HotwordVocabulary()
    var locked = false

    func loadVocabulary() throws -> HotwordVocabulary {
        if locked { throw ConfigError.lockTimeout }
        return vocab
    }

    func updateVocabulary(_ transform: (inout HotwordVocabulary) throws -> Void) throws -> HotwordVocabulary {
        if locked { throw ConfigError.lockTimeout }
        try transform(&vocab)
        return vocab
    }
}

@Suite("RealtimeCoordinatorAndSettings")
struct RealtimeCoordinatorAndSettingsTests {
    private static func makeSnapshot(generation: UInt64 = 0) -> TargetIdentitySnapshot {
        TargetIdentitySnapshot(
            capturedGeneration: generation,
            pid: 55,
            windowToken: "win",
            elementToken: "el",
            securityBlocked: false,
            accessibilityTrusted: true,
            postEventAccess: true,
            axObservation: .opaqueUnsupported
        )
    }

    @Test("rtOnly mode streams preview, normalizes final text, flushes tail before finish, and handles partial toast")
    @MainActor
    func rtOnlyCompleteAndPartial() async {
        let baseSnap = Self.makeSnapshot()
        let backend = FakeInsertionBackend(snapshot: baseSnap)
        let client = FakeRealtimeClient()
        let coordinator = DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { QuillConfig(engineMode: .rtOnly, activationMode: .hold) },
            snapshotProvider: { baseSnap },
            geometryProvider: { nil },
            engineRegistry: makeRealtimeRegistry { context in
                client.onPreview = context.onPreview
                return client
            },
            credentialSources: InMemorySpeechCredentialSources.withDefaultKey(),
            realtimeTransport: NoopCoreSpeechTransport()
        )

        _ = coordinator.handleShortcutEvent(.modifierPrimaryDown(nowMs: 0))
        _ = coordinator.handleShortcutEvent(.chordGraceTimeout(nowMs: 120))
        backend.generation = coordinator.currentGeneration
        backend.snapshot = Self.makeSnapshot(generation: coordinator.currentGeneration)
        #expect(coordinator.isRealtimeSessionActive)
        try? await Task.sleep(nanoseconds: 25_000_000)
        #expect(coordinator.islandVM.phase == .listeningExpanded)
        #expect(coordinator.islandVM.preview.combined.contains("你好"))
        coordinator.appendRealtimePCM(Data(repeating: 1, count: 640))
        coordinator.commitRealtimeSegment()
        _ = coordinator.handleShortcutEvent(.primaryUp(nowMs: 400, doubleTapEnabled: false))
        let outcome = await coordinator.finishActiveSession(tailPCM: Data(repeating: 2, count: 160))
        #expect(outcome == .pastedHID)
        #expect(coordinator.lastInsertedText == "你好 Quill！")
        let events = client.events
        let appendIdx = events.firstIndex(of: "append:160") ?? -1
        let finishIdx = events.firstIndex(of: "finish") ?? -1
        #expect(appendIdx >= 0 && finishIdx > appendIdx)

        client.finishResult = .usable(text: "已确认片段", completeness: .partial)
        _ = coordinator.handleShortcutEvent(.modifierPrimaryDown(nowMs: 900))
        _ = coordinator.handleShortcutEvent(.chordGraceTimeout(nowMs: 1_020))
        backend.generation = coordinator.currentGeneration
        backend.snapshot = Self.makeSnapshot(generation: coordinator.currentGeneration)
        _ = coordinator.handleShortcutEvent(.primaryUp(nowMs: 1_300, doubleTapEnabled: false))
        _ = await coordinator.finishActiveSession(tailPCM: nil, passesSpeechGate: true)
        if case .feedback(let message, .warning) = coordinator.islandVM.phase {
            #expect(message.contains("已保留"))
        } else {
            Issue.record("Expected partial warning toast")
        }
    }

    @Test("late preview emitted during finish does not reopen expanded island from refining")
    @MainActor
    func latePreviewIgnoredDuringRefining() async {
        let baseSnap = Self.makeSnapshot()
        let backend = FakeInsertionBackend(snapshot: baseSnap)
        let client = FakeRealtimeClient()
        let coordinator = DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { QuillConfig(engineMode: .rtOnly, activationMode: .hold) },
            snapshotProvider: { baseSnap },
            geometryProvider: { nil },
            engineRegistry: makeRealtimeRegistry { context in
                client.onPreview = context.onPreview
                return client
            },
            credentialSources: InMemorySpeechCredentialSources.withDefaultKey(),
            realtimeTransport: NoopCoreSpeechTransport()
        )
        var reopenedDuringFinish = false
        coordinator.onPhaseChanged = { [weak coordinator] in
            if coordinator?.currentShortcutState == .refining(isCommand: false),
               coordinator?.islandVM.phase == .listeningExpanded {
                reopenedDuringFinish = true
            }
        }
        _ = coordinator.handleShortcutEvent(.modifierPrimaryDown(nowMs: 0))
        _ = coordinator.handleShortcutEvent(.chordGraceTimeout(nowMs: 120))
        backend.generation = coordinator.currentGeneration
        backend.snapshot = Self.makeSnapshot(generation: coordinator.currentGeneration)
        try? await Task.sleep(nanoseconds: 25_000_000)
        client.emitPreviewDuringFinish = RealtimeTranscriptPreview(confirmed: "你好 Quill！", hypothesis: "")
        _ = coordinator.handleShortcutEvent(.primaryUp(nowMs: 400, doubleTapEnabled: false))
        let outcome = await coordinator.finishActiveSession(tailPCM: Data(repeating: 2, count: 160))
        #expect(outcome == .pastedHID)
        #expect(!reopenedDuringFinish)
    }

    @Test("rtOnly mode rejects missing keys and aborts silent speech gate")
    @MainActor
    func rtOnlyMissingKeyAndSilence() async {
        let baseSnap = Self.makeSnapshot()
        let backend = FakeInsertionBackend(snapshot: baseSnap)
        let creds = InMemorySpeechCredentialSources.withDefaultKey(nil)
        let client = FakeRealtimeClient()
        let coordinator = DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { QuillConfig(engineMode: .rtOnly, activationMode: .hold) },
            snapshotProvider: { baseSnap },
            geometryProvider: { nil },
            engineRegistry: makeRealtimeRegistry { _ in client },
            credentialSources: creds,
            realtimeTransport: NoopCoreSpeechTransport()
        )

        _ = coordinator.handleShortcutEvent(.modifierPrimaryDown(nowMs: 0))
        _ = coordinator.handleShortcutEvent(.chordGraceTimeout(nowMs: 120))
        #expect(!coordinator.isRealtimeSessionActive)
        _ = coordinator.handleShortcutEvent(.primaryUp(nowMs: 150, doubleTapEnabled: false))
        #expect(await coordinator.finishActiveSession() == .deniedNoWrite(.cancelled))

        creds.setKey("lky_ok")
        _ = coordinator.handleShortcutEvent(.modifierPrimaryDown(nowMs: 600))
        _ = coordinator.handleShortcutEvent(.chordGraceTimeout(nowMs: 720))
        _ = coordinator.handleShortcutEvent(.primaryUp(nowMs: 900, doubleTapEnabled: false))
        _ = await coordinator.finishActiveSession(passesSpeechGate: false, pcmByteCount: 0)
        #expect(client.events.contains("abort"))

        _ = coordinator.handleShortcutEvent(.modifierPrimaryDown(nowMs: 1_100))
        _ = coordinator.handleShortcutEvent(.chordGraceTimeout(nowMs: 1_220))
        _ = coordinator.handleShortcutEvent(.primaryUp(nowMs: 1_400, doubleTapEnabled: false))
        let silentLong = await coordinator.finishActiveSession(passesSpeechGate: false, pcmByteCount: 16_000)
        #expect(silentLong == .deniedNoWrite(.cancelled) && coordinator.islandVM.phase == .committed)

        client.finishResult = .usable(text: "低音量识别成功", completeness: .complete)
        _ = coordinator.handleShortcutEvent(.modifierPrimaryDown(nowMs: 1_600))
        _ = coordinator.handleShortcutEvent(.chordGraceTimeout(nowMs: 1_720))
        backend.generation = coordinator.currentGeneration
        backend.snapshot = Self.makeSnapshot(generation: coordinator.currentGeneration)
        coordinator.islandVM.preview = RealtimeTranscriptPreview(confirmed: "低音量", hypothesis: "")
        _ = coordinator.handleShortcutEvent(.primaryUp(nowMs: 1_900, doubleTapEnabled: false))
        let rescued = await coordinator.finishActiveSession(passesSpeechGate: false, pcmByteCount: 16_000)
        #expect(rescued == .pastedHID && coordinator.lastInsertedText == "低音量识别成功")
    }

    @Test("rtOnly preserves a higher-priority handshake rejection over a finish timeout")
    @MainActor
    func rtOnlyHandshakeRejectedAfterStop() async {
        let snap = Self.makeSnapshot()
        let client = FakeRealtimeClient()
        client.startError = TransportError.handshakeRejected(statusCode: 403, errorCode: "ip_not_allowed", message: nil)
        client.finishResult = .failed(makeStubFailure(stage: .finish, kind: .handshakeTimeout))
        let coordinator = DictationSessionCoordinator(
            insertionBackend: FakeInsertionBackend(snapshot: snap),
            configProvider: { QuillConfig(engineMode: .rtOnly) },
            snapshotProvider: { snap },
            geometryProvider: { nil },
            engineRegistry: makeRealtimeRegistry { _ in client },
            credentialSources: InMemorySpeechCredentialSources.withDefaultKey(),
            realtimeTransport: NoopCoreSpeechTransport()
        )

        coordinator.handleShortcutEvent(.uiStartTap)
        coordinator.handleShortcutEvent(.uiStopTap)
        let deadline = ContinuousClock.now + .seconds(2)
        while coordinator.islandVM.isConnecting && ContinuousClock.now < deadline { await Task.yield() }
        #expect(!coordinator.islandVM.isConnecting)
        #expect(coordinator.currentShortcutState == .refining(isCommand: false))
        #expect(await coordinator.finishActiveSession() == .deniedNoWrite(.cancelled))
        if case .feedback(let msg, .error) = coordinator.islandVM.phase {
            #expect(msg.contains("未获授权"))
        } else {
            Issue.record("Expected jargon-free IP authorization guidance")
        }
        #expect(coordinator.currentShortcutState == .idle)
    }

    @Test("rtOnly mode handles empty transcript, IP denial, timeout, and cancel")
    @MainActor
    func rtOnlyGatewayErrorsAndCancel() async {
        let baseSnap = Self.makeSnapshot()
        let backend = FakeInsertionBackend(snapshot: baseSnap)
        let client = FakeRealtimeClient()
        let coordinator = DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { QuillConfig(engineMode: .rtOnly, activationMode: .hold) },
            snapshotProvider: { baseSnap },
            geometryProvider: { nil },
            engineRegistry: makeRealtimeRegistry { _ in client },
            credentialSources: InMemorySpeechCredentialSources.withDefaultKey(),
            realtimeTransport: NoopCoreSpeechTransport()
        )

        client.finishResult = .empty
        _ = coordinator.handleShortcutEvent(.modifierPrimaryDown(nowMs: 1_200))
        _ = coordinator.handleShortcutEvent(.chordGraceTimeout(nowMs: 1_320))
        _ = coordinator.handleShortcutEvent(.primaryUp(nowMs: 1_500, doubleTapEnabled: false))
        #expect(await coordinator.finishActiveSession() == .deniedNoWrite(.cancelled))

        client.finishResult = .failed(makeStubFailure(stage: .handshake, kind: .accessDeniedIP, reason: .ipNotAllowed))
        _ = coordinator.handleShortcutEvent(.modifierPrimaryDown(nowMs: 1_800))
        _ = coordinator.handleShortcutEvent(.chordGraceTimeout(nowMs: 1_920))
        _ = coordinator.handleShortcutEvent(.primaryUp(nowMs: 2_100, doubleTapEnabled: false))
        #expect(await coordinator.finishActiveSession() == .deniedNoWrite(.cancelled))
        if case .feedback(let msg, .error) = coordinator.islandVM.phase {
            #expect(msg.contains("未获授权"))
        } else {
            Issue.record("Expected accessDeniedIP feedback")
        }

        client.startError = TransportError.handshakeTimeout
        _ = coordinator.handleShortcutEvent(.modifierPrimaryDown(nowMs: 2_400))
        _ = coordinator.handleShortcutEvent(.chordGraceTimeout(nowMs: 2_520))
        try? await Task.sleep(nanoseconds: 25_000_000)
        if case .feedback(let startMsg, .error) = coordinator.islandVM.phase {
            #expect(startMsg.contains("超时"))
        } else {
            Issue.record("Expected handshake timeout error toast")
        }
        #expect(coordinator.currentShortcutState == .idle)
        #expect(!coordinator.isRealtimeSessionActive)
        coordinator.cancelActiveSession()
        #expect(!coordinator.isRealtimeSessionActive)
    }

    @Test("SettingsViewModel manages provider credentials lifecycle, diagnostics, and probe execution")
    @MainActor
    func settingsCredentialFileAndProbe() async {
        let store = InMemoryConfigStore()
        let creds = InMemorySpeechCredentialSources.withDefaultKey(nil)
        let sink = InMemorySpeechDiagnosticsSink()
        sink.record(SpeechDiagnosticEvent(
            provider: .mai, stage: .connect, severity: .info, kind: .connectStarted, latencyMs: 12
        ))
        let sampleReport = SpeechProbeReport(
            provider: .mai,
            gatewayOrigin: "https://larky.hexly.ai",
            keySource: "file",
            maskedKey: "lky_1234****",
            realtime: ProbeCheckResult(status: "ok", latencyMs: 180),
            exitCodeValue: CLIExitCode.ok.rawValue
        )
        let perms = PermissionsSnapshot(
            microphone: .authorized, accessibilityTrusted: true, postEventAccess: true, hotkeyBackend: .hidTap
        )
        let settingsVM = SettingsViewModel(
            store: store,
            permissionsReader: { perms },
            micRequester: {},
            axPrompter: {},
            openSettings: { _ in },
            probeRunner: { _ in sampleReport },
            engineRegistry: makeStubSpeechRegistry(),
            credentialSources: creds,
            diagnostics: sink
        )

        #expect(settingsVM.activeProviderCredentialStatus == "未配置")
        #expect(settingsVM.formattedDiagnosticsLog().contains("connectStarted"))
        settingsVM.saveAPIKey("   ")
        #expect(settingsVM.keyFeedbackMessage?.contains("不能为空") == true)
        settingsVM.saveAPIKey("lky_12345678")
        #expect(settingsVM.activeProviderCredentialStatus.contains("file"))
        settingsVM.applyConfig(key: "larkyBaseURL", value: "https://larky.hexly.ai/mai")
        #expect(settingsVM.statusMessage == nil)
        settingsVM.applyConfig(key: "larkyBaseURL", value: "http://evil.example.com")
        #expect(settingsVM.statusMessage != nil)
        await settingsVM.runRealtimeProbe()
        #expect(settingsVM.probeReport == sampleReport && !settingsVM.isProbing)
        settingsVM.deleteAPIKey()
        #expect(settingsVM.activeProviderCredentialStatus == "未配置")
        creds.shouldThrow = true
        settingsVM.saveAPIKey("lky_fail")
        #expect(settingsVM.keyFeedbackMessage?.contains("保存失败") == true)
        settingsVM.deleteAPIKey()
        #expect(settingsVM.keyFeedbackMessage?.contains("清除失败") == true)
    }
}

extension RealtimeCoordinatorAndSettingsTests {
    @Test("records latency metrics and updates settings telemetry and hotwords")
    @MainActor
    func telemetryAndMetrics() {
        let store = InMemoryConfigStore()
        let hotwordStore = InMemoryHotwordStore()
        let settingsVM = SettingsViewModel(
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
            openSettings: { _ in },
            hotwordStore: hotwordStore
        )
        settingsVM.addHotword("Larky")
        #expect(settingsVM.hotwords == ["Larky"])
        hotwordStore.locked = true
        settingsVM.refreshHotwords()
        #expect(settingsVM.hotwords == ["Larky"] && settingsVM.statusMessage != nil)
        settingsVM.clearHotwords()
        #expect(settingsVM.hotwords == ["Larky"] && settingsVM.statusMessage != nil)
        hotwordStore.locked = false
        settingsVM.removeHotword("larky")
        #expect(settingsVM.statusMessage == nil)
        #expect(settingsVM.hotwords.isEmpty)
        settingsVM.addHotword("Quill")
        settingsVM.clearHotwords()
        #expect(settingsVM.hotwords.isEmpty)
        settingsVM.updateHotwordStatus("上次提取：候选 2 → 保留 1（Larky）")
        #expect(settingsVM.hotwordStatusText.contains("Larky"))
        settingsVM.updateTelemetry(warmStatus: "已预热", latencySummary: "复用 · 建连 0ms")
        #expect(settingsVM.warmStatusText == "已预热" && settingsVM.lastLatencySummary.contains("0ms"))
        let snap = Self.makeSnapshot()
        let coord = DictationSessionCoordinator(
            insertionBackend: FakeInsertionBackend(snapshot: snap),
            configProvider: { QuillConfig() },
            snapshotProvider: { snap },
            geometryProvider: { nil }
        )
        let metrics = RealtimeLatencyMetrics(connectMs: 0, firstTextMs: 220, finishMs: 260, reusedConnection: true)
        coord.recordLatencyMetrics(metrics)
        #expect(coord.lastLatencyMetrics == metrics)
    }
}
