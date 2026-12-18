import Foundation

public struct DemoMockEngine: Sendable {
    public static let defaultSteps: [RealtimeTranscriptPreview] = [
        RealtimeTranscriptPreview(confirmed: "", hypothesis: "你好"),
        RealtimeTranscriptPreview(confirmed: "你好，", hypothesis: "这是"),
        RealtimeTranscriptPreview(confirmed: "你好，这是 ", hypothesis: "Quill"),
        RealtimeTranscriptPreview(confirmed: "你好，这是 Quill ", hypothesis: "灵动岛演示"),
        RealtimeTranscriptPreview(confirmed: "你好，这是 Quill 灵动岛演示输出。", hypothesis: "")
    ]

    public let phrase: String
    public let stepIntervalMs: Int64
    public let refiningDurationMs: Int64

    public init(
        phrase: String = QuillConfig.defaultDemoPhrase,
        stepIntervalMs: Int64 = 120,
        refiningDurationMs: Int64 = 180
    ) {
        self.phrase = phrase
        self.stepIntervalMs = stepIntervalMs
        self.refiningDurationMs = refiningDurationMs
    }

    public func previewSteps() -> [RealtimeTranscriptPreview] {
        if phrase == QuillConfig.defaultDemoPhrase {
            return Self.defaultSteps
        }
        let chars = Array(phrase)
        guard !chars.isEmpty else { return [] }
        let stepCount = min(5, max(1, chars.count))
        return (1...stepCount).map { idx in
            let cut = Int((Double(chars.count) * Double(idx) / Double(stepCount)).rounded(.up))
            let confirmed = String(chars[0..<min(cut, chars.count)])
            return RealtimeTranscriptPreview(confirmed: confirmed, hypothesis: "")
        }
    }

    public func finalizedText() -> String {
        phrase
    }
}
