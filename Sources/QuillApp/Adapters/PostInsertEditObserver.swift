import AppKit
import ApplicationServices
import Carbon
import Foundation
import QuillCore

@MainActor
final class PostInsertEditObserver {
    private static let settleDelayNs: UInt64 = 120_000_000
    private static let pollIntervalNs: UInt64 = 500_000_000
    private static let editIdleSeconds: TimeInterval = 2.0
    private static let maxWindowSeconds: TimeInterval = 10.0
    private static let maxDirectValueChars = 16_000
    private static let windowPaddingUTF16 = 320

    private final class ActiveSession {
        let request: PostInsertObservationRequest
        let completion: @MainActor (PostInsertObservationResult) -> Void
        var anchor: PostInsertAnchor?
        var latestSpan: String
        var lastObservedText: String = ""
        var hasEdited = false
        var lastEditTime: TimeInterval = 0
        var targetPID: pid_t = 0
        var targetWindowToken: String?
        var targetElementHash: CFHashCode = 0
        var task: Task<Void, Never>?
        var completed = false

        init(
            request: PostInsertObservationRequest,
            completion: @escaping @MainActor (PostInsertObservationResult) -> Void
        ) {
            self.request = request
            self.completion = completion
            self.latestSpan = request.insertedText
        }
    }

    private let isTestMode: Bool
    private var active: ActiveSession?

    init(isTestMode: Bool) {
        self.isTestMode = isTestMode
    }

    func observe(
        request: PostInsertObservationRequest,
        completion: @escaping @MainActor (PostInsertObservationResult) -> Void
    ) {
        flushNow()
        guard !isTestMode,
              !request.insertedText.isEmpty,
              !request.snapshot.securityBlocked,
              AXIsProcessTrusted(),
              !IsSecureEventInputEnabled() else {
            completion(.unchanged)
            return
        }
        let session = ActiveSession(request: request, completion: completion)
        active = session
        session.task = Task { @MainActor [weak self] in
            await self?.runSession(session)
        }
    }

    func flushNow() {
        guard let session = active else { return }
        session.task?.cancel()
        session.task = nil
        if let anchor = session.anchor, let current = readMatchingFieldText(for: session) {
            if case .span(let span) = anchor.extractCurrentSpan(from: current.text) {
                session.latestSpan = span
            }
        }
        finish(session)
    }

    func cancelAll() {
        guard let session = active else { return }
        session.completed = true
        session.task?.cancel()
        session.task = nil
        active = nil
    }

    private func runSession(_ session: ActiveSession) async {
        try? await Task.sleep(nanoseconds: Self.settleDelayNs)
        guard !Task.isCancelled, !session.completed else { return }
        guard let initial = captureInitialSnapshot(expectedPID: session.request.snapshot.pid),
              let anchor = PostInsertAnchor.capture(
                insertedText: session.request.insertedText,
                fieldText: initial.text,
                cursorEndUTF16: initial.cursorEndUTF16
              ) else {
            finish(session)
            return
        }
        session.anchor = anchor
        session.latestSpan = anchor.insertedText
        session.targetPID = initial.pid
        session.targetWindowToken = initial.windowToken
        session.targetElementHash = initial.elementHash

        let startTime = ProcessInfo.processInfo.systemUptime
        session.lastObservedText = initial.text
        session.hasEdited = false
        session.lastEditTime = startTime
        while !Task.isCancelled && !session.completed {
            try? await Task.sleep(nanoseconds: Self.pollIntervalNs)
            guard !Task.isCancelled, !session.completed else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if now - startTime >= Self.maxWindowSeconds { break }
            guard let live = readMatchingFieldText(for: session) else { break }
            if !handlePollSample(liveText: live.text, now: now, anchor: anchor, session: session) {
                return
            }
        }
        finish(session)
    }

    private func handlePollSample(
        liveText: String,
        now: TimeInterval,
        anchor: PostInsertAnchor,
        session: ActiveSession
    ) -> Bool {
        if liveText == session.lastObservedText {
            if session.hasEdited && now - session.lastEditTime >= Self.editIdleSeconds {
                finish(session)
                return false
            }
            return true
        }
        session.lastObservedText = liveText
        switch anchor.extractCurrentSpan(from: liveText) {
        case .cleared, .lost:
            finish(session)
            return false
        case .span(let span):
            if span != session.latestSpan {
                session.latestSpan = span
                session.hasEdited = true
                session.lastEditTime = now
            } else if session.hasEdited && now - session.lastEditTime >= Self.editIdleSeconds {
                finish(session)
                return false
            }
            return true
        }
    }

    private func finish(_ session: ActiveSession) {
        guard !session.completed else { return }
        session.completed = true
        session.task = nil
        if active === session { active = nil }
        guard let anchor = session.anchor else {
            session.completion(.unchanged)
            return
        }
        let outcome = PostInsertEditDiff.evaluate(original: anchor.insertedText, edited: session.latestSpan)
        session.completion(outcome)
    }

    private struct FieldSnapshot {
        let pid: pid_t
        let windowToken: String?
        let elementHash: CFHashCode
        let text: String
        let cursorEndUTF16: Int?
    }

    private func captureInitialSnapshot(expectedPID: Int32) -> FieldSnapshot? {
        guard !IsSecureEventInputEnabled(),
              let frontmost = NSWorkspace.shared.frontmostApplication,
              frontmost.processIdentifier > 0 else {
            return nil
        }
        let pidMatches = expectedPID == 0 || frontmost.processIdentifier == expectedPID
        guard pidMatches,
              let ctx = AXPasteboardAdapter.currentFocusedContext(),
              AXPasteboardAdapter.stringAttribute(ctx.element, kAXSubroleAttribute as CFString)
                != "AXSecureTextField",
              let textData = Self.readTextWindow(from: ctx.element) else {
            return nil
        }
        return FieldSnapshot(
            pid: frontmost.processIdentifier,
            windowToken: AXPasteboardAdapter.windowToken(appElement: ctx.app),
            elementHash: CFHash(ctx.element),
            text: textData.text,
            cursorEndUTF16: textData.cursorEndUTF16
        )
    }

    private func readMatchingFieldText(for session: ActiveSession) -> FieldSnapshot? {
        guard !IsSecureEventInputEnabled(),
              let frontmost = NSWorkspace.shared.frontmostApplication,
              frontmost.processIdentifier == session.targetPID,
              let ctx = AXPasteboardAdapter.currentFocusedContext(),
              AXPasteboardAdapter.stringAttribute(ctx.element, kAXSubroleAttribute as CFString)
                != "AXSecureTextField" else {
            return nil
        }
        let winToken = AXPasteboardAdapter.windowToken(appElement: ctx.app)
        if let expectedWin = session.targetWindowToken, winToken != expectedWin { return nil }
        guard CFHash(ctx.element) == session.targetElementHash else { return nil }
        guard let textData = Self.readTextWindow(from: ctx.element) else { return nil }
        return FieldSnapshot(
            pid: frontmost.processIdentifier,
            windowToken: winToken,
            elementHash: session.targetElementHash,
            text: textData.text,
            cursorEndUTF16: textData.cursorEndUTF16
        )
    }

    private static func readTextWindow(from element: AXUIElement) -> (text: String, cursorEndUTF16: Int?)? {
        let selectedRange = readSelectedCFRange(from: element)
        if let totalChars = readNumberOfCharacters(from: element),
           totalChars > maxDirectValueChars,
           let selectedRange {
            let winStart = max(0, selectedRange.location - windowPaddingUTF16)
            let winEnd = min(totalChars, selectedRange.location + selectedRange.length + windowPaddingUTF16)
            let range = CFRange(location: winStart, length: max(0, winEnd - winStart))
            guard let slice = readStringForRange(from: element, range: range) else { return nil }
            let relCursor = (selectedRange.location + selectedRange.length) - winStart
            return (slice, relCursor)
        }
        guard let value = AXPasteboardAdapter.stringAttribute(element, kAXValueAttribute as CFString) else {
            return nil
        }
        let cursorEnd = selectedRange.map { $0.location + $0.length }
        return (value, cursorEnd)
    }

    private static func readNumberOfCharacters(from element: AXUIElement) -> Int? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXNumberOfCharactersAttribute as CFString, &ref) == .success,
              let num = ref as? NSNumber else { return nil }
        return num.intValue
    }

    private static func readSelectedCFRange(from element: AXUIElement) -> CFRange? {
        var rangeRef: CFTypeRef?
        var cfRange = CFRange(location: kCFNotFound, length: 0)
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
              let axVal = rangeRef, CFGetTypeID(axVal) == AXValueGetTypeID(),
              AXValueGetValue(unsafeDowncast(axVal, to: AXValue.self), .cfRange, &cfRange),
              cfRange.location >= 0, cfRange.length >= 0 else {
            return nil
        }
        return cfRange
    }

    private static func readStringForRange(from element: AXUIElement, range: CFRange) -> String? {
        var copy = range
        guard let axRange = AXValueCreate(.cfRange, &copy) else { return nil }
        var outRef: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXStringForRangeParameterizedAttribute as CFString,
            axRange,
            &outRef
        ) == .success else { return nil }
        return outRef as? String
    }
}
