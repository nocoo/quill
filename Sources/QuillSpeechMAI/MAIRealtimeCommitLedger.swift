import Foundation
import QuillCore

public enum MAIRealtimeItemPhase: Sendable, Equatable {
    case pending
    case completedText(String)
    case completedEmpty
    case failed(String)

    public var isTerminal: Bool {
        if case .pending = self { return false }
        return true
    }
}

public struct MAIRealtimeItemState: Sendable, Equatable {
    public let itemID: String
    public var deltas: [String] = []
    public var confirmedText: String = ""
    public var intermediate: String = ""
    public var phase: MAIRealtimeItemPhase = .pending

    public init(itemID: String) {
        self.itemID = itemID
    }
}

public struct MAICommitTicket: Sendable, Equatable {
    public let id: UInt64
    public let clientEventID: String

    public init(id: UInt64) {
        self.id = id
        self.clientEventID = "quill-commit-\(id)"
    }
}

public struct MAIRealtimeCommitLedger: Sendable {
    public private(set) var appendedBytesTotal = 0
    public private(set) var committedBytesTotal = 0
    public private(set) var pendingCommitQueue: [MAICommitTicket] = []
    public private(set) var failedCommitTickets: [(ticketID: UInt64, code: String)] = []
    public private(set) var hasUnattributedResponse = false

    private var nextTicketID: UInt64 = 0
    private var seenServerEventIDs: Set<String> = []
    private var committedItemToTicket: [String: UInt64] = [:]
    private var settledClientEventIDs: Set<String> = []
    private var itemOrder: [String] = []
    private var items: [String: MAIRealtimeItemState] = [:]
    private var completedPrefix = ""
    private var completedPrefixCount = 0

    public init() {}

    public mutating func recordAppended(byteCount: Int) {
        guard byteCount > 0 else { return }
        appendedBytesTotal += byteCount
    }

    public var hasUncommittedAudio: Bool {
        appendedBytesTotal > committedBytesTotal
    }

    public mutating func registerCommit() -> MAICommitTicket {
        nextTicketID += 1
        let ticket = MAICommitTicket(id: nextTicketID)
        committedBytesTotal = appendedBytesTotal
        pendingCommitQueue.append(ticket)
        return ticket
    }

    public mutating func recordCommitted(serverEventID: String?, itemID: String) {
        // Deduplicate BEFORE dequeuing so a replayed T1 acknowledgement never pops pending T2.
        if let serverEventID, seenServerEventIDs.contains(serverEventID) {
            return
        }
        if committedItemToTicket[itemID] != nil {
            if let serverEventID { seenServerEventIDs.insert(serverEventID) }
            return
        }
        guard !pendingCommitQueue.isEmpty else {
            hasUnattributedResponse = true
            return
        }
        let ticket = pendingCommitQueue.removeFirst()
        if let serverEventID { seenServerEventIDs.insert(serverEventID) }
        committedItemToTicket[itemID] = ticket.id
        ensureItem(itemID)
    }

    public mutating func recordError(serverEventID: String?, clientEventID: String?, code: String) {
        if let serverEventID, seenServerEventIDs.contains(serverEventID) {
            return
        }
        guard let clientEventID, !clientEventID.isEmpty else {
            hasUnattributedResponse = true
            return
        }
        if settledClientEventIDs.contains(clientEventID) {
            if let serverEventID { seenServerEventIDs.insert(serverEventID) }
            return
        }
        guard let idx = pendingCommitQueue.firstIndex(where: { $0.clientEventID == clientEventID }) else {
            hasUnattributedResponse = true
            return
        }
        let ticket = pendingCommitQueue.remove(at: idx)
        settledClientEventIDs.insert(clientEventID)
        if let serverEventID { seenServerEventIDs.insert(serverEventID) }
        // Only confirmed empty tail commits are benign; all other itemless commit failures taint completeness.
        if code != "input_audio_buffer_commit_empty" {
            failedCommitTickets.append((ticketID: ticket.id, code: code))
        }
    }

    public mutating func markCommitSendFailed(ticketID: UInt64, code: String) {
        guard let idx = pendingCommitQueue.firstIndex(where: { $0.id == ticketID }) else { return }
        let ticket = pendingCommitQueue.remove(at: idx)
        settledClientEventIDs.insert(ticket.clientEventID)
        failedCommitTickets.append((ticketID: ticket.id, code: code))
    }

    public mutating func recordDelta(itemID: String, text: String) {
        ensureItem(itemID)
        guard var state = items[itemID], state.phase == .pending else { return }
        if !text.isEmpty {
            state.deltas.append(text)
            state.confirmedText.append(text)
            state.intermediate = Self.trimOverlappingPrefix(
                confirmed: state.confirmedText,
                hypothesis: state.intermediate
            )
        }
        items[itemID] = state
    }

    public mutating func recordIntermediate(itemID: String, text: String) {
        ensureItem(itemID)
        guard var state = items[itemID], state.phase == .pending else { return }
        state.intermediate = text
        items[itemID] = state
    }

    public mutating func recordCompleted(itemID: String, transcript: String) {
        ensureItem(itemID)
        guard var state = items[itemID], state.phase == .pending else { return }
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            state.phase = .completedText(trimmed)
        } else {
            let fromDeltas = state.confirmedText.trimmingCharacters(in: .whitespacesAndNewlines)
            state.phase = fromDeltas.isEmpty ? .completedEmpty : .completedText(fromDeltas)
        }
        state.deltas.removeAll()
        state.confirmedText = ""
        state.intermediate = ""
        items[itemID] = state
        advanceCompletedPrefixIfPossible()
    }

    private mutating func advanceCompletedPrefixIfPossible() {
        while completedPrefixCount < itemOrder.count {
            let id = itemOrder[completedPrefixCount]
            guard let state = items[id], state.phase.isTerminal else { break }
            if case .completedText(let text) = state.phase {
                completedPrefix.append(text)
            }
            completedPrefixCount += 1
        }
    }

    public mutating func recordItemFailed(itemID: String, code: String) {
        ensureItem(itemID)
        guard var state = items[itemID], state.phase == .pending else { return }
        state.phase = .failed(code)
        state.intermediate = ""
        items[itemID] = state
    }

    public var isDrainSettled: Bool {
        pendingCommitQueue.isEmpty
            && !hasUnattributedResponse
            && itemOrder.allSatisfy { items[$0]?.phase.isTerminal ?? true }
    }

    public var isCompleteSuccess: Bool {
        guard isDrainSettled, failedCommitTickets.isEmpty else { return false }
        return !itemOrder.contains { id in
            if case .failed = items[id]?.phase { return true }
            return false
        }
    }

    public func livePreview() -> RealtimeTranscriptPreview {
        var confirmed = completedPrefix
        var activeHypothesis = ""
        for idx in completedPrefixCount..<itemOrder.count {
            let id = itemOrder[idx]
            guard let state = items[id] else { continue }
            switch state.phase {
            case .completedText(let text):
                confirmed.append(text)
            case .pending:
                if !state.confirmedText.isEmpty {
                    confirmed.append(state.confirmedText)
                }
                if !state.intermediate.isEmpty {
                    activeHypothesis = Self.dedupeHypothesis(
                        confirmed: confirmed,
                        hypothesis: state.intermediate
                    )
                }
            case .completedEmpty, .failed:
                break
            }
        }
        return RealtimeTranscriptPreview(confirmed: confirmed, hypothesis: activeHypothesis)
    }

    public func settleIfReady(allowComplete: Bool = true) -> RealtimeTranscriptResult? {
        guard isDrainSettled else { return nil }
        let text = collectConfirmedText(includePendingDeltas: false)
        if isCompleteSuccess {
            if text.isEmpty { return .empty }
            return .usable(text: text, completeness: allowComplete ? .complete : .partial)
        }
        if !text.isEmpty {
            return .usable(text: text, completeness: .partial)
        }
        let code = failedCommitTickets.first?.code ?? firstFailedItemCode()
        return .failed(MAIFailureClassifier.classifyServerErrorCode(code, stage: .finish))
    }

    public func settleAtDeadline(
        failure: SpeechFailure? = nil,
        allowComplete: Bool = true
    ) -> RealtimeTranscriptResult {
        if let immediate = settleIfReady(allowComplete: allowComplete) {
            return immediate
        }
        // Only confirmed deltas and completed items may be salvaged; never promote unconfirmed intermediate text.
        let salvaged = collectConfirmedText(includePendingDeltas: true)
        if !salvaged.isEmpty {
            return .usable(text: salvaged, completeness: .partial)
        }
        if let failure {
            return .failed(failure)
        }
        return .failed(SpeechFailure(
            provider: MAISpeechEngine.providerID,
            stage: .finish,
            kind: .requestTimeout,
            reason: .drainTimeout
        ))
    }

    private func collectConfirmedText(includePendingDeltas: Bool) -> String {
        var parts: [String] = []
        for id in itemOrder {
            guard let state = items[id] else { continue }
            switch state.phase {
            case .completedText(let text):
                parts.append(text)
            case .pending where includePendingDeltas:
                let confirmed = state.confirmedText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !confirmed.isEmpty {
                    parts.append(confirmed)
                }
            default:
                break
            }
        }
        return parts.joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func firstFailedItemCode() -> String? {
        for id in itemOrder {
            if case .failed(let code) = items[id]?.phase {
                return code
            }
        }
        return nil
    }

    private mutating func ensureItem(_ itemID: String) {
        if items[itemID] == nil {
            itemOrder.append(itemID)
            items[itemID] = MAIRealtimeItemState(itemID: itemID)
        }
    }

    public static func dedupeHypothesis(confirmed: String, hypothesis: String) -> String {
        trimOverlappingPrefix(confirmed: confirmed, hypothesis: hypothesis)
    }

    private static func trimOverlappingPrefix(confirmed: String, hypothesis: String) -> String {
        guard !confirmed.isEmpty, !hypothesis.isEmpty else { return hypothesis }
        let maxWindow = 256
        let confTail = confirmed.count > maxWindow ? String(confirmed.suffix(maxWindow)) : confirmed
        let confChars = Array(confTail)
        let hypoHead = hypothesis.count > maxWindow ? String(hypothesis.prefix(maxWindow)) : hypothesis
        let hypoChars = Array(hypoHead)
        let maxLen = min(confChars.count, hypoChars.count)

        for len in stride(from: maxLen, through: 1, by: -1) {
            let suffix = confChars[(confChars.count - len)..<confChars.count]
            let prefix = hypoChars[0..<len]
            guard suffix.elementsEqual(prefix) else { continue }
            if len == 1, hypoChars.count > 1, isSingleCJK(hypoChars[0]) {
                continue
            }
            if isASCIIWordBoundaryConflict(confChars: confChars, hypoChars: hypoChars, overlapLen: len) {
                continue
            }
            let dropIdx = hypothesis.index(hypothesis.startIndex, offsetBy: len)
            return String(hypothesis[dropIdx...])
        }
        return hypothesis
    }

    private static func isASCIIWordBoundaryConflict(
        confChars: [Character],
        hypoChars: [Character],
        overlapLen: Int
    ) -> Bool {
        let beforeConf = confChars.count > overlapLen ? confChars[confChars.count - overlapLen - 1] : nil
        let afterHypo = hypoChars.count > overlapLen ? hypoChars[overlapLen] : nil
        let firstOverlap = hypoChars[0]
        let lastOverlap = hypoChars[overlapLen - 1]
        if let beforeConf, isASCIIAlnum(beforeConf) && isASCIIAlnum(firstOverlap) {
            return true
        }
        if let afterHypo, isASCIIAlnum(lastOverlap) && isASCIIAlnum(afterHypo) {
            return true
        }
        return false
    }

    private static func isASCIIAlnum(_ ch: Character) -> Bool {
        ch.isASCII && (ch.isLetter || ch.isNumber)
    }

    private static func isSingleCJK(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first else { return false }
        return (0x4E00...0x9FFF).contains(scalar.value)
    }
}
