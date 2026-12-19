import Foundation

public struct TranscriptToken: Sendable, Equatable, Identifiable {
    public let id: Int
    public let text: String
    public let isConfirmed: Bool

    public init(id: Int, text: String, isConfirmed: Bool) {
        self.id = id
        self.text = text
        self.isConfirmed = isConfirmed
    }
}

public enum StreamingTokenSegmenter {
    // Splits preview text into stable grapheme tokens so SwiftUI animates only newly arriving
    // characters/words instead of re-flashing the entire line.
    public static func tokens(from preview: RealtimeTranscriptPreview) -> [TranscriptToken] {
        var result: [TranscriptToken] = []
        var nextID = 0
        for chunk in splitWordsAndCJK(preview.confirmed) {
            result.append(TranscriptToken(id: nextID, text: chunk, isConfirmed: true))
            nextID += 1
        }
        for chunk in splitWordsAndCJK(preview.hypothesis) {
            result.append(TranscriptToken(id: nextID, text: chunk, isConfirmed: false))
            nextID += 1
        }
        return result
    }

    private static func splitWordsAndCJK(_ input: String) -> [String] {
        guard !input.isEmpty else { return [] }
        var chunks: [String] = []
        var asciiBuffer = ""

        for ch in input {
            if ch.isASCII && (ch.isLetter || ch.isNumber || ch == "." || ch == "-" || ch == "_") {
                asciiBuffer.append(ch)
            } else {
                if !asciiBuffer.isEmpty {
                    chunks.append(asciiBuffer)
                    asciiBuffer.removeAll(keepingCapacity: true)
                }
                chunks.append(String(ch))
            }
        }
        if !asciiBuffer.isEmpty {
            chunks.append(asciiBuffer)
        }
        return chunks
    }
}

public struct DemoMockEngine: Sendable {
    public static let defaultSteps: [RealtimeTranscriptPreview] = [
        RealtimeTranscriptPreview(confirmed: "", hypothesis: "你"),
        RealtimeTranscriptPreview(confirmed: "你", hypothesis: "好"),
        RealtimeTranscriptPreview(confirmed: "你好", hypothesis: "，"),
        RealtimeTranscriptPreview(confirmed: "你好，", hypothesis: "这"),
        RealtimeTranscriptPreview(confirmed: "你好，这", hypothesis: "是 "),
        RealtimeTranscriptPreview(confirmed: "你好，这是 ", hypothesis: "Quill"),
        RealtimeTranscriptPreview(confirmed: "你好，这是 Quill ", hypothesis: "灵"),
        RealtimeTranscriptPreview(confirmed: "你好，这是 Quill 灵", hypothesis: "动"),
        RealtimeTranscriptPreview(confirmed: "你好，这是 Quill 灵动", hypothesis: "岛"),
        RealtimeTranscriptPreview(confirmed: "你好，这是 Quill 灵动岛的", hypothesis: "流畅"),
        RealtimeTranscriptPreview(confirmed: "你好，这是 Quill 灵动岛的流畅", hypothesis: "实时"),
        RealtimeTranscriptPreview(confirmed: "你好，这是 Quill 灵动岛的流畅实时", hypothesis: "演示"),
        RealtimeTranscriptPreview(confirmed: "你好，这是 Quill 灵动岛的流畅实时演示。", hypothesis: "")
    ]

    public let phrase: String
    public let stepIntervalMs: Int64
    public let refiningDurationMs: Int64

    public init(
        phrase: String = QuillConfig.defaultDemoPhrase,
        stepIntervalMs: Int64 = 105,
        refiningDurationMs: Int64 = 260
    ) {
        self.phrase = phrase
        self.stepIntervalMs = stepIntervalMs
        self.refiningDurationMs = refiningDurationMs
    }

    public func previewSteps() -> [RealtimeTranscriptPreview] {
        if phrase == QuillConfig.defaultDemoPhrase {
            return Self.defaultSteps
        }
        let pieces = StreamingTokenSegmenter.tokens(from: RealtimeTranscriptPreview(confirmed: phrase)).map(\.text)
        guard !pieces.isEmpty else { return [] }
        var steps: [RealtimeTranscriptPreview] = []
        var confirmed = ""
        for (idx, piece) in pieces.enumerated() {
            let nextHypothesis = idx + 1 < pieces.count ? pieces[idx + 1] : ""
            confirmed += piece
            steps.append(RealtimeTranscriptPreview(confirmed: confirmed, hypothesis: nextHypothesis))
        }
        return steps
    }

    public func finalizedText() -> String {
        phrase
    }
}
