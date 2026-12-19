import Foundation
import QuillCore
import Testing

private final class StubCredentialProvider: LarkyCredentialProviding, @unchecked Sendable {
    var resolved: ResolvedLarkyCredentials
    var saved: (key: String, origin: String)?
    var deletedOrigin: String?
    var shouldThrow = false

    init(resolved: ResolvedLarkyCredentials) {
        self.resolved = resolved
    }

    func resolve(preferredBaseURL: String) -> ResolvedLarkyCredentials {
        resolved
    }

    func saveKey(_ apiKey: String, forOrigin origin: String) throws {
        if shouldThrow { throw ConfigError.lockTimeout }
        saved = (apiKey, origin)
        resolved = ResolvedLarkyCredentials(baseURL: origin, apiKey: apiKey, source: .keychain)
    }

    func deleteKey(forOrigin origin: String) throws {
        if shouldThrow { throw ConfigError.lockTimeout }
        deletedOrigin = origin
        resolved = ResolvedLarkyCredentials(baseURL: origin, apiKey: nil, source: .unset)
    }
}

private final class FakeRealtimeClient: RealtimeDictationClient, @unchecked Sendable {
    private let lock = NSLock()
    var startError: Error?
    var finishResult: RealtimeTranscriptResult = .usable(text: "“你好  Quill ！”", completeness: .complete)
    var emitPreviewDuringFinish: RealtimeTranscriptPreview?
    private var storage: [String] = []
    var onPreview: (@Sendable (RealtimeTranscriptPreview) -> Void)?

    var events: [String] {
        lock.withLock { storage }
    }

    private func record(_ event: String) {
        lock.withLock { storage.append(event) }
    }

    func start() async throws {
        record("start")
        if let startError { throw startError }
        onPreview?(RealtimeTranscriptPreview(confirmed: "你好", hypothesis: "Quill"))
    }

    func appendPCM(_ data: Data) async {
        record("append:\(data.count)")
    }

    func commitSegment() async {
        record("commit")
    }

    func finish() async -> RealtimeTranscriptResult {
        record("finish")
        if let late = emitPreviewDuringFinish {
            onPreview?(late)
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return finishResult
    }

    func abort() async {
        record("abort")
    }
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
        let creds = StubCredentialProvider(
            resolved: ResolvedLarkyCredentials(baseURL: "https://larky.hexly.ai/mai", apiKey: "lky_1234", source: .envFile)
        )
        let client = FakeRealtimeClient()
        let coordinator = DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { QuillConfig(engineMode: .rtOnly, activationMode: .hold) },
            snapshotProvider: { baseSnap },
            geometryProvider: { nil },
            realtimeClientFactory: { _, onPreview in
                client.onPreview = onPreview
                return client
            },
            credentialProvider: creds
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
        let creds = StubCredentialProvider(
            resolved: ResolvedLarkyCredentials(baseURL: "https://larky.hexly.ai/mai", apiKey: "lky_1234", source: .envFile)
        )
        let client = FakeRealtimeClient()
        let coordinator = DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { QuillConfig(engineMode: .rtOnly, activationMode: .hold) },
            snapshotProvider: { baseSnap },
            geometryProvider: { nil },
            realtimeClientFactory: { _, onPreview in
                client.onPreview = onPreview
                return client
            },
            credentialProvider: creds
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
        let creds = StubCredentialProvider(
            resolved: ResolvedLarkyCredentials(baseURL: "https://larky.hexly.ai/mai", apiKey: nil, source: .unset)
        )
        let client = FakeRealtimeClient()
        let coordinator = DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { QuillConfig(engineMode: .rtOnly, activationMode: .hold) },
            snapshotProvider: { baseSnap },
            geometryProvider: { nil },
            realtimeClientFactory: { _, _ in client },
            credentialProvider: creds
        )

        _ = coordinator.handleShortcutEvent(.modifierPrimaryDown(nowMs: 0))
        _ = coordinator.handleShortcutEvent(.chordGraceTimeout(nowMs: 120))
        #expect(!coordinator.isRealtimeSessionActive)
        _ = coordinator.handleShortcutEvent(.primaryUp(nowMs: 150, doubleTapEnabled: false))
        #expect(await coordinator.finishActiveSession() == .deniedNoWrite(.cancelled))

        creds.resolved = ResolvedLarkyCredentials(
            baseURL: "https://larky.hexly.ai/mai",
            apiKey: "lky_ok",
            source: .keychain
        )
        _ = coordinator.handleShortcutEvent(.modifierPrimaryDown(nowMs: 600))
        _ = coordinator.handleShortcutEvent(.chordGraceTimeout(nowMs: 720))
        _ = coordinator.handleShortcutEvent(.primaryUp(nowMs: 900, doubleTapEnabled: false))
        _ = await coordinator.finishActiveSession(passesSpeechGate: false, pcmByteCount: 0)
        #expect(client.events.contains("abort"))

        // Silence longer than 200ms without cloud preview must abort immediately without entering refining/LLM.
        _ = coordinator.handleShortcutEvent(.modifierPrimaryDown(nowMs: 1_100))
        _ = coordinator.handleShortcutEvent(.chordGraceTimeout(nowMs: 1_220))
        _ = coordinator.handleShortcutEvent(.primaryUp(nowMs: 1_400, doubleTapEnabled: false))
        let silentLong = await coordinator.finishActiveSession(passesSpeechGate: false, pcmByteCount: 16_000)
        #expect(silentLong == .deniedNoWrite(.cancelled) && coordinator.islandVM.phase == .committed)

        // Low-RMS speech with already-streamed cloud preview must NOT be aborted locally.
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

    @Test("rtOnly preserves a late handshake rejection over the finish timeout")
    @MainActor
    func rtOnlyHandshakeRejectedAfterStop() async {
        let snap = Self.makeSnapshot()
        let client = FakeRealtimeClient()
        client.startError = TransportError.handshakeRejected(statusCode: 403, errorCode: "ip_not_allowed", message: nil)
        client.finishResult = .failed("handshakeTimeout")
        let coordinator = DictationSessionCoordinator(
            insertionBackend: FakeInsertionBackend(snapshot: snap),
            configProvider: { QuillConfig(engineMode: .rtOnly) },
            snapshotProvider: { snap },
            geometryProvider: { nil },
            realtimeClientFactory: { _, _ in client },
            credentialProvider: StubCredentialProvider(
                resolved: ResolvedLarkyCredentials(baseURL: "https://example.test", apiKey: "stub", source: .envFile)
            )
        )

        coordinator.handleShortcutEvent(.uiStartTap)
        coordinator.handleShortcutEvent(.uiStopTap)
        let deadline = ContinuousClock.now + .seconds(2)
        while coordinator.islandVM.isConnecting && ContinuousClock.now < deadline { await Task.yield() }
        #expect(!coordinator.islandVM.isConnecting)
        #expect(coordinator.currentShortcutState == .refining(isCommand: false))
        #expect(await coordinator.finishActiveSession() == .deniedNoWrite(.cancelled))
        let message = DictationSessionCoordinator.formatRealtimeError("ip_not_allowed")
        #expect(coordinator.islandVM.phase == .feedback(message: message, tone: .error))
        #expect(coordinator.currentShortcutState == .idle)
    }

    @Test("rtOnly mode handles empty transcript, 403, timeout, and cancel")
    @MainActor
    func rtOnlyGatewayErrorsAndCancel() async {
        let baseSnap = Self.makeSnapshot()
        let backend = FakeInsertionBackend(snapshot: baseSnap)
        let creds = StubCredentialProvider(
            resolved: ResolvedLarkyCredentials(baseURL: "https://larky.hexly.ai/mai", apiKey: "lky_ok", source: .keychain)
        )
        let client = FakeRealtimeClient()
        let coordinator = DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { QuillConfig(engineMode: .rtOnly, activationMode: .hold) },
            snapshotProvider: { baseSnap },
            geometryProvider: { nil },
            realtimeClientFactory: { _, _ in client },
            credentialProvider: creds
        )

        client.finishResult = .empty
        _ = coordinator.handleShortcutEvent(.modifierPrimaryDown(nowMs: 1_200))
        _ = coordinator.handleShortcutEvent(.chordGraceTimeout(nowMs: 1_320))
        _ = coordinator.handleShortcutEvent(.primaryUp(nowMs: 1_500, doubleTapEnabled: false))
        #expect(await coordinator.finishActiveSession() == .deniedNoWrite(.cancelled))

        client.finishResult = .failed("ip_not_allowed")
        _ = coordinator.handleShortcutEvent(.modifierPrimaryDown(nowMs: 1_800))
        _ = coordinator.handleShortcutEvent(.chordGraceTimeout(nowMs: 1_920))
        _ = coordinator.handleShortcutEvent(.primaryUp(nowMs: 2_100, doubleTapEnabled: false))
        #expect(await coordinator.finishActiveSession() == .deniedNoWrite(.cancelled))
        if case .feedback(let msg, .error) = coordinator.islandVM.phase {
            #expect(msg.contains("403"))
        } else {
            Issue.record("Expected 403 error feedback")
        }

        #expect(DictationSessionCoordinator.formatRealtimeError("401 unauthorized").contains("401"))
        #expect(DictationSessionCoordinator.formatRealtimeError("missingAPIKey").contains("API Key"))
        #expect(DictationSessionCoordinator.formatRealtimeError("handshakeTimeout").contains("超时"))
        #expect(DictationSessionCoordinator.formatRealtimeError("other").contains("other"))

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

    @Test("SettingsViewModel manages Larky URL, Keychain key lifecycle, and probe execution")
    @MainActor
    func settingsKeychainAndProbe() async {
        let store = InMemoryConfigStore()
        let creds = StubCredentialProvider(
            resolved: ResolvedLarkyCredentials(baseURL: "https://larky.hexly.ai/mai", apiKey: nil, source: .unset)
        )
        let sampleReport = LarkyProbeReport(
            gatewayOrigin: "https://larky.hexly.ai",
            keySource: "keychain",
            maskedKey: "lky_1234****",
            maiRealtime: ProbeCheckResult(status: "ok", latencyMs: 180),
            exitCodeValue: CLIExitCode.ok.rawValue
        )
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
            probeRunner: { _ in sampleReport },
            credentialProvider: creds
        )

        #expect(settingsVM.larkyKeyStatus == "未配置")
        settingsVM.saveLarkyAPIKey("   ")
        #expect(settingsVM.keyFeedbackMessage?.contains("不能为空") == true)
        settingsVM.saveLarkyAPIKey("lky_12345678")
        #expect(creds.saved?.origin == "https://larky.hexly.ai")
        #expect(settingsVM.larkyKeyStatus.contains("keychain"))
        settingsVM.applyConfig(key: "larkyBaseURL", value: "https://larky.hexly.ai/mai")
        #expect(settingsVM.statusMessage == nil)
        settingsVM.applyConfig(key: "larkyBaseURL", value: "http://evil.example.com")
        #expect(settingsVM.statusMessage != nil)
        await settingsVM.runRealtimeProbe()
        #expect(settingsVM.probeReport == sampleReport && !settingsVM.isProbing)
        settingsVM.deleteLarkyAPIKey()
        #expect(settingsVM.larkyKeyStatus == "未配置")
        creds.shouldThrow = true
        settingsVM.saveLarkyAPIKey("lky_fail")
        #expect(settingsVM.keyFeedbackMessage?.contains("保存失败") == true)
        settingsVM.deleteLarkyAPIKey()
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
