import Foundation
import QuillCore
import Testing

final class ScriptedRealtimeSession: RealtimeWebSocketSession, @unchecked Sendable {
    private let lock = NSLock()
    var sent: [String] = []
    var closedNormal: Bool?
    var sendError: Error?
    private var incoming: [String]
    private var waiters: [CheckedContinuation<String, Error>] = []

    init(incoming: [String] = []) {
        self.incoming = incoming
    }

    func push(_ text: String) {
        let waiter: CheckedContinuation<String, Error>? = lock.withLock {
            if !waiters.isEmpty {
                return waiters.removeFirst()
            }
            incoming.append(text)
            return nil
        }
        waiter?.resume(returning: text)
    }

    func failAll(_ error: Error) {
        let list: [CheckedContinuation<String, Error>] = lock.withLock {
            let copy = waiters
            waiters.removeAll()
            return copy
        }
        for waiter in list {
            waiter.resume(throwing: error)
        }
    }

    func sendText(_ text: String) async throws {
        if let err = lock.withLock({ sendError }) {
            throw err
        }
        lock.withLock { sent.append(text) }
    }

    func receiveText() async throws -> String {
        let queued: String? = lock.withLock {
            incoming.isEmpty ? nil : incoming.removeFirst()
        }
        if let queued { return queued }
        return try await withCheckedThrowingContinuation { cont in
            lock.withLock { waiters.append(cont) }
        }
    }

    func close(normal: Bool) {
        lock.withLock { closedNormal = normal }
        failAll(TransportError.connectionClosed(code: nil, reason: "closed"))
    }
}

final class ScriptedRealtimeTransport: RealtimeWebSocketTransport, @unchecked Sendable {
    var session: ScriptedRealtimeSession?
    var connectError: Error?
    var diagResponse: (statusCode: Int, body: Data)?

    func connect(
        url: URL,
        headers: [String: String],
        timeoutSeconds: TimeInterval
    ) async throws -> any RealtimeWebSocketSession {
        if let connectError { throw connectError }
        guard let session else { throw TransportError.connectionClosed(code: nil, reason: "no session") }
        return session
    }

    func diagnoseHTTP(
        url: URL,
        headers: [String: String],
        timeoutSeconds: TimeInterval
    ) async -> (statusCode: Int, body: Data)? {
        diagResponse
    }
}

@Suite("MaiRealtimeClient")
struct MaiRealtimeClientTests {
    @Test("word-boundary dedupe avoids mangling words and CJK characters")
    func dedupeHypothesis() {
        #expect(RealtimeCommitLedger.dedupeHypothesis(confirmed: "makes", hypothesis: "sense") == "sense")
        #expect(RealtimeCommitLedger.dedupeHypothesis(confirmed: "你好", hypothesis: "好朋友") == "好朋友")
        #expect(RealtimeCommitLedger.dedupeHypothesis(confirmed: "Hello wor", hypothesis: "world") == "world")
        #expect(RealtimeCommitLedger.dedupeHypothesis(confirmed: "你好世界", hypothesis: "世界和平") == "和平")
        #expect(RealtimeCommitLedger.dedupeHypothesis(confirmed: "", hypothesis: "abc") == "abc")
    }

    @Test("replayed T1 committed event does not consume pending T2 ticket")
    func idempotentCommitTickets() {
        var ledger = RealtimeCommitLedger()
        ledger.recordAppended(byteCount: 1_280)
        let t1 = ledger.registerCommit()
        ledger.recordAppended(byteCount: 1_280)
        let t2 = ledger.registerCommit()

        ledger.recordCommitted(serverEventID: "srv-1", itemID: "item-1")
        ledger.recordCommitted(serverEventID: "srv-1", itemID: "item-1")
        ledger.recordCommitted(serverEventID: "srv-dup", itemID: "item-1")
        #expect(ledger.pendingCommitQueue == [t2])
        #expect(!ledger.isDrainSettled)

        ledger.recordCompleted(itemID: "item-1", transcript: "第一段")
        #expect(ledger.settleIfReady() == nil)

        ledger.recordCommitted(serverEventID: "srv-2", itemID: "item-2")
        ledger.recordCompleted(itemID: "item-2", transcript: "第二段")
        #expect(t1.id == 1 && t2.id == 2)
        #expect(ledger.settleIfReady() == .usable(text: "第一段第二段", completeness: .complete))
    }

    @Test("separates isDrainSettled from isCompleteSuccess across empty, failed item, and itemless error")
    func completenessMatrix() {
        var okWithEmpty = RealtimeCommitLedger()
        okWithEmpty.recordAppended(byteCount: 100)
        _ = okWithEmpty.registerCommit()
        okWithEmpty.recordCommitted(serverEventID: "e1", itemID: "i1")
        okWithEmpty.recordCompleted(itemID: "i1", transcript: "你好")
        okWithEmpty.recordCompleted(itemID: "aux", transcript: "")
        #expect(okWithEmpty.settleIfReady() == .usable(text: "你好", completeness: .complete))

        var failedItem = RealtimeCommitLedger()
        failedItem.recordAppended(byteCount: 100)
        _ = failedItem.registerCommit()
        failedItem.recordCommitted(serverEventID: "e1", itemID: "i1")
        failedItem.recordCompleted(itemID: "i1", transcript: "把这段翻译成英文")
        failedItem.recordItemFailed(itemID: "i2", code: "asr_error")
        #expect(failedItem.isDrainSettled)
        #expect(!failedItem.isCompleteSuccess)
        #expect(failedItem.settleIfReady() == .usable(text: "把这段翻译成英文", completeness: .partial))

        var itemlessError = RealtimeCommitLedger()
        itemlessError.recordAppended(byteCount: 100)
        _ = itemlessError.registerCommit()
        itemlessError.recordCommitted(serverEventID: "e1", itemID: "i1")
        itemlessError.recordCompleted(itemID: "i1", transcript: "把这段翻译成英文")
        itemlessError.recordAppended(byteCount: 100)
        let t2 = itemlessError.registerCommit()
        itemlessError.recordError(serverEventID: "e2", clientEventID: t2.clientEventID, code: "server_busy")
        #expect(itemlessError.isDrainSettled)
        #expect(itemlessError.settleIfReady() == .usable(text: "把这段翻译成英文", completeness: .partial))

        var benignEmpty = RealtimeCommitLedger()
        benignEmpty.recordAppended(byteCount: 100)
        let te = benignEmpty.registerCommit()
        benignEmpty.recordError(
            serverEventID: "ee",
            clientEventID: te.clientEventID,
            code: "input_audio_buffer_commit_empty"
        )
        #expect(benignEmpty.isCompleteSuccess)
        #expect(benignEmpty.settleIfReady() == .empty)

        var unattributed = RealtimeCommitLedger()
        unattributed.recordAppended(byteCount: 100)
        _ = unattributed.registerCommit()
        unattributed.recordError(serverEventID: "eu", clientEventID: nil, code: "unknown")
        #expect(unattributed.hasUnattributedResponse)
        #expect(!unattributed.isCompleteSuccess)
    }

    @Test("deadline salvage keeps confirmed deltas and excludes unconfirmed intermediate text")
    func deadlineSalvage() {
        var ledger = RealtimeCommitLedger()
        ledger.recordAppended(byteCount: 100)
        _ = ledger.registerCommit()
        ledger.recordCommitted(serverEventID: "e1", itemID: "i1")
        ledger.recordDelta(itemID: "i1", text: "已确认")
        ledger.recordIntermediate(itemID: "i1", text: "未确认尾部")
        #expect(ledger.livePreview().combined == "已确认未确认尾部")
        #expect(ledger.settleAtDeadline() == .usable(text: "已确认", completeness: .partial))
    }

    @Test("protocol omits prompt and client prebuffers early audio until session.updated")
    func clientPrebufferAndFinish() async throws {
        let cfgJSON = MaiRealtimeProtocol.sessionUpdateJSON(language: nil)
        #expect(!cfgJSON.contains("\"prompt\""))
        #expect(cfgJSON.contains("\"mai-transcribe-2-streaming\""))

        let session = ScriptedRealtimeSession()
        let transport = ScriptedRealtimeTransport()
        transport.session = session
        let client = MaiRealtimeStreamClient(
            config: MaiRealtimeConfig(baseURL: "https://larky.hexly.ai/mai", apiKey: "lky_test", drainMaxMs: 200),
            transport: transport
        )
        try await client.start()
        await client.appendPCM(Data(repeating: 1, count: 1_280))
        #expect(session.sent.filter { $0.contains("input_audio_buffer.append") }.isEmpty)

        session.push("{\"type\":\"session.updated\"}")
        try? await Task.sleep(nanoseconds: 20_000_000)
        #expect(session.sent.contains { $0.contains("input_audio_buffer.append") })

        let finishTask = Task { await client.finish() }
        try? await Task.sleep(nanoseconds: 20_000_000)
        session.push("{\"type\":\"input_audio_buffer.committed\",\"event_id\":\"s1\",\"item_id\":\"i1\"}")
        session.push(
            "{\"type\":\"conversation.item.input_audio_transcription.completed\","
            + "\"item_id\":\"i1\",\"transcript\":\"你好 Larky\"}"
        )
        let result = await finishTask.value
        #expect(result == .usable(text: "你好 Larky", completeness: .complete))
        #expect(session.closedNormal == true)
    }

    @Test("client surfaces structured HTTP 403 ip_not_allowed and abort sends zero commits")
    func handshake403AndAbort() async throws {
        let transport = ScriptedRealtimeTransport()
        transport.connectError = TransportError.connectionClosed(code: nil, reason: "bad status")
        transport.diagResponse = (
            statusCode: 403,
            body: Data("{\"error\":{\"code\":\"ip_not_allowed\",\"message\":\"blocked\"}}".utf8)
        )
        let failing = MaiRealtimeStreamClient(
            config: MaiRealtimeConfig(baseURL: "https://larky.hexly.ai/mai", apiKey: "lky_test"),
            transport: transport
        )
        await #expect(
            throws: TransportError.handshakeRejected(statusCode: 403, errorCode: "ip_not_allowed", message: "blocked")
        ) {
            try await failing.start()
        }

        let session = ScriptedRealtimeSession()
        transport.connectError = nil
        transport.session = session
        let abortable = MaiRealtimeStreamClient(
            config: MaiRealtimeConfig(baseURL: "https://larky.hexly.ai/mai", apiKey: "lky_test"),
            transport: transport
        )
        try await abortable.start()
        await abortable.abort()
        #expect(session.sent.filter { $0.contains("input_audio_buffer.commit") }.isEmpty)
        #expect(session.closedNormal == false)
    }

    @Test("finish before session.updated flushes audio, handles deltas, errors, and deadline salvage")
    func earlyReleaseDeltaAndTimeout() async throws {
        let transport = ScriptedRealtimeTransport()
        let missingKey = MaiRealtimeStreamClient(
            config: MaiRealtimeConfig(baseURL: "https://larky.hexly.ai/mai", apiKey: ""),
            transport: transport
        )
        await #expect(throws: TransportError.missingAPIKey) {
            try await missingKey.start()
        }

        let session = ScriptedRealtimeSession()
        transport.session = session
        final class PreviewBox: @unchecked Sendable { var latest = RealtimeTranscriptPreview() }
        let previews = PreviewBox()
        let client = MaiRealtimeStreamClient(
            config: MaiRealtimeConfig(
                baseURL: "https://larky.hexly.ai/mai",
                apiKey: "lky_test",
                language: "zh",
                handshakeTimeoutSeconds: 1.0,
                drainMaxMs: 120
            ),
            transport: transport
        ) { previews.latest = $0 }
        try await client.start()
        await client.appendPCM(Data(repeating: 2, count: 640))

        let earlyFinish = Task { await client.finish() }
        try? await Task.sleep(nanoseconds: 20_000_000)
        session.push("{\"type\":\"session.updated\"}")
        try? await Task.sleep(nanoseconds: 20_000_000)
        session.push("{\"type\":\"input_audio_buffer.committed\",\"event_id\":\"s1\",\"item_id\":\"i1\"}")
        session.push(
            "{\"type\":\"conversation.item.input_audio_transcription.delta\","
            + "\"item_id\":\"i1\",\"delta\":\"你好\"}"
        )
        session.push(
            "{\"type\":\"conversation.item.input_audio_transcription.intermediate\","
            + "\"item_id\":\"i1\",\"delta\":\"世界\"}"
        )
        let salvaged = await earlyFinish.value
        #expect(salvaged == .usable(text: "你好", completeness: .partial))
        #expect(previews.latest.combined == "你好世界")
    }

    @Test("client surfaces item failure on finish")
    func clientItemFailure() async throws {
        let transport = ScriptedRealtimeTransport()
        let session2 = ScriptedRealtimeSession()
        transport.session = session2
        let client2 = MaiRealtimeStreamClient(
            config: MaiRealtimeConfig(baseURL: "https://larky.hexly.ai/mai", apiKey: "lky_test", drainMaxMs: 120),
            transport: transport
        )
        try await client2.start()
        session2.push("{\"type\":\"session.updated\"}")
        try? await Task.sleep(nanoseconds: 15_000_000)
        await client2.appendPCM(Data(repeating: 3, count: 640))
        await client2.commitSegment()
        session2.push(
            "{\"type\":\"error\",\"event_id\":\"e9\",\"item_id\":\"ix\","
            + "\"error\":{\"code\":\"asr_fail\",\"message\":\"boom\"}}"
        )
        try? await Task.sleep(nanoseconds: 15_000_000)
        let failed = await client2.finish()
        if case .failed = failed { #expect(Bool(true)) } else { Issue.record("Expected failure") }

        #expect(MaiRealtimeProtocol.extractGatewayError(from: Data("not-json".utf8)).code == nil)
        let session3 = ScriptedRealtimeSession()
        transport.session = session3
        let client3 = MaiRealtimeStreamClient(
            config: MaiRealtimeConfig(
                baseURL: "https://larky.hexly.ai/mai",
                apiKey: "lky_test",
                handshakeTimeoutSeconds: 0.1,
                drainMaxMs: 50
            ),
            transport: transport
        )
        try await client3.start()
        let timeoutRes = await client3.finish()
        if case .failed = timeoutRes { #expect(Bool(true)) } else { Issue.record("Expected timeout failure") }
        let afterAbort = await client3.finish()
        if case .failed = afterAbort { #expect(Bool(true)) } else { Issue.record("Expected failure after close") }

        await client3.abort()
        if case .failed(let abortMsg) = await client3.finish() {
            #expect(!abortMsg.isEmpty)
        } else {
            Issue.record("Expected failure after abort")
        }
    }

    @Test("ledger handles unattributed committed, duplicate error, and empty fallback from deltas")
    func ledgerExtraEdgeCases() {
        var ledger = RealtimeCommitLedger()
        ledger.recordCommitted(serverEventID: "orphan", itemID: "i0")
        #expect(ledger.hasUnattributedResponse)

        var ledger2 = RealtimeCommitLedger()
        ledger2.recordAppended(byteCount: 64)
        let ticket = ledger2.registerCommit()
        ledger2.recordError(serverEventID: "e1", clientEventID: ticket.clientEventID, code: "bad")
        ledger2.recordError(serverEventID: "e1", clientEventID: ticket.clientEventID, code: "bad")
        ledger2.recordError(serverEventID: "e2", clientEventID: ticket.clientEventID, code: "bad")
        #expect(ledger2.failedCommitTickets.count == 1)

        var ledger3 = RealtimeCommitLedger()
        ledger3.recordAppended(byteCount: 64)
        _ = ledger3.registerCommit()
        ledger3.recordCommitted(serverEventID: "c1", itemID: "i1")
        ledger3.recordDelta(itemID: "i1", text: "fromDelta")
        ledger3.recordCompleted(itemID: "i1", transcript: "")
        #expect(ledger3.settleIfReady() == .usable(text: "fromDelta", completeness: .complete))
    }
}
