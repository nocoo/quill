import Foundation
import QuillCore

public struct MAIBatchTranscribeClient: BatchTranscriptionClient, Sendable {
    public static let maxAudioBytes = 25 * 1_024 * 1_024
    public static let maxVocabularyTerms = 10_000

    private let request: SpeechBatchRequest
    private let transport: any BatchHTTPTransport
    private let diagnostics: (any SpeechDiagnosticsSink)?
    private let sessionToken: UInt64?

    public init(
        request: SpeechBatchRequest,
        transport: any BatchHTTPTransport,
        diagnostics: (any SpeechDiagnosticsSink)? = nil,
        sessionToken: UInt64? = nil
    ) {
        self.request = request
        self.transport = transport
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

    private func validateEndpoints(for wavData: Data) -> Result<MAIResolvedEndpoints, SpeechFailure> {
        guard !request.apiKey.isEmpty else {
            return .failure(SpeechFailure(
                provider: MAISpeechEngine.providerID,
                stage: .credentials,
                kind: .missingCredentials,
                reason: .missingKey
            ))
        }
        guard !wavData.isEmpty, wavData.count <= Self.maxAudioBytes else {
            return .failure(SpeechFailure(
                provider: MAISpeechEngine.providerID,
                stage: .batch,
                kind: .invalidAudio,
                reason: wavData.isEmpty ? .emptyAudio : .oversizedAudio
            ))
        }
        do {
            return .success(try MAIEndpointResolver.resolve(request.baseURL))
        } catch {
            return .failure(MAIFailureClassifier.classifyError(error, stage: .batch))
        }
    }

    private func uploadAndParse(wavData: Data, endpoints: MAIResolvedEndpoints) async -> RealtimeTranscriptResult {
        let startedAt = Date()
        diagnostics?.record(SpeechDiagnosticEvent(
            sessionToken: sessionToken,
            provider: MAISpeechEngine.providerID,
            stage: .batch,
            severity: .info,
            kind: .batchStarted
        ))
        let boundary = "QuillBoundary-\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        let normalizedPhrases = SpeechVocabularyNormalizer.normalize(
            terms: request.vocabulary,
            providerLimit: Self.maxVocabularyTerms
        )
        let body = Self.buildMultipartBody(wavData: wavData, phrases: normalizedPhrases, boundary: boundary)
        let headers = [
            "api-key": request.apiKey,
            "Content-Type": "multipart/form-data; boundary=\(boundary)"
        ]
        do {
            let response = try await transport.post(
                url: endpoints.batchTranscribeURL,
                headers: headers,
                body: body,
                timeoutSeconds: request.timeoutSeconds
            )
            let result = Self.parseResponse(statusCode: response.statusCode, body: response.body)
            recordOutcome(result, startedAt: startedAt)
            return result
        } catch {
            return recordAndReturnFailure(
                MAIFailureClassifier.classifyError(error, stage: .batch),
                startedAt: startedAt
            )
        }
    }

    public static func buildMultipartBody(wavData: Data, phrases: [String], boundary: String) -> Data {
        let definitionData = buildDefinitionJSON(phrases: phrases)
        var out = Data(capacity: wavData.count + definitionData.count + 512)
        out.appendUTF8("--\(boundary)\r\n")
        out.appendUTF8("Content-Disposition: form-data; name=\"audio\"; filename=\"audio.wav\"\r\n")
        out.appendUTF8("Content-Type: audio/wav\r\n\r\n")
        out.append(wavData)
        out.appendUTF8("\r\n--\(boundary)\r\n")
        out.appendUTF8("Content-Disposition: form-data; name=\"definition\"\r\n")
        out.appendUTF8("Content-Type: application/json\r\n\r\n")
        out.append(definitionData)
        out.appendUTF8("\r\n--\(boundary)--\r\n")
        return out
    }

    public static func buildDefinitionJSON(phrases: [String]) -> Data {
        // Omit locales and diarization: MAI-Transcribe-2.5 auto-detects 65+ languages cleanly.
        var definition: [String: Any] = [
            "enhancedMode": [
                "enabled": true,
                "model": "MAI-Transcribe-2.5"
            ]
        ]
        let cleanPhrases = SpeechVocabularyNormalizer.normalize(
            terms: phrases,
            providerLimit: maxVocabularyTerms
        )
        if !cleanPhrases.isEmpty {
            definition["phraseList"] = ["phrases": cleanPhrases]
        }
        return (try? JSONSerialization.data(withJSONObject: definition, options: [.sortedKeys])) ?? Data("{}".utf8)
    }

    public static func parseResponse(statusCode: Int, body: Data) -> RealtimeTranscriptResult {
        guard statusCode == 200 else {
            let parsed = MAIRealtimeProtocol.extractGatewayError(from: body)
            return .failed(MAIFailureClassifier.classifyHTTPStatus(
                statusCode,
                errorCode: parsed.code,
                stage: .batch
            ))
        }
        guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            return .failed(SpeechFailure(
                provider: MAISpeechEngine.providerID,
                stage: .batch,
                kind: .invalidResponse,
                reason: .invalidJSON,
                httpStatus: statusCode
            ))
        }
        let combined = extractTextArray(obj["combinedPhrases"])
        let raw = combined.isEmpty ? extractTextArray(obj["phrases"]) : combined
        let cleaned = TextNormalizer.cleanRealtimeOutput(raw)
        return cleaned.isEmpty ? .empty : .usable(text: cleaned, completeness: .complete)
    }

    private func recordOutcome(_ result: RealtimeTranscriptResult, startedAt: Date) {
        let latencyMs = max(0, Int(Date().timeIntervalSince(startedAt) * 1_000.0))
        switch result {
        case .usable:
            diagnostics?.record(SpeechDiagnosticEvent(
                sessionToken: sessionToken,
                provider: MAISpeechEngine.providerID,
                stage: .batch,
                severity: .info,
                kind: .batchSucceeded,
                latencyMs: latencyMs
            ))
        case .empty:
            diagnostics?.record(SpeechDiagnosticEvent(
                sessionToken: sessionToken,
                provider: MAISpeechEngine.providerID,
                stage: .batch,
                severity: .info,
                kind: .batchEmpty,
                latencyMs: latencyMs
            ))
        case .failed(let failure):
            diagnostics?.recordFailure(
                failure,
                kind: .batchFailed,
                sessionToken: sessionToken,
                latencyMs: latencyMs
            )
        }
    }

    private func recordAndReturnFailure(
        _ failure: SpeechFailure,
        startedAt: Date?
    ) -> RealtimeTranscriptResult {
        let latencyMs = startedAt.map { max(0, Int(Date().timeIntervalSince($0) * 1_000.0)) }
        diagnostics?.recordFailure(
            failure,
            kind: .batchFailed,
            sessionToken: sessionToken,
            latencyMs: latencyMs
        )
        return .failed(failure)
    }

    private static func extractTextArray(_ raw: Any?) -> String {
        guard let list = raw as? [[String: Any]] else { return "" }
        return list.compactMap { $0["text"] as? String }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

private extension Data {
    mutating func appendUTF8(_ string: String) {
        append(Data(string.utf8))
    }
}
