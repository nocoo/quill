import Foundation

extension DictationSessionCoordinator {
    private static let nonBlockingAlertPriorityThreshold = 70

    func recordSessionFailure(_ failure: SpeechFailure, forToken token: UInt64) {
        guard failure.kind != .cancelled else { return }
        var list = sessionFailuresByToken[token] ?? []
        list.append(failure)
        sessionFailuresByToken[token] = list
        if sessionFailuresByToken.count > 16, let oldest = sessionFailuresByToken.keys.min() {
            sessionFailuresByToken.removeValue(forKey: oldest)
        }
    }

    func arbitrateSessionWarning(
        forToken token: UInt64,
        allowMinorFailures: Bool
    ) -> UserFacingSpeechAlert? {
        guard !emittedWarningTokens.contains(token),
              let failures = sessionFailuresByToken[token],
              let top = SpeechErrorPresenter.highestPriorityFailure(in: failures) else {
            return nil
        }
        let priority = SpeechErrorPresenter.priority(for: top.kind)
        if !allowMinorFailures && priority < Self.nonBlockingAlertPriorityThreshold {
            return nil
        }
        _ = claimToken(&emittedWarningTokens, token, limit: 32)
        return presentSpeechFailure(top, token: token)
    }

    func presentSpeechFailure(_ failure: SpeechFailure, token: UInt64) -> UserFacingSpeechAlert {
        let context = makePresentationContext(for: failure.provider, token: token)
        return SpeechErrorPresenter.present(failure: failure, context: context)
    }

    func makePresentationContext(
        for providerID: SpeechProviderID,
        token: UInt64
    ) -> SpeechErrorPresentationContext {
        let snap = snapshot(forToken: token)
        let providerName = engineRegistry.descriptor(for: providerID)?.shortName
            ?? snap?.descriptor.shortName
            ?? providerID.rawValue.uppercased()
        let config = snap?.config ?? configProvider()
        let alternates = engineRegistry.alternateEngines(excluding: providerID)
        var chosenAlt: (engine: any SpeechProviderEngine, configured: Bool)?
        for alt in alternates {
            let configured = credentialSources.map {
                alt.resolveCredentials(from: $0, config: config).isConfigured
            } ?? false
            if configured {
                chosenAlt = (alt, true)
                break
            }
            if chosenAlt == nil {
                chosenAlt = (alt, false)
            }
        }
        return SpeechErrorPresentationContext(
            providerName: providerName,
            alternateProviderID: chosenAlt?.engine.id,
            alternateProviderName: chosenAlt?.engine.descriptor.shortName,
            alternateConfigured: chosenAlt?.configured ?? false
        )
    }

    func classifyFallbackFailure(
        _ error: Error,
        provider: SpeechProviderID,
        stage: SpeechStage
    ) -> SpeechFailure {
        if let existing = error as? SpeechFailure {
            return existing
        }
        if let transport = error as? TransportError {
            return classifyTransportFallback(transport, provider: provider, stage: stage)
        }
        if error is EndpointValidationError {
            return SpeechFailure(provider: provider, stage: stage, kind: .invalidEndpoint, reason: .badEndpoint)
        }
        if error is CancellationError {
            return SpeechFailure(provider: provider, stage: stage, kind: .cancelled, reason: .cancelled)
        }
        return SpeechFailure(provider: provider, stage: stage, kind: .unknown, reason: .unknown)
    }

    private func classifyTransportFallback(
        _ error: TransportError,
        provider: SpeechProviderID,
        stage: SpeechStage
    ) -> SpeechFailure {
        switch error {
        case .missingAPIKey:
            return SpeechFailure(provider: provider, stage: stage, kind: .missingCredentials, reason: .missingKey)
        case .handshakeTimeout:
            return SpeechFailure(provider: provider, stage: stage, kind: .handshakeTimeout, reason: .handshakeTimeout)
        case .networkTimeout:
            return SpeechFailure(provider: provider, stage: stage, kind: .requestTimeout, reason: .requestTimeout)
        case .networkUnreachable, .testModeBlocksExternalHost:
            return SpeechFailure(provider: provider, stage: stage, kind: .networkUnavailable, reason: .networkError)
        case .handshakeRejected(let status, let code, _):
            return classifyHandshakeRejected(status: status, code: code, provider: provider, stage: stage)
        case .connectionClosed(let code, let reason):
            if reason == "cancelled" {
                return SpeechFailure(provider: provider, stage: stage, kind: .cancelled, reason: .cancelled)
            }
            return SpeechFailure(
                provider: provider,
                stage: stage,
                kind: .connectionInterrupted,
                reason: .socketClosed,
                wsCloseCode: code
            )
        case .redirectBlocked(let status):
            return SpeechFailure(
                provider: provider,
                stage: stage,
                kind: .invalidEndpoint,
                reason: .unexpectedStatus,
                httpStatus: status
            )
        case .invalidResponse:
            return SpeechFailure(provider: provider, stage: stage, kind: .invalidResponse, reason: .unexpectedStatus)
        }
    }

    private func classifyHandshakeRejected(
        status: Int,
        code: String?,
        provider: SpeechProviderID,
        stage: SpeechStage
    ) -> SpeechFailure {
        if status == 403 && code == "ip_not_allowed" {
            return SpeechFailure(
                provider: provider,
                stage: stage,
                kind: .accessDeniedIP,
                reason: .ipNotAllowed,
                httpStatus: status
            )
        }
        if status == 401 || status == 403 {
            return SpeechFailure(
                provider: provider,
                stage: stage,
                kind: .invalidCredentials,
                reason: .invalidKey,
                httpStatus: status
            )
        }
        if status == 429 {
            return SpeechFailure(
                provider: provider,
                stage: stage,
                kind: .quotaOrRateLimited,
                reason: .rateLimited,
                httpStatus: status
            )
        }
        let kind: SpeechFailureKind = (500...599).contains(status) ? .upstreamServerError : .invalidResponse
        return SpeechFailure(
            provider: provider,
            stage: stage,
            kind: kind,
            reason: (500...599).contains(status) ? .serverError : .unexpectedStatus,
            httpStatus: status
        )
    }
}
