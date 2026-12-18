import Foundation

public struct RealtimeTranscriptPreview: Sendable, Equatable {
    public var confirmed: String
    public var hypothesis: String

    public init(confirmed: String = "", hypothesis: String = "") {
        self.confirmed = confirmed
        self.hypothesis = hypothesis
    }

    public var combined: String {
        confirmed + hypothesis
    }

    public var isEmpty: Bool {
        confirmed.isEmpty && hypothesis.isEmpty
    }
}

public enum SelectionSnapshot: Sendable, Equatable {
    case none
    case verifiedEditable(fullUnits: [UInt16], text: String, checkedRange: Range<Int>)
    case verifiedReadOnly(text: String)
    case unsupportedByAX
}

public struct AudioSpectrumFrame: Sendable, Equatable {
    public static let bandCount = 7
    public static let silence = AudioSpectrumFrame(
        bands: Array(repeating: 0, count: bandCount),
        level: 0,
        isAudioAlive: true
    )

    public let bands: [Float]
    public let level: Float
    public let isAudioAlive: Bool

    public init(bands: [Float], level: Float, isAudioAlive: Bool) {
        self.bands = bands
        self.level = level
        self.isAudioAlive = isAudioAlive
    }
}
