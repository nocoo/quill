import Foundation

public struct TextInsertionEngine: Sendable {
    public let pasteboardCoordinator: PasteboardTransactionCoordinator
    let makeUUID: @Sendable () -> String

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
        let isCommand: Bool
        if case .command = mode { isCommand = true } else { isCommand = false }
        if let denial = checkPreconditions(
            captured: captured,
            live: live,
            currentGeneration: currentGeneration,
            requirePostEvent: requirePostEvent,
            allowOpaqueIdentityFallback: !isCommand
        ) {
            return .denied(denial)
        }
        let exactMatch = Self.snapshotsMatch(captured: captured.axObservation, live: live.axObservation)
        if case .command(let expected) = mode {
            guard exactMatch,
                  case .observedText(let units, let range, true) = live.axObservation,
                  !range.isEmpty,
                  UTF16RangeValidator.sliceEquals(units: units, range: range, expected: expected) else {
                return .denied(exactMatch ? .commandReplacementUnprovable : .targetSnapshotDrifted)
            }
            return .authorizedCommandAXOnly
        }
        if exactMatch, case .observedText(_, _, true) = live.axObservation {
            return .authorizedDictationAXPreferred
        }
        if Self.hasSelectionChanged(captured: captured.axObservation, live: live.axObservation) {
            return .holdSelectionChanged
        }
        // In dictation mode, dynamic updates in opaque or unchanged-range inputs fall back to Cmd+V.
        return .authorizedDictationPasteChannelB
    }

    public func insert(
        text: String,
        captured: TargetIdentitySnapshot,
        mode: InsertionMode,
        backend: any TextInsertionBackend,
        settleDelay: () -> Void = {},
        scheduleRestore: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void = { $0() }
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
            if let outcome = executeDictationAX(text: text, captured: captured, backend: backend) { return outcome }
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
        case .holdSelectionChanged:
            backend.holdFallbackText(text, reason: "selectionChanged")
            return .heldOnClipboardUnverified
        }
    }

    @MainActor
    public func insertAsync(
        text: String,
        captured: TargetIdentitySnapshot,
        mode: InsertionMode,
        backend: any TextInsertionBackend,
        settleDelay: @MainActor () async -> Void = {},
        scheduleRestore: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void = { $0() }
    ) async -> InsertionOutcome {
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
            if let outcome = executeDictationAX(text: text, captured: captured, backend: backend) { return outcome }
            return await executeChannelBAsync(
                text: text,
                context: ChannelBContext(captured: captured, mode: mode, backend: backend),
                settleDelay: settleDelay,
                scheduleRestore: scheduleRestore
            )
        case .authorizedDictationPasteChannelB:
            return await executeChannelBAsync(
                text: text,
                context: ChannelBContext(captured: captured, mode: mode, backend: backend),
                settleDelay: settleDelay,
                scheduleRestore: scheduleRestore
            )
        case .holdSelectionChanged:
            backend.holdFallbackText(text, reason: "selectionChanged")
            return .heldOnClipboardUnverified
        }
    }

    struct ChannelBContext {
        let captured: TargetIdentitySnapshot
        let mode: InsertionMode
        let backend: any TextInsertionBackend
    }
}

private extension TextInsertionEngine {
    func executeCommandAX(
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

    func executeDictationAX(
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

    @MainActor
    func executeChannelBAsync(
        text: String,
        context: ChannelBContext,
        settleDelay: @MainActor () async -> Void,
        scheduleRestore: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void
    ) async -> InsertionOutcome {
        let backend = context.backend
        guard backend.hasPostEventAccess() else {
            backend.holdFallbackText(text, reason: "permissionMissing")
            return .deniedNoWrite(.permissionMissing)
        }
        guard await backend.waitForModifiersClearAsync(timeoutMs: 400) else {
            backend.holdFallbackText(text, reason: "modifiersHeld")
            return .abortedModifiersHeld
        }
        let sessionUUID = makeUUID()
        let tx = pasteboardCoordinator.begin(text: text, sessionUUID: sessionUUID, backend: backend)
        guard tx.accepted else {
            scheduleIfPending(tx: tx, sessionUUID: sessionUUID, backend: backend, scheduleRestore: scheduleRestore)
            backend.holdFallbackText(text, reason: "oversizedClipboard")
            return .heldHistoryOversizedClipboard
        }
        await settleDelay()
        backend.beforePasteKeyDown()
        if let aborted = verifyBeforePaste(
            text: text,
            context: context,
            tx: tx,
            sessionUUID: sessionUUID,
            scheduleRestore: scheduleRestore
        ) {
            return aborted
        }
        let posted = await performGuardedCommandVAsync(
            text: text,
            context: context,
            tx: tx,
            sessionUUID: sessionUUID,
            scheduleRestore: scheduleRestore
        )
        scheduleRestoreChain(tx: tx, sessionUUID: sessionUUID, backend: backend, scheduleRestore: scheduleRestore)
        return posted ? .pastedHID : .deniedNoWrite(.cancelled)
    }

    @MainActor
    func performGuardedCommandVAsync(
        text: String,
        context: ChannelBContext,
        tx: (changeCount: Int, accepted: Bool),
        sessionUUID: String,
        scheduleRestore: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void
    ) async -> Bool {
        let backend = context.backend
        guard await backend.postCommandDownAsync() else { return false }
        defer { backend.postCommandUp() }
        guard !Task.isCancelled,
              verifyBeforePaste(
                  text: text,
                  context: context,
                  tx: tx,
                  sessionUUID: sessionUUID,
                  scheduleRestore: scheduleRestore
              ) == nil else {
            return false
        }
        // Keep verification and V Down in one uninterrupted @MainActor turn.
        guard backend.postVKeyDown() else { return false }
        try? await Task.sleep(nanoseconds: 12_000_000)
        let up = backend.postVKeyUp()
        try? await Task.sleep(nanoseconds: 8_000_000)
        return up
    }

    func executeChannelB(
        text: String,
        context: ChannelBContext,
        settleDelay: () -> Void,
        scheduleRestore: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void
    ) -> InsertionOutcome {
        let backend = context.backend
        guard backend.hasPostEventAccess() else {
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
            scheduleIfPending(tx: tx, sessionUUID: sessionUUID, backend: backend, scheduleRestore: scheduleRestore)
            backend.holdFallbackText(text, reason: "oversizedClipboard")
            return .heldHistoryOversizedClipboard
        }
        settleDelay()
        backend.beforePasteKeyDown()
        if let aborted = verifyBeforePaste(
            text: text,
            context: context,
            tx: tx,
            sessionUUID: sessionUUID,
            scheduleRestore: scheduleRestore
        ) {
            return aborted
        }
        let posted = performGuardedCommandV(backend: backend, capturedGeneration: context.captured.capturedGeneration)
        scheduleRestoreChain(tx: tx, sessionUUID: sessionUUID, backend: backend, scheduleRestore: scheduleRestore)
        return posted ? .pastedHID : .deniedNoWrite(.cancelled)
    }

    private func scheduleIfPending(
        tx: (changeCount: Int, accepted: Bool),
        sessionUUID: String,
        backend: any TextInsertionBackend,
        scheduleRestore: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void
    ) {
        guard pasteboardCoordinator.hasPendingRestore(sessionUUID: sessionUUID) else { return }
        scheduleRestoreChain(tx: tx, sessionUUID: sessionUUID, backend: backend, scheduleRestore: scheduleRestore)
    }

    private func scheduleRestoreChain(
        tx: (changeCount: Int, accepted: Bool),
        sessionUUID: String,
        backend: any TextInsertionBackend,
        scheduleRestore: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void
    ) {
        Self.scheduleRestoreAttempt(
            RestoreRetryRequest(
                coordinator: pasteboardCoordinator,
                expectedChangeCount: tx.changeCount,
                sessionUUID: sessionUUID,
                backend: backend,
                remaining: 3
            ),
            scheduleRestore: scheduleRestore
        )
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

    private func restoreOrRetry(
        tx: (changeCount: Int, accepted: Bool),
        sessionUUID: String,
        backend: any TextInsertionBackend,
        scheduleRestore: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void
    ) {
        let restored = pasteboardCoordinator.restoreIfStillOwned(
            expectedChangeCount: tx.changeCount,
            sessionUUID: sessionUUID,
            backend: backend
        )
        guard !restored else { return }
        Self.scheduleRestoreAttempt(
            RestoreRetryRequest(
                coordinator: pasteboardCoordinator,
                expectedChangeCount: tx.changeCount,
                sessionUUID: sessionUUID,
                backend: backend,
                remaining: 3
            ),
            scheduleRestore: scheduleRestore
        )
    }

    func verifyBeforePaste(
        text: String,
        context: ChannelBContext,
        tx: (changeCount: Int, accepted: Bool),
        sessionUUID: String,
        scheduleRestore: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void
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
            restoreOrRetry(tx: tx, sessionUUID: sessionUUID, backend: backend, scheduleRestore: scheduleRestore)
            backend.holdFallbackText(text, reason: "\(reason)")
            return .deniedNoWrite(reason)
        }
        if case .holdSelectionChanged = finalAuth {
            restoreOrRetry(tx: tx, sessionUUID: sessionUUID, backend: backend, scheduleRestore: scheduleRestore)
            backend.holdFallbackText(text, reason: "selectionChanged")
            return .heldOnClipboardUnverified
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

    func performGuardedCommandV(backend: any TextInsertionBackend, capturedGeneration: UInt64) -> Bool {
        guard backend.postCommandDown() else { return false }
        defer { backend.postCommandUp() }
        guard backend.currentGeneration() == capturedGeneration else { return false }
        return backend.postVKeyPress()
    }

    func checkPreconditions(
        captured: TargetIdentitySnapshot,
        live: TargetIdentitySnapshot,
        currentGeneration: UInt64,
        requirePostEvent: Bool,
        allowOpaqueIdentityFallback: Bool
    ) -> WriteDenialReason? {
        if currentGeneration != captured.capturedGeneration { return .cancelled }
        if captured.securityBlocked || live.securityBlocked { return .securityBlocked }
        if !live.accessibilityTrusted || (requirePostEvent && !live.postEventAccess) { return .permissionMissing }
        guard live.pid > 0, captured.pid > 0 else { return .unknownTarget }
        if live.pid != captured.pid { return .targetFocusChanged }
        return checkElementIdentity(captured: captured, live: live, allowOpaque: allowOpaqueIdentityFallback)
    }

    func checkElementIdentity(
        captured: TargetIdentitySnapshot,
        live: TargetIdentitySnapshot,
        allowOpaque: Bool
    ) -> WriteDenialReason? {
        let badObs = captured.axObservation == .unreadableOrInconsistent
            || live.axObservation == .unreadableOrInconsistent
        if badObs && !allowOpaque { return .unknownTarget }
        if let cw = captured.windowToken, let lw = live.windowToken, cw != lw { return .targetFocusChanged }
        if let ce = captured.elementToken, let le = live.elementToken, ce != le { return .targetFocusChanged }
        if !allowOpaque && (captured.windowToken == nil || live.windowToken == nil
            || captured.elementToken == nil || live.elementToken == nil) { return .unknownTarget }
        return nil
    }

    static func hasSelectionChanged(captured: AXObservationState, live: AXObservationState) -> Bool {
        guard let capRange = comparableRange(of: captured),
              let liveRange = comparableRange(of: live) else {
            return false
        }
        return capRange != liveRange
    }

    static func comparableRange(of observation: AXObservationState) -> CheckedRange? {
        switch observation {
        case .observedText(_, let range, _), .observedRangeOnly(let range):
            return range
        case .opaqueUnsupported, .unreadableOrInconsistent:
            return nil
        }
    }

    static func snapshotsMatch(captured: AXObservationState, live: AXObservationState) -> Bool {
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
