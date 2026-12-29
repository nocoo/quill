import Foundation
import QuillCore

public struct GoogleSpeechEngine: SpeechProviderEngine, Sendable {
    public static let providerID = SpeechProviderID(staticValidated: "google")
    public static let magpieProvidersRelativePath = "magpie/providers.json"
    public static let envKeyName = "GEMINI_API_KEY"

    public let id = GoogleSpeechEngine.providerID
    public let descriptor = SpeechProviderDescriptor(
        id: GoogleSpeechEngine.providerID,
        displayName: "Google Gemini",
        shortName: "Gemini",
        realtimeModelName: "gemini-transcribe-live-1",
        batchModelName: "gemini-transcribe-1",
        supportsRealtimeVocabulary: true,
        maxVocabularyTerms: GoogleRealtimeProtocol.maxVocabularyTerms,
        supportsCustomBaseURL: false,
        supportsInlineKeyManagement: false,
        credentialSourceHint: "自动读取 Magpie 中的 Google 密钥或 GEMINI_API_KEY"
    )

    public let baseURLOverride: String?
    public let timing: GoogleRealtimeTiming

    public var allowsLoopbackOverride: Bool {
        baseURLOverride != nil
    }

    public init(baseURLOverride: String? = nil, timing: GoogleRealtimeTiming = .default) {
        self.baseURLOverride = baseURLOverride
        self.timing = timing
    }

    public func validateBaseURL(_ rawBaseURL: String) throws -> String {
        let resolved = try GoogleEndpointResolver.resolve(
            rawBaseURL,
            allowLoopbackOverride: allowsLoopbackOverride
        )
        return "\(resolved.gatewayOrigin)/v1beta"
    }

    public func resolveCredentials(
        from sources: any SpeechCredentialSourceAccess,
        config: QuillConfig
    ) -> ResolvedSpeechCredentials {
        let baseURL = baseURLOverride ?? GoogleEndpointResolver.productionBaseURL
        guard !sources.isTestMode else {
            return ResolvedSpeechCredentials(provider: id, baseURL: baseURL, apiKey: nil, source: .unset)
        }
        if let data = sources.readPrivateFileData(at: Self.magpieProvidersRelativePath),
           let magpieKey = MagpieProvidersParser.extractGoogleSpeechKey(from: data) {
            return ResolvedSpeechCredentials(
                provider: id,
                baseURL: baseURL,
                apiKey: magpieKey,
                source: .magpieConfig
            )
        }
        if let envKey = sources.environmentValue(forKey: Self.envKeyName)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !envKey.isEmpty {
            return ResolvedSpeechCredentials(
                provider: id,
                baseURL: baseURL,
                apiKey: envKey,
                source: .environment
            )
        }
        return ResolvedSpeechCredentials(provider: id, baseURL: baseURL, apiKey: nil, source: .unset)
    }

    public func warmSessionPolicy() -> WarmSessionPolicy {
        WarmSessionPolicy(
            idleTTLSeconds: 90.0,
            maxSessionAgeSeconds: 600.0,
            minRemainingLifetimeForBorrowSeconds: 340.0,
            maxTurnsPerSocket: 12
        )
    }

    public func warmSessionKey(for request: SpeechRealtimeRequest) -> SpeechWarmSessionKey {
        let effectiveURL = request.baseURL.isEmpty
            ? (baseURLOverride ?? GoogleEndpointResolver.productionBaseURL)
            : request.baseURL
        let normalizedOrigin = (try? GoogleEndpointResolver.resolve(
            effectiveURL,
            allowLoopbackOverride: allowsLoopbackOverride
        ).gatewayOrigin) ?? GoogleEndpointResolver.productionBaseURL
        let normalizedVocab = SpeechVocabularyNormalizer.normalize(
            terms: request.vocabulary,
            providerLimit: descriptor.maxVocabularyTerms
        )
        let languageCodes = GoogleRealtimeProtocol.resolveLanguageCodes(
            language: request.language,
            languageHints: request.languageHints
        )
        return SpeechWarmSessionKey(
            provider: id,
            normalizedOrigin: normalizedOrigin,
            routeKey: GoogleEndpointResolver.liveWSPath,
            apiKeyFingerprint: EndpointSafetyValidator.sha256Hex(request.apiKey),
            language: languageCodes.isEmpty ? nil : languageCodes.joined(separator: ","),
            vocabularyFingerprint: SpeechVocabularyNormalizer.fingerprint(of: normalizedVocab)
        )
    }

    public func openWarmSession(
        request: SpeechRealtimeRequest,
        transport: any RealtimeWebSocketTransport,
        clock: any SpeechMonotonicClock,
        diagnostics: (any SpeechDiagnosticsSink)?
    ) async throws -> SpeechReusableSession {
        let effectiveURL = request.baseURL.isEmpty
            ? (baseURLOverride ?? GoogleEndpointResolver.productionBaseURL)
            : request.baseURL
        let endpoints = try GoogleEndpointResolver.resolve(
            effectiveURL,
            allowLoopbackOverride: allowsLoopbackOverride
        )
        let ws = try await transport.connect(
            url: endpoints.realtimeWebSocketURL,
            headers: ["x-goog-api-key": request.apiKey],
            timeoutSeconds: request.handshakeTimeoutSeconds
        )
        let hooks = SpeechReusableSessionHooks(
            readyClassifier: { GoogleRealtimeProtocol.classifyHandshakeMessage($0) },
            goAwayPredicate: { GoogleRealtimeProtocol.isGoAwayFrame($0) },
            unexpectedParkedFramePredicate: { GoogleRealtimeProtocol.isUnexpectedParkedFrame($0) }
        )
        let reusable = SpeechReusableSession(
            key: warmSessionKey(for: request),
            policy: warmSessionPolicy(),
            session: ws,
            hooks: hooks,
            clock: clock
        )
        do {
            try await reusable.sendText(GoogleRealtimeProtocol.setupJSON(
                vocabulary: request.vocabulary,
                language: request.language,
                languageHints: request.languageHints
            ))
            let signal = await reusable.waitUntilReady(timeoutSeconds: request.handshakeTimeoutSeconds)
            guard signal == .ready else {
                await reusable.close(normal: false)
                throw mapWarmHandshakeSignal(signal)
            }
            return reusable
        } catch {
            await reusable.close(normal: false)
            throw GoogleFailureClassifier.classifyError(error, stage: .handshake)
        }
    }

    public func makeRealtimeClient(context: SpeechRealtimeClientContext) -> any RealtimeDictationClient {
        GoogleRealtimeStreamClient(engine: self, context: context, timing: timing)
    }

    public func makeBatchClient(
        request: SpeechBatchRequest,
        transport: any BatchHTTPTransport,
        diagnostics: (any SpeechDiagnosticsSink)?,
        sessionToken: UInt64?
    ) -> any BatchTranscriptionClient {
        GoogleBatchTranscribeClient(
            request: request,
            transport: transport,
            allowLoopbackOverride: allowsLoopbackOverride,
            diagnostics: diagnostics,
            sessionToken: sessionToken
        )
    }

    private func mapWarmHandshakeSignal(_ signal: WarmHandshakeSignal) -> SpeechFailure {
        switch signal {
        case .failed(let reason):
            let kind: SpeechFailureKind = switch reason {
            case .invalidKey: .invalidCredentials
            case .quotaExceeded, .rateLimited: .quotaOrRateLimited
            case .goAway, .socketClosed: .connectionInterrupted
            case .handshakeTimeout: .handshakeTimeout
            default: .upstreamServerError
            }
            return SpeechFailure(provider: id, stage: .handshake, kind: kind, reason: reason)
        default:
            return SpeechFailure(provider: id, stage: .handshake, kind: .handshakeTimeout, reason: .handshakeTimeout)
        }
    }
}

public extension GoogleSpeechEngine {
    func probeRealtime(
        credentials: ResolvedSpeechCredentials,
        transport: any RealtimeWebSocketTransport,
        diagnostics: (any SpeechDiagnosticsSink)?,
        timeoutSeconds: TimeInterval
    ) async -> SpeechProbeReport {
        let effectiveURL = credentials.baseURL.isEmpty
            ? (baseURLOverride ?? GoogleEndpointResolver.productionBaseURL)
            : credentials.baseURL
        let endpoints: GoogleResolvedEndpoints
        do {
            endpoints = try GoogleEndpointResolver.resolve(
                effectiveURL,
                allowLoopbackOverride: allowsLoopbackOverride
            )
        } catch {
            let failure = GoogleFailureClassifier.classifyError(error, stage: .probe)
            let safeOrigin = ErrorSanitizer.endpointSummary(effectiveURL, apiKey: credentials.apiKey ?? "")
            return makeProbeFailureReport(
                origin: safeOrigin,
                credentials: credentials,
                failure: failure,
                errorCode: "invalid_url",
                diagnostics: diagnostics
            )
        }
        guard let apiKey = credentials.apiKey, !apiKey.isEmpty else {
            let failure = SpeechFailure(
                provider: id,
                stage: .probe,
                kind: .missingCredentials,
                reason: .missingKey
            )
            return makeProbeFailureReport(
                origin: endpoints.gatewayOrigin,
                credentials: credentials,
                failure: failure,
                errorCode: "missing_api_key",
                diagnostics: diagnostics
            )
        }
        let request = SpeechRealtimeRequest(
            baseURL: effectiveURL,
            apiKey: apiKey,
            handshakeTimeoutSeconds: timeoutSeconds,
            drainMaxMs: 300
        )
        return await executeProbe(
            request: request,
            origin: endpoints.gatewayOrigin,
            credentials: credentials,
            transport: transport,
            diagnostics: diagnostics
        )
    }

    private func executeProbe(
        request: SpeechRealtimeRequest,
        origin: String,
        credentials: ResolvedSpeechCredentials,
        transport: any RealtimeWebSocketTransport,
        diagnostics: (any SpeechDiagnosticsSink)?
    ) async -> SpeechProbeReport {
        let startedAt = Date()
        let client = GoogleRealtimeStreamClient(
            engine: self,
            context: SpeechRealtimeClientContext(
                request: request,
                transport: transport,
                diagnostics: diagnostics
            ),
            timing: timing
        )
        do {
            try await client.start()
            try await client.waitUntilReady()
            let latencyMs = max(0, Int(Date().timeIntervalSince(startedAt) * 1_000.0))
            _ = await client.finish()
            diagnostics?.record(SpeechDiagnosticEvent(
                provider: id,
                stage: .probe,
                severity: .info,
                kind: .probeSucceeded,
                latencyMs: latencyMs
            ))
            return SpeechProbeReport(
                provider: id,
                gatewayOrigin: origin,
                keySource: credentials.source.rawValue,
                maskedKey: credentials.maskedKey,
                realtime: ProbeCheckResult(status: "ok", latencyMs: latencyMs),
                exitCodeValue: CLIExitCode.ok.rawValue
            )
        } catch {
            let latencyMs = max(0, Int(Date().timeIntervalSince(startedAt) * 1_000.0))
            let failure = GoogleFailureClassifier.classifyError(error, stage: .probe)
            await client.abort()
            return makeProbeFailureReport(
                origin: origin,
                credentials: credentials,
                failure: failure,
                errorCode: Self.probeErrorCode(for: failure),
                diagnostics: diagnostics,
                latencyMs: latencyMs
            )
        }
    }

    private func makeProbeFailureReport(
        origin: String,
        credentials: ResolvedSpeechCredentials,
        failure: SpeechFailure,
        errorCode: String,
        diagnostics: (any SpeechDiagnosticsSink)?,
        latencyMs: Int? = nil
    ) -> SpeechProbeReport {
        diagnostics?.recordFailure(failure, kind: .probeFailed, latencyMs: latencyMs)
        let alert = SpeechErrorPresenter.present(
            failure: failure,
            context: SpeechErrorPresentationContext(providerName: descriptor.shortName)
        )
        let exitCode: CLIExitCode = switch failure.kind {
        case .missingCredentials, .invalidCredentials, .accessDeniedIP, .invalidEndpoint, .unknownProvider:
            .configOrAuthError
        default:
            .upstreamOrNetworkError
        }
        return SpeechProbeReport(
            provider: id,
            gatewayOrigin: origin,
            keySource: credentials.source.rawValue,
            maskedKey: credentials.maskedKey,
            realtime: ProbeCheckResult(
                status: "error",
                latencyMs: latencyMs,
                errorCode: errorCode,
                message: alert.detailGuidance
            ),
            failureKind: failure.kind,
            userGuidance: alert.detailGuidance,
            exitCodeValue: exitCode.rawValue
        )
    }

    private static func probeErrorCode(for failure: SpeechFailure) -> String {
        switch failure.kind {
        case .missingCredentials: "missing_api_key"
        case .invalidCredentials: "invalid_credentials"
        case .quotaOrRateLimited: "quota_or_rate_limited"
        case .invalidEndpoint: "invalid_url"
        default: failure.reason.rawValue
        }
    }
}
