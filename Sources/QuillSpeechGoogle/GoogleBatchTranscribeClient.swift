import Foundation
import QuillCore

public struct GoogleBatchTranscribeClient: BatchTranscriptionClient, Sendable {
    public static let maxAudioBytes = 25 * 1_024 * 1_024
    public static let maxVocabularyTerms = GoogleRealtimeProtocol.maxVocabularyTerms

    private let request: SpeechBatchRequest
    private let transport: any BatchHTTPTransport
    private let allowLoopbackOverride: Bool
    private let diagnostics: (any SpeechDiagnosticsSink)?
    private let sessionToken: UInt64?

    public init(
        request: SpeechBatchRequest,
        transport: any BatchHTTPTransport,
        allowLoopbackOverride: Bool = false,
        diagnostics: (any SpeechDiagnosticsSink)? = nil,
        sessionToken: UInt64? = nil
    ) {
        self.request = request
        self.transport = transport
        self.allowLoopbackOverride = allowLoopbackOverride
        self.diagnostics = diagnostics
        self.sessionToken = sessionToken
    }

    public func transcribe(wavData: Data) async -> RealtimeTranscriptResult {
        switch validateEndpoints(for: wavData) {
        case .failure(let failure):
            return recordAndReturnFailure(failure, startedAt: nil)
        case .success(let endpoints):
            return await uploadAndParse(wavData: wavData, endpoints: endpoints)
        }
    }

    private func validateEndpoints(for wavData: Data) -> Result<GoogleResolvedEndpoints, SpeechFailure> {
        guard !request.apiKey.isEmpty else {
            return .failure(SpeechFailure(
                provider: GoogleSpeechEngine.providerID,
                stage: .credentials,
                kind: .missingCredentials,
                reason: .missingKey
            ))
        }
        guard !wavData.isEmpty, wavData.count <= Self.maxAudioBytes else {
            return .failure(SpeechFailure(
                provider: GoogleSpeechEngine.providerID,
                stage: .batch,
                kind: .invalidAudio,
                reason: wavData.isEmpty ? .emptyAudio : .oversizedAudio
            ))
        }
        do {
            let resolved = try GoogleEndpointResolver.resolve(
                request.baseURL,
                allowLoopbackOverride: allowLoopbackOverride
            )
            return .success(resolved)
        } catch {
            return .failure(GoogleFailureClassifier.classifyError(error, stage: .batch))
        }
    }

    private func uploadAndParse(wavData: Data, endpoints: GoogleResolvedEndpoints) async -> RealtimeTranscriptResult {
        let startedAt = Date()
        diagnostics?.record(SpeechDiagnosticEvent(
            sessionToken: sessionToken,
            provider: GoogleSpeechEngine.providerID,
            stage: .batch,
            severity: .info,
            kind: .batchStarted
        ))
        let vocab = SpeechVocabularyNormalizer.normalize(
            terms: request.vocabulary,
            providerLimit: Self.maxVocabularyTerms
        )
        let languageCodes = GoogleRealtimeProtocol.resolveLanguageCodes(
            language: request.language,
            languageHints: request.languageHints
        )
        let body = await Task.detached(priority: .userInitiated) {
            Self.buildRequestBody(wavData: wavData, vocabulary: vocab, languageCodes: languageCodes)
        }.value
        let headers = [
            "Content-Type": "application/json",
            "x-goog-api-key": request.apiKey,
            "Api-Revision": GoogleRealtimeProtocol.apiRevision
        ]
        do {
            let response = try await transport.post(
                url: endpoints.batchInteractionsURL,
                headers: headers,
                body: body,
                timeoutSeconds: request.timeoutSeconds
            )
            let result = Self.parseResponse(statusCode: response.statusCode, body: response.body)
            recordOutcome(result, startedAt: startedAt)
            return result
        } catch {
            return recordAndReturnFailure(
                GoogleFailureClassifier.classifyError(error, stage: .batch),
                startedAt: startedAt
            )
        }
    }

    public static func buildRequestBody(
        wavData: Data,
        vocabulary: [String],
        languageCodes: [String] = []
    ) -> Data {
        var transcriptionConfig: [String: Any] = [
            "mode": ["type": "verbatim"]
        ]
        let normalized = SpeechVocabularyNormalizer.normalize(
            terms: vocabulary,
            providerLimit: maxVocabularyTerms
        )
        if !normalized.isEmpty {
            transcriptionConfig["custom_vocabulary"] = normalized
        }
        let resolvedCodes = GoogleRealtimeProtocol.resolveLanguageCodes(languageHints: languageCodes)
        if !resolvedCodes.isEmpty {
            transcriptionConfig["language_codes"] = resolvedCodes
        }
        let payload: [String: Any] = [
            "model": GoogleRealtimeProtocol.batchModelName,
            "store": false,
            "input": [
                [
                    "type": "audio",
                    "mime_type": "audio/wav",
                    "data": wavData.base64EncodedString()
                ]
            ],
            "generation_config": [
                "transcription_config": transcriptionConfig
            ]
        ]
        return (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) ?? Data()
    }

    public static func parseResponse(statusCode: Int, body: Data) -> RealtimeTranscriptResult {
        guard statusCode == 200 else {
            let info = GoogleFailureClassifier.extractStructuredError(from: body)
            return .failed(GoogleFailureClassifier.classifyHTTPStatus(
                statusCode,
                grpcStatus: info.grpcStatus,
                errorReason: info.errorReason,
                stage: .batch
            ))
        }
        guard let root = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            return .failed(invalidResponse(.invalidJSON, httpStatus: statusCode))
        }
        if root["error"] != nil {
            let info = GoogleFailureClassifier.extractStructuredError(from: body)
            return .failed(GoogleFailureClassifier.classifyHTTPStatus(
                500,
                grpcStatus: info.grpcStatus,
                errorReason: info.errorReason,
                stage: .batch
            ))
        }
        if let terminalError = validateEnvelopeStatus(root, statusCode: statusCode) {
            return .failed(terminalError)
        }
        guard let usage = extractUsageCounts(root) else {
            return .failed(invalidResponse(.invalidJSON, httpStatus: statusCode))
        }
        return parseSteps(root: root, usage: usage, statusCode: statusCode)
    }

    private static func validateEnvelopeStatus(_ root: [String: Any], statusCode: Int) -> SpeechFailure? {
        guard (root["object"] as? String) == "interaction",
              let status = root["status"] as? String else {
            return invalidResponse(.nonTerminalState, httpStatus: statusCode)
        }
        if status == "completed" {
            return nil
        }
        if status == "failed" || status == "cancelled" {
            return SpeechFailure(
                provider: GoogleSpeechEngine.providerID,
                stage: .batch,
                kind: .upstreamServerError,
                reason: .serverError,
                httpStatus: statusCode
            )
        }
        return invalidResponse(.nonTerminalState, httpStatus: statusCode)
    }

    private static func extractUsageCounts(_ root: [String: Any]) -> (input: Int, output: Int)? {
        guard let usage = root["usage"] as? [String: Any],
              let input = exactInteger(usage["total_input_tokens"]),
              let output = exactInteger(usage["total_output_tokens"]) else {
            return nil
        }
        return (input, output)
    }

    private static func exactInteger(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
            return nil
        }
        let intVal = number.intValue
        guard number.doubleValue == Double(intVal) else { return nil }
        return intVal
    }

    private static func parseSteps(
        root: [String: Any],
        usage: (input: Int, output: Int),
        statusCode: Int
    ) -> RealtimeTranscriptResult {
        guard let rawSteps = root["steps"] else {
            return usage.output == 0 && usage.input > 0
                ? .empty
                : .failed(invalidResponse(.unexpectedStatus, httpStatus: statusCode))
        }
        guard !(rawSteps is NSNull), let steps = rawSteps as? [Any] else {
            return .failed(invalidResponse(.invalidJSON, httpStatus: statusCode))
        }
        if steps.isEmpty {
            return usage.output == 0 && usage.input > 0
                ? .empty
                : .failed(invalidResponse(.unexpectedStatus, httpStatus: statusCode))
        }
        guard let extracted = extractStepTexts(steps) else {
            return .failed(invalidResponse(.invalidJSON, httpStatus: statusCode))
        }
        let cleaned = TextNormalizer.cleanRealtimeOutput(extracted.texts.joined(separator: " "))
        if !cleaned.isEmpty {
            return .usable(text: cleaned, completeness: .complete)
        }
        if usage.output == 0 && extracted.allStepsWereModelOutput {
            return .empty
        }
        return .failed(invalidResponse(.unexpectedStatus, httpStatus: statusCode))
    }

    private static func extractStepTexts(
        _ steps: [Any]
    ) -> (texts: [String], allStepsWereModelOutput: Bool)? {
        var texts: [String] = []
        var allModelOutput = true
        for rawStep in steps {
            guard let step = rawStep as? [String: Any],
                  let type = step["type"] as? String else {
                return nil
            }
            guard type == "model_output" else {
                allModelOutput = false
                continue
            }
            guard let content = step["content"] as? [Any] else {
                return nil
            }
            for rawBlock in content {
                guard let block = rawBlock as? [String: Any],
                      let blockType = block["type"] as? String else {
                    return nil
                }
                if blockType == "text" {
                    guard let text = block["text"] as? String else { return nil }
                    texts.append(text)
                }
            }
        }
        return (texts, allModelOutput)
    }

    private static func invalidResponse(_ reason: SpeechDiagnosticReason, httpStatus: Int) -> SpeechFailure {
        SpeechFailure(
            provider: GoogleSpeechEngine.providerID,
            stage: .batch,
            kind: .invalidResponse,
            reason: reason,
            httpStatus: httpStatus
        )
    }

    private func recordOutcome(_ result: RealtimeTranscriptResult, startedAt: Date) {
        let ms = max(0, Int(Date().timeIntervalSince(startedAt) * 1_000.0))
        switch result {
        case .usable:
            diagnostics?.record(SpeechDiagnosticEvent(
                sessionToken: sessionToken,
                provider: GoogleSpeechEngine.providerID,
                stage: .batch,
                severity: .info,
                kind: .batchSucceeded,
                latencyMs: ms
            ))
        case .empty:
            diagnostics?.record(SpeechDiagnosticEvent(
                sessionToken: sessionToken,
                provider: GoogleSpeechEngine.providerID,
                stage: .batch,
                severity: .info,
                kind: .batchEmpty,
                latencyMs: ms
            ))
        case .failed(let failure):
            diagnostics?.recordFailure(failure, kind: .batchFailed, sessionToken: sessionToken, latencyMs: ms)
        }
    }

    private func recordAndReturnFailure(_ failure: SpeechFailure, startedAt: Date?) -> RealtimeTranscriptResult {
        let ms = startedAt.map { max(0, Int(Date().timeIntervalSince($0) * 1_000.0)) }
        diagnostics?.recordFailure(failure, kind: .batchFailed, sessionToken: sessionToken, latencyMs: ms)
        return .failed(failure)
    }
}
