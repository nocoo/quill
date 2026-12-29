import Foundation
import QuillCore
import QuillSpeechMAI
import Testing

@Suite("MAIRealtimeClient")
struct MAIRealtimeClientTests {
    @Test("word-boundary dedupe avoids mangling words and CJK characters")
    func dedupeHypothesis() {
        #expect(MAIRealtimeCommitLedger.dedupeHypothesis(confirmed: "makes", hypothesis: "sense") == "sense")
        #expect(MAIRealtimeCommitLedger.dedupeHypothesis(confirmed: "你好", hypothesis: "好朋友") == "好朋友")
        #expect(MAIRealtimeCommitLedger.dedupeHypothesis(confirmed: "Hello wor", hypothesis: "world") == "world")
        #expect(MAIRealtimeCommitLedger.dedupeHypothesis(confirmed: "你好世界", hypothesis: "世界和平") == "和平")
        #expect(MAIRealtimeCommitLedger.dedupeHypothesis(confirmed: "", hypothesis: "abc") == "abc")
    }

    @Test("replayed T1 committed event does not consume pending T2 ticket")
    func idempotentCommitTickets() {
        var ledger = MAIRealtimeCommitLedger()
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

    @Test("separates isDrainSettled from isCompleteSuccess and deadline salvage")
    func completenessMatrixAndSalvage() {
        var okWithEmpty = MAIRealtimeCommitLedger()
        okWithEmpty.recordAppended(byteCount: 100)
        _ = okWithEmpty.registerCommit()
        okWithEmpty.recordCommitted(serverEventID: "e1", itemID: "i1")
        okWithEmpty.recordCompleted(itemID: "i1", transcript: "你好")
        okWithEmpty.recordCompleted(itemID: "aux", transcript: "")
        #expect(okWithEmpty.settleIfReady() == .usable(text: "你好", completeness: .complete))
        #expect(okWithEmpty.settleIfReady(allowComplete: false) == .usable(text: "你好", completeness: .partial))

        var failedItem = MAIRealtimeCommitLedger()
        failedItem.recordAppended(byteCount: 100)
        _ = failedItem.registerCommit()
        failedItem.recordCommitted(serverEventID: "e1", itemID: "i1")
        failedItem.recordCompleted(itemID: "i1", transcript: "把这段翻译成英文")
        failedItem.recordItemFailed(itemID: "i2", code: "asr_error")
        #expect(failedItem.isDrainSettled && !failedItem.isCompleteSuccess)
        #expect(failedItem.settleIfReady() == .usable(text: "把这段翻译成英文", completeness: .partial))

        var benignEmpty = MAIRealtimeCommitLedger()
        benignEmpty.recordAppended(byteCount: 100)
        let te = benignEmpty.registerCommit()
        benignEmpty.recordError(
            serverEventID: "ee",
            clientEventID: te.clientEventID,
            code: "input_audio_buffer_commit_empty"
        )
        #expect(benignEmpty.isCompleteSuccess && benignEmpty.settleIfReady() == .empty)

        var salvage = MAIRealtimeCommitLedger()
        salvage.recordAppended(byteCount: 100)
        _ = salvage.registerCommit()
        salvage.recordCommitted(serverEventID: "e1", itemID: "i1")
        salvage.recordDelta(itemID: "i1", text: "已确认")
        salvage.recordIntermediate(itemID: "i1", text: "未确认尾部")
        #expect(salvage.livePreview().combined == "已确认未确认尾部")
        #expect(salvage.settleAtDeadline() == .usable(text: "已确认", completeness: .partial))

        var orphan = MAIRealtimeCommitLedger()
        orphan.recordCommitted(serverEventID: "o1", itemID: "i0")
        #expect(orphan.hasUnattributedResponse)
        var deltaFallback = MAIRealtimeCommitLedger()
        deltaFallback.recordAppended(byteCount: 64)
        _ = deltaFallback.registerCommit()
        deltaFallback.recordCommitted(serverEventID: "c1", itemID: "i1")
        deltaFallback.recordDelta(itemID: "i1", text: "fromDelta")
        deltaFallback.recordCompleted(itemID: "i1", transcript: "")
        #expect(deltaFallback.settleIfReady() == .usable(text: "fromDelta", completeness: .complete))
    }

    @Test("protocol omits prompt, prebuffers early audio, and pads 360ms trailing silence")
    func prebufferTrailingSilenceAndFinish() async throws {
        let cfgJSON = MAIRealtimeProtocol.sessionUpdateJSON(language: nil)
        #expect(!cfgJSON.contains("\"prompt\""))
        #expect(cfgJSON.contains("\"mai-transcribe-2-streaming\""))

        let session = MAIScriptedSession()
        let transport = MAIScriptedTransport()
        transport.session = session
        let sink = InMemorySpeechDiagnosticsSink()
        let client = MAIRealtimeStreamClient(
            context: SpeechRealtimeClientContext(
                request: SpeechRealtimeRequest(baseURL: "https://larky.hexly.ai/mai", apiKey: "lky_test", drainMaxMs: 250),
                transport: transport,
                diagnostics: sink,
                sessionToken: 42
            )
        )
        try await client.start()
        await client.appendPCM(Data(repeating: 1, count: 1_280))
        #expect(session.sent.filter { $0.contains("input_audio_buffer.append") }.isEmpty)

        session.push(#"{"type":"session.updated"}"#)
        try await client.waitUntilReady()
        #expect(session.sent.contains { $0.contains("input_audio_buffer.append") })

        let finishTask = Task { await client.finish() }
        try? await Task.sleep(nanoseconds: 25_000_000)
        session.push(#"{"type":"input_audio_buffer.committed","event_id":"s1","item_id":"i1"}"#)
        session.push(
            #"{"type":"conversation.item.input_audio_transcription.completed","item_id":"i1","transcript":"你好 Larky"}"#
        )
        let result = await finishTask.value
        #expect(result == .usable(text: "你好 Larky", completeness: .complete))
        #expect(session.closedNormal == true)
        let appendFrames = session.sent.filter { $0.contains("input_audio_buffer.append") }
        #expect(appendFrames.count >= 2)
        #expect(sink.recentEvents(limit: 20).contains { $0.kind == .finishSucceeded && $0.sessionToken == 42 })
    }

    @Test("client maps 403 ip_not_allowed and abort sends zero commits")
    func handshake403AndAbort() async throws {
        let transport = MAIScriptedTransport()
        transport.connectError = TransportError.connectionClosed(code: nil, reason: "rejected")
        transport.diagResponse = (403, Data(#"{"error":{"code":"ip_not_allowed","message":"blocked"}}"#.utf8))
        let failing = MAIRealtimeStreamClient(
            context: SpeechRealtimeClientContext(
                request: SpeechRealtimeRequest(baseURL: "https://larky.hexly.ai/mai", apiKey: "lky_test"),
                transport: transport
            )
        )
        do {
            try await failing.start()
            Issue.record("Expected accessDeniedIP failure")
        } catch let failure as SpeechFailure {
            #expect(failure.kind == .accessDeniedIP && failure.diagnosticProbeStatus == 403)
        }

        let abortSession = MAIScriptedSession()
        transport.connectError = nil
        transport.diagResponse = nil
        transport.session = abortSession
        let abortable = MAIRealtimeStreamClient(
            context: SpeechRealtimeClientContext(
                request: SpeechRealtimeRequest(baseURL: "https://larky.hexly.ai/mai", apiKey: "lky_test"),
                transport: transport
            )
        )
        try await abortable.start()
        await abortable.abort()
        #expect(abortSession.sent.filter { $0.contains("input_audio_buffer.commit") }.isEmpty)
        #expect(abortSession.closedNormal == false)
    }

    @Test("buffer overflow demotes complete to partial and records overflow event")
    func bufferOverflowDemotesComplete() async throws {
        let session = MAIScriptedSession()
        let transport = MAIScriptedTransport()
        transport.session = session
        let sink = InMemorySpeechDiagnosticsSink()
        let client = MAIRealtimeStreamClient(
            context: SpeechRealtimeClientContext(
                request: SpeechRealtimeRequest(baseURL: "https://larky.hexly.ai/mai", apiKey: "lky_test", drainMaxMs: 200),
                transport: transport,
                diagnostics: sink
            )
        )
        try await client.start()
        await client.noteUpstreamBufferOverflow()
        session.push(#"{"type":"session.updated"}"#)
        try await client.waitUntilReady()
        await client.appendPCM(Data(repeating: 1, count: 640))
        let finishTask = Task { await client.finish() }
        try? await Task.sleep(nanoseconds: 25_000_000)
        session.push(#"{"type":"input_audio_buffer.committed","event_id":"s1","item_id":"i1"}"#)
        let done = "{\"type\":\"conversation.item.input_audio_transcription.completed\","
            + "\"item_id\":\"i1\",\"transcript\":\"溢出降级\"}"
        session.push(done)
        #expect(await finishTask.value == .usable(text: "溢出降级", completeness: .partial))
        #expect(sink.recentEvents(limit: 20).contains { $0.kind == .streamBufferOverflow })
    }

    @Test("multi-turn warm reuse via SpeechWarmConnectionPool returns clean lease and reports metrics")
    func warmPoolMultiTurnReuse() async throws {
        let engine = MAISpeechEngine()
        let transport = MAIScriptedTransport()
        let reusedWS = MAIScriptedSession(incoming: [#"{"type":"session.updated"}"#])
        transport.session = reusedWS
        let sink = InMemorySpeechDiagnosticsSink()
        let pool = SpeechWarmConnectionPool(transport: transport, isTestMode: false, diagnostics: sink)
        let req = SpeechRealtimeRequest(baseURL: "https://larky.hexly.ai/mai", apiKey: "lky_pool", drainMaxMs: 250)
        await pool.prewarm(engine: engine, request: req)
        for _ in 0..<40 where await !pool.hasReadySlot {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(await pool.hasReadySlot)

        let metrics = MAIMetricsBox()
        let client1 = engine.makeRealtimeClient(context: SpeechRealtimeClientContext(
            request: req,
            transport: transport,
            warmPool: pool,
            diagnostics: sink,
            onPreview: { _ in },
            onMetrics: { metrics.append($0) }
        ))
        try await client1.start()
        await client1.appendPCM(Data(repeating: 1, count: 640))
        let f1 = Task { await client1.finish() }
        try? await Task.sleep(for: .milliseconds(25))
        reusedWS.push(#"{"type":"input_audio_buffer.committed","event_id":"s1","item_id":"i1"}"#)
        let done1 = "{\"type\":\"conversation.item.input_audio_transcription.completed\","
            + "\"item_id\":\"i1\",\"transcript\":\"第一句\"}"
        reusedWS.push(done1)
        #expect(await f1.value == .usable(text: "第一句", completeness: .complete))
        #expect(metrics.first()?.reusedConnection == true)
        #expect(await pool.hasReadySlot)

        let client2 = engine.makeRealtimeClient(context: SpeechRealtimeClientContext(
            request: req, transport: transport, warmPool: pool, diagnostics: sink
        ))
        try await client2.start()
        await client2.appendPCM(Data(repeating: 2, count: 640))
        let f2 = Task { await client2.finish() }
        try? await Task.sleep(for: .milliseconds(25))
        reusedWS.push(#"{"type":"input_audio_buffer.committed","event_id":"s2","item_id":"i2"}"#)
        let done2 = "{\"type\":\"conversation.item.input_audio_transcription.completed\","
            + "\"item_id\":\"i2\",\"transcript\":\"第二句\"}"
        reusedWS.push(done2)
        #expect(await f2.value == .usable(text: "第二句", completeness: .complete))
        #expect(reusedWS.sent.filter { $0.contains("session.update") }.count == 1)
    }

    @Test("handles missing key and server handshake rate-limit failure cleanly")
    func clientHandshakeErrors() async throws {
        let transport = MAIScriptedTransport()
        let missingKey = MAIRealtimeStreamClient(
            context: SpeechRealtimeClientContext(
                request: SpeechRealtimeRequest(baseURL: "https://larky.hexly.ai/mai", apiKey: ""),
                transport: transport
            )
        )
        do {
            try await missingKey.start()
            Issue.record("Expected missingCredentials")
        } catch let err as SpeechFailure {
            #expect(err.kind == .missingCredentials)
        }

        let session = MAIScriptedSession()
        transport.session = session
        let client = MAIRealtimeStreamClient(
            context: SpeechRealtimeClientContext(
                request: SpeechRealtimeRequest(
                    baseURL: "https://larky.hexly.ai/mai",
                    apiKey: "lky_test",
                    language: "zh",
                    handshakeTimeoutSeconds: 0.15,
                    drainMaxMs: 120
                ),
                transport: transport
            )
        )
        try await client.start()
        session.push(#"{"type":"error","error":{"code":"rate_limit_exceeded","message":"429"}}"#)
        if case .failed(let failure) = await client.finish() {
            #expect(failure.kind == .quotaOrRateLimited)
        } else {
            Issue.record("Expected quotaOrRateLimited failure")
        }
    }

    @Test("handles item failure and send failure during stream cleanly")
    func clientItemAndSendFailure() async throws {
        let transport = MAIScriptedTransport()
        let session = MAIScriptedSession()
        transport.session = session
        let client = MAIRealtimeStreamClient(
            context: SpeechRealtimeClientContext(
                request: SpeechRealtimeRequest(baseURL: "https://larky.hexly.ai/mai", apiKey: "lky_test", drainMaxMs: 100),
                transport: transport
            )
        )
        try await client.start()
        session.push(#"{"type":"session.updated"}"#)
        try await client.waitUntilReady()
        await client.appendPCM(Data(repeating: 3, count: 640))
        await client.commitSegment()
        session.push(#"{"type":"error","event_id":"e9","item_id":"ix","error":{"code":"asr_fail","message":"boom"}}"#)
        try? await Task.sleep(for: .milliseconds(20))
        if case .failed(let err) = await client.finish() {
            #expect(err.kind == .upstreamServerError)
        } else {
            Issue.record("Expected item failure")
        }
    }
}
