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

public enum SpeechGateEvaluator {
    public static let minUsableSpeechMs = 180.0
    public static let fastUtterancePeakRMS: Float = 0.018

    public static func passes(
        hadContinuousSpeech: Bool,
        usableSpeechDurationMs: Double,
        peakRMS: Float
    ) -> Bool {
        guard usableSpeechDurationMs.isFinite,
              peakRMS.isFinite,
              usableSpeechDurationMs >= minUsableSpeechMs else {
            return false
        }
        return hadContinuousSpeech || peakRMS >= fastUtterancePeakRMS
    }
}
