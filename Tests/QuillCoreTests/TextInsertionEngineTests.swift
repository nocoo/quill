import Foundation
import QuillCore
import Testing

final class FakeInsertionBackend: TextInsertionBackend, @unchecked Sendable {
    var generation: UInt64 = 1
    var snapshot: TargetIdentitySnapshot
    var axOutcome: AXWriteOutcome = .notInserted
    var modifiersCleared = true
    var pasteboard: PasteboardSnapshot
    var events: [String] = []
    var onBeforePasteKeyDown: (() -> Void)?
    var onAfterCommandDown: (() -> Void)?
    var heldReasons: [String] = []
    var nextChangeCount = 10

    init(
        snapshot: TargetIdentitySnapshot,
        pasteboard: PasteboardSnapshot = .init(byteCount: 1, text: "A", changeCount: 1)
    ) {
        self.snapshot = snapshot
        self.pasteboard = pasteboard
    }

    func currentGeneration() -> UInt64 { generation }
    func liveSnapshot() -> TargetIdentitySnapshot { snapshot }

    func performAXReplace(text: String, originalUnits: [UInt16], range: CheckedRange) -> AXWriteOutcome {
        events.append("ax:\(text)")
        return axOutcome
    }

    func waitForModifiersClear(timeoutMs: Int) -> Bool { modifiersCleared }
    func readPasteboard() -> PasteboardSnapshot { pasteboard }

    func writeTransientPasteboard(
        text: String,
        sessionUUID: String,
        expectedOwnership: PasteboardOwnership?
    ) -> PasteboardWriteResult {
        if let expected = expectedOwnership,
           pasteboard.changeCount != expected.changeCount || pasteboard.sessionUUID != expected.sessionUUID {
            return .failedBeforeClear
        }
        nextChangeCount += 1
        pasteboard = PasteboardSnapshot(
            byteCount: text.utf8.count,
            text: text,
            changeCount: nextChangeCount,
            sessionUUID: sessionUUID
        )
        events.append("pbWrite:\(text)")
        return .wrote(changeCount: nextChangeCount)
    }

    @discardableResult
    func restorePasteboard(
        _ snapshot: PasteboardSnapshot,
        expectedOwnership: PasteboardOwnership?
    ) -> PasteboardRestoreResult {
        if let expected = expectedOwnership,
           pasteboard.changeCount != expected.changeCount || pasteboard.sessionUUID != expected.sessionUUID {
            return .skippedExternalChange
        }
        pasteboard = snapshot
        events.append("pbRestore:\(snapshot.text ?? "")")
        return .restored
    }

    func beforePasteKeyDown() {
        onBeforePasteKeyDown?()
    }

    func postCommandDown() -> Bool {
        events.append("cmdDown")
        onAfterCommandDown?()
        return true
    }

    func postVKeyPress() -> Bool {
        events.append("vPress")
        return true
    }

    func postCommandUp() {
        events.append("cmdUp")
    }

    func holdFallbackText(_ text: String, reason: String) {
        heldReasons.append(reason)
    }
}

@Suite("TextInsertionEngine")
struct TextInsertionEngineTests {
    private static func makeSnapshot(
        pid: Int32 = 42,
        window: String? = "w1",
        element: String? = "e1",
        securityBlocked: Bool = false,
        trusted: Bool = true,
        postEvent: Bool = true,
        observation: AXObservationState = .opaqueUnsupported
    ) -> TargetIdentitySnapshot {
        TargetIdentitySnapshot(
            capturedGeneration: 1,
            pid: pid,
            windowToken: window,
            elementToken: element,
            securityBlocked: securityBlocked,
            accessibilityTrusted: trusted,
            postEventAccess: postEvent,
            axObservation: observation
        )
    }

    @Test("UTF16RangeValidator rejects sentinels, negatives, overflows, split surrogates, and mismatches")
    func utf16RangeValidation() {
        let emojiUnits = Array("A😀B".utf16)
        #expect(UTF16RangeValidator.validate(location: -1, length: 1, units: emojiUnits, requireNonEmpty: true) == nil)
        #expect(UTF16RangeValidator.validate(location: 0, length: -1, units: emojiUnits, requireNonEmpty: false) == nil)
        #expect(UTF16RangeValidator.validate(location: Int.max, length: 1, units: emojiUnits, requireNonEmpty: true)
            == nil)
        #expect(UTF16RangeValidator.validate(location: 2, length: 1, units: emojiUnits, requireNonEmpty: true) == nil)
        #expect(UTF16RangeValidator.validate(location: 1, length: 1, units: emojiUnits, requireNonEmpty: true) == nil)
        #expect(UTF16RangeValidator.validate(location: 1, length: 0, units: emojiUnits, requireNonEmpty: true) == nil)
        #expect(UTF16RangeValidator.validateRangeOnly(location: Int.max, length: 1) == nil)
        #expect(UTF16RangeValidator.validateRangeOnly(location: 1, length: 2)?.end == 3)

        let valid = UTF16RangeValidator.validate(location: 1, length: 2, units: emojiUnits, requireNonEmpty: true)
        #expect(valid != nil)
        if let valid {
            #expect(UTF16RangeValidator.sliceEquals(units: emojiUnits, range: valid, expected: "😀"))
            #expect(!UTF16RangeValidator.sliceEquals(units: emojiUnits, range: valid, expected: "B"))
        }
    }

    @Test("dictation holds clipboard on changed selection while opaque fallback pastes and command denies drift")
    func deniesDriftAndBlocksCommandFallback() {
        let units = Array("hello world".utf16)
        let range = CheckedRange(location: 0, length: 5)
        let captured = Self.makeSnapshot(
            observation: .observedText(fullUnits: units, checkedRange: range, supportsDirectAXWrite: true)
        )
        let driftedLive = Self.makeSnapshot(
            observation: .observedText(
                fullUnits: units,
                checkedRange: CheckedRange(location: 6, length: 5),
                supportsDirectAXWrite: true
            )
        )
        let engine = TextInsertionEngine()
        let dictationBackend = FakeInsertionBackend(snapshot: driftedLive)
        let dictationOutcome = engine.insert(text: "X", captured: captured, mode: .dictation, backend: dictationBackend)
        #expect(dictationOutcome == .heldOnClipboardUnverified)
        #expect(!dictationBackend.events.contains("vPress"))
        #expect(dictationBackend.heldReasons == ["selectionChanged"])

        let cmdDriftBackend = FakeInsertionBackend(snapshot: driftedLive)
        let cmdDrifted = engine.insert(
            text: "Translated",
            captured: captured,
            mode: .command(expectedSelectedText: "hello"),
            backend: cmdDriftBackend
        )
        #expect(cmdDrifted == .deniedNoWrite(.targetSnapshotDrifted))
        #expect(!cmdDriftBackend.events.contains("vPress"))

        let opaque = Self.makeSnapshot(window: nil, element: nil)
        let opaqueBackend = FakeInsertionBackend(snapshot: opaque)
        #expect(engine.insert(text: "X", captured: opaque, mode: .dictation, backend: opaqueBackend) == .pastedHID)
        let cmdNil = FakeInsertionBackend(snapshot: opaque)
        let hiMode = InsertionMode.command(expectedSelectedText: "hi")
        let cmdNilOut = engine.insert(text: "X", captured: opaque, mode: hiMode, backend: cmdNil)
        #expect(cmdNilOut == .deniedNoWrite(.unknownTarget))

        let zeroPID = Self.makeSnapshot(pid: 0, window: nil, element: nil)
        let zeroBackend = FakeInsertionBackend(snapshot: zeroPID)
        #expect(engine.insert(text: "X", captured: zeroPID, mode: .dictation, backend: zeroBackend) ==
            .deniedNoWrite(.unknownTarget))

        let cmdBackend = FakeInsertionBackend(snapshot: captured)
        cmdBackend.axOutcome = .notInserted
        let cmdMode = InsertionMode.command(expectedSelectedText: "hello")
        let cmdOutcome = engine.insert(text: "Translated", captured: captured, mode: cmdMode, backend: cmdBackend)
        #expect(cmdOutcome == .heldClipboardCommandPreview && !cmdBackend.events.contains("vPress"))
    }

    @Test("beforePasteKeyDown catches late field switch, Esc, security block, and pairs Command-up")
    func beforePasteKeyDownFinalGate() {
        let captured = Self.makeSnapshot()
        let engine = TextInsertionEngine()

        let fieldBackend = FakeInsertionBackend(snapshot: captured)
        fieldBackend.onBeforePasteKeyDown = { fieldBackend.snapshot = Self.makeSnapshot(element: "e2") }
        #expect(engine.insert(text: "T1", captured: captured, mode: .dictation, backend: fieldBackend) ==
            .deniedNoWrite(.targetFocusChanged))
        #expect(!fieldBackend.events.contains("vPress"))

        let secBackend = FakeInsertionBackend(snapshot: captured)
        secBackend.onBeforePasteKeyDown = { secBackend.snapshot = Self.makeSnapshot(securityBlocked: true) }
        #expect(engine.insert(text: "T1", captured: captured, mode: .dictation, backend: secBackend) ==
            .deniedNoWrite(.securityBlocked))
        #expect(!secBackend.events.contains("vPress"))

        let escAfterDown = FakeInsertionBackend(snapshot: captured)
        escAfterDown.onAfterCommandDown = { escAfterDown.generation = 2 }
        #expect(engine.insert(text: "T1", captured: captured, mode: .dictation, backend: escAfterDown) ==
            .deniedNoWrite(.cancelled))
        #expect(escAfterDown.events.contains("cmdDown"))
        #expect(escAfterDown.events.contains("cmdUp"))
        #expect(!escAfterDown.events.contains("vPress"))
    }

    private final class UUIDSequence: @unchecked Sendable {
        private var index = 0
        func next() -> String {
            index += 1
            return "uuid-\(index)"
        }
    }

    @Test("pasteboard ownership handoff preserves user copy B across sessions and 25ms window")
    func pasteboardOwnershipSafety() {
        let captured = Self.makeSnapshot()
        let seq = UUIDSequence()
        let coordinator = PasteboardTransactionCoordinator()
        let engine = TextInsertionEngine(pasteboardCoordinator: coordinator) { seq.next() }
        let backend = FakeInsertionBackend(
            snapshot: captured,
            pasteboard: PasteboardSnapshot(byteCount: 1, text: "A", changeCount: 1)
        )
        final class RestoreSlot: @unchecked Sendable { var fn: (@Sendable () -> Void)? }
        let pendingRestore = RestoreSlot()
        let r1 = engine.insert(
            text: "T1",
            captured: captured,
            mode: .dictation,
            backend: backend,
            settleDelay: {},
            scheduleRestore: { pendingRestore.fn = $0 }
        )
        #expect(r1 == .pastedHID)

        backend.pasteboard = PasteboardSnapshot(byteCount: 1, text: "B", changeCount: 99)
        let pendingRestore2 = RestoreSlot()
        let r2 = engine.insert(
            text: "T2",
            captured: captured,
            mode: .dictation,
            backend: backend,
            settleDelay: {},
            scheduleRestore: { pendingRestore2.fn = $0 }
        )
        #expect(r2 == .pastedHID)
        pendingRestore.fn?()
        pendingRestore2.fn?()
        #expect(backend.pasteboard.text == "B")

        let raceBackend = FakeInsertionBackend(
            snapshot: captured,
            pasteboard: PasteboardSnapshot(byteCount: 1, text: "A", changeCount: 1)
        )
        raceBackend.onBeforePasteKeyDown = {
            raceBackend.pasteboard = PasteboardSnapshot(byteCount: 1, text: "B", changeCount: 200)
        }
        let r3 = engine.insert(text: "T3", captured: captured, mode: .dictation, backend: raceBackend)
        #expect(r3 == .abortedClipboardOverwritten)
        #expect(!raceBackend.events.contains("vPress"))
        #expect(raceBackend.pasteboard.text == "B")
    }

    @Test("dictation AX branches, oversized clipboard, and held modifiers")
    func dictationBranchesAndGuards() {
        let units = Array("abc".utf16)
        let range = CheckedRange(location: 3, length: 0)
        let axSnap = Self.makeSnapshot(
            observation: .observedText(fullUnits: units, checkedRange: range, supportsDirectAXWrite: true)
        )
        let engine = TextInsertionEngine()

        let okAX = FakeInsertionBackend(snapshot: axSnap)
        okAX.axOutcome = .inserted
        #expect(engine.insert(text: "hi", captured: axSnap, mode: .dictation, backend: okAX) == .insertedAX)

        let unverifiedAX = FakeInsertionBackend(snapshot: axSnap)
        unverifiedAX.axOutcome = .unverified
        #expect(engine.insert(text: "hi", captured: axSnap, mode: .dictation, backend: unverifiedAX) ==
            .heldOnClipboardUnverified)
        #expect(!unverifiedAX.events.contains("vPress"))

        let fallbackAX = FakeInsertionBackend(snapshot: axSnap)
        fallbackAX.axOutcome = .notInserted
        #expect(engine.insert(text: "hi", captured: axSnap, mode: .dictation, backend: fallbackAX) == .pastedHID)

        let opaque = Self.makeSnapshot()
        let heldMods = FakeInsertionBackend(snapshot: opaque)
        heldMods.modifiersCleared = false
        #expect(engine.insert(text: "hi", captured: opaque, mode: .dictation, backend: heldMods) ==
            .abortedModifiersHeld)

        let hugePB = FakeInsertionBackend(
            snapshot: opaque,
            pasteboard: PasteboardSnapshot(byteCount: 20_000_000, text: nil, changeCount: 7)
        )
        #expect(engine.insert(text: "hi", captured: opaque, mode: .dictation, backend: hugePB) ==
            .heldHistoryOversizedClipboard)
        #expect(hugePB.pasteboard.changeCount == 7)

        let noPostSnap = Self.makeSnapshot(postEvent: false)
        let noPost = FakeInsertionBackend(snapshot: noPostSnap)
        #expect(engine.insert(text: "hi", captured: noPostSnap, mode: .dictation, backend: noPost) ==
            .deniedNoWrite(.permissionMissing))
    }

    @Test("clipboard coordinator preserves multi-item binary entries and refuses incomplete snapshots")
    func richMultiItemAndIncompleteClipboard() {
        let opaque = Self.makeSnapshot()
        let engine = TextInsertionEngine()
        let incompletePB = FakeInsertionBackend(
            snapshot: opaque,
            pasteboard: PasteboardSnapshot(byteCount: 4, text: "A", changeCount: 8, isComplete: false)
        )
        #expect(engine.insert(text: "hi", captured: opaque, mode: .dictation, backend: incompletePB) ==
            .heldHistoryOversizedClipboard)
        #expect(incompletePB.pasteboard.changeCount == 8)

        let multiItem = [
            [
                PasteboardEntry(typeIdentifier: "public.png", data: Data([0x89, 0x50, 0x4E, 0x47])),
                PasteboardEntry(typeIdentifier: "public.rtf", data: Data("rtf".utf8))
            ],
            [PasteboardEntry(typeIdentifier: "public.file-url", data: Data("file:///tmp/a".utf8))]
        ]
        let richPB = FakeInsertionBackend(
            snapshot: opaque,
            pasteboard: PasteboardSnapshot(byteCount: 20, text: nil, changeCount: 9, items: multiItem)
        )
        final class RichSlot: @unchecked Sendable { var fn: (@Sendable () -> Void)? }
        let restoreRich = RichSlot()
        let outcome = engine.insert(
            text: "hi",
            captured: opaque,
            mode: .dictation,
            backend: richPB,
            settleDelay: {},
            scheduleRestore: { restoreRich.fn = $0 }
        )
        #expect(outcome == .pastedHID)
        restoreRich.fn?()
        #expect(richPB.pasteboard.items == multiItem)
    }

    private final class NegWriteBackend: TextInsertionBackend, @unchecked Sendable {
        let base: FakeInsertionBackend
        init(_ base: FakeInsertionBackend) { self.base = base }
        func currentGeneration() -> UInt64 { base.currentGeneration() }
        func liveSnapshot() -> TargetIdentitySnapshot { base.liveSnapshot() }
        func performAXReplace(text: String, originalUnits: [UInt16], range: CheckedRange) -> AXWriteOutcome {
            .notInserted
        }
        func waitForModifiersClear(timeoutMs: Int) -> Bool { true }
        func readPasteboard() -> PasteboardSnapshot { base.readPasteboard() }
        func writeTransientPasteboard(
            text: String,
            sessionUUID: String,
            expectedOwnership: PasteboardOwnership?
        ) -> PasteboardWriteResult {
            .failedBeforeClear
        }
        @discardableResult
        func restorePasteboard(
            _ snapshot: PasteboardSnapshot,
            expectedOwnership: PasteboardOwnership?
        ) -> PasteboardRestoreResult {
            base.restorePasteboard(snapshot, expectedOwnership: expectedOwnership)
        }
        func beforePasteKeyDown() {}
        func postCommandDown() -> Bool { true }
        func postVKeyPress() -> Bool { true }
        func postCommandUp() {}
        func holdFallbackText(_ text: String, reason: String) { base.holdFallbackText(text, reason: reason) }
    }

    @Test("async insertion exercises async defaults, write failure, and selection drift after settle")
    @MainActor
    func asyncInsertionAndWriteFailure() async {
        let opaque = Self.makeSnapshot()
        let engine = TextInsertionEngine()
        let backend = FakeInsertionBackend(snapshot: opaque)
        let ok = await engine.insertAsync(text: "Async", captured: opaque, mode: .dictation, backend: backend)
        #expect(ok == .pastedHID)
        #expect(backend.events.contains("vPress"))

        let failingWrite = FakeInsertionBackend(snapshot: opaque)
        failingWrite.nextChangeCount = -2
        let neg = NegWriteBackend(failingWrite)
        let failed = await engine.insertAsync(text: "NoPB", captured: opaque, mode: .dictation, backend: neg)
        #expect(failed == .heldHistoryOversizedClipboard)
        #expect(failingWrite.heldReasons == ["oversizedClipboard"])

        let units = Array("hello world".utf16)
        let cap = Self.makeSnapshot(
            observation: .observedText(
                fullUnits: units,
                checkedRange: CheckedRange(location: 0, length: 0),
                supportsDirectAXWrite: false
            )
        )
        let driftBackend = FakeInsertionBackend(snapshot: cap)
        driftBackend.onBeforePasteKeyDown = {
            driftBackend.snapshot = Self.makeSnapshot(
                observation: .observedText(
                    fullUnits: units,
                    checkedRange: CheckedRange(location: 2, length: 3),
                    supportsDirectAXWrite: false
                )
            )
        }
        let held = await engine.insertAsync(text: "Keep", captured: cap, mode: .dictation, backend: driftBackend)
        #expect(held == .heldOnClipboardUnverified)
        engine.pasteboardCoordinator.restoreAllOwned(backend: driftBackend)
    }
}
