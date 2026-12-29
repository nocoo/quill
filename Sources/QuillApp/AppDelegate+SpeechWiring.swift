import AppKit
import Foundation
import QuillCore
import QuillPlatform
import QuillSpeechGoogle
import QuillSpeechMAI

extension AppDelegate {
    static func makeSpeechEngineRegistry() -> SpeechEngineRegistry {
        SpeechEngineRegistry.makeValidated([
            MAISpeechEngine(),
            GoogleSpeechEngine()
        ])
    }

    struct HistoryRetranscribeRuntime: Sendable {
        let registry: SpeechEngineRegistry
        let credentialSources: LocalSpeechCredentialSources
        let transport: any BatchHTTPTransport
        let diagnostics: (any SpeechDiagnosticsSink)?
    }

    struct HistoryRetranscribePayload: Sendable {
        let entry: DictationHistoryEntry
        let wavData: Data
        let config: QuillConfig
        let vocabulary: [String]
        let mappings: [VocabularyMapping]
    }

    func makeCoordinator() -> DictationSessionCoordinator {
        let capturedCache = snapshotCache
        let capturedAdapter = pasteboardAdapter
        let capturedNetwork = networkAdapter
        let coordinator = DictationSessionCoordinator(
            insertionBackend: capturedAdapter,
            configProvider: { capturedCache.config() },
            snapshotProvider: { capturedAdapter.liveSnapshot() },
            geometryProvider: {
                let mode = capturedCache.config().islandDisplayMode
                return MainActor.assumeIsolated { NSScreenGeometryAdapter.resolveCurrentGeometry(mode: mode) }
            },
            engineRegistry: speechRegistry,
            credentialSources: credentialSources,
            realtimeTransport: capturedNetwork,
            batchTransport: capturedNetwork,
            warmPool: warmPool,
            diagnostics: speechDiagnostics,
            postProcessor: MagpieCleanupClient(
                transport: capturedNetwork,
                googleDecisionCredentials: credentialSources
            ),
            vocabularyProvider: {
                TriggerWordMatcher.effectiveVocabulary(
                    base: capturedCache.vocabulary().stablePromptTerms,
                    triggerWords: capturedCache.config().triggerWords
                )
            },
            vocabularyMappingsProvider: { capturedCache.vocabulary().mappings },
            vocabularySnapshotProvider: { capturedCache.vocabulary() },
            triggerCommandExecutor: TriggerCommandRunner(),
            pasteSettleDelay: { [weak self] in
                await self?.menuBarController?.dismiss()
                try? await Task.sleep(nanoseconds: 30_000_000)
            },
            restoreScheduler: { work in DispatchQueue.main.asyncAfter(deadline: .now() + 0.65, execute: work) }
        )
        bindCoordinatorCallbacks(coordinator)
        return coordinator
    }

    func startWakeObserver() {
        stopWakeObserver()
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let pool = self.warmPool
                await pool.invalidate()
                self.prewarmRealtimeIfNeeded()
            }
        }
    }

    func stopWakeObserver() {
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
    }

    func prewarmRealtimeIfNeeded() {
        guard !paths.isTestMode else { return }
        let cfg = snapshotCache.config()
        let pool = warmPool
        guard cfg.engineMode == .rtOnly || cfg.engineMode == .hybrid else {
            Task { await pool.invalidate() }
            return
        }
        guard let engine = speechRegistry.engine(for: cfg.speechProvider) else {
            Task { await pool.invalidate() }
            return
        }
        let creds = engine.resolveCredentials(from: credentialSources, config: cfg)
        guard let apiKey = creds.apiKey, !apiKey.isEmpty else {
            Task { await pool.invalidate() }
            return
        }
        let effectiveVocab = TriggerWordMatcher.effectiveVocabulary(
            base: snapshotCache.vocabulary().stablePromptTerms,
            triggerWords: cfg.triggerWords
        )
        let normalized = SpeechVocabularyNormalizer.normalize(
            terms: effectiveVocab,
            providerLimit: engine.descriptor.maxVocabularyTerms
        )
        let request = SpeechRealtimeRequest(
            baseURL: creds.baseURL,
            apiKey: apiKey,
            languageHints: cfg.outputLanguage.speechLanguageHints,
            vocabulary: normalized
        )
        Task { await pool.prewarm(engine: engine, request: request) }
    }

    static func runSpeechProbe(
        config: QuillConfig,
        registry: SpeechEngineRegistry,
        credentialSources: any SpeechCredentialSourceAccess,
        transport: any RealtimeWebSocketTransport,
        diagnostics: (any SpeechDiagnosticsSink)?
    ) async -> SpeechProbeReport {
        guard let engine = registry.engine(for: config.speechProvider) else {
            let failure = SpeechFailure(
                provider: config.speechProvider,
                stage: .probe,
                kind: .unknownProvider,
                reason: .unregisteredProvider
            )
            diagnostics?.recordFailure(failure, kind: .probeFailed)
            let alert = SpeechErrorPresenter.present(
                failure: failure,
                context: SpeechErrorPresentationContext(providerName: config.speechProvider.rawValue)
            )
            return SpeechProbeReport(
                provider: config.speechProvider,
                gatewayOrigin: "unregistered",
                keySource: CredentialSource.unset.rawValue,
                maskedKey: "unset",
                realtime: ProbeCheckResult(
                    status: "error",
                    errorCode: "unknown_provider",
                    message: alert.detailGuidance
                ),
                failureKind: .unknownProvider,
                userGuidance: alert.detailGuidance,
                exitCodeValue: CLIExitCode.configOrAuthError.rawValue
            )
        }
        let creds = engine.resolveCredentials(from: credentialSources, config: config)
        return await engine.probeRealtime(
            credentials: creds,
            transport: transport,
            diagnostics: diagnostics,
            timeoutSeconds: 6.0
        )
    }

    static func retranscribeHistoryAudio(
        payload: HistoryRetranscribePayload,
        runtime: HistoryRetranscribeRuntime
    ) async -> DualEnginePostProcessor.HistoryRetranscribeResult {
        guard let engine = runtime.registry.engine(for: payload.config.speechProvider) else {
            return DualEnginePostProcessor.HistoryRetranscribeResult(
                errorMessage: "当前所选语音服务商不可用，请在云端设置重新选择"
            )
        }
        let creds = engine.resolveCredentials(from: runtime.credentialSources, config: payload.config)
        guard let apiKey = creds.apiKey, !apiKey.isEmpty else {
            let failure = SpeechFailure(
                provider: engine.id,
                stage: .credentials,
                kind: .missingCredentials,
                reason: .missingKey
            )
            let alert = SpeechErrorPresenter.present(
                failure: failure,
                context: SpeechErrorPresentationContext(providerName: engine.descriptor.shortName)
            )
            return DualEnginePostProcessor.HistoryRetranscribeResult(
                errorMessage: alert.islandMessage ?? alert.detailGuidance
            )
        }
        let normalizedVocab = SpeechVocabularyNormalizer.normalize(
            terms: payload.vocabulary,
            providerLimit: engine.descriptor.maxVocabularyTerms
        )
        let batchClient = engine.makeBatchClient(
            request: SpeechBatchRequest(
                baseURL: creds.baseURL,
                apiKey: apiKey,
                languageHints: payload.config.outputLanguage.speechLanguageHints,
                vocabulary: normalizedVocab
            ),
            transport: runtime.transport,
            diagnostics: runtime.diagnostics,
            sessionToken: nil
        )
        let postProcessor = MagpieCleanupClient(
            transport: runtime.transport,
            googleDecisionCredentials: runtime.credentialSources
        )
        return await DualEnginePostProcessor.retranscribeHistoryEntry(
            payload.entry,
            wavData: payload.wavData,
            batchClient: batchClient,
            postProcessor: postProcessor,
            config: payload.config,
            vocabulary: normalizedVocab,
            mappings: payload.mappings,
            providerDisplayName: engine.descriptor.shortName
        )
    }
}
