import Foundation
@testable import QuillCore
import Testing

private struct NoopBatchStub: BatchTranscriptionClient {
    func transcribe(wavData: Data) async -> RealtimeTranscriptResult { .empty }
}

private struct NoopCredsStub: LarkyCredentialProviding {
    func resolve(preferredBaseURL: String) -> ResolvedLarkyCredentials {
        ResolvedLarkyCredentials(baseURL: "https://larky.hexly.ai/mai", apiKey: "lky_ok", source: .envFile)
    }
    func saveKey(_ apiKey: String, forOrigin origin: String) throws {}
    func deleteKey(forOrigin origin: String) throws {}
}

@Suite("SettingsTelemetry")
struct SettingsTelemetryTests {
    private static func makeSnap() -> TargetIdentitySnapshot {
        TargetIdentitySnapshot(
            capturedGeneration: 1,
            pid: 10,
            windowToken: "win",
            elementToken: "el",
            securityBlocked: false,
            accessibilityTrusted: true,
            postEventAccess: true,
            axObservation: .opaqueUnsupported
        )
    }

    @Test("SettingsTelemetrySummary aggregates series without leaking older round values")
    func summaryAggregationAndFilter() {
        #expect(SettingsSection.allCases.count == 3)
        #expect(SettingsSection.allCases.allSatisfy { !$0.id.isEmpty && !$0.title.isEmpty && !$0.tabs.isEmpty })
        #expect(SettingsTab.allCases.count == 9)
        #expect(SettingsTab.primaryTabs == SettingsSection.allCases.flatMap(\.tabs))
        #expect(SettingsTab.primaryTabs.count == 8)
        #expect(SettingsTab.allCases.allSatisfy { !$0.id.isEmpty && !$0.title.isEmpty && !$0.symbolName.isEmpty })
        #expect(SettingsTab.about.section == nil)
        #expect(SettingsSection.localHardware.tabs == [.devices, .controls, .system])
        #expect(SettingsSection.cloudIntelligence.tabs == [.cloud, .vocabulary, .triggers])
        for section in SettingsSection.allCases {
            #expect(section.tabs.allSatisfy { $0.section == section })
        }
        let empty = SettingsTelemetrySummary.empty
        #expect(empty.latestPrimaryMs == nil && empty.peakPrimaryMs == nil && empty.secondarySamples.isEmpty)

        let samples = [
            RealtimeLatencyMetrics(
                connectMs: 120, firstTextMs: 180, finishMs: 0, reusedConnection: false, batchMs: 900
            ),
            RealtimeLatencyMetrics(
                connectMs: 0, firstTextMs: 150, finishMs: 340, reusedConnection: true, batchMs: 1_200, llmMs: 280
            ),
            RealtimeLatencyMetrics(connectMs: 0, firstTextMs: 200, finishMs: 260, reusedConnection: true, llmMs: 410)
        ]
        let summary = SettingsTelemetrySummary(metrics: samples)
        #expect(summary.primarySamples == [0, 340, 260])
        #expect(summary.latestPrimaryMs == 260 && summary.peakPrimaryMs == 340)
        #expect(summary.secondarySamples == [900, 280, 410])
        #expect(summary.latestSecondaryMs == 410 && summary.peakSecondaryMs == 900)
        #expect(summary.latestLLMMs == 410 && summary.latestFirstTextMs == 200 && summary.latestReused)

        let tail = RealtimeLatencyMetrics(connectMs: 0, firstTextMs: 120, finishMs: 0, reusedConnection: true)
        let rtOnlySummary = SettingsTelemetrySummary(metrics: samples + [tail])
        #expect(rtOnlySummary.latestPrimaryMs == 0)
        #expect(rtOnlySummary.latestSecondaryMs == nil)

        #expect(SettingsTelemetrySummary.gatewayHost(from: "https://larky.hexly.ai/mai") == "larky.hexly.ai")
        #expect(SettingsTelemetrySummary.gatewayHost(from: "not-a-url") == "not-a-url")
        let terms = ["Larky", "SwiftPM", "灵动岛"]
        #expect(SettingsTelemetrySummary.filterHotwords(terms, query: "  ") == terms)
        #expect(SettingsTelemetrySummary.filterHotwords(terms, query: "swi") == ["SwiftPM"])
        #expect(SettingsTelemetrySummary.filterHotwords(terms, query: "灵动") == ["灵动岛"])
    }

    @Test("coordinator respects doubleTapLatchEnabled=false and caps latency FIFO at 20")
    @MainActor
    func doubleTapConfigAndFIFOCap() {
        let snap = Self.makeSnap()
        let coord = DictationSessionCoordinator(
            insertionBackend: FakeInsertionBackend(snapshot: snap),
            configProvider: {
                QuillConfig(engineMode: .batchOnly, activationMode: .hold, doubleTapLatchEnabled: false)
            },
            snapshotProvider: { snap },
            geometryProvider: { nil },
            batchClientFactory: { _ in NoopBatchStub() },
            credentialProvider: NoopCredsStub()
        )
        _ = coord.handleShortcutEvent(.modifierPrimaryDown(nowMs: 100))
        if case .discardAccidentalTap = coord.handleShortcutEvent(.primaryUp(nowMs: 180, doubleTapEnabled: true)) {
            #expect(coord.currentShortcutState == .idle)
        } else {
            Issue.record("Expected quick release with doubleTapLatchEnabled=false to discard cleanly")
        }
        _ = coord.handleShortcutEvent(.modifierPrimaryDown(nowMs: 300))
        _ = coord.handleShortcutEvent(.chordGraceTimeout(nowMs: 430))
        if case .finishAndTranscribe = coord.handleShortcutEvent(.primaryUp(nowMs: 520, doubleTapEnabled: true)) {
            #expect(Bool(true))
        } else {
            Issue.record("Expected release after grace window with doubleTapLatchEnabled=false to finish")
        }
        for index in 0..<(DictationSessionCoordinator.maxRecentLatencySamples + 5) {
            coord.recordLatencyMetrics(
                RealtimeLatencyMetrics(connectMs: 0, firstTextMs: index, finishMs: index + 10, reusedConnection: true)
            )
        }
        #expect(coord.recentLatencyMetrics.count == DictationSessionCoordinator.maxRecentLatencySamples)
        #expect(coord.recentLatencyMetrics.first?.firstTextMs == 5)
    }

    @Test("hybrid stashes RT metrics for one sample and ignores stale token callbacks")
    @MainActor
    func hybridSingleSampleAndProbeInvalidation() async {
        let snap = Self.makeSnap()
        let rtSample = RealtimeLatencyMetrics(connectMs: 0, firstTextMs: 180, finishMs: 240, reusedConnection: true)
        let hybrid = DictationSessionCoordinator(
            insertionBackend: FakeInsertionBackend(snapshot: snap),
            configProvider: { QuillConfig(engineMode: .hybrid) },
            snapshotProvider: { snap },
            geometryProvider: { nil }
        )
        hybrid.activeMetricsSession = (token: 7, mode: .hybrid)
        hybrid.recordRealtimeMetrics(rtSample, forToken: 7)
        #expect(hybrid.recentLatencyMetrics.isEmpty && hybrid.pendingRealtimeMetrics == rtSample)
        hybrid.recordRealtimeMetrics(rtSample, forToken: 99)
        #expect(hybrid.pendingRealtimeMetrics == rtSample)

        let rtOnly = DictationSessionCoordinator(
            insertionBackend: FakeInsertionBackend(snapshot: snap),
            configProvider: { QuillConfig(engineMode: .rtOnly) },
            snapshotProvider: { snap },
            geometryProvider: { nil }
        )
        rtOnly.activeMetricsSession = (token: 3, mode: .rtOnly)
        rtOnly.recordRealtimeMetrics(rtSample, forToken: 3)
        rtOnly.recordRealtimeMetrics(rtSample, forToken: 3)
        #expect(rtOnly.recentLatencyMetrics.count == 1)
    }

    @Test("menu reloads and edits synchronize hotkeys only after a stored change")
    @MainActor
    func shortcutSynchronization() {
        let store = InMemoryConfigStore()
        store.config.primaryShortcut = .rightOption
        var bindings: [[ShortcutSpec]] = []
        let vm = SettingsViewModel(
            store: store,
            permissionsReader: {
                PermissionsSnapshot(
                    microphone: .authorized,
                    accessibilityTrusted: true,
                    postEventAccess: true,
                    hotkeyBackend: .hidTap
                )
            },
            micRequester: {},
            axPrompter: {},
            openSettings: { _ in },
            onShortcutChanged: { bindings.append([$0, $1]) }
        )
        vm.reload()
        vm.applyConfig(key: "historyLimit", value: "20")
        #expect(bindings == [[.rightOption, .defaultCommand]])
        store.config.primaryShortcut = .defaultPrimary
        vm.reload()
        vm.updateCommandShortcut(.optionSpace)
        #expect(bindings.suffix(2) == [[.defaultPrimary, .defaultCommand], [.defaultPrimary, .optionSpace]])
        store.shouldThrowOnUpdate = ConfigError.lockTimeout
        vm.updatePrimaryShortcut(.f5Key)
        #expect(bindings.count == 3 && vm.statusMessage != nil)
        #expect(vm.config.primaryShortcut == .defaultPrimary)
    }

    @Test("SettingsViewModel invalidates probe report on config change and reload")
    @MainActor
    func probeInvalidationOnChangeAndReload() async {
        let store = InMemoryConfigStore()
        let vm = SettingsViewModel(
            store: store,
            permissionsReader: {
                PermissionsSnapshot(
                    microphone: .authorized,
                    accessibilityTrusted: true,
                    postEventAccess: true,
                    hotkeyBackend: .hidTap
                )
            },
            micRequester: {},
            axPrompter: {},
            openSettings: { _ in },
            probeRunner: { _ in
                LarkyProbeReport(
                    gatewayOrigin: "https://larky.hexly.ai",
                    keySource: "keychain",
                    maskedKey: "lky_***",
                    maiRealtime: ProbeCheckResult(status: "ok", latencyMs: 123),
                    exitCodeValue: 0
                )
            }
        )
        await vm.runRealtimeProbe()
        #expect(vm.probeReport?.isRealtimeOK == true)
        vm.applyConfig(key: "engineMode", value: "rtOnly")
        #expect(vm.probeReport == nil)
        await vm.runRealtimeProbe()
        #expect(vm.probeReport?.isRealtimeOK == true)
        vm.keyFeedbackMessage = "previous gateway"
        _ = try? store.updateConfig { $0.larkyBaseURL = "https://other.hexly.ai/mai" }
        vm.reload()
        #expect(vm.probeReport == nil)
        #expect(vm.keyFeedbackMessage == nil)
    }

    @Test("SettingsViewModel surfaces hotword store errors and recovers on next save")
    @MainActor
    func hotwordStoreErrorHandling() {
        final class FlakyHotwordStore: HotwordStoreProviding, @unchecked Sendable {
            var vocab = HotwordVocabulary(terms: ["Larky"])
            var shouldThrow = false
            func loadVocabulary() throws -> HotwordVocabulary {
                if shouldThrow { throw ConfigError.lockTimeout }
                return vocab
            }
            func updateVocabulary(_ transform: (inout HotwordVocabulary) throws -> Void) throws -> HotwordVocabulary {
                if shouldThrow { throw ConfigError.lockTimeout }
                try transform(&vocab)
                return vocab
            }
        }
        let hotwords = FlakyHotwordStore()
        var shortcutEvents = 0
        let vm = SettingsViewModel(
            store: InMemoryConfigStore(),
            permissionsReader: {
                PermissionsSnapshot(
                    microphone: .authorized,
                    accessibilityTrusted: true,
                    postEventAccess: true,
                    hotkeyBackend: .hidTap
                )
            },
            micRequester: {},
            axPrompter: {},
            openSettings: { _ in },
            onShortcutChanged: { _, _ in shortcutEvents += 1 },
            hotwordStore: hotwords
        )
        #expect(vm.hotwords == ["Larky"])
        vm.keyFeedbackMessage = "old key status"
        vm.applyConfig(key: "larkyBaseURL", value: "https://other.hexly.ai/mai")
        #expect(vm.keyFeedbackMessage == nil)
        #expect(shortcutEvents == 1)

        hotwords.shouldThrow = true
        vm.refreshHotwords()
        #expect(vm.statusMessage?.contains("读取热词失败") == true)
        #expect(vm.hotwords == ["Larky"])

        vm.addHotword("Quill")
        #expect(vm.statusMessage?.contains("保存热词失败") == true)
        #expect(vm.hotwords == ["Larky"])

        hotwords.shouldThrow = false
        vm.addHotword("Quill")
        #expect(vm.statusMessage == nil)
        #expect(vm.hotwords.contains("Quill"))
    }
}
