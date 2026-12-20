import Foundation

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
    public let isConfirmedNonEditable: Bool

    public init(
        capturedGeneration: UInt64,
        pid: Int32,
        windowToken: String?,
        elementToken: String?,
        securityBlocked: Bool,
        accessibilityTrusted: Bool,
        postEventAccess: Bool,
        axObservation: AXObservationState,
        isConfirmedNonEditable: Bool = false
    ) {
        self.capturedGeneration = capturedGeneration
        self.pid = pid
        self.windowToken = windowToken
        self.elementToken = elementToken
        self.securityBlocked = securityBlocked
        self.accessibilityTrusted = accessibilityTrusted
        self.postEventAccess = postEventAccess
        self.axObservation = axObservation
        self.isConfirmedNonEditable = isConfirmedNonEditable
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
            axObservation: axObservation,
            isConfirmedNonEditable: isConfirmedNonEditable
        )
    }
}

public enum InsertionMode: Sendable, Equatable {
    case dictation
    case command(expectedSelectedText: String)
    case commandVerifiedSelectionPaste(expectedSelectedText: String)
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
    case holdSelectionChanged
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

public struct PasteboardEntry: Sendable, Equatable {
    public let typeIdentifier: String
    public let data: Data

    public init(typeIdentifier: String, data: Data) {
        self.typeIdentifier = typeIdentifier
        self.data = data
    }
}

public struct PasteboardOwnership: Sendable, Equatable {
    public let changeCount: Int
    public let sessionUUID: String?

    public init(changeCount: Int, sessionUUID: String?) {
        self.changeCount = changeCount
        self.sessionUUID = sessionUUID
    }
}

public struct PasteboardSnapshot: Sendable, Equatable {
    public let byteCount: Int
    public let text: String?
    public let changeCount: Int
    public let sessionUUID: String?
    public let items: [[PasteboardEntry]]
    public let isComplete: Bool

    public init(
        byteCount: Int,
        text: String?,
        changeCount: Int,
        sessionUUID: String? = nil,
        items: [[PasteboardEntry]] = [],
        isComplete: Bool = true
    ) {
        self.byteCount = byteCount
        self.text = text
        self.changeCount = changeCount
        self.sessionUUID = sessionUUID
        self.items = items
        self.isComplete = isComplete
    }
}

public enum PasteboardWriteResult: Sendable, Equatable {
    case wrote(changeCount: Int)
    case failedBeforeClear
    case failedAfterClear(changeCount: Int)
}

public enum PasteboardRestoreResult: Sendable, Equatable {
    case restored
    case skippedExternalChange
    case failedBeforeClear
    case failedAfterClear(changeCount: Int)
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
    func waitForModifiersClearAsync(timeoutMs: Int) async -> Bool
    func hasPostEventAccess() -> Bool
    func readPasteboardOwnership() -> PasteboardOwnership
    func readPasteboard() -> PasteboardSnapshot
    func readSelectedText() -> String?
    func writeTransientPasteboard(
        text: String,
        sessionUUID: String,
        expectedOwnership: PasteboardOwnership?
    ) -> PasteboardWriteResult
    @discardableResult
    func restorePasteboard(
        _ snapshot: PasteboardSnapshot,
        expectedOwnership: PasteboardOwnership?
    ) -> PasteboardRestoreResult
    func beforePasteKeyDown()
    func postCommandDown() -> Bool
    func postCommandDownAsync() async -> Bool
    func postVKeyPress() -> Bool
    func postVKeyDown() -> Bool
    func postVKeyUp() -> Bool
    func postCommandUp()
    func holdFallbackText(_ text: String, reason: String)
}

public extension TextInsertionBackend {
    func hasPostEventAccess() -> Bool {
        liveSnapshot().postEventAccess
    }

    func readPasteboardOwnership() -> PasteboardOwnership {
        let snap = readPasteboard()
        return PasteboardOwnership(changeCount: snap.changeCount, sessionUUID: snap.sessionUUID)
    }

    func readSelectedText() -> String? {
        nil
    }

    func waitForModifiersClearAsync(timeoutMs: Int) async -> Bool {
        waitForModifiersClear(timeoutMs: timeoutMs)
    }

    func postCommandDownAsync() async -> Bool {
        postCommandDown()
    }

    func postVKeyDown() -> Bool {
        postVKeyPress()
    }

    func postVKeyUp() -> Bool {
        true
    }
}

public final class PasteboardTransactionCoordinator: @unchecked Sendable {
    public static let maxBackupBytes = 16_000_000

    private enum OwnershipState: Equatable {
        case transientOwned(changeCount: Int, sessionUUID: String)
        case clearedPendingRestore(changeCount: Int)

        var expectedOwnership: PasteboardOwnership {
            switch self {
            case .transientOwned(let cc, let uuid):
                return PasteboardOwnership(changeCount: cc, sessionUUID: uuid)
            case .clearedPendingRestore(let cc):
                return PasteboardOwnership(changeCount: cc, sessionUUID: nil)
            }
        }
    }

    private struct ActiveTransaction {
        let sessionUUID: String
        var state: OwnershipState
        let originalSnapshot: PasteboardSnapshot
    }

    private let lock = NSLock()
    private var active: ActiveTransaction?

    public init() {}

    private struct ResolvedSnapshot {
        let snapshot: PasteboardSnapshot
        let reusedPrev: Bool
        let expected: PasteboardOwnership
    }

    public func begin(
        text: String,
        sessionUUID: String,
        backend: any TextInsertionBackend
    ) -> (changeCount: Int, accepted: Bool) {
        let ownership = backend.readPasteboardOwnership()
        guard let resolved = resolveOriginalSnapshot(
            ownership: ownership,
            backend: backend
        ) else {
            return (backend.readPasteboardOwnership().changeCount, false)
        }
        switch backend.writeTransientPasteboard(
            text: text,
            sessionUUID: sessionUUID,
            expectedOwnership: resolved.expected
        ) {
        case .wrote(let nextChangeCount):
            lock.withLock {
                active = ActiveTransaction(
                    sessionUUID: sessionUUID,
                    state: .transientOwned(changeCount: nextChangeCount, sessionUUID: sessionUUID),
                    originalSnapshot: resolved.snapshot
                )
            }
            return (nextChangeCount, true)
        case .failedBeforeClear:
            if !resolved.reusedPrev { lock.withLock { active = nil } }
            return (ownership.changeCount, false)
        case .failedAfterClear(let clearedCount):
            handleWriteFailedAfterClear(
                clearedCount: clearedCount,
                sessionUUID: sessionUUID,
                original: resolved.snapshot,
                backend: backend
            )
            return (clearedCount, false)
        }
    }

    private func resolveOriginalSnapshot(
        ownership: PasteboardOwnership,
        backend: any TextInsertionBackend
    ) -> ResolvedSnapshot? {
        if let prev = lock.withLock({ active }), Self.matches(prev, ownership: ownership) {
            return ResolvedSnapshot(snapshot: prev.originalSnapshot, reusedPrev: true, expected: ownership)
        }
        lock.withLock { active = nil }
        let current = backend.readPasteboard()
        guard current.isComplete, current.byteCount <= Self.maxBackupBytes else { return nil }
        let expected = PasteboardOwnership(changeCount: current.changeCount, sessionUUID: current.sessionUUID)
        guard backend.readPasteboardOwnership() == expected else { return nil }
        return ResolvedSnapshot(snapshot: current, reusedPrev: false, expected: expected)
    }

    private func handleWriteFailedAfterClear(
        clearedCount: Int,
        sessionUUID: String,
        original: PasteboardSnapshot,
        backend: any TextInsertionBackend
    ) {
        let expected = PasteboardOwnership(changeCount: clearedCount, sessionUUID: nil)
        guard backend.readPasteboardOwnership() == expected else {
            lock.withLock { active = nil }
            return
        }
        switch backend.restorePasteboard(original, expectedOwnership: expected) {
        case .restored, .skippedExternalChange:
            lock.withLock { active = nil }
        case .failedBeforeClear:
            lock.withLock {
                active = ActiveTransaction(
                    sessionUUID: sessionUUID,
                    state: .clearedPendingRestore(changeCount: clearedCount),
                    originalSnapshot: original
                )
            }
        case .failedAfterClear(let restoreClearedCount):
            lock.withLock {
                active = ActiveTransaction(
                    sessionUUID: sessionUUID,
                    state: .clearedPendingRestore(changeCount: restoreClearedCount),
                    originalSnapshot: original
                )
            }
        }
    }

    public func stillOwns(expectedChangeCount: Int, sessionUUID: String, backend: any TextInsertionBackend) -> Bool {
        let current = backend.readPasteboardOwnership()
        return current.changeCount == expectedChangeCount && current.sessionUUID == sessionUUID
    }

    public func retireIfLost(expectedChangeCount: Int, sessionUUID: String) {
        lock.withLock {
            if let tx = active,
               tx.sessionUUID == sessionUUID,
               tx.state.expectedOwnership.changeCount == expectedChangeCount {
                active = nil
            }
        }
    }

    @discardableResult
    public func restoreIfStillOwned(
        expectedChangeCount: Int,
        sessionUUID: String,
        backend: any TextInsertionBackend
    ) -> Bool {
        guard let tx = lock.withLock({ active }), tx.sessionUUID == sessionUUID else {
            return true
        }
        if case .transientOwned(let cc, _) = tx.state, cc != expectedChangeCount {
            return true
        }
        let expected = tx.state.expectedOwnership
        guard backend.readPasteboardOwnership() == expected else {
            lock.withLock { active = nil }
            return true
        }
        switch backend.restorePasteboard(tx.originalSnapshot, expectedOwnership: expected) {
        case .restored, .skippedExternalChange:
            lock.withLock { active = nil }
            return true
        case .failedBeforeClear:
            return false
        case .failedAfterClear(let restoreClearedCount):
            lock.withLock {
                active = ActiveTransaction(
                    sessionUUID: tx.sessionUUID,
                    state: .clearedPendingRestore(changeCount: restoreClearedCount),
                    originalSnapshot: tx.originalSnapshot
                )
            }
            return false
        }
    }

    public func hasPendingRestore(sessionUUID: String) -> Bool {
        lock.withLock { active?.sessionUUID == sessionUUID }
    }

    public func scheduleRestoreChain(
        expectedChangeCount: Int,
        sessionUUID: String,
        backend: any TextInsertionBackend,
        remaining: Int,
        scheduleRestore: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void
    ) {
        let req = RestoreRetryRequest(
            coordinator: self,
            expectedChangeCount: expectedChangeCount,
            sessionUUID: sessionUUID,
            backend: backend,
            remaining: remaining
        )
        Self.scheduleRestoreAttempt(req, scheduleRestore: scheduleRestore)
    }

    private struct RestoreRetryRequest: Sendable {
        let coordinator: PasteboardTransactionCoordinator
        let expectedChangeCount: Int
        let sessionUUID: String
        let backend: any TextInsertionBackend
        let remaining: Int
    }

    private static func scheduleRestoreAttempt(
        _ request: RestoreRetryRequest,
        scheduleRestore: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void
    ) {
        scheduleRestore {
            let restored = request.coordinator.restoreIfStillOwned(
                expectedChangeCount: request.expectedChangeCount,
                sessionUUID: request.sessionUUID,
                backend: request.backend
            )
            guard !restored, request.remaining > 0 else { return }
            let next = RestoreRetryRequest(
                coordinator: request.coordinator,
                expectedChangeCount: request.expectedChangeCount,
                sessionUUID: request.sessionUUID,
                backend: request.backend,
                remaining: request.remaining - 1
            )
            scheduleRestoreAttempt(next, scheduleRestore: scheduleRestore)
        }
    }

    @discardableResult
    public func restoreAllOwned(backend: any TextInsertionBackend) -> Bool {
        guard let tx = lock.withLock({ active }) else { return true }
        return restoreIfStillOwned(
            expectedChangeCount: tx.state.expectedOwnership.changeCount,
            sessionUUID: tx.sessionUUID,
            backend: backend
        )
    }

    private static func matches(_ tx: ActiveTransaction, ownership: PasteboardOwnership) -> Bool {
        ownership == tx.state.expectedOwnership
    }
}
