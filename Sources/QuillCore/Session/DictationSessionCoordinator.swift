import Foundation
import Observation

public enum FeedbackTone: Sendable, Equatable {
    case info
    case warning
    case error
}

public enum IslandPhase: Sendable, Equatable {
    case hidden
    case listeningCompact
    case listeningExpanded
    case refining
    case committed
    case feedback(message: String, tone: FeedbackTone)
}

@Observable
@MainActor
public final class IslandViewModel {
    public var phase: IslandPhase = .hidden
    public var isLatched = false
    public var elapsedSeconds = 0
    public var spectrum: AudioSpectrumFrame = .silence
    public var preview = RealtimeTranscriptPreview()
    public var geometry: IslandVisualGeometry?
    public private(set) var mountGeneration: UInt64 = 0
    public private(set) var toastGeneration: UInt64 = 0

    public init() {}

    @discardableResult
    public func beginPresentation(phase: IslandPhase, geometry: IslandVisualGeometry?) -> UInt64 {
        mountGeneration &+= 1
        self.geometry = geometry
        self.phase = phase
        self.isLatched = false
        self.elapsedSeconds = 0
        self.preview = RealtimeTranscriptPreview()
        self.spectrum = .silence
        return mountGeneration
    }

    @discardableResult
    public func showFeedback(message: String, tone: FeedbackTone, geometry: IslandVisualGeometry?) -> UInt64 {
        mountGeneration &+= 1
        toastGeneration &+= 1
        self.geometry = geometry
        self.phase = .feedback(message: message, tone: tone)
        self.isLatched = false
        return toastGeneration
    }

    public func beginCollapse() -> UInt64 {
        phase = .committed
        return mountGeneration
    }

    public func finalizeTeardownIfCurrent(generation: UInt64) -> Bool {
        guard generation == mountGeneration, phase == .committed || phase == .hidden else {
            return false
        }
        phase = .hidden
        isLatched = false
        spectrum = .silence
        preview = RealtimeTranscriptPreview()
        return true
    }

    public func finalizeToastIfCurrent(toastGeneration: UInt64) -> Bool {
        guard toastGeneration == self.toastGeneration, case .feedback = phase else {
            return false
        }
        phase = .hidden
        return true
    }
}

public protocol NetworkRequestGuard: Sendable {
    var attemptCount: Int { get }
    func rejectOutboundRequest(endpoint: String) throws
}

public struct M1NetworkDisabledError: Error, Sendable, Equatable {
    public let endpoint: String

    public init(endpoint: String) {
        self.endpoint = endpoint
    }
}

public final class RejectingNetworkGuard: NetworkRequestGuard, @unchecked Sendable {
    public private(set) var attemptCount = 0

    public init() {}

    public func rejectOutboundRequest(endpoint: String) throws {
        attemptCount += 1
        throw M1NetworkDisabledError(endpoint: endpoint)
    }
}

public protocol RealtimeDictationClient: Sendable {
    func start() async throws
    func appendPCM(_ data: Data) async
    func commitSegment() async
    func finish() async -> RealtimeTranscriptResult
    func abort() async
}

extension MaiRealtimeStreamClient: RealtimeDictationClient {}

@MainActor
public final class DictationSessionCoordinator {
    public let islandVM: IslandViewModel
    public let networkGuard: any NetworkRequestGuard
    public private(set) var lastInsertedText: String?
    public private(set) var lastOutcome: InsertionOutcome?
    public private(set) var activeEngineMode: EngineMode?

    private var shortcutController = ShortcutSessionController()
    private let insertionEngine: TextInsertionEngine
    private let configProvider: @Sendable () -> QuillConfig
    private let snapshotProvider: @Sendable () -> TargetIdentitySnapshot
    private let insertionBackend: any TextInsertionBackend
    private let geometryProvider: @Sendable () -> IslandVisualGeometry?
    private let credentialProvider: (any LarkyCredentialProviding)?
    private let realtimeClientFactory: (
        @Sendable (MaiRealtimeConfig, @escaping @Sendable (RealtimeTranscriptPreview) -> Void)
        -> any RealtimeDictationClient
    )?
    private let pasteSettleDelay: @Sendable () -> Void
    private let restoreScheduler: @Sendable (@escaping @Sendable () -> Void) -> Void

    private var capturedSnapshot: TargetIdentitySnapshot?
    private var activeDemoEngine: DemoMockEngine?
    private var activeRealtimeClient: (any RealtimeDictationClient)?
    private var realtimeStartError: String?
    private var realtimeSessionToken: UInt64 = 0
    private var demoStepIndex = 0

    public init(
        islandVM: IslandViewModel = IslandViewModel(),
        networkGuard: any NetworkRequestGuard = RejectingNetworkGuard(),
        insertionEngine: TextInsertionEngine = TextInsertionEngine(),
        insertionBackend: any TextInsertionBackend,
        configProvider: @escaping @Sendable () -> QuillConfig,
        snapshotProvider: @escaping @Sendable () -> TargetIdentitySnapshot,
        geometryProvider: @escaping @Sendable () -> IslandVisualGeometry?,
        realtimeClientFactory: (
            @Sendable (MaiRealtimeConfig, @escaping @Sendable (RealtimeTranscriptPreview) -> Void)
            -> any RealtimeDictationClient
        )? = nil,
        pasteSettleDelay: @escaping @Sendable () -> Void = {},
        restoreScheduler: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void = { $0() },
        credentialProvider: (any LarkyCredentialProviding)? = nil
    ) {
        self.islandVM = islandVM
        self.networkGuard = networkGuard
        self.insertionEngine = insertionEngine
        self.configProvider = configProvider
        self.snapshotProvider = snapshotProvider
        self.insertionBackend = insertionBackend
        self.geometryProvider = geometryProvider
        self.credentialProvider = credentialProvider
        self.realtimeClientFactory = realtimeClientFactory
        self.pasteSettleDelay = pasteSettleDelay
        self.restoreScheduler = restoreScheduler
    }

    public var currentShortcutState: ShortcutSessionState { shortcutController.state }
    public var currentGeneration: UInt64 { shortcutController.sessionGeneration }
    public var isRealtimeSessionActive: Bool { activeEngineMode == .rtOnly && activeRealtimeClient != nil }

    public func startManualDemo() {
        beginDemoSession(isLatched: true)
    }

    public func advanceDemoPreviewStep() -> Bool {
        guard let engine = activeDemoEngine else { return false }
        let steps = engine.previewSteps()
        guard demoStepIndex < steps.count else { return false }
        let step = steps[demoStepIndex]
        demoStepIndex += 1
        islandVM.preview = step
        if configProvider().showLiveTranscript {
            islandVM.phase = .listeningExpanded
        }
        return true
    }

    public func updateSpectrum(_ frame: AudioSpectrumFrame) {
        if case .listeningCompact = islandVM.phase {
            islandVM.spectrum = frame
        } else if case .listeningExpanded = islandVM.phase {
            islandVM.spectrum = frame
        }
    }

    public func appendRealtimePCM(_ data: Data) {
        guard let client = activeRealtimeClient else { return }
        Task { await client.appendPCM(data) }
    }

    public func commitRealtimeSegment() {
        guard let client = activeRealtimeClient else { return }
        Task { await client.commitSegment() }
    }

    public func finishActiveDemo() -> InsertionOutcome {
        guard let engine = activeDemoEngine else { return .deniedNoWrite(.cancelled) }
        islandVM.phase = .refining
        let text = engine.finalizedText()
        let outcome = performInsertion(text: text)
        resetActiveSessionState()
        presentInsertionFeedback(outcome: outcome, text: text, partialWarning: false)
        return outcome
    }

    public func finishActiveSession(
        tailPCM: Data? = nil,
        passesSpeechGate: Bool = true,
        pcmByteCount: Int = 0
    ) async -> InsertionOutcome {
        guard activeEngineMode == .rtOnly else {
            return finishActiveDemo()
        }
        guard let client = activeRealtimeClient else {
            let msg = realtimeStartError ?? "实时连接尚未就绪"
            resetActiveSessionState()
            _ = islandVM.showFeedback(message: msg, tone: .error, geometry: geometryProvider())
            return .deniedNoWrite(.cancelled)
        }
        let token = realtimeSessionToken
        let hasCloudText = !islandVM.preview.combined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasEnoughAudio = pcmByteCount >= 6_400 // >= 200ms @ 16kHz Int16 mono
        // Never discard a live session when cloud ASR already produced text or substantial audio arrived.
        if !passesSpeechGate && !hasCloudText && !hasEnoughAudio {
            await client.abort()
            guard token == realtimeSessionToken else { return .deniedNoWrite(.cancelled) }
            resetActiveSessionState()
            _ = islandVM.showFeedback(message: "未检测到清晰语句", tone: .info, geometry: geometryProvider())
            return .deniedNoWrite(.cancelled)
        }
        if let tailPCM, !tailPCM.isEmpty {
            await client.appendPCM(tailPCM)
        }
        islandVM.phase = .refining
        let result = await client.finish()
        guard token == realtimeSessionToken else { return .deniedNoWrite(.cancelled) }
        return handleRealtimeResult(result)
    }

    public func cancelActiveSession() {
        let client = activeRealtimeClient
        resetActiveSessionState()
        if let client {
            Task { await client.abort() }
        }
        _ = shortcutController.handle(.escapeDown(isAutoRepeat: false))
        _ = islandVM.beginCollapse()
    }

    @discardableResult
    public func handleShortcutEvent(_ event: ShortcutEvent) -> ShortcutAction {
        let mode = configProvider().activationMode
        let action = shortcutController.handle(event, activationMode: mode)
        switch action {
        case .startLocalBufferOnly:
            capturedSnapshot = snapshotProvider()
            _ = islandVM.beginPresentation(phase: .listeningCompact, geometry: geometryProvider())
        case .startNetworkSession, .promoteToLockedDictationAndConnect:
            beginConfiguredSession(isLatched: false)
        case .latchToHandsFree:
            if activeDemoEngine == nil && activeRealtimeClient == nil {
                beginConfiguredSession(isLatched: true)
            } else {
                islandVM.isLatched = true
            }
        case .rejectCommandBeforeNetwork:
            cancelRunningClientOnly()
            let msg = "当前无可读选区 · 请从菜单触发剪贴板指令"
            _ = islandVM.showFeedback(message: msg, tone: .info, geometry: geometryProvider())
        case .abortAsComboKey, .discardAccidentalTap, .cancelImmediately:
            cancelRunningClientOnly()
            _ = islandVM.beginCollapse()
        case .finishAndTranscribe:
            if activeEngineMode == .demo {
                _ = finishActiveDemo()
            }
        default:
            break
        }
        return action
    }

    private func beginConfiguredSession(isLatched: Bool) {
        let config = configProvider()
        switch config.engineMode {
        case .demo:
            beginDemoSession(isLatched: isLatched)
        case .rtOnly, .batchOnly, .hybrid:
            // M2 strictly runs MAI-Transcribe-2-RT only; batch 2.5 and LLM land in M3.
            beginRealtimeSession(config: config, isLatched: isLatched)
        }
    }

    private func beginDemoSession(isLatched: Bool) {
        cancelRunningClientOnly()
        let config = configProvider()
        activeEngineMode = .demo
        activeDemoEngine = DemoMockEngine(phrase: config.demoPhrase)
        demoStepIndex = 0
        let base = capturedSnapshot ?? snapshotProvider()
        capturedSnapshot = base.withGeneration(shortcutController.sessionGeneration)
        _ = islandVM.beginPresentation(phase: .listeningCompact, geometry: geometryProvider())
        islandVM.isLatched = isLatched
    }

    private func beginRealtimeSession(config: QuillConfig, isLatched: Bool) {
        cancelRunningClientOnly()
        activeEngineMode = .rtOnly
        let base = capturedSnapshot ?? snapshotProvider()
        capturedSnapshot = base.withGeneration(shortcutController.sessionGeneration)
        guard let credentialProvider, let realtimeClientFactory else {
            abortToIdle()
            realtimeStartError = "实时引擎未配置"
            _ = islandVM.showFeedback(message: "实时引擎未配置", tone: .error, geometry: geometryProvider())
            return
        }
        let creds = credentialProvider.resolve(preferredBaseURL: config.larkyBaseURL)
        guard let apiKey = creds.apiKey, !apiKey.isEmpty else {
            abortToIdle()
            let msg = "未配置 Larky API Key · 请在偏好设置录入"
            realtimeStartError = msg
            _ = islandVM.showFeedback(message: msg, tone: .warning, geometry: geometryProvider())
            return
        }
        realtimeSessionToken &+= 1
        let token = realtimeSessionToken
        let rtConfig = MaiRealtimeConfig(baseURL: creds.baseURL, apiKey: apiKey)
        let client = realtimeClientFactory(rtConfig) { [weak self] prev in
            Task { @MainActor in
                guard let self, token == self.realtimeSessionToken else { return }
                self.islandVM.preview = prev
                if self.configProvider().showLiveTranscript && !prev.combined.isEmpty {
                    self.islandVM.phase = .listeningExpanded
                }
            }
        }
        activeRealtimeClient = client
        realtimeStartError = nil
        _ = islandVM.beginPresentation(phase: .listeningCompact, geometry: geometryProvider())
        islandVM.isLatched = isLatched
        Task { [weak self] in
            do {
                try await client.start()
            } catch {
                await MainActor.run {
                    guard let self, token == self.realtimeSessionToken else { return }
                    let msg = Self.formatRealtimeError("\(error)")
                    self.realtimeStartError = msg
                    _ = self.islandVM.showFeedback(message: msg, tone: .error, geometry: self.geometryProvider())
                }
            }
        }
    }

    private func handleRealtimeResult(_ result: RealtimeTranscriptResult) -> InsertionOutcome {
        switch result {
        case .usable(let rawText, let completeness):
            let text = TextNormalizer.cleanRealtimeOutput(rawText)
            guard !text.isEmpty else {
                resetActiveSessionState()
                _ = islandVM.showFeedback(message: "未检测到清晰语句", tone: .info, geometry: geometryProvider())
                return .deniedNoWrite(.cancelled)
            }
            let outcome = performInsertion(text: text)
            resetActiveSessionState()
            presentInsertionFeedback(outcome: outcome, text: text, partialWarning: completeness == .partial)
            return outcome
        case .empty:
            resetActiveSessionState()
            _ = islandVM.showFeedback(message: "未检测到清晰语句", tone: .info, geometry: geometryProvider())
            return .deniedNoWrite(.cancelled)
        case .failed(let reason):
            let msg = Self.formatRealtimeError(realtimeStartError ?? reason)
            resetActiveSessionState()
            _ = islandVM.showFeedback(message: msg, tone: .error, geometry: geometryProvider())
            return .deniedNoWrite(.cancelled)
        }
    }

    private func performInsertion(text: String) -> InsertionOutcome {
        let captured = (capturedSnapshot ?? snapshotProvider()).withGeneration(shortcutController.sessionGeneration)
        let outcome = insertionEngine.insert(
            text: text,
            captured: captured,
            mode: .dictation,
            backend: insertionBackend,
            settleDelay: pasteSettleDelay,
            scheduleRestore: restoreScheduler
        )
        lastOutcome = outcome
        return outcome
    }

    private func resetActiveSessionState() {
        realtimeSessionToken &+= 1
        activeDemoEngine = nil
        activeRealtimeClient = nil
        activeEngineMode = nil
        realtimeStartError = nil
        capturedSnapshot = nil
        _ = shortcutController.handle(.sessionFinished)
    }

    private func abortToIdle() {
        cancelRunningClientOnly()
        _ = shortcutController.handle(.escapeDown(isAutoRepeat: false))
    }

    private func cancelRunningClientOnly() {
        let client = activeRealtimeClient
        realtimeSessionToken &+= 1
        activeDemoEngine = nil
        activeRealtimeClient = nil
        activeEngineMode = nil
        realtimeStartError = nil
        capturedSnapshot = nil
        if let client {
            Task { await client.abort() }
        }
    }
}

extension DictationSessionCoordinator {
    func presentInsertionFeedback(outcome: InsertionOutcome, text: String, partialWarning: Bool) {
        switch outcome {
        case .insertedAX, .pastedHID:
            lastInsertedText = text
            if partialWarning {
                _ = islandVM.showFeedback(
                    message: "连接超时 · 已保留已确认片段",
                    tone: .warning,
                    geometry: geometryProvider()
                )
            } else {
                _ = islandVM.beginCollapse()
            }
        case .deniedNoWrite(.securityBlocked):
            _ = islandVM.showFeedback(message: "安全输入已锁定 · 未自动写入", tone: .warning, geometry: geometryProvider())
        case .deniedNoWrite(.targetFocusChanged), .deniedNoWrite(.targetSnapshotDrifted):
            _ = islandVM.showFeedback(message: "焦点已切换 · 按 ⌥⌘V 粘贴", tone: .info, geometry: geometryProvider())
        case .deniedNoWrite(.permissionMissing):
            _ = islandVM.showFeedback(message: "缺少辅助功能/发键权限 · 已暂存", tone: .warning, geometry: geometryProvider())
        case .deniedNoWrite(.unknownTarget):
            _ = islandVM.showFeedback(message: "未检测到活跃输入框 · 已暂存", tone: .warning, geometry: geometryProvider())
        case .abortedModifiersHeld:
            _ = islandVM.showFeedback(message: "请先松开快捷键修饰键 · 已暂存", tone: .warning, geometry: geometryProvider())
        case .heldOnClipboardUnverified:
            _ = islandVM.showFeedback(message: "输入框未确认写入 · 按 ⌥⌘V 粘贴", tone: .info, geometry: geometryProvider())
        default:
            _ = islandVM.showFeedback(message: "未能自动写入 · 结果已暂存", tone: .warning, geometry: geometryProvider())
        }
    }

    public static func formatRealtimeError(_ raw: String) -> String {
        if raw.contains("ip_not_allowed") {
            return "网关拦截 (403) · 请检查 IP/IPv6 白名单"
        }
        if raw.contains("401") || raw.contains("unauthorized") {
            return "API Key 无效 (401) · 请重新保存"
        }
        if raw.contains("missingAPIKey") || raw.contains("missing_api_key") || raw.contains("Missing") {
            return "未配置 Larky API Key"
        }
        if raw.contains("handshakeTimeout") || raw.contains("Timed out") {
            return "Larky 握手超时 · 请检查网络"
        }
        return "实时识别失败 · \(raw.prefix(40))"
    }
}
