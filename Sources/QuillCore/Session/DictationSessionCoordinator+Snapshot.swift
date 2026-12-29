import Foundation

extension DictationSessionCoordinator {
    func beginRealtimeSession(config: QuillConfig, mode: EngineMode, isLatched: Bool) {
        teardownSession(reason: .superseded, clearSnapshot: false, shortcutDisposition: .none)
        activeEngineMode = mode
        let base = capturedSnapshot ?? snapshotProvider()
        capturedSnapshot = base.withGeneration(currentGeneration)
        let token = realtimeSessionToken
        guard let (engine, snapshot) = resolveTurnEngineAndSnapshot(config: config, token: token),
              let realtimeTransport else {
            if realtimeTransport == nil && activeSessionSnapshot != nil {
                presentStartFailure(SpeechFailure(
                    provider: config.speechProvider,
                    stage: .connect,
                    kind: .unknownProvider,
                    reason: .unregisteredProvider
                ), token: token)
            }
            return
        }
        guard let apiKey = snapshot.credentials.apiKey, !apiKey.isEmpty else { return }
        pendingRealtimeMetrics = nil
        activeMetricsSession = (token, mode)
        let client = makeRealtimeClient(
            engine: engine,
            snapshot: snapshot,
            apiKey: apiKey,
            transport: realtimeTransport,
            token: token
        )
        activeRealtimeClient = client
        startOutboundQueue(for: client)
        _ = islandVM.beginPresentation(phase: .listeningCompact, geometry: geometryProvider())
        islandVM.outputLanguageBadge = snapshot.config.outputLanguage.badge
        applyCommandPresentationIfNeeded()
        islandVM.isLatched = isLatched
        islandVM.isConnecting = true
        onPhaseChanged?()
        diagnostics?.record(SpeechDiagnosticEvent(
            sessionToken: token,
            provider: snapshot.providerID,
            stage: .connect,
            severity: .info,
            kind: .sessionStarted
        ))
        launchRealtimeClient(client, token: token, providerID: snapshot.providerID)
    }

    private func makeRealtimeClient(
        engine: any SpeechProviderEngine,
        snapshot: SpeechSessionSnapshot,
        apiKey: String,
        transport: any RealtimeWebSocketTransport,
        token: UInt64
    ) -> any RealtimeDictationClient {
        let request = SpeechRealtimeRequest(
            baseURL: snapshot.credentials.baseURL,
            apiKey: apiKey,
            languageHints: snapshot.config.outputLanguage.speechLanguageHints,
            vocabulary: snapshot.effectiveVocabulary
        )
        let context = SpeechRealtimeClientContext(
            request: request,
            transport: transport,
            warmPool: warmPool,
            diagnostics: diagnostics,
            sessionToken: token,
            onPreview: { [weak self] prev in
                Task { @MainActor in self?.handleRealtimePreview(prev, token: token) }
            },
            onMetrics: { [weak self] metrics in
                Task { @MainActor in self?.recordRealtimeMetrics(metrics, forToken: token) }
            }
        )
        return engine.makeRealtimeClient(context: context)
    }

    func resolveTurnEngineAndSnapshot(
        config: QuillConfig,
        token: UInt64
    ) -> (any SpeechProviderEngine, SpeechSessionSnapshot)? {
        guard let engine = engineRegistry.engine(for: config.speechProvider) else {
            presentStartFailure(SpeechFailure(
                provider: config.speechProvider,
                stage: .credentials,
                kind: .unknownProvider,
                reason: .unregisteredProvider
            ), token: token)
            return nil
        }
        guard let credentialSources else {
            presentStartFailure(SpeechFailure(
                provider: engine.id,
                stage: .credentials,
                kind: .missingCredentials,
                reason: .missingKey
            ), token: token)
            return nil
        }
        let creds = engine.resolveCredentials(from: credentialSources, config: config)
        guard creds.isConfigured else {
            presentStartFailure(SpeechFailure(
                provider: engine.id,
                stage: .credentials,
                kind: .missingCredentials,
                reason: .missingKey
            ), token: token)
            return nil
        }
        let normalizedVocab = SpeechVocabularyNormalizer.normalize(
            terms: vocabularyProvider?() ?? [],
            providerLimit: engine.descriptor.maxVocabularyTerms
        )
        let snapshot = SpeechSessionSnapshot(
            providerID: engine.id,
            descriptor: engine.descriptor,
            engineMode: config.engineMode,
            hybridMergeStrategy: config.hybridMergeStrategy,
            credentials: creds,
            effectiveVocabulary: normalizedVocab,
            vocabularyMappings: vocabularyMappingsProvider?() ?? [],
            config: config
        )
        activeSessionSnapshot = snapshot
        storeSnapshot(snapshot, forToken: token)
        return (engine, snapshot)
    }

    func makeBatchClient(for snapshot: SpeechSessionSnapshot, token: UInt64) -> (any BatchTranscriptionClient)? {
        guard let engine = engineRegistry.engine(for: snapshot.providerID),
              let batchTransport,
              let apiKey = snapshot.credentials.apiKey, !apiKey.isEmpty else {
            return nil
        }
        let request = SpeechBatchRequest(
            baseURL: snapshot.credentials.baseURL,
            apiKey: apiKey,
            languageHints: snapshot.config.outputLanguage.speechLanguageHints,
            vocabulary: snapshot.effectiveVocabulary
        )
        return engine.makeBatchClient(
            request: request,
            transport: batchTransport,
            diagnostics: diagnostics,
            sessionToken: token
        )
    }

    func snapshot(forToken token: UInt64) -> SpeechSessionSnapshot? {
        snapshotsByToken[token] ?? activeSessionSnapshot
    }

    func storeSnapshot(_ snapshot: SpeechSessionSnapshot, forToken token: UInt64) {
        snapshotsByToken[token] = snapshot
        if snapshotsByToken.count > 8, let oldest = snapshotsByToken.keys.min() {
            snapshotsByToken.removeValue(forKey: oldest)
        }
    }

    private func handleRealtimePreview(_ prev: RealtimeTranscriptPreview, token: UInt64) {
        guard token == realtimeSessionToken else { return }
        guard islandVM.phase == .listeningCompact || islandVM.phase == .listeningExpanded else { return }
        islandVM.isConnecting = false
        notifyReadyToSpeakIfListening(token: token)
        islandVM.preview = prev
        endpointDetector.recordStreamingText(prev.combined, at: ProcessInfo.processInfo.systemUptime)
        let showLive = (activeSessionSnapshot?.config ?? configProvider()).showLiveTranscript
        if showLive && !prev.combined.isEmpty {
            let changed = islandVM.phase != .listeningExpanded
            islandVM.phase = .listeningExpanded
            if changed { onPhaseChanged?() }
        }
    }

    private func presentStartFailure(_ failure: SpeechFailure, token: UInt64) {
        recordSessionFailure(failure, forToken: token)
        diagnostics?.recordFailure(failure, kind: .handshakeFailed, sessionToken: token)
        let alert = presentSpeechFailure(failure, token: token)
        teardownSession(reason: .cancelled, clearSnapshot: true, shortcutDisposition: .escape)
        if let message = alert.islandMessage {
            _ = islandVM.showFeedback(message: message, tone: alert.tone, geometry: geometryProvider())
        }
        onSpeechAlert?(alert)
        onPhaseChanged?()
    }
}
