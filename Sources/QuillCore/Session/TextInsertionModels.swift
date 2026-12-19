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
    func readPasteboardOwnership() -> PasteboardOwnership
    func readPasteboard() -> PasteboardSnapshot
    func writeTransientPasteboard(text: String, sessionUUID: String) -> Int
    func restorePasteboard(_ snapshot: PasteboardSnapshot)
    func beforePasteKeyDown()
    func postCommandDown() -> Bool
    func postCommandDownAsync() async -> Bool
    func postVKeyPress() -> Bool
    func postVKeyPressAsync() async -> Bool
    func postCommandUp()
    func holdFallbackText(_ text: String, reason: String)
}

public extension TextInsertionBackend {
    func readPasteboardOwnership() -> PasteboardOwnership {
        let snap = readPasteboard()
        return PasteboardOwnership(changeCount: snap.changeCount, sessionUUID: snap.sessionUUID)
    }

    func waitForModifiersClearAsync(timeoutMs: Int) async -> Bool {
        waitForModifiersClear(timeoutMs: timeoutMs)
    }

    func postCommandDownAsync() async -> Bool {
        postCommandDown()
    }

    func postVKeyPressAsync() async -> Bool {
        postVKeyPress()
    }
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
        let ownership = backend.readPasteboardOwnership()
        let original: PasteboardSnapshot
        if let prev = active,
           ownership.changeCount == prev.expectedChangeCount,
           ownership.sessionUUID == prev.sessionUUID {
            original = prev.originalSnapshot
        } else {
            active = nil
            let current = backend.readPasteboard()
            guard current.isComplete, current.byteCount <= Self.maxBackupBytes else {
                return (current.changeCount, false)
            }
            original = current
        }
        let nextChangeCount = backend.writeTransientPasteboard(text: text, sessionUUID: sessionUUID)
        guard nextChangeCount >= 0 else {
            return (ownership.changeCount, false)
        }
        active = ActiveTransaction(
            sessionUUID: sessionUUID,
            expectedChangeCount: nextChangeCount,
            originalSnapshot: original
        )
        return (nextChangeCount, true)
    }

    public func stillOwns(expectedChangeCount: Int, sessionUUID: String, backend: any TextInsertionBackend) -> Bool {
        let current = backend.readPasteboardOwnership()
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
