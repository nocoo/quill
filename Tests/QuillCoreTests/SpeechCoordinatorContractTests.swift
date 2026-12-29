import Foundation
import QuillCore
import Testing

private actor OverflowRecordingRTClient: RealtimeDictationClient {
    private(set) var appendedBytes = 0
    private(set) var commitCount = 0
    private(set) var overflowCount = 0
    private var gate: CheckedContinuation<Void, Never>?
    var blockFirstAppend = false

    func start() async throws {}
    func appendPCM(_ data: Data) async {
        if blockFirstAppend {
            blockFirstAppend = false
            await withCheckedContinuation { gate = $0 }
        }
        appendedBytes += data.count
    }

    func releaseGate() {
        gate?.resume()
        gate = nil
    }

    func commitSegment() async { commitCount += 1 }
    func noteUpstreamBufferOverflow() async { overflowCount += 1 }
    func finish() async -> RealtimeTranscriptResult { .empty }
    func abort() async { releaseGate() }
}

@Suite("SpeechCoordinatorContracts")
struct SpeechCoordinatorContractTests {
    private static func makeSnap(generation: UInt64 = 1) -> TargetIdentitySnapshot {
        TargetIdentitySnapshot(
            capturedGeneration: generation,
            pid: 42,
            windowToken: "w",
            elementToken: "e",
            securityBlocked: false,
            accessibilityTrusted: true,
            postEventAccess: true,
            axObservation: .opaqueUnsupported
        )
    }

    @Test("SpeechOutboundPump bounds queued bytes and notifies client on overflow")
    @MainActor
    func outboundPumpBoundsQueueAndSignalsOverflow() async {
        let client = OverflowRecordingRTClient()
        let pump = SpeechOutboundPump(client: client, maxQueuedBytes: 1_024)
        await client.setBlockFirstAppend(true)

        pump.enqueuePCM(Data(repeating: 1, count: 600))
        try? await Task.sleep(for: .milliseconds(10))
        pump.enqueuePCM(Data(repeating: 2, count: 600))
        pump.enqueuePCM(Data(repeating: 3, count: 600))
        pump.enqueueCommitSegment()
        #expect(pump.overflowed)

        await client.releaseGate()
        await pump.flushAndStop()

        #expect(await client.appendedBytes == 1_200)
        #expect(await client.overflowCount == 1)
        #expect(await client.commitCount == 1)
    }

    @Test("unregistered persisted provider blocks all outbound speech requests with unknownProvider alert")
    @MainActor
    func unknownProviderBlocksNetwork() async {
        let snap = Self.makeSnap()
        let backend = FakeInsertionBackend(snapshot: snap)
        let sink = InMemorySpeechDiagnosticsSink()
        final class Counter: @unchecked Sendable { var calls = 0 }
        let counter = Counter()
        let unknownID = SpeechProviderID(staticValidated: "azure_legacy")
        let coord = DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { QuillConfig(speechProvider: unknownID, engineMode: .hybrid) },
            snapshotProvider: { snap },
            geometryProvider: { nil },
            engineRegistry: makeStubSpeechRegistry(
                realtimeFactory: { _ in counter.calls += 1; return CoreStubRealtimeClient() },
                batchFactory: { _ in counter.calls += 1; return CoreStubBatchClient(result: .empty) }
            ),
            credentialSources: InMemorySpeechCredentialSources.withDefaultKey(),
            realtimeTransport: NoopCoreSpeechTransport(),
            batchTransport: NoopCoreSpeechTransport(),
            diagnostics: sink
        )
        var capturedAlert: UserFacingSpeechAlert?
        coord.onSpeechAlert = { capturedAlert = $0 }
        coord.handleShortcutEvent(.uiStartTap)
        #expect(counter.calls == 0)
        #expect(!coord.isCloudSessionActive)
        #expect(capturedAlert?.islandMessage?.contains("重新选择") == true)
        #expect(sink.recentEvents(limit: 10).contains { $0.failureKind == .unknownProvider })
    }

    @Test("Hybrid RT quota failure with Batch rescue inserts text and surfaces one-click switch guidance")
    @MainActor
    func hybridQuotaWarningWithAlternateReady() async {
        let snap = Self.makeSnap()
        let backend = FakeInsertionBackend(snapshot: snap)
        let transport = NoopCoreSpeechTransport()
        let googleID = SpeechProviderID(staticValidated: "google")
        let registry = SpeechEngineRegistry.makeValidated([
            CoreStubSpeechEngine(
                id: .mai,
                shortName: "MAI",
                envKeyName: "MAI_KEY",
                realtimeFactory: { _ in
                    CoreStubRealtimeClient(
                        startError: SpeechFailure(
                            provider: .mai,
                            stage: .handshake,
                            kind: .quotaOrRateLimited,
                            reason: .quotaExceeded,
                            httpStatus: 429
                        )
                    )
                },
                batchFactory: { _ in CoreStubBatchClient(result: .usable(text: "Batch 兜底成功", completeness: .complete)) }
            ),
            CoreStubSpeechEngine(id: googleID, shortName: "Google", envKeyName: "GOOGLE_KEY")
        ])
        let creds = InMemorySpeechCredentialSources(env: ["MAI_KEY": "k1", "GOOGLE_KEY": "k2"])
        let coord = DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { QuillConfig(speechProvider: .mai, engineMode: .hybrid, llmEnabled: false) },
            snapshotProvider: { snap },
            geometryProvider: { nil },
            engineRegistry: registry,
            credentialSources: creds,
            realtimeTransport: transport,
            batchTransport: transport
        )
        var alerts: [UserFacingSpeechAlert] = []
        coord.onSpeechAlert = { alerts.append($0) }
        coord.handleShortcutEvent(.uiStartTap)
        for _ in 0..<40 where coord.islandVM.isConnecting { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(coord.islandVM.isBatchFallback)

        backend.generation = coord.currentGeneration
        backend.snapshot = Self.makeSnap(generation: coord.currentGeneration)
        coord.handleShortcutEvent(.uiStopTap)
        let outcome = await coord.finishActiveSession(wavData: Data([1, 2, 3]), pcmByteCount: 8_000)
        #expect(outcome == .pastedHID && coord.lastInsertedText == "Batch 兜底成功")
        #expect(alerts.count == 1)
        #expect(alerts.first?.suggestedAction == .switchProvider(googleID))
        #expect(alerts.first?.islandMessage?.contains("Google") == true)
    }

    private final class SwitchProviderBox: @unchecked Sendable {
        private let lock = NSLock()
        var current: SpeechProviderID = .mai
        var batchProviders: [SpeechProviderID] = []
        func set(_ id: SpeechProviderID) { lock.withLock { current = id } }
        func get() -> SpeechProviderID { lock.withLock { current } }
        func recordBatch(_ id: SpeechProviderID) { lock.withLock { batchProviders.append(id) } }
        func recorded() -> [SpeechProviderID] { lock.withLock { batchProviders } }
    }

    private static func makeDualRegistry(box: SwitchProviderBox, googleID: SpeechProviderID) -> SpeechEngineRegistry {
        SpeechEngineRegistry.makeValidated([
            CoreStubSpeechEngine(
                id: .mai,
                shortName: "MAI",
                envKeyName: "KEY",
                realtimeFactory: { _ in
                    CoreStubRealtimeClient(result: .usable(text: "mai rt", completeness: .complete))
                },
                batchFactory: { _ in
                    box.recordBatch(.mai)
                    return CoreStubBatchClient(result: .usable(text: "mai batch", completeness: .complete))
                }
            ),
            CoreStubSpeechEngine(
                id: googleID,
                shortName: "Google",
                envKeyName: "KEY",
                realtimeFactory: { _ in
                    CoreStubRealtimeClient(result: .usable(text: "g rt", completeness: .complete))
                },
                batchFactory: { _ in
                    box.recordBatch(googleID)
                    return CoreStubBatchClient(result: .usable(text: "g batch", completeness: .complete))
                }
            )
        ])
    }

    @Test("mid-turn provider switch keeps active turn pinned to frozen snapshot and takes effect next turn")
    @MainActor
    func frozenTurnSnapshotAcrossMidTurnProviderSwitch() async {
        let snap = Self.makeSnap()
        let backend = FakeInsertionBackend(snapshot: snap)
        let transport = NoopCoreSpeechTransport()
        let googleID = SpeechProviderID(staticValidated: "google")
        let box = SwitchProviderBox()
        let coord = DictationSessionCoordinator(
            insertionBackend: backend,
            configProvider: { QuillConfig(speechProvider: box.get(), engineMode: .hybrid, llmEnabled: false) },
            snapshotProvider: { snap },
            geometryProvider: { nil },
            engineRegistry: Self.makeDualRegistry(box: box, googleID: googleID),
            credentialSources: InMemorySpeechCredentialSources(env: ["KEY": "k1"]),
            realtimeTransport: transport,
            batchTransport: transport
        )
        var history: [DictationHistoryEntry] = []
        coord.onHistoryRecorded = { history.append($0) }

        coord.handleShortcutEvent(.uiStartTap)
        box.set(googleID)
        backend.generation = coord.currentGeneration
        backend.snapshot = Self.makeSnap(generation: coord.currentGeneration)
        coord.handleShortcutEvent(.uiStopTap)
        _ = await coord.finishActiveSession(wavData: Data([1, 2, 3]), pcmByteCount: 8_000)

        #expect(box.recorded() == [.mai])
        #expect(history.first?.realtimeProvider == .mai && history.first?.batchProvider == .mai)

        coord.handleShortcutEvent(.uiStartTap)
        backend.generation = coord.currentGeneration
        backend.snapshot = Self.makeSnap(generation: coord.currentGeneration)
        coord.handleShortcutEvent(.uiStopTap)
        _ = await coord.finishActiveSession(wavData: Data([1, 2, 3]), pcmByteCount: 8_000)
        #expect(box.recorded() == [.mai, googleID])
        #expect(history.last?.realtimeProvider == googleID && history.last?.batchProvider == googleID)
    }

    @Test("coordinator classifies all TransportError and fallback start failures into user-facing alerts")
    @MainActor
    func fallbackFailureClassificationMatrix() async {
        let cases: [(Error, String)] = [
            (TransportError.missingAPIKey, "未配置"),
            (TransportError.handshakeTimeout, "超时"),
            (TransportError.networkTimeout, "超时"),
            (TransportError.networkUnreachable, "网络"),
            (TransportError.handshakeRejected(statusCode: 403, errorCode: "ip_not_allowed", message: nil), "网络未获授权"),
            (TransportError.handshakeRejected(statusCode: 401, errorCode: nil, message: nil), "无效"),
            (TransportError.handshakeRejected(statusCode: 429, errorCode: nil, message: nil), "额度受限"),
            (TransportError.handshakeRejected(statusCode: 503, errorCode: nil, message: nil), "服务"),
            (TransportError.connectionClosed(code: 1006, reason: "eof"), "中断"),
            (TransportError.redirectBlocked(statusCode: 302), "地址"),
            (TransportError.invalidResponse, "异常"),
            (EndpointValidationError.insecureScheme("http"), "地址"),
            (NSError(domain: "test", code: 9), "识别失败")
        ]
        for (err, expectedNeedle) in cases {
            let snap = Self.makeSnap()
            let coord = DictationSessionCoordinator(
                insertionBackend: FakeInsertionBackend(snapshot: snap),
                configProvider: { QuillConfig(engineMode: .rtOnly, activationMode: .toggle) },
                snapshotProvider: { snap },
                geometryProvider: { nil },
                engineRegistry: makeRealtimeRegistry { _ in CoreStubRealtimeClient(startError: err) },
                credentialSources: InMemorySpeechCredentialSources.withDefaultKey(),
                realtimeTransport: NoopCoreSpeechTransport()
            )
            var alert: UserFacingSpeechAlert?
            coord.onSpeechAlert = { alert = $0 }
            coord.handleShortcutEvent(.uiStartTap)
            for _ in 0..<40 where coord.islandVM.isConnecting { try? await Task.sleep(for: .milliseconds(5)) }
            #expect(
                alert?.islandMessage?.contains(expectedNeedle) == true,
                "case \(err) -> \(String(describing: alert))"
            )
        }
    }

    @Test("batchOnly without batchTransport and rtOnly finish before ready surface graceful errors")
    @MainActor
    func missingTransportAndNotReadyGuards() async {
        let snap = Self.makeSnap()
        let batchCoord = DictationSessionCoordinator(
            insertionBackend: FakeInsertionBackend(snapshot: snap),
            configProvider: { QuillConfig(engineMode: .batchOnly, activationMode: .toggle) },
            snapshotProvider: { snap },
            geometryProvider: { nil },
            engineRegistry: makeStubSpeechRegistry(),
            credentialSources: InMemorySpeechCredentialSources.withDefaultKey(),
            batchTransport: nil
        )
        var batchAlert: UserFacingSpeechAlert?
        batchCoord.onSpeechAlert = { batchAlert = $0 }
        batchCoord.handleShortcutEvent(.uiStartTap)
        #expect(batchAlert?.islandMessage != nil && !batchCoord.isCloudSessionActive)

        let rtCoord = DictationSessionCoordinator(
            insertionBackend: FakeInsertionBackend(snapshot: snap),
            configProvider: { QuillConfig(engineMode: .rtOnly, activationMode: .toggle) },
            snapshotProvider: { snap },
            geometryProvider: { nil },
            engineRegistry: makeStubSpeechRegistry(),
            credentialSources: InMemorySpeechCredentialSources.withDefaultKey(),
            realtimeTransport: nil
        )
        let outcome = await rtCoord.finishActiveSession(tailPCM: nil, passesSpeechGate: true, pcmByteCount: 8_000)
        #expect(outcome == .deniedNoWrite(.cancelled))
    }

    @Test("RealtimeLatencyMetrics, TransportError descriptions, and default protocol hooks")
    func latencyMetricsAndTransportDescriptions() async throws {
        let rtMetrics = RealtimeLatencyMetrics(connectMs: 42, firstTextMs: 110, finishMs: 80, reusedConnection: true)
        #expect(rtMetrics.summaryText.contains("复用") && rtMetrics.summaryText.contains("110ms"))
        let coldMetrics = RealtimeLatencyMetrics(
            connectMs: 120, firstTextMs: nil, finishMs: 90, reusedConnection: false
        )
        #expect(coldMetrics.summaryText.contains("新建") && coldMetrics.summaryText.contains("-"))
        let dual = RealtimeLatencyMetrics(
            connectMs: 0,
            firstTextMs: nil,
            finishMs: 150,
            reusedConnection: false,
            batchMs: 95,
            llmMs: 40,
            strategyLabel: "Hybrid"
        )
        #expect(dual.summaryText.contains("Batch 95ms") && dual.summaryText.contains("整理 40ms"))

        let errors: [TransportError] = [
            .testModeBlocksExternalHost("example.com"),
            .redirectBlocked(statusCode: 302),
            .invalidResponse,
            .connectionClosed(code: 1006, reason: "eof"),
            .connectionClosed(code: nil, reason: ""),
            .handshakeTimeout,
            .handshakeRejected(statusCode: 403, errorCode: "ip_not_allowed", message: nil),
            .handshakeRejected(statusCode: 500, errorCode: nil, message: nil),
            .missingAPIKey,
            .networkTimeout,
            .networkUnreachable
        ]
        #expect(errors.allSatisfy { !$0.description.isEmpty })

        struct MinimalRT: RealtimeDictationClient {
            func start() async throws {}
            func appendPCM(_ data: Data) async {}
            func commitSegment() async {}
            func finish() async -> RealtimeTranscriptResult { .empty }
            func abort() async {}
        }
        let minimal = MinimalRT()
        try await minimal.waitUntilReady()
        await minimal.noteUpstreamBufferOverflow()
    }
}

private extension OverflowRecordingRTClient {
    func setBlockFirstAppend(_ value: Bool) {
        blockFirstAppend = value
    }
}
