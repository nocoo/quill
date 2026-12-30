import Foundation

public enum RemoteVoiceMappingResolver {
    public static let wakeRetryDelaysSeconds: [Double] = [0.5, 2.0, 5.0]

    public static func resolve(
        enabled: Bool,
        target: RemoteVoiceKeyTarget,
        primaryShortcut: ShortcutSpec,
        profile: RemoteHardwareProfile = .xiaomiRC003
    ) -> ResolvedRemoteVoiceMapping? {
        guard enabled else { return nil }
        switch target {
        case .followPrimary:
            if primaryShortcut.kind == .modifierOnly,
               let modifierUsage = RemoteHIDUsage.modifierUsage(forKeyCode: primaryShortcut.keyCode) {
                return ResolvedRemoteVoiceMapping(
                    sourceUsage: profile.voiceKeySourceUsage,
                    destinationUsage: modifierUsage,
                    directTriggerKeyCode: nil,
                    displayLabel: primaryShortcut.displayName
                )
            }
            return ResolvedRemoteVoiceMapping(
                sourceUsage: profile.voiceKeySourceUsage,
                destinationUsage: RemoteHIDUsage.keyboardF19,
                directTriggerKeyCode: RemoteHIDUsage.directTriggerKeyCode,
                displayLabel: "Quill 直达（F19）"
            )
        case .fn:
            return ResolvedRemoteVoiceMapping(
                sourceUsage: profile.voiceKeySourceUsage,
                destinationUsage: RemoteHIDUsage.appleFn,
                directTriggerKeyCode: nil,
                displayLabel: "Fn"
            )
        case .rightOption:
            return ResolvedRemoteVoiceMapping(
                sourceUsage: profile.voiceKeySourceUsage,
                destinationUsage: RemoteHIDUsage.rightOption,
                directTriggerKeyCode: nil,
                displayLabel: "Right ⌥"
            )
        case .rightCommand:
            return ResolvedRemoteVoiceMapping(
                sourceUsage: profile.voiceKeySourceUsage,
                destinationUsage: RemoteHIDUsage.rightCommand,
                directTriggerKeyCode: nil,
                displayLabel: "Right ⌘"
            )
        case .directTrigger:
            return ResolvedRemoteVoiceMapping(
                sourceUsage: profile.voiceKeySourceUsage,
                destinationUsage: RemoteHIDUsage.keyboardF19,
                directTriggerKeyCode: RemoteHIDUsage.directTriggerKeyCode,
                displayLabel: "Quill 直达（F19）"
            )
        }
    }
}

public enum RemoteHIDReportDecoder {
    public static let expectedReportID: UInt32 = 1

    // Xiaomi RC003 sends report ID 1 with up to three 16-bit LE HID usages (6 bytes, or 7 bytes with leading report ID).
    public static func decodeUsages(reportID: UInt32, data: Data) -> Set<UInt16>? {
        guard reportID == expectedReportID else { return nil }
        var bytes = Array(data)
        if bytes.count == 7, bytes.first == UInt8(reportID) {
            bytes.removeFirst()
        }
        guard !bytes.isEmpty, bytes.count.isMultiple(of: 2) else { return nil }
        var usages = Set<UInt16>()
        for index in stride(from: 0, to: bytes.count, by: 2) {
            let value = UInt16(bytes[index]) | (UInt16(bytes[index + 1]) << 8)
            if value != 0 {
                usages.insert(value)
            }
        }
        return usages
    }
}

public struct RemoteButtonEdgeTracker: Sendable {
    public static let duplicateWindowMs: Int64 = 20

    private var activeButtons = Set<RemoteControlButton>()
    private var lastReportUsages: Set<UInt16>?
    private var lastReportTimestampMs: Int64?

    public init() {}

    public mutating func ingest(usages: Set<UInt16>, timestampMs: Int64) -> [RemoteButtonEvent] {
        if let prevUsages = lastReportUsages,
           let prevTs = lastReportTimestampMs,
           prevUsages == usages,
           abs(timestampMs - prevTs) <= Self.duplicateWindowMs {
            return []
        }
        lastReportUsages = usages
        lastReportTimestampMs = timestampMs

        let currentButtons = Set(usages.compactMap(RemoteControlButton.from(hidUsage:)))
        let pressed = currentButtons.subtracting(activeButtons).sorted { $0.hidUsage < $1.hidUsage }
        let released = activeButtons.subtracting(currentButtons).sorted { $0.hidUsage < $1.hidUsage }
        activeButtons = currentButtons

        var events: [RemoteButtonEvent] = []
        events.reserveCapacity(pressed.count + released.count)
        for button in pressed {
            events.append(RemoteButtonEvent(button: button, phase: .down, timestampMs: timestampMs))
        }
        for button in released {
            events.append(RemoteButtonEvent(button: button, phase: .up, timestampMs: timestampMs))
        }
        return events
    }

    public mutating func reset(at timestampMs: Int64) -> [RemoteButtonEvent] {
        let released = activeButtons.sorted { $0.hidUsage < $1.hidUsage }
        activeButtons.removeAll()
        lastReportUsages = nil
        lastReportTimestampMs = nil
        return released.map { RemoteButtonEvent(button: $0, phase: .up, timestampMs: timestampMs) }
    }
}

public enum RemoteDispatchedEffect: Sendable, Equatable {
    case none
    case fallbackDictationDown(timestampMs: Int64)
    case fallbackDictationUp(timestampMs: Int64)
    case launchApplication(bundleIdentifier: String)
}

public enum RemoteControlActionDispatcher {
    public static func dispatch(
        event: RemoteButtonEvent,
        bindings: [RemoteButtonBinding],
        voiceMappingApplied: Bool
    ) -> RemoteDispatchedEffect {
        let action = effectiveAction(for: event.button, bindings: bindings)
        switch action {
        case .none:
            return .none
        case .dictationTrigger:
            if event.button == .voice && voiceMappingApplied {
                return .none
            }
            return event.phase == .down
                ? .fallbackDictationDown(timestampMs: event.timestampMs)
                : .fallbackDictationUp(timestampMs: event.timestampMs)
        case .launchApplication(let bundleIdentifier):
            guard event.phase == .down else { return .none }
            let trimmed = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return .none }
            return .launchApplication(bundleIdentifier: trimmed)
        }
    }

    public static func effectiveAction(
        for button: RemoteControlButton,
        bindings: [RemoteButtonBinding]
    ) -> RemoteButtonAction {
        if let bound = bindings.first(where: { $0.button == button }) {
            return bound.action
        }
        return button == .voice ? .dictationTrigger : .none
    }
}

public enum RemoteConfirmStopPolicy {
    public static func shouldInterceptReturn(
        remoteEnabled: Bool,
        remoteConnected: Bool,
        shortcutState: ShortcutSessionState,
        hasCommitablePreview: Bool
    ) -> Bool {
        switch shortcutState {
        case .refining(let isCommand):
            return !isCommand && hasCommitablePreview
        case .holdListening, .latchedListening:
            return remoteEnabled && remoteConnected
        case .idle, .holdPendingChord, .awaitDoubleTap:
            return false
        }
    }
}

public enum FeedbackCopyShortcutPolicy {
    public static func shouldInterceptCommandC(
        shortcutState: ShortcutSessionState,
        isPersistentFeedback: Bool,
        hasCopyableText: Bool,
        hasCopied: Bool
    ) -> Bool {
        shortcutState == .idle && isPersistentFeedback && hasCopyableText && !hasCopied
    }
}
