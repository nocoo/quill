import Foundation

public struct NoAudioSpeechMonitor: Sendable, Equatable {
    public static let warningDelaySeconds = 4.5
    public static let startupGraceSeconds = 0.22
    public static let requiredContinuousSpeechSeconds = 0.10
    public static let speechRMSThreshold: Float = 0.006

    public private(set) var hadSpeech = false
    public private(set) var continuousSpeechSeconds = 0.0
    public private(set) var noAudioWarning = false

    public init() {}

    public mutating func reset() {
        self = Self()
    }

    @discardableResult
    public mutating func ingest(rms: Float, durationSeconds: Double, elapsedSeconds: Double) -> Bool {
        guard !hadSpeech,
              durationSeconds.isFinite, durationSeconds > 0,
              elapsedSeconds.isFinite else {
            return noAudioWarning
        }
        let afterGrace = elapsedSeconds - Self.startupGraceSeconds
        if afterGrace <= 0 || !rms.isFinite || rms < Self.speechRMSThreshold {
            continuousSpeechSeconds = 0
        } else {
            continuousSpeechSeconds += min(durationSeconds, 0.05, afterGrace)
            if continuousSpeechSeconds + 1e-9 >= Self.requiredContinuousSpeechSeconds {
                hadSpeech = true
                noAudioWarning = false
            }
        }
        return checkTimeout(elapsedSeconds: elapsedSeconds)
    }

    @discardableResult
    public mutating func checkTimeout(elapsedSeconds: Double) -> Bool {
        guard elapsedSeconds.isFinite else { return noAudioWarning }
        noAudioWarning = !hadSpeech && elapsedSeconds >= Self.warningDelaySeconds
        return noAudioWarning
    }
}

public struct SpeechEndMonitor: Sendable, Equatable {
    public static let requiredSpeechSeconds = 0.25
    public static let speechRMSThreshold: Float = 0.008

    public private(set) var hadSpeech = false
    public private(set) var activeSpeechSeconds = 0.0
    public private(set) var trailingSilenceSeconds = 0.0
    public private(set) var didTriggerStop = false

    public init() {}

    public mutating func reset() {
        self = Self()
    }

    @discardableResult
    public mutating func ingest(rms: Float, durationSeconds: Double, thresholdSeconds: Double) -> Bool {
        guard thresholdSeconds.isFinite, thresholdSeconds > 0,
              !didTriggerStop,
              durationSeconds.isFinite, durationSeconds > 0 else {
            return false
        }
        if rms.isFinite && rms >= Self.speechRMSThreshold {
            trailingSilenceSeconds = 0
            if !hadSpeech {
                activeSpeechSeconds += min(durationSeconds, 0.25)
                if activeSpeechSeconds + 1e-9 >= Self.requiredSpeechSeconds {
                    hadSpeech = true
                }
            }
            return false
        }
        guard hadSpeech else {
            activeSpeechSeconds = 0
            return false
        }
        trailingSilenceSeconds += min(durationSeconds, 0.25)
        if trailingSilenceSeconds + 1e-9 >= thresholdSeconds {
            didTriggerStop = true
            return true
        }
        return false
    }
}
