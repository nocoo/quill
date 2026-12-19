import Foundation

public struct MaiBatchConfig: Sendable, Equatable {
    public static let maxAudioBytes = 25 * 1_024 * 1_024

    public let baseURL: String
    public let apiKey: String
    public let phrases: [String]
    public let timeoutSeconds: TimeInterval

    public init(
        baseURL: String,
        apiKey: String,
        phrases: [String] = [],
        timeoutSeconds: TimeInterval = 10.0
    ) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.phrases = phrases
        self.timeoutSeconds = timeoutSeconds
    }
}

public protocol BatchTranscriptionClient: Sendable {
    func transcribe(wavData: Data) async -> RealtimeTranscriptResult
}

public struct MaiBatchTranscribeClient: BatchTranscriptionClient, Sendable {
    private let config: MaiBatchConfig
    private let transport: any BatchHTTPTransport

    public init(config: MaiBatchConfig, transport: any BatchHTTPTransport) {
        self.config = config
        self.transport = transport
    }

    public func transcribe(wavData: Data) async -> RealtimeTranscriptResult {
        guard !config.apiKey.isEmpty else {
            return .failed("missingAPIKey")
        }
        guard !wavData.isEmpty, wavData.count <= MaiBatchConfig.maxAudioBytes else {
            return .failed("invalidAudioSize")
        }
        let endpoints: LarkyResolvedEndpoints
        do {
            endpoints = try LarkyEndpointResolver.resolve(config.baseURL)
        } catch {
            return .failed(ErrorSanitizer.endpointSummary("\(error)", apiKey: config.apiKey))
        }
        let boundary = "QuillBoundary-\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        let body = Self.buildMultipartBody(wavData: wavData, phrases: config.phrases, boundary: boundary)
        let headers = [
            "api-key": config.apiKey,
            "Content-Type": "multipart/form-data; boundary=\(boundary)"
        ]
        do {
            let response = try await transport.post(
                url: endpoints.batchTranscribeURL,
                headers: headers,
                body: body,
                timeoutSeconds: config.timeoutSeconds
            )
            return Self.parseResponse(statusCode: response.statusCode, body: response.body, apiKey: config.apiKey)
        } catch {
            return .failed(ErrorSanitizer.redact("\(error)", apiKey: config.apiKey))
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
        let cleanPhrases = phrases
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !cleanPhrases.isEmpty {
            definition["phraseList"] = ["phrases": cleanPhrases]
        }
        return (try? JSONSerialization.data(withJSONObject: definition, options: [.sortedKeys])) ?? Data("{}".utf8)
    }

    public static func parseResponse(statusCode: Int, body: Data, apiKey: String = "") -> RealtimeTranscriptResult {
        guard statusCode == 200 else {
            let parsed = MaiRealtimeProtocol.extractGatewayError(from: body)
            if let code = parsed.code, !code.isEmpty {
                return .failed("HTTP \(statusCode) \(ErrorSanitizer.redact(code, apiKey: apiKey))")
            }
            return .failed("HTTP \(statusCode)")
        }
        guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            return .failed("invalidBatchJSON")
        }
        let combined = extractTextArray(obj["combinedPhrases"])
        let raw = combined.isEmpty ? extractTextArray(obj["phrases"]) : combined
        let cleaned = TextNormalizer.cleanRealtimeOutput(raw)
        return cleaned.isEmpty ? .empty : .usable(text: cleaned, completeness: .complete)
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
