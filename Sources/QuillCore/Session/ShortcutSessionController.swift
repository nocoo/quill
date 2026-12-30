import Foundation

public enum ShortcutSessionState: Sendable, Equatable {
    case idle
    case holdPendingChord
    case holdListening(isCommand: Bool)
    case awaitDoubleTap
    case latchedListening
    case refining(isCommand: Bool)
}

public enum ShortcutEvent: Sendable, Equatable {
    case modifierPrimaryDown(nowMs: Int64)
    case nonModifierPrimaryDown(nowMs: Int64)
    case commandShortcutDown(hasReadableSelection: Bool, nowMs: Int64)
    case commandShortcutUp(nowMs: Int64)
    case commandChordCompleted(hasReadableSelection: Bool, nowMs: Int64)
    case chordGraceTimeout(nowMs: Int64)
    case otherKeyOrMouse(nowMs: Int64)
    case primaryUp(nowMs: Int64, doubleTapEnabled: Bool)
    case doubleTapTimeout(usableSpeechMs: Double)
    case uiStartTap
    case uiStopTap
    case escapeDown(isAutoRepeat: Bool)
    case copyFeedbackShortcutDown(isAutoRepeat: Bool)
    case sessionFinished
}

public enum ShortcutAction: Sendable, Equatable {
    case none
    case startLocalBufferOnly(graceWindowMs: Int64)
    case startNetworkSession(isCommand: Bool, generation: UInt64)
    case rejectCommandBeforeNetwork
    case promoteToLockedDictationAndConnect(generation: UInt64)
    case ignoreLateCommandUpgrade
    case abortAsComboKey
    case armDoubleTapTimer(windowMs: Int64)
    case latchToHandsFree(generation: UInt64)
    case discardAccidentalTap
    case finishAndTranscribe(isCommand: Bool, generation: UInt64)
    case commitStreamingNow(generation: UInt64)
    case cancelImmediately(generation: UInt64)
}

public struct ShortcutSessionController: Sendable {
    public static let chordGraceWindowMs: Int64 = 120
    public static let doubleTapHoldMaxMs: Int64 = 300
    public static let doubleTapWindowMs: Int64 = 280
    public static let minUsableSpeechMs: Double = 180.0

    public private(set) var state: ShortcutSessionState = .idle
    public private(set) var sessionGeneration: UInt64 = 0
    private var pressedAtMs: Int64 = 0
    private var networkStartedForCurrentHold = false
    private var isCommandSession = false

    public init() {}

    public mutating func handle(
        _ event: ShortcutEvent,
        activationMode: ActivationMode = .hold,
        hasCommitablePreview: Bool = true
    ) -> ShortcutAction {
        if case .escapeDown(let isAutoRepeat) = event {
            return handleEscape(isAutoRepeat: isAutoRepeat)
        }
        switch state {
        case .idle:
            return handleIdle(event, activationMode: activationMode)
        case .holdPendingChord:
            return handlePendingChord(event, activationMode: activationMode)
        case .holdListening(let isCommand):
            return handleHoldListening(event, isCommand: isCommand)
        case .awaitDoubleTap:
            return handleAwaitDoubleTap(event)
        case .latchedListening:
            return handleLatched(event)
        case .refining(let isCommand):
            return handleRefining(event, isCommand: isCommand, hasCommitablePreview: hasCommitablePreview)
        }
    }

    private mutating func handleRefining(
        _ event: ShortcutEvent,
        isCommand: Bool,
        hasCommitablePreview: Bool
    ) -> ShortcutAction {
        if case .sessionFinished = event {
            state = .idle
            networkStartedForCurrentHold = false
            isCommandSession = false
            return .none
        }
        guard !isCommand, hasCommitablePreview else { return .none }
        switch event {
        case .modifierPrimaryDown, .nonModifierPrimaryDown, .uiStopTap:
            state = .idle
            networkStartedForCurrentHold = false
            return .commitStreamingNow(generation: sessionGeneration)
        default:
            return .none
        }
    }

    private mutating func handleIdle(_ event: ShortcutEvent, activationMode: ActivationMode) -> ShortcutAction {
        switch event {
        case .uiStartTap:
            return latchHandsFree()
        case .modifierPrimaryDown(let nowMs):
            pressedAtMs = nowMs
            networkStartedForCurrentHold = false
            state = .holdPendingChord
            return .startLocalBufferOnly(graceWindowMs: Self.chordGraceWindowMs)
        case .nonModifierPrimaryDown(let nowMs):
            if activationMode == .toggle {
                pressedAtMs = nowMs
                return latchHandsFree()
            }
            return startDictation(nowMs: nowMs)
        case .commandShortcutDown(let hasSelection, let nowMs):
            return handleCommandPrecheck(hasSelection: hasSelection, nowMs: nowMs, activationMode: activationMode)
        default:
            return .none
        }
    }

    private mutating func handlePendingChord(
        _ event: ShortcutEvent,
        activationMode: ActivationMode
    ) -> ShortcutAction {
        switch event {
        case .commandChordCompleted(let hasSelection, let nowMs):
            return handleCommandPrecheck(hasSelection: hasSelection, nowMs: nowMs, activationMode: activationMode)
        case .otherKeyOrMouse:
            state = .idle
            networkStartedForCurrentHold = false
            return .abortAsComboKey
        case .chordGraceTimeout:
            return activationMode == .toggle ? latchHandsFree() : promoteToLockedDictation()
        case .primaryUp(let nowMs, let doubleTapEnabled):
            if activationMode == .toggle {
                return latchHandsFree()
            }
            if !doubleTapEnabled {
                state = .idle
                networkStartedForCurrentHold = false
                return .discardAccidentalTap
            }
            return handlePrimaryUp(nowMs: nowMs, doubleTapEnabled: true, isCommand: false)
        default:
            return .none
        }
    }

    private mutating func handleHoldListening(_ event: ShortcutEvent, isCommand: Bool) -> ShortcutAction {
        switch event {
        case .uiStopTap:
            state = .refining(isCommand: isCommand)
            return .finishAndTranscribe(isCommand: isCommand, generation: sessionGeneration)
        case .commandShortcutUp:
            guard isCommand else { return .none }
            state = .refining(isCommand: true)
            return .finishAndTranscribe(isCommand: true, generation: sessionGeneration)
        case .commandChordCompleted:
            return .ignoreLateCommandUpgrade
        case .primaryUp(let nowMs, let doubleTapEnabled):
            return handlePrimaryUp(nowMs: nowMs, doubleTapEnabled: doubleTapEnabled, isCommand: isCommand)
        default:
            return .none
        }
    }

    private mutating func handleAwaitDoubleTap(_ event: ShortcutEvent) -> ShortcutAction {
        switch event {
        case .modifierPrimaryDown, .nonModifierPrimaryDown:
            return latchHandsFree()
        case .doubleTapTimeout(let usableSpeechMs):
            return handleDoubleTapTimeout(usableSpeechMs: usableSpeechMs)
        default:
            return .none
        }
    }

    private mutating func handleLatched(_ event: ShortcutEvent) -> ShortcutAction {
        switch event {
        case .modifierPrimaryDown, .nonModifierPrimaryDown, .commandShortcutDown, .uiStopTap:
            let wasCommand = isCommandSession
            state = .refining(isCommand: wasCommand)
            return .finishAndTranscribe(isCommand: wasCommand, generation: sessionGeneration)
        default:
            return .none
        }
    }

    private mutating func startDictation(nowMs: Int64) -> ShortcutAction {
        sessionGeneration &+= 1
        pressedAtMs = nowMs
        networkStartedForCurrentHold = true
        state = .holdListening(isCommand: false)
        return .startNetworkSession(isCommand: false, generation: sessionGeneration)
    }

    private mutating func handleCommandPrecheck(
        hasSelection: Bool,
        nowMs: Int64,
        activationMode: ActivationMode
    ) -> ShortcutAction {
        guard hasSelection else {
            state = .idle
            networkStartedForCurrentHold = false
            isCommandSession = false
            return .rejectCommandBeforeNetwork
        }
        sessionGeneration &+= 1
        pressedAtMs = nowMs
        networkStartedForCurrentHold = true
        isCommandSession = true
        if activationMode == .toggle {
            state = .latchedListening
            return .latchToHandsFree(generation: sessionGeneration)
        }
        state = .holdListening(isCommand: true)
        return .startNetworkSession(isCommand: true, generation: sessionGeneration)
    }

    private mutating func promoteToLockedDictation() -> ShortcutAction {
        sessionGeneration &+= 1
        networkStartedForCurrentHold = true
        state = .holdListening(isCommand: false)
        return .promoteToLockedDictationAndConnect(generation: sessionGeneration)
    }

    private mutating func handlePrimaryUp(nowMs: Int64, doubleTapEnabled: Bool, isCommand: Bool) -> ShortcutAction {
        let heldMs = max(0, nowMs - pressedAtMs)
        if !isCommand && doubleTapEnabled && heldMs <= Self.doubleTapHoldMaxMs {
            state = .awaitDoubleTap
            return .armDoubleTapTimer(windowMs: Self.doubleTapWindowMs)
        }
        if !networkStartedForCurrentHold {
            sessionGeneration &+= 1
            networkStartedForCurrentHold = true
        }
        state = .refining(isCommand: isCommand)
        return .finishAndTranscribe(isCommand: isCommand, generation: sessionGeneration)
    }

    private mutating func latchHandsFree() -> ShortcutAction {
        if !networkStartedForCurrentHold {
            sessionGeneration &+= 1
            networkStartedForCurrentHold = true
        }
        state = .latchedListening
        return .latchToHandsFree(generation: sessionGeneration)
    }

    private mutating func handleDoubleTapTimeout(usableSpeechMs: Double) -> ShortcutAction {
        // Never emit finishAndTranscribe when the 120ms grace window never started an engine.
        guard networkStartedForCurrentHold, usableSpeechMs >= Self.minUsableSpeechMs else {
            state = .idle
            networkStartedForCurrentHold = false
            return .discardAccidentalTap
        }
        state = .refining(isCommand: false)
        return .finishAndTranscribe(isCommand: false, generation: sessionGeneration)
    }

    private mutating func handleEscape(isAutoRepeat: Bool) -> ShortcutAction {
        guard !isAutoRepeat, state != .idle else {
            return .none
        }
        sessionGeneration &+= 1
        networkStartedForCurrentHold = false
        isCommandSession = false
        state = .idle
        return .cancelImmediately(generation: sessionGeneration)
    }
}
