import Foundation
import QuillCore
import Testing

@Suite("WarmConnectionPool")
struct WarmConnectionPoolTests {
    @Test("parses server intermediate field and wakes finish when warm attach completes")
    func intermediateFieldAndWarmPoolFinish() async throws {
        let session = ScriptedRealtimeSession(incoming: ["{\"type\":\"session.updated\"}"])
        let transport = ScriptedRealtimeTransport()
        transport.session = session
        final class PreviewBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value = RealtimeTranscriptPreview()
            func set(_ next: RealtimeTranscriptPreview) { lock.withLock { value = next } }
            func get() -> RealtimeTranscriptPreview { lock.withLock { value } }
        }
        let previews = PreviewBox()
        let cfg = MaiRealtimeConfig(baseURL: "https://larky.hexly.ai/mai", apiKey: "lky_warm", drainMaxMs: 200)
        let pool = LarkyWarmConnectionPool(transport: transport, isTestMode: false, idleTTLSeconds: 5.0)
        await pool.prewarm(config: cfg)
        try? await Task.sleep(nanoseconds: 35_000_000)

        let client = MaiRealtimeStreamClient(
            config: cfg,
            transport: transport,
            warmPool: pool
        ) { previews.set($0) }
        await client.appendPCM(Data(repeating: 9, count: 640))
        try await client.start()
        #expect(session.sent.filter { $0.contains("session.update") }.count == 1)
        #expect(session.sent.contains { $0.contains("input_audio_buffer.append") })

        let inter = "{\"type\":\"conversation.item.input_audio_transcription.intermediate\","
            + "\"item_id\":\"i1\",\"intermediate\":\"正在说话\"}"
        session.push(inter)
        var got = ""
        for _ in 0..<60 {
            got = previews.get().hypothesis
            if got == "正在说话" { break }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(got == "正在说话")

        let finishTask = Task { await client.finish() }
        try? await Task.sleep(nanoseconds: 20_000_000)
        session.push("{\"type\":\"input_audio_buffer.committed\",\"event_id\":\"s1\",\"item_id\":\"i1\"}")
        session.push(
            "{\"type\":\"conversation.item.input_audio_transcription.completed\","
            + "\"item_id\":\"i1\",\"transcript\":\"正在说话完成了\"}"
        )
        session.push(
            "{\"type\":\"conversation.item.input_audio_transcription.completed\","
            + "\"item_id\":\"i1\",\"transcript\":\"晚到重复不应覆盖\"}"
        )
        #expect(await finishTask.value == .usable(text: "正在说话完成了", completeness: .complete))
    }

    @Test("finish started while warm acquire is pending succeeds immediately when ready")
    func finishBeforeWarmAcquireResolves() async throws {
        let slowWS = ScriptedRealtimeSession()
        let transport = ScriptedRealtimeTransport()
        transport.session = slowWS
        let cfg = MaiRealtimeConfig(
            baseURL: "https://larky.hexly.ai/mai",
            apiKey: "lky_warm_race",
            handshakeTimeoutSeconds: 1.5,
            drainMaxMs: 250
        )
        let pool = LarkyWarmConnectionPool(transport: transport, isTestMode: false, idleTTLSeconds: 5.0)
        await pool.prewarm(config: cfg)
        let client = MaiRealtimeStreamClient(config: cfg, transport: transport, warmPool: pool)
        let startTask = Task { try await client.start() }
        await client.appendPCM(Data(repeating: 3, count: 640))
        let finishTask = Task { await client.finish() }
        try? await Task.sleep(nanoseconds: 25_000_000)
        slowWS.push("{\"type\":\"session.updated\"}")
        try await startTask.value
        try? await Task.sleep(nanoseconds: 20_000_000)
        slowWS.push("{\"type\":\"input_audio_buffer.committed\",\"event_id\":\"s1\",\"item_id\":\"i1\"}")
        slowWS.push(
            "{\"type\":\"conversation.item.input_audio_transcription.completed\","
            + "\"item_id\":\"i1\",\"transcript\":\"短句成功\"}"
        )
        #expect(await finishTask.value == .usable(text: "短句成功", completeness: .complete))
    }

    @Test("pool respects testMode, mismatch, TTL expiry, and single-flight coalescing")
    func poolControlsAndSingleFlight() async {
        let transport = ScriptedRealtimeTransport()
        let cfg = MaiRealtimeConfig(baseURL: "https://larky.hexly.ai/mai", apiKey: "lky_pool", drainMaxMs: 200)

        let disabled = LarkyWarmConnectionPool(transport: transport, isTestMode: true)
        await disabled.prewarm(config: cfg)
        #expect(await disabled.acquireSession(for: cfg) == nil)

        let slowWS = ScriptedRealtimeSession()
        transport.session = slowWS
        let pool = LarkyWarmConnectionPool(transport: transport, isTestMode: false, idleTTLSeconds: 5.0)
        await pool.prewarm(config: cfg)
        let coalescedTask = Task { await pool.acquireSession(for: cfg) }
        try? await Task.sleep(nanoseconds: 25_000_000)
        slowWS.push("{\"type\":\"session.updated\"}")
        let coalesced = await coalescedTask.value
        #expect(coalesced != nil)
        await coalesced?.close(normal: true)

        let other = MaiRealtimeConfig(baseURL: "https://larky.hexly.ai/mai", apiKey: "lky_other")
        transport.session = ScriptedRealtimeSession(incoming: ["{\"type\":\"session.updated\"}"])
        await pool.prewarm(config: cfg)
        try? await Task.sleep(nanoseconds: 35_000_000)
        #expect(await pool.currentStatus == .ready)
        #expect(await pool.acquireSession(for: other) == nil)
        #expect(!(await pool.hasReadySlot))

        transport.session = ScriptedRealtimeSession(incoming: ["{\"type\":\"session.updated\"}"])
        let shortPool = LarkyWarmConnectionPool(transport: transport, isTestMode: false, idleTTLSeconds: 0.1)
        await shortPool.prewarm(config: cfg)
        try? await Task.sleep(nanoseconds: 180_000_000)
        #expect(!(await shortPool.hasReadySlot))
    }

    @Test("multi-turn reuse returns clean session to pool and reports latency metrics")
    func multiTurnReuseAndMetrics() async throws {
        let transport = ScriptedRealtimeTransport()
        let cfg = MaiRealtimeConfig(baseURL: "https://larky.hexly.ai/mai", apiKey: "lky_pool", drainMaxMs: 200)
        let reusedWS = ScriptedRealtimeSession(incoming: ["{\"type\":\"session.updated\"}"])
        transport.session = reusedWS
        let pool = LarkyWarmConnectionPool(transport: transport, isTestMode: false, idleTTLSeconds: 5.0)
        await pool.prewarm(config: cfg)
        try? await Task.sleep(nanoseconds: 35_000_000)

        final class MetricsBox: @unchecked Sendable {
            private let lock = NSLock()
            var list: [RealtimeLatencyMetrics] = []
            func append(_ entry: RealtimeLatencyMetrics) { lock.withLock { list.append(entry) } }
            func all() -> [RealtimeLatencyMetrics] { lock.withLock { list } }
        }
        let metrics = MetricsBox()
        let client1 = MaiRealtimeStreamClient(
            config: cfg,
            transport: transport,
            warmPool: pool,
            onPreview: { _ in },
            onMetrics: { metrics.append($0) }
        )
        try await client1.start()
        await client1.appendPCM(Data(repeating: 1, count: 640))
        let finish1 = Task { await client1.finish() }
        try? await Task.sleep(nanoseconds: 20_000_000)
        reusedWS.push("{\"type\":\"input_audio_buffer.committed\",\"event_id\":\"s1\",\"item_id\":\"i1\"}")
        reusedWS.push(
            "{\"type\":\"conversation.item.input_audio_transcription.completed\","
            + "\"item_id\":\"i1\",\"transcript\":\"第一句\"}"
        )
        #expect(await finish1.value == .usable(text: "第一句", completeness: .complete))
        #expect(await pool.hasReadySlot)
        #expect(metrics.all().first?.reusedConnection == true)
        #expect(metrics.all().first?.summaryText.contains("复用") == true)

        let client2 = MaiRealtimeStreamClient(config: cfg, transport: transport, warmPool: pool)
        try await client2.start()
        await client2.appendPCM(Data(repeating: 2, count: 640))
        let finish2 = Task { await client2.finish() }
        try? await Task.sleep(nanoseconds: 20_000_000)
        reusedWS.push("{\"type\":\"input_audio_buffer.committed\",\"event_id\":\"s2\",\"item_id\":\"i2\"}")
        reusedWS.push(
            "{\"type\":\"conversation.item.input_audio_transcription.completed\","
            + "\"item_id\":\"i2\",\"transcript\":\"第二句\"}"
        )
        #expect(await finish2.value == .usable(text: "第二句", completeness: .complete))
    }
}
