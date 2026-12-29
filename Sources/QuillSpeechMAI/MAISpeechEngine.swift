import Foundation
import QuillCore

public struct MAISpeechEngine: SpeechCredentialEditableEngine, Sendable {
    public static let providerID = SpeechProviderID.mai
    public static let envRelativePath = "larky/keys/quill.env"

    public let id = MAISpeechEngine.providerID
    public let descriptor = SpeechProviderDescriptor(
        id: MAISpeechEngine.providerID,
        displayName: "Microsoft MAI (Larky)",
        shortName: "MAI",
        realtimeModelName: "MAI-Transcribe-2-RT",
        batchModelName: "MAI-Transcribe-2.5",
        supportsRealtimeVocabulary: false,
        maxVocabularyTerms: MAIBatchTranscribeClient.maxVocabularyTerms,
        supportsCustomBaseURL: true,
        supportsInlineKeyManagement: true,
        credentialSourceHint: "0600 文件 ~/.config/larky/keys/quill.env → 环境变量 LARKY_API_KEY"
    )

    public init() {}

    public func validateBaseURL(_ rawBaseURL: String) throws -> String {
        try MAIEndpointResolver.resolve(rawBaseURL).gatewayOrigin
    }

    public func resolveCredentials(
        from sources: any SpeechCredentialSourceAccess,
        config: QuillConfig
    ) -> ResolvedSpeechCredentials {
        guard !sources.isTestMode else {
            return ResolvedSpeechCredentials(
                provider: id,
                baseURL: config.larkyBaseURL,
                apiKey: nil,
                source: .unset
            )
        }
        if let content = sources.readPrivateFileUTF8(at: Self.envRelativePath) {
            let parsed = EnvFileParser.parse(content)
            if let fileKey = parsed["LARKY_API_KEY"], !fileKey.isEmpty {
                let fileURL = parsed["LARKY_MAI_BASE_URL"] ?? parsed["LARKY_BASE_URL"] ?? config.larkyBaseURL
                return ResolvedSpeechCredentials(provider: id, baseURL: fileURL, apiKey: fileKey, source: .envFile)
            }
        }
        if let envKey = sources.environmentValue(forKey: "LARKY_API_KEY") {
            let envURL = sources.environmentValue(forKey: "LARKY_MAI_BASE_URL")
                ?? sources.environmentValue(forKey: "LARKY_BASE_URL")
                ?? config.larkyBaseURL
            let preferredOrigin = (try? MAIEndpointResolver.resolve(config.larkyBaseURL).gatewayOrigin)
                ?? config.larkyBaseURL
            let envOrigin = try? MAIEndpointResolver.resolve(envURL).gatewayOrigin
            if envOrigin == preferredOrigin
                || envURL == config.larkyBaseURL
                || sources.environmentValue(forKey: "LARKY_MAI_BASE_URL") == nil {
                return ResolvedSpeechCredentials(provider: id, baseURL: envURL, apiKey: envKey, source: .environment)
            }
        }
        return ResolvedSpeechCredentials(provider: id, baseURL: config.larkyBaseURL, apiKey: nil, source: .unset)
    }

    public func saveAPIKey(
        _ apiKey: String,
        config: QuillConfig,
        using sources: any SpeechCredentialSourceAccess
    ) throws {
        let origin = try validateBaseURL(config.larkyBaseURL)
        let existing = sources.readPrivateFileUTF8(at: Self.envRelativePath)
        let cleaned = existing.map { EnvFileParser.removing(contents: $0, keys: ["LARKY_MAI_BASE_URL"]) }
        let updated = EnvFileParser.upsert(
            contents: cleaned,
            updates: [("LARKY_BASE_URL", origin), ("LARKY_API_KEY", apiKey)]
        )
        try sources.writePrivateFileAtomically(Data(updated.utf8), at: Self.envRelativePath)
    }

    public func deleteAPIKey(
        config: QuillConfig,
        using sources: any SpeechCredentialSourceAccess
    ) throws {
        _ = try validateBaseURL(config.larkyBaseURL)
        guard let existing = sources.readPrivateFileUTF8(at: Self.envRelativePath) else {
            if sources.isTestMode {
                try sources.removePrivateFileIfPresent(at: Self.envRelativePath)
            }
            return
        }
        let updated = EnvFileParser.removing(contents: existing, keys: ["LARKY_API_KEY"])
        if updated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try sources.removePrivateFileIfPresent(at: Self.envRelativePath)
            return
        }
        try sources.writePrivateFileAtomically(Data(updated.utf8), at: Self.envRelativePath)
    }

    public func warmSessionPolicy() -> WarmSessionPolicy {
        WarmSessionPolicy(
            idleTTLSeconds: 90,
            maxSessionAgeSeconds: 600,
            minRemainingLifetimeForBorrowSeconds: 120,
            maxTurnsPerSocket: 12
        )
    }

    public func warmSessionKey(for request: SpeechRealtimeRequest) -> SpeechWarmSessionKey {
        let resolved = try? MAIEndpointResolver.resolve(request.baseURL)
        return SpeechWarmSessionKey(
            provider: id,
            normalizedOrigin: resolved?.gatewayOrigin ?? request.baseURL,
            routeKey: resolved?.maiRoutePrefix ?? MAIEndpointResolver.defaultRoutePrefix,
            apiKeyFingerprint: EndpointSafetyValidator.sha256Hex(request.apiKey),
            language: request.language,
            vocabularyFingerprint: ""
        )
    }

    public func openWarmSession(
        request: SpeechRealtimeRequest,
        transport: any RealtimeWebSocketTransport,
        clock: any SpeechMonotonicClock,
        diagnostics: (any SpeechDiagnosticsSink)?
    ) async throws -> SpeechReusableSession {
        let endpoints = try MAIEndpointResolver.resolve(request.baseURL)
        let ws = try await transport.connect(
            url: endpoints.realtimeWebSocketURL,
            headers: ["api-key": request.apiKey],
            timeoutSeconds: request.handshakeTimeoutSeconds
        )
        let key = warmSessionKey(for: request)
        let hooks = SpeechReusableSessionHooks { MAIRealtimeProtocol.classifyHandshakeMessage($0) }
        let reusable = SpeechReusableSession(
            key: key,
            policy: warmSessionPolicy(),
            session: ws,
            hooks: hooks,
            clock: clock
        )
        let handshakeTimeout = min(5.0, request.handshakeTimeoutSeconds)
        do {
            try await reusable.sendText(MAIRealtimeProtocol.sessionUpdateJSON(language: request.language))
            let signal = await reusable.waitUntilReady(timeoutSeconds: handshakeTimeout)
            guard case .ready = signal, !Task.isCancelled else {
                await reusable.close(normal: true)
                let reason: SpeechDiagnosticReason
                if case .failed(let failedReason) = signal {
                    reason = failedReason
                } else {
                    reason = .handshakeTimeout
                }
                throw SpeechFailure(
                    provider: id,
                    stage: .handshake,
                    kind: reason == .handshakeTimeout ? .handshakeTimeout : .connectionInterrupted,
                    reason: reason
                )
            }
            diagnostics?.record(SpeechDiagnosticEvent(
                provider: id,
                stage: .handshake,
                severity: .info,
                kind: .warmPoolPrewarmed
            ))
            return reusable
        } catch {
            await reusable.close(normal: false)
            throw MAIFailureClassifier.classifyError(error, stage: .handshake)
        }
    }

    public func makeRealtimeClient(context: SpeechRealtimeClientContext) -> any RealtimeDictationClient {
        MAIRealtimeStreamClient(engine: self, context: context)
    }

    public func makeBatchClient(
        request: SpeechBatchRequest,
        transport: any BatchHTTPTransport,
        diagnostics: (any SpeechDiagnosticsSink)?,
        sessionToken: UInt64?
    ) -> any BatchTranscriptionClient {
        MAIBatchTranscribeClient(
            request: request,
            transport: transport,
            diagnostics: diagnostics,
            sessionToken: sessionToken
        )
    }
}

public extension MAISpeechEngine {
    func probeRealtime(
        credentials: ResolvedSpeechCredentials,
        transport: any RealtimeWebSocketTransport,
        diagnostics: (any SpeechDiagnosticsSink)?,
        timeoutSeconds: TimeInterval
    ) async -> SpeechProbeReport {
        let endpoints: MAIResolvedEndpoints
        do {
            endpoints = try MAIEndpointResolver.resolve(credentials.baseURL)
        } catch {
            let failure = MAIFailureClassifier.classifyError(error, stage: .probe)
            let safeOrigin = ErrorSanitizer.endpointSummary(credentials.baseURL, apiKey: credentials.apiKey ?? "")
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
            baseURL: credentials.baseURL,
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
        let start = Date()
        let client = MAIRealtimeStreamClient(
            engine: self,
            context: SpeechRealtimeClientContext(request: request, transport: transport)
        )
        do {
            try await client.start()
            try await client.waitUntilReady()
            let finishResult = await client.finish()
            let latencyMs = max(0, Int(Date().timeIntervalSince(start) * 1_000.0))
            if case .failed(let failure) = finishResult, failure.reason != .drainTimeout {
                return makeProbeFailureReport(
                    origin: origin,
                    credentials: credentials,
                    failure: failure,
                    errorCode: failure.reason.rawValue,
                    diagnostics: diagnostics,
                    latencyMs: latencyMs
                )
            }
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
            let latencyMs = max(0, Int(Date().timeIntervalSince(start) * 1_000.0))
            let failure = MAIFailureClassifier.classifyError(error, stage: .probe)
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
        case .accessDeniedIP: "ip_not_allowed"
        case .missingCredentials: "missing_api_key"
        case .invalidCredentials: "invalid_credentials"
        case .quotaOrRateLimited: "quota_or_rate_limited"
        case .invalidEndpoint: "invalid_url"
        default: failure.reason.rawValue
        }
    }
}
