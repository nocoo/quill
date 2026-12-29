import Foundation
import QuillCore
import QuillSpeechMAI
import Testing

@Suite("MAIBatchClient")
struct MAIBatchClientTests {
    @Test("MAI-Transcribe-2.5 builds valid multipart body, omits locales/diarization, and parses success")
    func batchSuccessAndMultipart() async {
        let defData = MAIBatchTranscribeClient.buildDefinitionJSON(phrases: [" Quill ", "", "Larky", "quill"])
        let defObj = try? JSONSerialization.jsonObject(with: defData) as? [String: Any]
        #expect(defObj?["locales"] == nil)
        #expect(defObj?["diarization"] == nil)
        let phraseList = (defObj?["phraseList"] as? [String: Any])?["phrases"] as? [String]
        #expect(phraseList == ["Quill", "Larky"])

        let body = MAIBatchTranscribeClient.buildMultipartBody(
            wavData: Data([1, 2, 3]),
            phrases: ["Quill"],
            boundary: "B1"
        )
        let bodyText = String(bytes: body, encoding: .utf8) ?? ""
        #expect(bodyText.contains("name=\"audio\"") && bodyText.contains("MAI-Transcribe-2.5"))

        let okJSON = Data(#"{"combinedPhrases":[{"text":"你好 Quill "}]}"#.utf8)
        let transport = MAIScriptedBatchTransport { _, _, _ in (200, okJSON) }
        let sink = InMemorySpeechDiagnosticsSink()
        let client = MAISpeechEngine().makeBatchClient(
            request: SpeechBatchRequest(baseURL: "https://larky.hexly.ai/mai", apiKey: "lky_ok", vocabulary: ["Quill"]),
            transport: transport,
            diagnostics: sink,
            sessionToken: 9
        )
        let ok = await client.transcribe(wavData: Data(repeating: 1, count: 64))
        #expect(ok == .usable(text: "你好 Quill", completeness: .complete))
        #expect(transport.requests.first?.url.path == "/mai/speechtotext/transcriptions:transcribe")
        #expect(sink.recentEvents(limit: 10).contains { $0.kind == .batchSucceeded && $0.sessionToken == 9 })

        #expect(
            MAIBatchTranscribeClient.parseResponse(
                statusCode: 200,
                body: Data(#"{"phrases":[{"text":" 回退句 "}]}"#.utf8)
            ) == .usable(text: "回退句", completeness: .complete)
        )
        #expect(MAIBatchTranscribeClient.parseResponse(statusCode: 200, body: Data("{}".utf8)) == .empty)
    }

    @Test("MAI-Transcribe-2.5 maps HTTP and JSON errors to typed SpeechFailure")
    func batchParseErrors() {
        if case .failed(let f403) = MAIBatchTranscribeClient.parseResponse(
            statusCode: 403, body: Data(#"{"error":{"code":"ip_not_allowed"}}"#.utf8)
        ) {
            #expect(f403.kind == .accessDeniedIP && f403.httpStatus == 403)
        } else { Issue.record("Expected 403 SpeechFailure") }

        if case .failed(let f429) = MAIBatchTranscribeClient.parseResponse(
            statusCode: 429, body: Data(#"{"error":{"code":"quota_exceeded"}}"#.utf8)
        ) {
            #expect(f429.kind == .quotaOrRateLimited && f429.reason == .quotaExceeded)
        } else { Issue.record("Expected 429 SpeechFailure") }

        if case .failed(let f500) = MAIBatchTranscribeClient.parseResponse(statusCode: 500, body: Data()) {
            #expect(f500.kind == .upstreamServerError && f500.httpStatus == 500)
        } else { Issue.record("Expected 500 SpeechFailure") }

        if case .failed(let badJSON) = MAIBatchTranscribeClient.parseResponse(statusCode: 200, body: Data("bad".utf8)) {
            #expect(badJSON.kind == .invalidResponse && badJSON.reason == .invalidJSON)
        } else { Issue.record("Expected invalidJSON SpeechFailure") }
    }

    @Test("MAI-Transcribe-2.5 maps size, key, URL, and transport errors to typed SpeechFailure")
    func batchRuntimeErrors() async {
        let sink = InMemorySpeechDiagnosticsSink()
        let transport = MAIScriptedBatchTransport { _, _, _ in (200, Data()) }
        let client = MAIBatchTranscribeClient(
            request: SpeechBatchRequest(baseURL: "https://larky.hexly.ai/mai", apiKey: "lky_ok"),
            transport: transport,
            diagnostics: sink
        )
        let missingKey = MAIBatchTranscribeClient(
            request: SpeechBatchRequest(baseURL: "https://larky.hexly.ai/mai", apiKey: ""),
            transport: transport
        )
        if case .failed(let mk) = await missingKey.transcribe(wavData: Data([1])) {
            #expect(mk.kind == .missingCredentials)
        } else { Issue.record("Expected missingCredentials") }

        if case .failed(let emptyAudio) = await client.transcribe(wavData: Data()) {
            #expect(emptyAudio.kind == .invalidAudio && emptyAudio.reason == .emptyAudio)
        } else { Issue.record("Expected invalidAudio") }

        let badURL = MAIBatchTranscribeClient(
            request: SpeechBatchRequest(baseURL: "http://evil.example.com", apiKey: "k"),
            transport: transport
        )
        if case .failed(let urlErr) = await badURL.transcribe(wavData: Data([1])) {
            #expect(urlErr.kind == .invalidEndpoint)
        } else { Issue.record("Expected invalidEndpoint") }

        let throwing = MAIScriptedBatchTransport { _, _, _ in throw TransportError.networkTimeout }
        let failing = MAIBatchTranscribeClient(
            request: SpeechBatchRequest(baseURL: "https://larky.hexly.ai/mai", apiKey: "k"),
            transport: throwing,
            diagnostics: sink
        )
        if case .failed(let timeout) = await failing.transcribe(wavData: Data([1])) {
            #expect(timeout.kind == .requestTimeout)
        } else { Issue.record("Expected requestTimeout") }
        #expect(sink.recentEvents(limit: 10).contains { $0.kind == .batchFailed })
    }
}
