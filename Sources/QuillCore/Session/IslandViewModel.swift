import Foundation
import Observation

public enum FeedbackTone: Sendable, Equatable {
    case info
    case warning
    case error
}

public enum IslandBorderAlert: Sendable, Equatable {
    case none
    case warning
    case critical
}

public enum IslandPhase: Sendable, Equatable {
    case hidden
    case listeningCompact
    case listeningExpanded
    case refining
    case committed
    case feedback(message: String, tone: FeedbackTone)
}

@Observable
@MainActor
public final class IslandViewModel {
    public var phase: IslandPhase = .hidden
    public var isLatched = false
    public var isConnecting = false
    public var isLocalOnly = false
    public var isBatchFallback = false
    public var isCommandMode = false
    public var selectedTextCount: Int?
    public var noAudioWarning = false
    public var outputLanguageBadge: String?
    public var pendingCopyText: String?
    public var isPersistentFeedback = false
    public var hasCopiedPendingText = false
    public var elapsedSeconds = 0
    public var recordingTimeLimitSeconds: Int?
    public var spectrum: AudioSpectrumFrame = .silence
    public var preview = RealtimeTranscriptPreview()
    public var geometry: IslandVisualGeometry?
    public var transientNotice: String?
    public private(set) var mountGeneration: UInt64 = 0
    public private(set) var toastGeneration: UInt64 = 0
    private var noticeGeneration: UInt64 = 0

    public init() {}

    public var remainingRecordingSeconds: Int? {
        guard let limit = recordingTimeLimitSeconds else { return nil }
        return max(0, limit - elapsedSeconds)
    }

    public var isRecordingLimitWarning: Bool {
        guard phase == .listeningCompact || phase == .listeningExpanded,
              let remaining = remainingRecordingSeconds else {
            return false
        }
        return remaining <= RemoteRecordingLimit.warningThresholdSeconds
    }

    public var borderAlert: IslandBorderAlert {
        switch phase {
        case .hidden, .committed:
            return .none
        case .feedback(_, .error):
            return .critical
        case .feedback(_, .warning):
            return .warning
        case .feedback(_, .info), .refining:
            return transientNotice != nil ? .warning : .none
        case .listeningCompact, .listeningExpanded:
            if !spectrum.isAudioAlive {
                return .critical
            }
            if let remaining = remainingRecordingSeconds,
               remaining <= RemoteRecordingLimit.criticalThresholdSeconds {
                return .critical
            }
            if isRecordingLimitWarning || noAudioWarning || isBatchFallback || transientNotice != nil {
                return .warning
            }
            return .none
        }
    }

    @discardableResult
    public func showTransientNotice(_ message: String) -> UInt64 {
        noticeGeneration &+= 1
        transientNotice = message
        return noticeGeneration
    }

    public func clearTransientNoticeIfCurrent(_ generation: UInt64) {
        guard generation == noticeGeneration else { return }
        transientNotice = nil
    }

    @discardableResult
    public func beginPresentation(phase: IslandPhase, geometry: IslandVisualGeometry?) -> UInt64 {
        mountGeneration &+= 1
        self.geometry = geometry
        self.phase = phase
        self.isLatched = false
        self.isConnecting = false
        self.isLocalOnly = false
        self.isBatchFallback = false
        self.isCommandMode = false
        self.selectedTextCount = nil
        self.noAudioWarning = false
        self.outputLanguageBadge = nil
        self.pendingCopyText = nil
        self.isPersistentFeedback = false
        self.hasCopiedPendingText = false
        self.elapsedSeconds = 0
        self.recordingTimeLimitSeconds = nil
        self.preview = RealtimeTranscriptPreview()
        self.spectrum = .silence
        return mountGeneration
    }

    @discardableResult
    public func showFeedback(
        message: String,
        tone: FeedbackTone,
        geometry: IslandVisualGeometry?,
        copyableText: String? = nil,
        persistent: Bool = false
    ) -> UInt64 {
        mountGeneration &+= 1
        toastGeneration &+= 1
        self.geometry = geometry
        self.phase = .feedback(message: message, tone: tone)
        self.isLatched = false
        self.isConnecting = false
        self.isLocalOnly = false
        self.isBatchFallback = false
        self.isCommandMode = false
        self.selectedTextCount = nil
        self.noAudioWarning = false
        self.recordingTimeLimitSeconds = nil
        let normalizedCopy = copyableText.flatMap { $0.isEmpty ? nil : $0 }
        self.pendingCopyText = normalizedCopy
        self.isPersistentFeedback = persistent && normalizedCopy != nil
        self.hasCopiedPendingText = false
        return toastGeneration
    }

    @discardableResult
    public func markPendingTextCopied() -> Bool {
        guard case .feedback = phase,
              let text = pendingCopyText,
              !text.isEmpty,
              !hasCopiedPendingText else {
            return false
        }
        hasCopiedPendingText = true
        return true
    }

    public func dismissFeedback() {
        guard case .feedback = phase else { return }
        toastGeneration &+= 1
        mountGeneration &+= 1
        phase = .hidden
        pendingCopyText = nil
        isPersistentFeedback = false
        hasCopiedPendingText = false
    }

    public func beginCollapse() -> UInt64 {
        phase = .committed
        isConnecting = false
        return mountGeneration
    }

    public func finalizeTeardownIfCurrent(generation: UInt64) -> Bool {
        guard generation == mountGeneration, phase == .committed || phase == .hidden else {
            return false
        }
        phase = .hidden
        isLatched = false
        isConnecting = false
        isLocalOnly = false
        isBatchFallback = false
        isCommandMode = false
        selectedTextCount = nil
        noAudioWarning = false
        outputLanguageBadge = nil
        pendingCopyText = nil
        isPersistentFeedback = false
        hasCopiedPendingText = false
        recordingTimeLimitSeconds = nil
        spectrum = .silence
        preview = RealtimeTranscriptPreview()
        return true
    }

    public func finalizeToastIfCurrent(toastGeneration: UInt64) -> Bool {
        guard toastGeneration == self.toastGeneration, case .feedback = phase else {
            return false
        }
        phase = .hidden
        pendingCopyText = nil
        isPersistentFeedback = false
        hasCopiedPendingText = false
        return true
    }
}
