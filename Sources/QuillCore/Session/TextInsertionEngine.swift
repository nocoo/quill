import Foundation

public struct CheckedRange: Sendable, Equatable {
    public let location: Int
    public let length: Int
    public var end: Int { location + length }
    public var isEmpty: Bool { length == 0 }
    public var swiftRange: Range<Int> { location..<end }

    public init(location: Int, length: Int) {
        self.location = location
        self.length = length
    }
}

public enum UTF16RangeValidator {
    public static let cfNotFound = -1

    private static func isTrailSurrogate(_ unit: UInt16) -> Bool {
        unit >= 0xDC00 && unit <= 0xDFFF
    }

    public static func validate(
        location: Int,
        length: Int,
        units: [UInt16],
        requireNonEmpty: Bool
    ) -> CheckedRange? {
        guard location != cfNotFound, length != cfNotFound else { return nil }
        let count = units.count
        guard location >= 0, location <= count else { return nil }
        guard length >= 0, length <= count - location else { return nil }
        if requireNonEmpty && length == 0 {
            return nil
        }
        let end = location + length
        if location < count && isTrailSurrogate(units[location]) {
            return nil
        }
        if end > 0 && end < count && isTrailSurrogate(units[end]) {
            return nil
        }
        return CheckedRange(location: location, length: length)
    }

    public static func validateRangeOnly(location: Int, length: Int) -> CheckedRange? {
        guard location != cfNotFound, length != cfNotFound else { return nil }
        guard location >= 0, length >= 0, location <= Int.max - length else { return nil }
        return CheckedRange(location: location, length: length)
    }

    public static func sliceEquals(units: [UInt16], range: CheckedRange, expected: String) -> Bool {
        let slice = Array(units[range.swiftRange])
        return slice == Array(expected.utf16)
    }
}

public enum AXObservationState: Sendable, Equatable {
    case observedText(fullUnits: [UInt16], checkedRange: CheckedRange, supportsDirectAXWrite: Bool)
    case observedRangeOnly(checkedRange: CheckedRange)
    case opaqueUnsupported
    case unreadableOrInconsistent
}

public struct TargetIdentitySnapshot: Sendable, Equatable {
    public let capturedGeneration: UInt64
    public let pid: Int32
    public let windowToken: String?
    public let elementToken: String?
    public let securityBlocked: Bool
    public let accessibilityTrusted: Bool
    public let postEventAccess: Bool
    public let axObservation: AXObservationState

    public init(
        capturedGeneration: UInt64,
        pid: Int32,
        windowToken: String?,
        elementToken: String?,
        securityBlocked: Bool,
        accessibilityTrusted: Bool,
        postEventAccess: Bool,
        axObservation: AXObservationState
    ) {
        self.capturedGeneration = capturedGeneration
        self.pid = pid
        self.windowToken = windowToken
        self.elementToken = elementToken
        self.securityBlocked = securityBlocked
        self.accessibilityTrusted = accessibilityTrusted
        self.postEventAccess = postEventAccess
        self.axObservation = axObservation
    }

    public func withGeneration(_ generation: UInt64) -> TargetIdentitySnapshot {
        TargetIdentitySnapshot(
            capturedGeneration: generation,
            pid: pid,
            windowToken: windowToken,
            elementToken: elementToken,
            securityBlocked: securityBlocked,
            accessibilityTrusted: accessibilityTrusted,
            postEventAccess: postEventAccess,
            axObservation: axObservation
        )
    }
}

public enum InsertionMode: Sendable, Equatable {
    case dictation
    case command(expectedSelectedText: String)
}

public enum WriteDenialReason: Sendable, Equatable {
    case cancelled
    case securityBlocked
    case permissionMissing
    case unknownTarget
    case targetFocusChanged
    case targetSnapshotDrifted
    case commandReplacementUnprovable
}

public enum WriteAuthorization: Sendable, Equatable {
    case denied(WriteDenialReason)
    case authorizedCommandAXOnly
    case authorizedDictationAXPreferred
    case authorizedDictationPasteChannelB
}

public enum AXWriteOutcome: Sendable, Equatable {
    case inserted
    case notInserted
    case unverified
}

public enum InsertionOutcome: Sendable, Equatable {
    case insertedAX
    case pastedHID
    case deniedNoWrite(WriteDenialReason)
    case heldOnClipboardUnverified
    case abortedModifiersHeld
    case abortedClipboardOverwritten
    case heldHistoryOversizedClipboard
    case heldClipboardCommandPreview
}

public struct PasteboardSnapshot: Sendable, Equatable {
    public let byteCount: Int
    public let text: String?
    public let changeCount: Int
    public let sessionUUID: String?

    public init(byteCount: Int, text: String?, changeCount: Int, sessionUUID: String? = nil) {
        self.byteCount = byteCount
        self.text = text
        self.changeCount = changeCount
        self.sessionUUID = sessionUUID
    }
}

public protocol TextInsertionBackend: Sendable {
    func currentGeneration() -> UInt64
    func liveSnapshot() -> TargetIdentitySnapshot
    func performAXReplace(
        text: String,
        originalUnits: [UInt16],
        range: CheckedRange
    ) -> AXWriteOutcome
    func waitForModifiersClear(timeoutMs: Int) -> Bool
    func readPasteboard() -> PasteboardSnapshot
    func writeTransientPasteboard(text: String, sessionUUID: String) -> Int
    func restorePasteboard(_ snapshot: PasteboardSnapshot)
    func beforePasteKeyDown()
    func postCommandDown() -> Bool
    func postVKeyPress() -> Bool
    func postCommandUp()
    func holdFallbackText(_ text: String, reason: String)
}

public final class PasteboardTransactionCoordinator: @unchecked Sendable {
    public static let maxBackupBytes = 16_000_000

    private struct ActiveTransaction {
        let sessionUUID: String
        let expectedChangeCount: Int
        let originalSnapshot: PasteboardSnapshot
    }

    private var active: ActiveTransaction?

    public init() {}

    public func begin(
        text: String,
        sessionUUID: String,
        backend: any TextInsertionBackend
    ) -> (changeCount: Int, accepted: Bool) {
        let current = backend.readPasteboard()
        let original: PasteboardSnapshot
        if let prev = active,
           current.changeCount == prev.expectedChangeCount,
           current.sessionUUID == prev.sessionUUID {
            original = prev.originalSnapshot
        } else {
            active = nil
            guard current.byteCount <= Self.maxBackupBytes else {
                return (current.changeCount, false)
            }
            original = current
        }
        let nextChangeCount = backend.writeTransientPasteboard(text: text, sessionUUID: sessionUUID)
        active = ActiveTransaction(
            sessionUUID: sessionUUID,
            expectedChangeCount: nextChangeCount,
            originalSnapshot: original
        )
        return (nextChangeCount, true)
    }

    public func stillOwns(expectedChangeCount: Int, sessionUUID: String, backend: any TextInsertionBackend) -> Bool {
        let current = backend.readPasteboard()
        return current.changeCount == expectedChangeCount && current.sessionUUID == sessionUUID
    }

    public func retireIfLost(expectedChangeCount: Int, sessionUUID: String) {
        if active?.expectedChangeCount == expectedChangeCount && active?.sessionUUID == sessionUUID {
            active = nil
        }
    }

    public func restoreIfStillOwned(
        expectedChangeCount: Int,
        sessionUUID: String,
        backend: any TextInsertionBackend
    ) {
        guard let tx = active,
              tx.expectedChangeCount == expectedChangeCount,
              tx.sessionUUID == sessionUUID else {
            return
        }
        guard stillOwns(expectedChangeCount: expectedChangeCount, sessionUUID: sessionUUID, backend: backend) else {
            active = nil
            return
        }
        backend.restorePasteboard(tx.originalSnapshot)
        active = nil
    }
}

public struct TextInsertionEngine: Sendable {
    private let pasteboardCoordinator: PasteboardTransactionCoordinator
    private let makeUUID: @Sendable () -> String

    public init(
        pasteboardCoordinator: PasteboardTransactionCoordinator = PasteboardTransactionCoordinator(),
        makeUUID: @escaping @Sendable () -> String = { UUID().uuidString }
    ) {
        self.pasteboardCoordinator = pasteboardCoordinator
        self.makeUUID = makeUUID
    }

    public func authorizeWrite(
        captured: TargetIdentitySnapshot,
        live: TargetIdentitySnapshot,
        currentGeneration: UInt64,
        mode: InsertionMode,
        requirePostEvent: Bool = false
    ) -> WriteAuthorization {
        if let denial = checkPreconditions(
            captured: captured,
            live: live,
            currentGeneration: currentGeneration,
            requirePostEvent: requirePostEvent
        ) {
            return .denied(denial)
        }
        if !Self.snapshotsMatch(captured: captured.axObservation, live: live.axObservation) {
            return .denied(.targetSnapshotDrifted)
        }
        if case .command(let expected) = mode {
            guard case .observedText(let units, let range, true) = live.axObservation,
                  !range.isEmpty,
                  UTF16RangeValidator.sliceEquals(units: units, range: range, expected: expected) else {
                return .denied(.commandReplacementUnprovable)
            }
            return .authorizedCommandAXOnly
        }
        if case .observedText(_, _, true) = live.axObservation {
            return .authorizedDictationAXPreferred
        }
        return .authorizedDictationPasteChannelB
    }

    public func insert(
        text: String,
        captured: TargetIdentitySnapshot,
        mode: InsertionMode,
        backend: any TextInsertionBackend,
        settleDelay: () -> Void = {},
        scheduleRestore: (@escaping @Sendable () -> Void) -> Void = { $0() }
    ) -> InsertionOutcome {
        let auth = authorizeWrite(
            captured: captured,
            live: backend.liveSnapshot(),
            currentGeneration: backend.currentGeneration(),
            mode: mode
        )
        switch auth {
        case .denied(let reason):
            backend.holdFallbackText(text, reason: "\(reason)")
            return .deniedNoWrite(reason)
        case .authorizedCommandAXOnly:
            return executeCommandAX(text: text, captured: captured, backend: backend)
        case .authorizedDictationAXPreferred:
            let outcome = executeDictationAX(text: text, captured: captured, backend: backend)
            if let outcome { return outcome }
            return executeChannelB(
                text: text,
                context: ChannelBContext(captured: captured, mode: mode, backend: backend),
                settleDelay: settleDelay,
                scheduleRestore: scheduleRestore
            )
        case .authorizedDictationPasteChannelB:
            return executeChannelB(
                text: text,
                context: ChannelBContext(captured: captured, mode: mode, backend: backend),
                settleDelay: settleDelay,
                scheduleRestore: scheduleRestore
            )
        }
    }

    private struct ChannelBContext {
        let captured: TargetIdentitySnapshot
        let mode: InsertionMode
        let backend: any TextInsertionBackend
    }

    private func executeCommandAX(
        text: String,
        captured: TargetIdentitySnapshot,
        backend: any TextInsertionBackend
    ) -> InsertionOutcome {
        guard case .observedText(let units, let range, true) = captured.axObservation else {
            backend.holdFallbackText(text, reason: "commandReplacementUnprovable")
            return .deniedNoWrite(.commandReplacementUnprovable)
        }
        switch backend.performAXReplace(text: text, originalUnits: units, range: range) {
        case .inserted:
            return .insertedAX
        case .notInserted, .unverified:
            backend.holdFallbackText(text, reason: "commandAXFailedNoPaste")
            return .heldClipboardCommandPreview
        }
    }

    private func executeDictationAX(
        text: String,
        captured: TargetIdentitySnapshot,
        backend: any TextInsertionBackend
    ) -> InsertionOutcome? {
        guard case .observedText(let units, let range, true) = captured.axObservation else {
            return nil
        }
        switch backend.performAXReplace(text: text, originalUnits: units, range: range) {
        case .inserted:
            return .insertedAX
        case .unverified:
            backend.holdFallbackText(text, reason: "axUnverifiedNoPaste")
            return .heldOnClipboardUnverified
        case .notInserted:
            let liveObs = backend.liveSnapshot().axObservation
            guard Self.snapshotsMatch(captured: captured.axObservation, live: liveObs) else {
                backend.holdFallbackText(text, reason: "targetSnapshotDrifted")
                return .deniedNoWrite(.targetSnapshotDrifted)
            }
            return nil
        }
    }

    private func executeChannelB(
        text: String,
        context: ChannelBContext,
        settleDelay: () -> Void,
        scheduleRestore: (@escaping @Sendable () -> Void) -> Void
    ) -> InsertionOutcome {
        let backend = context.backend
        guard backend.liveSnapshot().postEventAccess else {
            backend.holdFallbackText(text, reason: "permissionMissing")
            return .deniedNoWrite(.permissionMissing)
        }
        guard backend.waitForModifiersClear(timeoutMs: 400) else {
            backend.holdFallbackText(text, reason: "modifiersHeld")
            return .abortedModifiersHeld
        }
        let sessionUUID = makeUUID()
        let tx = pasteboardCoordinator.begin(text: text, sessionUUID: sessionUUID, backend: backend)
        guard tx.accepted else {
            backend.holdFallbackText(text, reason: "oversizedClipboard")
            return .heldHistoryOversizedClipboard
        }
        settleDelay()
        backend.beforePasteKeyDown()
        if let aborted = verifyBeforePaste(text: text, context: context, tx: tx, sessionUUID: sessionUUID) {
            return aborted
        }
        let posted = performGuardedCommandV(backend: backend, capturedGeneration: context.captured.capturedGeneration)
        let coordinator = pasteboardCoordinator
        scheduleRestore {
            coordinator.restoreIfStillOwned(
                expectedChangeCount: tx.changeCount,
                sessionUUID: sessionUUID,
                backend: backend
            )
        }
        return posted ? .pastedHID : .deniedNoWrite(.cancelled)
    }

    private func verifyBeforePaste(
        text: String,
        context: ChannelBContext,
        tx: (changeCount: Int, accepted: Bool),
        sessionUUID: String
    ) -> InsertionOutcome? {
        let backend = context.backend
        let finalAuth = authorizeWrite(
            captured: context.captured,
            live: backend.liveSnapshot(),
            currentGeneration: backend.currentGeneration(),
            mode: context.mode,
            requirePostEvent: true
        )
        if case .denied(let reason) = finalAuth {
            pasteboardCoordinator.restoreIfStillOwned(
                expectedChangeCount: tx.changeCount,
                sessionUUID: sessionUUID,
                backend: backend
            )
            backend.holdFallbackText(text, reason: "\(reason)")
            return .deniedNoWrite(reason)
        }
        guard pasteboardCoordinator.stillOwns(
            expectedChangeCount: tx.changeCount,
            sessionUUID: sessionUUID,
            backend: backend
        ) else {
            pasteboardCoordinator.retireIfLost(expectedChangeCount: tx.changeCount, sessionUUID: sessionUUID)
            return .abortedClipboardOverwritten
        }
        return nil
    }

    private func performGuardedCommandV(backend: any TextInsertionBackend, capturedGeneration: UInt64) -> Bool {
        let didDown = backend.postCommandDown()
        guard didDown else { return false }
        defer { backend.postCommandUp() }
        guard backend.currentGeneration() == capturedGeneration else {
            return false
        }
        return backend.postVKeyPress()
    }

    private func checkPreconditions(
        captured: TargetIdentitySnapshot,
        live: TargetIdentitySnapshot,
        currentGeneration: UInt64,
        requirePostEvent: Bool
    ) -> WriteDenialReason? {
        if currentGeneration != captured.capturedGeneration { return .cancelled }
        if captured.securityBlocked || live.securityBlocked { return .securityBlocked }
        if !live.accessibilityTrusted || (requirePostEvent && !live.postEventAccess) {
            return .permissionMissing
        }
        guard let capWin = captured.windowToken, let liveWin = live.windowToken,
              let capElem = captured.elementToken, let liveElem = live.elementToken,
              captured.axObservation != .unreadableOrInconsistent,
              live.axObservation != .unreadableOrInconsistent else {
            return .unknownTarget
        }
        if live.pid != captured.pid || liveWin != capWin || liveElem != capElem {
            return .targetFocusChanged
        }
        return nil
    }

    private static func snapshotsMatch(captured: AXObservationState, live: AXObservationState) -> Bool {
        switch (captured, live) {
        case (.observedText(let capUnits, let capRange, _), .observedText(let liveUnits, let liveRange, _)):
            return capUnits == liveUnits && capRange == liveRange
        case (.observedRangeOnly(let capRange), .observedRangeOnly(let liveRange)):
            return capRange == liveRange
        case (.opaqueUnsupported, .opaqueUnsupported):
            return true
        default:
            return false
        }
    }
}
