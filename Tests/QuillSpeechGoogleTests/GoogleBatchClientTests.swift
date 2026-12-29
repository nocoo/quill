import Foundation
import QuillCore
import QuillSpeechGoogle
import Testing

@Suite("GoogleBatchClient")
struct GoogleBatchClientTests {
    @Test("builds Interactions v1beta verbatim JSON request with headers and parses multi-part output")
    func requestFixtureAndSuccessParsing() async throws {
        let transport = GoogleScriptedTransport()
        let responseJSON = """
        {
          "object": "interaction",
          "status": "completed",
          "model": "gemini-transcribe-1",
          "usage": { "total_input_tokens": 30, "total_output_tokens": 5 },
          "steps": [
            {
              "type": "model_output",
              "content": [
                { "type": "text", "text": "Hello" },
                { "type": "text", "text": "Quill" }
              ]
            }
          ]
        }
        """
        transport.postResponse = (200, Data(responseJSON.utf8))
        let sink = InMemorySpeechDiagnosticsSink()
        let req = SpeechBatchRequest(
            baseURL: GoogleEndpointResolver.productionBaseURL,
            apiKey: "AIzaBatchKey1234",
            languageHints: ["cmn-Hans-CN", "en-US"],
            vocabulary: ["Quill", "quill", "Kubernetes"]
        )
        let client = GoogleSpeechEngine().makeBatchClient(
            request: req, transport: transport, diagnostics: sink, sessionToken: 7
        )
        let wav = Data("RIFF0000WAVE".utf8)
        let res = await client.transcribe(wavData: wav)

        #expect(res == .usable(text: "Hello Quill", completeness: .complete))
        #expect(transport.lastPostURL?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/interactions")
        #expect(transport.lastPostHeaders["x-goog-api-key"] == "AIzaBatchKey1234")
        #expect(transport.lastPostHeaders["Api-Revision"] == "2026-05-20")
        #expect(transport.lastPostHeaders["Content-Type"] == "application/json")

        let sentBody = try #require(transport.lastPostBody)
        let obj = try #require(try JSONSerialization.jsonObject(with: sentBody) as? [String: Any])
        #expect((obj["model"] as? String) == "gemini-transcribe-1")
        #expect((obj["store"] as? Bool) == false)
        let genCfg = try #require(obj["generation_config"] as? [String: Any])
        let txCfg = try #require(genCfg["transcription_config"] as? [String: Any])
        #expect(((txCfg["mode"] as? [String: Any])?["type"] as? String) == "verbatim")
        #expect((txCfg["custom_vocabulary"] as? [String]) == ["Quill", "Kubernetes"])
        #expect((txCfg["language_codes"] as? [String]) == ["cmn-Hans-CN", "en-US"])
        #expect(sink.recentEvents(limit: 10).contains { $0.kind == .batchSucceeded })

        let noVocabData = GoogleBatchTranscribeClient.buildRequestBody(wavData: wav, vocabulary: [])
        let noVocabText = String(bytes: noVocabData, encoding: .utf8) ?? ""
        #expect(!noVocabText.contains("custom_vocabulary"))
        #expect(!noVocabText.contains("language_codes"))
    }

    @Test("accepts verified live silence fixture and rejects malformed or non-terminal envelopes")
    func strictResponseValidationMatrix() {
        let liveSilence = Data("""
        {"status":"completed","object":"interaction","model":"gemini-transcribe-1",
         "usage":{"total_tokens":26,"total_input_tokens":26,"total_output_tokens":0,
         "input_tokens_by_modality":[{"modality":"text","tokens":1},{"modality":"audio","tokens":25}]}}
        """.utf8)
        #expect(GoogleBatchTranscribeClient.parseResponse(statusCode: 200, body: liveSilence) == .empty)

        let emptyStepsSilence = Data(
            "{\"status\":\"completed\",\"object\":\"interaction\","
                .appending("\"usage\":{\"total_input_tokens\":10,\"total_output_tokens\":0},\"steps\":[]}").utf8
        )
        #expect(GoogleBatchTranscribeClient.parseResponse(statusCode: 200, body: emptyStepsSilence) == .empty)

        let okHdr = #"{"status":"completed","object":"interaction","usage":"#
        let uZero = #"{"total_input_tokens":10,"total_output_tokens":0}"#
        let invalidPayloads: [String] = [
            "\(okHdr)\(uZero),\"steps\":null}",
            "\(okHdr)\(uZero),\"steps\":\"bad\"}",
            "\(okHdr){\"total_input_tokens\":10,\"total_output_tokens\":5}}",
            "\(okHdr){\"total_input_tokens\":0,\"total_output_tokens\":0}}",
            "\(okHdr){\"total_input_tokens\":10,\"total_output_tokens\":false}}",
            #"{"status":"in_progress","object":"interaction","usage":"# + "\(uZero)}",
            #"{"status":"completed","object":"wrong","usage":"# + "\(uZero)}",
            "\(okHdr)\(uZero),\"steps\":[{\"type\":\"tool_call\"}]}",
            "\(okHdr)\(uZero),\"steps\":[{\"type\":\"model_output\",\"content\":\"bad\"}]}",
            "not-json"
        ]
        for payload in invalidPayloads {
            let res = GoogleBatchTranscribeClient.parseResponse(statusCode: 200, body: Data(payload.utf8))
            if case .failed(let failure) = res {
                #expect(failure.kind == .invalidResponse, "payload: \(payload)")
            } else {
                Issue.record("expected .invalidResponse for \(payload), got \(res)")
            }
        }

        let failedStatus = Data(
            "{\"status\":\"failed\",\"object\":\"interaction\",\"usage\":\(uZero)}".utf8
        )
        if case .failed(let failure) = GoogleBatchTranscribeClient.parseResponse(statusCode: 200, body: failedStatus) {
            #expect(failure.kind == .upstreamServerError)
        } else {
            Issue.record("expected upstreamServerError for failed status")
        }
    }

    @Test("classifies HTTP statuses, gRPC codes, audio bounds, and transport errors accurately")
    func errorClassificationMatrix() async {
        struct HTTPCase {
            let status: Int
            let body: String
            let expected: SpeechFailureKind
        }
        let httpCases: [HTTPCase] = [
            HTTPCase(status: 401, body: #"{}"#, expected: .invalidCredentials),
            HTTPCase(
                status: 400,
                body: #"{"error":{"details":[{"reason":"API_KEY_INVALID"}]}}"#,
                expected: .invalidCredentials
            ),
            HTTPCase(status: 403, body: #"{"error":{"status":"PERMISSION_DENIED"}}"#, expected: .invalidCredentials),
            HTTPCase(status: 400, body: #"{"error":{"status":"INVALID_ARGUMENT"}}"#, expected: .invalidAudio),
            HTTPCase(status: 429, body: #"{"error":{"status":"RESOURCE_EXHAUSTED"}}"#, expected: .quotaOrRateLimited),
            HTTPCase(status: 503, body: #"{"error":{"status":"UNAVAILABLE"}}"#, expected: .upstreamServerError)
        ]
        for item in httpCases {
            let res = GoogleBatchTranscribeClient.parseResponse(statusCode: item.status, body: Data(item.body.utf8))
            if case .failed(let failure) = res {
                #expect(failure.kind == item.expected, "status \(item.status) body \(item.body)")
            } else {
                Issue.record("expected \(item.expected) for \(item.status)")
            }
        }

        let transport = GoogleScriptedTransport()
        let noKeyClient = GoogleBatchTranscribeClient(
            request: SpeechBatchRequest(baseURL: GoogleEndpointResolver.productionBaseURL, apiKey: ""),
            transport: transport
        )
        if case .failed(let failure) = await noKeyClient.transcribe(wavData: Data([1, 2])) {
            #expect(failure.kind == .missingCredentials)
        } else {
            Issue.record("expected missingCredentials")
        }

        let validClient = GoogleBatchTranscribeClient(
            request: SpeechBatchRequest(baseURL: GoogleEndpointResolver.productionBaseURL, apiKey: "AIzaKey"),
            transport: transport
        )
        if case .failed(let failure) = await validClient.transcribe(wavData: Data()) {
            #expect(failure.kind == .invalidAudio && failure.reason == .emptyAudio)
        } else {
            Issue.record("expected emptyAudio")
        }

        transport.postError = URLError(.timedOut)
        if case .failed(let failure) = await validClient.transcribe(wavData: Data([1, 2, 3])) {
            #expect(failure.kind == .requestTimeout)
        } else {
            Issue.record("expected requestTimeout")
        }
    }
}
