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

@Observable
@MainActor
public final class SettingsViewModel {
    public private(set) var config: QuillConfig
    public private(set) var permissions: PermissionsSnapshot
    public var statusMessage: String?

    private let store: any QuillConfigStoreProviding
    private let permissionsReader: @Sendable () -> PermissionsSnapshot
    private let micRequester: @Sendable () -> Void
    private let axPrompter: @Sendable () -> Void
    private let openSettings: @Sendable (PermissionAction) -> Void

    public init(
        store: any QuillConfigStoreProviding,
        permissionsReader: @escaping @Sendable () -> PermissionsSnapshot,
        micRequester: @escaping @Sendable () -> Void,
        axPrompter: @escaping @Sendable () -> Void,
        openSettings: @escaping @Sendable (PermissionAction) -> Void
    ) {
        self.store = store
        self.permissionsReader = permissionsReader
        self.micRequester = micRequester
        self.axPrompter = axPrompter
        self.openSettings = openSettings
        self.config = (try? store.loadConfig()) ?? QuillConfig()
        self.permissions = permissionsReader()
    }

    public func reload() {
        config = (try? store.loadConfig()) ?? config
        permissions = permissionsReader()
    }

    public func refreshPermissions() {
        permissions = permissionsReader()
    }

    public func applyConfig(key: String, value: String) {
        do {
            config = try store.updateConfig { cfg in
                try cfg.apply(key: key, value: value)
            }
            statusMessage = nil
        } catch {
            statusMessage = "\(error)"
        }
    }

    public func updatePrimaryShortcut(_ spec: ShortcutSpec) {
        do {
            config = try store.updateConfig { cfg in
                cfg.primaryShortcut = spec
            }
            statusMessage = nil
        } catch {
            statusMessage = "\(error)"
        }
    }

    public func updateCommandShortcut(_ spec: ShortcutSpec) {
        do {
            config = try store.updateConfig { cfg in
                cfg.commandShortcut = spec
            }
            statusMessage = nil
        } catch {
            statusMessage = "\(error)"
        }
    }

    public func handleMicrophoneButton() {
        let machine = PermissionsStateMachine(initial: permissions)
        switch machine.actionForMicrophoneButton() {
        case .requestMicrophoneAccess:
            micRequester()
        case .openMicrophoneSettings:
            openSettings(.openMicrophoneSettings)
        default:
            break
        }
        refreshPermissions()
    }

    public func handleAccessibilityButton() {
        let machine = PermissionsStateMachine(initial: permissions)
        switch machine.actionForAccessibilityButton() {
        case .promptAccessibilityTrust:
            axPrompter()
        default:
            break
        }
        refreshPermissions()
    }
}

@MainActor
public final class DictationSessionCoordinator {
    public let islandVM: IslandViewModel
    public let networkGuard: any NetworkRequestGuard
    public private(set) var lastInsertedText: String?
    public private(set) var lastOutcome: InsertionOutcome?

    private var shortcutController = ShortcutSessionController()
    private let insertionEngine: TextInsertionEngine
    private let configProvider: @Sendable () -> QuillConfig
    private let snapshotProvider: @Sendable () -> TargetIdentitySnapshot
    private let insertionBackend: any TextInsertionBackend
    private let geometryProvider: @Sendable () -> IslandVisualGeometry?
    private let pasteSettleDelay: @Sendable () -> Void
    private let restoreScheduler: @Sendable (@escaping @Sendable () -> Void) -> Void

    private var capturedSnapshot: TargetIdentitySnapshot?
    private var activeDemoEngine: DemoMockEngine?
    private var demoStepIndex = 0

    public init(
        islandVM: IslandViewModel = IslandViewModel(),
        networkGuard: any NetworkRequestGuard = RejectingNetworkGuard(),
        insertionEngine: TextInsertionEngine = TextInsertionEngine(),
        insertionBackend: any TextInsertionBackend,
        configProvider: @escaping @Sendable () -> QuillConfig,
        snapshotProvider: @escaping @Sendable () -> TargetIdentitySnapshot,
        geometryProvider: @escaping @Sendable () -> IslandVisualGeometry?,
        pasteSettleDelay: @escaping @Sendable () -> Void = {},
        restoreScheduler: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void = { $0() }
    ) {
        self.islandVM = islandVM
        self.networkGuard = networkGuard
        self.insertionEngine = insertionEngine
        self.configProvider = configProvider
        self.snapshotProvider = snapshotProvider
        self.insertionBackend = insertionBackend
        self.geometryProvider = geometryProvider
        self.pasteSettleDelay = pasteSettleDelay
        self.restoreScheduler = restoreScheduler
    }

    public var currentShortcutState: ShortcutSessionState {
        shortcutController.state
    }

    public var currentGeneration: UInt64 {
        shortcutController.sessionGeneration
    }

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

    public func finishActiveDemo() -> InsertionOutcome {
        guard let engine = activeDemoEngine else {
            return .deniedNoWrite(.cancelled)
        }
        islandVM.phase = .refining
        let text = engine.finalizedText()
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
        activeDemoEngine = nil
        capturedSnapshot = nil
        _ = shortcutController.handle(.sessionFinished)

        switch outcome {
        case .insertedAX, .pastedHID:
            lastInsertedText = text
            _ = islandVM.beginCollapse()
        case .deniedNoWrite(.securityBlocked):
            _ = islandVM.showFeedback(message: "安全输入已锁定 · 未自动写入", tone: .warning, geometry: geometryProvider())
        case .deniedNoWrite(.targetFocusChanged), .deniedNoWrite(.targetSnapshotDrifted):
            _ = islandVM.showFeedback(message: "焦点已切换 · 按 ⌥⌘V 粘贴", tone: .info, geometry: geometryProvider())
        case .deniedNoWrite(.permissionMissing):
            _ = islandVM.showFeedback(message: "缺少辅助功能权限 · 已暂存", tone: .warning, geometry: geometryProvider())
        default:
            _ = islandVM.showFeedback(message: "未能自动写入 · 结果已暂存", tone: .warning, geometry: geometryProvider())
        }
        return outcome
    }

    public func cancelActiveSession() {
        activeDemoEngine = nil
        capturedSnapshot = nil
        _ = shortcutController.handle(.escapeDown(isAutoRepeat: false))
        _ = islandVM.beginCollapse()
    }

    @discardableResult
    public func handleShortcutEvent(_ event: ShortcutEvent) -> ShortcutAction {
        let action = shortcutController.handle(event)
        switch action {
        case .startLocalBufferOnly:
            capturedSnapshot = snapshotProvider()
            _ = islandVM.beginPresentation(phase: .listeningCompact, geometry: geometryProvider())
        case .startNetworkSession, .promoteToLockedDictationAndConnect:
            beginDemoSession(isLatched: false)
        case .latchToHandsFree:
            if activeDemoEngine == nil {
                beginDemoSession(isLatched: true)
            } else {
                islandVM.isLatched = true
            }
        case .rejectCommandBeforeNetwork:
            activeDemoEngine = nil
            capturedSnapshot = nil
            let msg = "当前无可读选区 · 请从菜单触发剪贴板指令"
            _ = islandVM.showFeedback(message: msg, tone: .info, geometry: geometryProvider())
        case .abortAsComboKey, .discardAccidentalTap, .cancelImmediately:
            activeDemoEngine = nil
            capturedSnapshot = nil
            _ = islandVM.beginCollapse()
        case .finishAndTranscribe:
            _ = finishActiveDemo()
        default:
            break
        }
        return action
    }

    private func beginDemoSession(isLatched: Bool) {
        let config = configProvider()
        activeDemoEngine = DemoMockEngine(phrase: config.demoPhrase)
        demoStepIndex = 0
        let base = capturedSnapshot ?? snapshotProvider()
        capturedSnapshot = base.withGeneration(shortcutController.sessionGeneration)
        _ = islandVM.beginPresentation(phase: .listeningCompact, geometry: geometryProvider())
        islandVM.isLatched = isLatched
    }
}
