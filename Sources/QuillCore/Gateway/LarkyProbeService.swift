import Foundation

public struct ProbeCheckResult: Codable, Sendable, Equatable {
    public let status: String
    public let latencyMs: Int?
    public let errorCode: String?
    public let message: String?

    public init(status: String, latencyMs: Int? = nil, errorCode: String? = nil, message: String? = nil) {
        self.status = status
        self.latencyMs = latencyMs
        self.errorCode = errorCode
        self.message = message
    }

    public static let skipped = ProbeCheckResult(status: "skipped")
}

public struct LarkyProbeReport: Codable, Sendable, Equatable {
    public let gatewayOrigin: String
    public let keySource: String
    public let maskedKey: String
    public let maiRealtime: ProbeCheckResult
    public let maiBatch25: ProbeCheckResult
    public let fastLlm: ProbeCheckResult
    public let exitCodeValue: Int32

    public init(
        gatewayOrigin: String,
        keySource: String,
        maskedKey: String,
        maiRealtime: ProbeCheckResult,
        maiBatch25: ProbeCheckResult = .skipped,
        fastLlm: ProbeCheckResult = .skipped,
        exitCodeValue: Int32
    ) {
        self.gatewayOrigin = gatewayOrigin
        self.keySource = keySource
        self.maskedKey = maskedKey
        self.maiRealtime = maiRealtime
        self.maiBatch25 = maiBatch25
        self.fastLlm = fastLlm
        self.exitCodeValue = exitCodeValue
    }

    public var isRealtimeOK: Bool {
        maiRealtime.status == "ok"
    }
}

public enum LarkyProbeService {
    public static func probeRealtime(
        credentials: ResolvedLarkyCredentials,
        transport: any RealtimeWebSocketTransport,
        timeoutSeconds: TimeInterval = 6.0
    ) async -> LarkyProbeReport {
        let endpoints: LarkyResolvedEndpoints
        do {
            endpoints = try LarkyEndpointResolver.resolve(credentials.baseURL)
        } catch {
            let safeOrigin = ErrorSanitizer.endpointSummary(credentials.baseURL, apiKey: credentials.apiKey ?? "")
            return LarkyProbeReport(
                gatewayOrigin: safeOrigin,
                keySource: credentials.source.rawValue,
                maskedKey: credentials.maskedKey,
                maiRealtime: ProbeCheckResult(
                    status: "error",
                    errorCode: "invalid_url",
                    message: safeOrigin
                ),
                exitCodeValue: CLIExitCode.configOrAuthError.rawValue
            )
        }
        guard let apiKey = credentials.apiKey, !apiKey.isEmpty else {
            return LarkyProbeReport(
                gatewayOrigin: endpoints.gatewayOrigin,
                keySource: credentials.source.rawValue,
                maskedKey: credentials.maskedKey,
                maiRealtime: ProbeCheckResult(
                    status: "error",
                    errorCode: "missing_api_key",
                    message: "No Larky API key configured"
                ),
                exitCodeValue: CLIExitCode.configOrAuthError.rawValue
            )
        }

        let start = Date()
        let client = MaiRealtimeStreamClient(
            config: MaiRealtimeConfig(
                baseURL: credentials.baseURL,
                apiKey: apiKey,
                handshakeTimeoutSeconds: timeoutSeconds,
                drainMaxMs: 300
            ),
            transport: transport
        )
        return await executeProbe(
            client: client,
            start: start,
            endpoints: endpoints,
            credentials: credentials
        )
    }

    private static func executeProbe(
        client: MaiRealtimeStreamClient,
        start: Date,
        endpoints: LarkyResolvedEndpoints,
        credentials: ResolvedLarkyCredentials
    ) async -> LarkyProbeReport {
        do {
            try await client.start()
            let finishResult = await client.finish()
            let latencyMs = max(0, Int(Date().timeIntervalSince(start) * 1_000.0))
            if case .failed(let reason) = finishResult, reason != "drainTimeout" {
                return errorReport(
                    origin: endpoints.gatewayOrigin,
                    credentials: credentials,
                    code: "ws_error",
                    message: ErrorSanitizer.redact(reason, apiKey: credentials.apiKey ?? ""),
                    exitCode: .upstreamOrNetworkError
                )
            }
            return LarkyProbeReport(
                gatewayOrigin: endpoints.gatewayOrigin,
                keySource: credentials.source.rawValue,
                maskedKey: credentials.maskedKey,
                maiRealtime: ProbeCheckResult(status: "ok", latencyMs: latencyMs),
                exitCodeValue: CLIExitCode.ok.rawValue
            )
        } catch let err as TransportError {
            return mapTransportError(err, endpoints: endpoints, credentials: credentials)
        } catch {
            return errorReport(
                origin: endpoints.gatewayOrigin,
                credentials: credentials,
                code: "network_error",
                message: ErrorSanitizer.redact("\(error)", apiKey: credentials.apiKey ?? ""),
                exitCode: .upstreamOrNetworkError
            )
        }
    }

    private static func errorReport(
        origin: String,
        credentials: ResolvedLarkyCredentials,
        code: String,
        message: String,
        exitCode: CLIExitCode
    ) -> LarkyProbeReport {
        LarkyProbeReport(
            gatewayOrigin: origin,
            keySource: credentials.source.rawValue,
            maskedKey: credentials.maskedKey,
            maiRealtime: ProbeCheckResult(status: "error", errorCode: code, message: message),
            exitCodeValue: exitCode.rawValue
        )
    }

    private static func mapTransportError(
        _ error: TransportError,
        endpoints: LarkyResolvedEndpoints,
        credentials: ResolvedLarkyCredentials
    ) -> LarkyProbeReport {
        switch error {
        case .handshakeRejected(let status, let code, _):
            let exitCode: CLIExitCode = (status == 401 || status == 403)
                ? .configOrAuthError
                : .upstreamOrNetworkError
            let safeCode = Self.sanitizeErrorCode(code, fallbackStatus: status, apiKey: credentials.apiKey)
            return LarkyProbeReport(
                gatewayOrigin: endpoints.gatewayOrigin,
                keySource: credentials.source.rawValue,
                maskedKey: credentials.maskedKey,
                maiRealtime: ProbeCheckResult(
                    status: "error",
                    errorCode: safeCode,
                    message: ErrorSanitizer.redact(error.description, apiKey: credentials.apiKey ?? "")
                ),
                exitCodeValue: exitCode.rawValue
            )
        default:
            return LarkyProbeReport(
                gatewayOrigin: endpoints.gatewayOrigin,
                keySource: credentials.source.rawValue,
                maskedKey: credentials.maskedKey,
                maiRealtime: ProbeCheckResult(
                    status: "error",
                    errorCode: "connect_failed",
                    message: ErrorSanitizer.redact(error.description, apiKey: credentials.apiKey ?? "")
                ),
                exitCodeValue: CLIExitCode.upstreamOrNetworkError.rawValue
            )
        }
    }

    private static func sanitizeErrorCode(_ raw: String?, fallbackStatus: Int, apiKey: String?) -> String {
        guard let raw, !raw.isEmpty, raw.count <= 48,
              raw.range(of: #"^[a-zA-Z0-9_.-]+$"#, options: .regularExpression) != nil else {
            return "http_\(fallbackStatus)"
        }
        if let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty, raw.contains(key) {
            return "http_\(fallbackStatus)"
        }
        return raw
    }
}
