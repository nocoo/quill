import Foundation
import QuillCore

public struct GoogleRealtimeTiming: Sendable, Equatable {
    public static let defaultCoalesceChunkBytes = 3_200 // 100ms @ 16kHz mono Int16LE

    public let postActivityEndGraceMs: Int
    public let interimFinalizationGraceMs: Int
    public let silenceConfirmGraceMs: Int
    public let coalesceChunkBytes: Int

    public init(
        postActivityEndGraceMs: Int = 250,
        interimFinalizationGraceMs: Int = 1_500,
        silenceConfirmGraceMs: Int = 150,
        coalesceChunkBytes: Int = GoogleRealtimeTiming.defaultCoalesceChunkBytes
    ) {
        self.postActivityEndGraceMs = max(1, postActivityEndGraceMs)
        self.interimFinalizationGraceMs = max(1, interimFinalizationGraceMs)
        self.silenceConfirmGraceMs = max(1, silenceConfirmGraceMs)
        self.coalesceChunkBytes = max(1, coalesceChunkBytes)
    }

    public static let `default` = GoogleRealtimeTiming()
}

public enum GoogleLivePhase: String, Sendable, Equatable {
    case connecting
    case ready
    case starting
    case streaming
    case draining
    case settled
    case parked
    case closed
}

public struct GoogleParsedServerFrame: Sendable, Equatable {
    public let isSetupComplete: Bool
    public let isGoAway: Bool
    public let goAwayTimeLeft: String?
    public let hasActivityEnd: Bool
    public let interimText: String?
    public let finalText: String?
    public let hasGenerationComplete: Bool
    public let errorInfo: GoogleFailureClassifier.StructuredErrorInfo?

    public init(
        isSetupComplete: Bool = false,
        isGoAway: Bool = false,
        goAwayTimeLeft: String? = nil,
        hasActivityEnd: Bool = false,
        interimText: String? = nil,
        finalText: String? = nil,
        hasGenerationComplete: Bool = false,
        errorInfo: GoogleFailureClassifier.StructuredErrorInfo? = nil
    ) {
        self.isSetupComplete = isSetupComplete
        self.isGoAway = isGoAway
        self.goAwayTimeLeft = goAwayTimeLeft
        self.hasActivityEnd = hasActivityEnd
        self.interimText = interimText
        self.finalText = finalText
        self.hasGenerationComplete = hasGenerationComplete
        self.errorInfo = errorInfo
    }
}

public enum GoogleRealtimeProtocol {
    public static let liveModelPath = "models/gemini-transcribe-live-1"
    public static let batchModelName = "gemini-transcribe-1"
    public static let apiRevision = "2026-05-20"
    public static let maxVocabularyTerms = 1_000

    public static func resolveLanguageCodes(language: String? = nil, languageHints: [String] = []) -> [String] {
        var seen = Set<String>()
        var codes: [String] = []
        let candidates = languageHints.isEmpty ? (language.map { [$0] } ?? []) : languageHints
        for raw in candidates {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted else { continue }
            codes.append(trimmed)
        }
        return codes
    }

    public static func setupJSON(
        vocabulary: [String] = [],
        language: String? = nil,
        languageHints: [String] = []
    ) -> String {
        // Lock VERBATIM mode so spoken phrases like "delete that" are never interpreted as voice edits.
        var transcription: [String: Any] = ["mode": "VERBATIM"]
        let normalized = SpeechVocabularyNormalizer.normalize(
            terms: vocabulary,
            providerLimit: maxVocabularyTerms
        )
        if !normalized.isEmpty {
            transcription["customVocabulary"] = normalized
        }
        let codes = resolveLanguageCodes(language: language, languageHints: languageHints)
        if !codes.isEmpty {
            transcription["languageCodes"] = codes
        }
        let payload: [String: Any] = [
            "setup": [
                "model": liveModelPath,
                "generationConfig": [
                    "responseModalities": ["TEXT"]
                ],
                "realtimeInputConfig": [
                    "automaticActivityDetection": ["disabled": true]
                ],
                "inputAudioTranscription": transcription
            ]
        ]
        return serializeJSON(payload)
    }

    public static func activityStartJSON() -> String {
        #"{"realtimeInput":{"activityStart":{}}}"#
    }

    public static func audioChunkJSON(pcmData: Data) -> String {
        "{\"realtimeInput\":{\"audio\":{\"data\":\"\(pcmData.base64EncodedString())\","
            + "\"mimeType\":\"audio/pcm;rate=16000\"}}}"
    }

    public static func activityEndJSON() -> String {
        #"{"realtimeInput":{"activityEnd":{}}}"#
    }

    public static func classifyHandshakeMessage(_ text: String) -> WarmHandshakeSignal {
        let frame = parseServerFrame(text)
        if frame.isSetupComplete {
            return .ready
        }
        if frame.isGoAway {
            return .failed(.goAway)
        }
        if let err = frame.errorInfo {
            let failure = GoogleFailureClassifier.classifyHTTPStatus(
                400,
                grpcStatus: err.grpcStatus,
                errorReason: err.errorReason,
                stage: .handshake
            )
            return .failed(failure.reason)
        }
        return .ignore
    }

    public static func isGoAwayFrame(_ text: String) -> Bool {
        parseServerFrame(text).isGoAway
    }

    public static func isUnexpectedParkedFrame(_ text: String) -> Bool {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        return json["serverContent"] != nil || json["error"] != nil
    }

    public static func parseServerFrame(_ raw: String) -> GoogleParsedServerFrame {
        guard let data = raw.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return GoogleParsedServerFrame()
        }
        if json["setupComplete"] != nil {
            return GoogleParsedServerFrame(isSetupComplete: true)
        }
        if let goAway = json["goAway"] as? [String: Any] {
            return GoogleParsedServerFrame(isGoAway: true, goAwayTimeLeft: goAway["timeLeft"] as? String)
        }
        if json["error"] != nil {
            let info = GoogleFailureClassifier.extractStructuredError(from: data)
            return GoogleParsedServerFrame(errorInfo: info)
        }
        let hasActivityEnd = extractActivityEnd(from: json)
        let content = json["serverContent"] as? [String: Any]
        let interimObj = content?["interimInputTranscription"] as? [String: Any]
        let finalObj = content?["inputTranscription"] as? [String: Any]
        let generationComplete = (content?["generationComplete"] as? Bool) ?? false
        return GoogleParsedServerFrame(
            hasActivityEnd: hasActivityEnd,
            interimText: interimObj?["text"] as? String,
            finalText: finalObj?["text"] as? String,
            hasGenerationComplete: generationComplete
        )
    }

    private static func extractActivityEnd(from json: [String: Any]) -> Bool {
        if let voiceActivity = json["voiceActivity"] as? [String: Any],
           let type = voiceActivity["type"] as? String,
           type == "ACTIVITY_END" {
            return true
        }
        if let vadSignal = json["voiceActivityDetectionSignal"] as? [String: Any],
           let type = vadSignal["vadSignalType"] as? String,
           type == "ACTIVITY_END" {
            return true
        }
        return false
    }

    private static func serializeJSON(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let text = String(bytes: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }
}
