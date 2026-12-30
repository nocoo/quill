import Foundation

public struct EventTapHeldState: Sendable, Equatable {
    public var isPrimaryModifierPressed: Bool
    public var pressedPrimaryKeyCode: Int?
    public var isCommandModifierPressed: Bool
    public var pressedCommandKeyCode: Int?
    public var suppressedConfirmKeyCode: Int?
    public var suppressedCopyKeyCode: Int?

    public init(
        isPrimaryModifierPressed: Bool = false,
        pressedPrimaryKeyCode: Int? = nil,
        isCommandModifierPressed: Bool = false,
        pressedCommandKeyCode: Int? = nil,
        suppressedConfirmKeyCode: Int? = nil,
        suppressedCopyKeyCode: Int? = nil
    ) {
        self.isPrimaryModifierPressed = isPrimaryModifierPressed
        self.pressedPrimaryKeyCode = pressedPrimaryKeyCode
        self.isCommandModifierPressed = isCommandModifierPressed
        self.pressedCommandKeyCode = pressedCommandKeyCode
        self.suppressedConfirmKeyCode = suppressedConfirmKeyCode
        self.suppressedCopyKeyCode = suppressedCopyKeyCode
    }

    public var hasTrackedKeys: Bool {
        isPrimaryModifierPressed
            || pressedPrimaryKeyCode != nil
            || isCommandModifierPressed
            || pressedCommandKeyCode != nil
            || suppressedConfirmKeyCode != nil
            || suppressedCopyKeyCode != nil
    }
}

public struct EventTapHardwareProbe: Sendable, Equatable {
    public var isPrimaryModifierDown: Bool
    public var isPrimaryKeyDown: Bool
    public var isCommandModifierDown: Bool
    public var isCommandKeyDown: Bool
    public var isSuppressedConfirmKeyDown: Bool
    public var isSuppressedCopyKeyDown: Bool

    public init(
        isPrimaryModifierDown: Bool = false,
        isPrimaryKeyDown: Bool = false,
        isCommandModifierDown: Bool = false,
        isCommandKeyDown: Bool = false,
        isSuppressedConfirmKeyDown: Bool = false,
        isSuppressedCopyKeyDown: Bool = false
    ) {
        self.isPrimaryModifierDown = isPrimaryModifierDown
        self.isPrimaryKeyDown = isPrimaryKeyDown
        self.isCommandModifierDown = isCommandModifierDown
        self.isCommandKeyDown = isCommandKeyDown
        self.isSuppressedConfirmKeyDown = isSuppressedConfirmKeyDown
        self.isSuppressedCopyKeyDown = isSuppressedCopyKeyDown
    }
}

public struct EventTapTimeoutRecoveryResult: Sendable, Equatable {
    public let state: EventTapHeldState
    public let events: [ShortcutEvent]

    public init(state: EventTapHeldState, events: [ShortcutEvent]) {
        self.state = state
        self.events = events
    }
}

public enum EventTapTimeoutRecovery {
    // Never synthesize Escape/cancel when macOS disables and re-enables a CGEventTap:
    // preserve keys that are still physically down and emit key-up only for keys released
    // during the outage so toggle sessions stay alive and hold sessions finish cleanly.
    public static func reconcile(
        tracked: EventTapHeldState,
        hardware: EventTapHardwareProbe,
        nowMs: Int64
    ) -> EventTapTimeoutRecoveryResult {
        var next = tracked
        var events: [ShortcutEvent] = []

        if reconcilePrimary(tracked: tracked, hardware: hardware, next: &next) {
            events.append(.primaryUp(nowMs: nowMs, doubleTapEnabled: false))
        }
        if reconcileCommand(tracked: tracked, hardware: hardware, next: &next) {
            events.append(.commandShortcutUp(nowMs: nowMs))
        }
        if tracked.suppressedConfirmKeyCode != nil, !hardware.isSuppressedConfirmKeyDown {
            next.suppressedConfirmKeyCode = nil
        }
        if tracked.suppressedCopyKeyCode != nil, !hardware.isSuppressedCopyKeyDown {
            next.suppressedCopyKeyCode = nil
        }

        return EventTapTimeoutRecoveryResult(state: next, events: events)
    }

    private static func reconcilePrimary(
        tracked: EventTapHeldState,
        hardware: EventTapHardwareProbe,
        next: inout EventTapHeldState
    ) -> Bool {
        var released = false
        if tracked.isPrimaryModifierPressed, !hardware.isPrimaryModifierDown {
            next.isPrimaryModifierPressed = false
            released = true
        }
        if tracked.pressedPrimaryKeyCode != nil, !hardware.isPrimaryKeyDown {
            next.pressedPrimaryKeyCode = nil
            released = true
        }
        return released
    }

    private static func reconcileCommand(
        tracked: EventTapHeldState,
        hardware: EventTapHardwareProbe,
        next: inout EventTapHeldState
    ) -> Bool {
        var released = false
        if tracked.isCommandModifierPressed, !hardware.isCommandModifierDown {
            next.isCommandModifierPressed = false
            released = true
        }
        if tracked.pressedCommandKeyCode != nil, !hardware.isCommandKeyDown {
            next.pressedCommandKeyCode = nil
            released = true
        }
        return released
    }
}
