import Foundation
import QuillCore

struct AudioCaptureFinishSummary: Sendable, Equatable {
    static let empty = Self(passesSpeechGate: false, pcmByteCount: 0, queuedEvents: [], tailChunk: nil, wavData: nil)
    let passesSpeechGate: Bool
    let pcmByteCount: Int
    let queuedEvents: [AVAudioCaptureAdapter.OutboxItem]
    let tailChunk: Data?
    let wavData: Data?
}

enum AudioCaptureStartError: Error, Sendable, LocalizedError {
    case microphoneDenied
    case invalidInputFormat
    case engineStartFailed(String)

    var errorDescription: String? {
        switch self {
        case .microphoneDenied:
            return "未授予麦克风权限 · 请在偏好设置中开启"
        case .invalidInputFormat:
            return "未检测到可用麦克风输入格式"
        case .engineStartFailed(let detail):
            return "麦克风启动失败 · \(detail)"
        }
    }
}

struct AudioCaptureStartInfo: Sendable, Equatable {
    let deviceUID: String?
    let hardwareStartUptime: TimeInterval?
    let recordingTimeLimitSeconds: Int?
}

struct AudioCaptureCallbacks: Sendable {
    let onStartResult: @Sendable (UInt64, Result<AudioCaptureStartInfo, Error>) -> Void
    let onSpectrum: @Sendable (UInt64, AudioSpectrumFrame) -> Void
    let onPCMChunk: @Sendable (UInt64, Data) -> Void
    let onCommitSegment: @Sendable (UInt64) -> Void
    let onNoAudioWarning: @Sendable (UInt64, Bool) -> Void
    let onMaxDurationReached: @Sendable (UInt64) -> Void
}
