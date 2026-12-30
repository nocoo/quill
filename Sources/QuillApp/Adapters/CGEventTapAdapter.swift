import AppKit
import Carbon
import Foundation
import os
import QuillCore

final class EventTapRunner: @unchecked Sendable {
    private let port: CFMachPort
    private let readySemaphore = DispatchSemaphore(value: 0)
    private let stoppedSemaphore = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var runLoop: CFRunLoop?
    private var thread: Thread?
    private var hasStopped = false

    init(port: CFMachPort) {
        self.port = port
    }

    func start() {
        let worker = Thread {
            self.run()
        }
        worker.name = "ai.hexly.quill.eventtap"
        worker.qualityOfService = .userInteractive
        lock.withLock { thread = worker }
        worker.start()
        readySemaphore.wait()
    }

    func reenableTap() {
        CGEvent.tapEnable(tap: port, enable: true)
    }

    func stop() {
        let (targetRunLoop, targetThread): (CFRunLoop?, Thread?) = lock.withLock {
            guard !hasStopped else { return (nil, nil) }
            hasStopped = true
            return (runLoop, thread)
        }
        CGEvent.tapEnable(tap: port, enable: false)
        if let targetRunLoop {
            CFRunLoopPerformBlock(targetRunLoop, CFRunLoopMode.commonModes.rawValue) {
                CFRunLoopStop(CFRunLoopGetCurrent())
            }
            CFRunLoopWakeUp(targetRunLoop)
        }
        if let targetThread, Thread.current !== targetThread {
            stoppedSemaphore.wait()
        }
        lock.withLock { thread = nil }
    }

    private func run() {
        let currentRunLoop = CFRunLoopGetCurrent()
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        lock.withLock { runLoop = currentRunLoop }
        if let source {
            CFRunLoopAddSource(currentRunLoop, source, .commonModes)
        }
        CGEvent.tapEnable(tap: port, enable: true)
        readySemaphore.signal()

        CFRunLoopRun()

        CGEvent.tapEnable(tap: port, enable: false)
        if let source {
            CFRunLoopRemoveSource(currentRunLoop, source, .commonModes)
        }
        CFMachPortInvalidate(port)
        lock.withLock { runLoop = nil }
        stoppedSemaphore.signal()
    }
}

final class CGEventTapAdapter: @unchecked Sendable {
    struct TapState: @unchecked Sendable {
        var runner: EventTapRunner?
        var isActive = false
        var backendStatus: HotkeyBackendStatus = .unavailable
        var primarySpec: ShortcutSpec = .defaultPrimary
        var commandSpec: ShortcutSpec = .defaultCommand
        var remoteTriggerKeyCode: Int?
        var pendingBindings: (primary: ShortcutSpec, command: ShortcutSpec)?
        var held = EventTapHeldState()
        var isEscapeActive = false
        var isConfirmStopActive = false
        var isCopyShortcutActive = false
        var isRecordingShortcut = false
        var onEvent: (@Sendable (ShortcutEvent) -> Void)?
    }

    struct EventDecision {
        var swallow = false
        var event: ShortcutEvent?
    }

    struct KeyEventContext: Sendable {
        let type: CGEventType
        let keyCode: Int
        let maskedFlags: UInt64
        let isAutoRepeat: Bool
        let nowMs: Int64
    }

    struct TapDisabledSnapshot: Sendable {
        let runner: EventTapRunner
        let primarySpec: ShortcutSpec
        let commandSpec: ShortcutSpec
        let tracked: EventTapHeldState
        let onEvent: (@Sendable (ShortcutEvent) -> Void)?
    }

    private static let logger = Logger(subsystem: "ai.hexly.quill", category: "hotkey")
    private let stateLock = OSAllocatedUnfairLock(initialState: TapState())

    var backendStatus: HotkeyBackendStatus {
        stateLock.withLock { $0.backendStatus }
    }

    deinit {
        stop()
    }

    func start(
        primary: ShortcutSpec,
        command: ShortcutSpec,
        onEvent: @escaping @Sendable (ShortcutEvent) -> Void
    ) -> HotkeyBackendStatus {
        stop()
        guard let (port, status) = createTapPort() else {
            stateLock.withLock { state in
                state.primarySpec = primary
                state.commandSpec = command
                state.onEvent = onEvent
                state.backendStatus = .unavailable
            }
            return .unavailable
        }

        let runner = EventTapRunner(port: port)
        stateLock.withLock { state in
            state.runner = runner
            state.isActive = true
            state.primarySpec = primary
            state.commandSpec = command
            state.onEvent = onEvent
            state.backendStatus = status
        }
        runner.start()
        return status
    }

    func updateBindings(primary: ShortcutSpec, command: ShortcutSpec) {
        stateLock.withLock { state in
            applyBindings(primary: primary, command: command, state: &state)
        }
    }

    func updateRemoteTriggerKeyCode(_ keyCode: Int?) {
        stateLock.withLock { state in
            guard state.remoteTriggerKeyCode != keyCode else { return }
            if let current = state.remoteTriggerKeyCode, state.held.pressedPrimaryKeyCode == current {
                state.held.pressedPrimaryKeyCode = nil
            }
            state.remoteTriggerKeyCode = keyCode
        }
    }

    func setEscapeActive(_ active: Bool) {
        stateLock.withLock { state in
            state.isEscapeActive = active
            if !active, let pending = state.pendingBindings {
                state.pendingBindings = nil
                applyBindings(primary: pending.primary, command: pending.command, state: &state)
            }
        }
    }

    func setConfirmStopActive(_ active: Bool) {
        stateLock.withLock { state in
            state.isConfirmStopActive = active
        }
    }

    func setCopyShortcutActive(_ active: Bool) {
        stateLock.withLock { state in
            state.isCopyShortcutActive = active
        }
    }

    func setRecordingShortcut(_ active: Bool) {
        stateLock.withLock { state in
            guard active != state.isRecordingShortcut else { return }
            state.isRecordingShortcut = active
            state.held.isPrimaryModifierPressed = false
            state.held.isCommandModifierPressed = false
            state.held.pressedPrimaryKeyCode = nil
            state.held.pressedCommandKeyCode = nil
        }
    }

    func stop() {
        let runner: EventTapRunner? = stateLock.withLock { state in
            let existing = state.runner
            state.runner = nil
            state.isActive = false
            state.held = EventTapHeldState()
            state.isEscapeActive = false
            state.isConfirmStopActive = false
            state.isCopyShortcutActive = false
            state.isRecordingShortcut = false
            state.pendingBindings = nil
            state.backendStatus = .unavailable
            return existing
        }
        runner?.stop()
    }

    private func createTapPort() -> (CFMachPort, HotkeyBackendStatus)? {
        let mask = (1 << CGEventType.flagsChanged.rawValue)
            | (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.leftMouseDown.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let adapter = Unmanaged<CGEventTapAdapter>.fromOpaque(userInfo).takeUnretainedValue()
            return adapter.handleCGEvent(type: type, event: event)
        }
        if let hid = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: callback,
            userInfo: refcon
        ) {
            return (hid, .hidTap)
        }
        if let session = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: callback,
            userInfo: refcon
        ) {
            return (session, .sessionTapFallback)
        }
        return nil
    }

    private func applyBindings(primary: ShortcutSpec, command: ShortcutSpec, state: inout TapState) {
        if state.isEscapeActive {
            state.pendingBindings = (primary, command)
            return
        }
        guard primary != state.primarySpec || command != state.commandSpec else { return }
        state.primarySpec = primary
        state.commandSpec = command
        state.held.isPrimaryModifierPressed = false
        state.held.isCommandModifierPressed = false
        state.held.pressedPrimaryKeyCode = nil
        state.held.pressedCommandKeyCode = nil
    }

    private func handleCGEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            handleTapDisabled(type: type)
            return Unmanaged.passUnretained(event)
        }
        if event.getIntegerValueField(.eventSourceUserData) == AXPasteboardAdapter.quillEventMarker {
            return Unmanaged.passUnretained(event)
        }
        let nowMs = Int64(ProcessInfo.processInfo.systemUptime * 1_000.0)
        let ctx = KeyEventContext(
            type: type,
            keyCode: Int(event.getIntegerValueField(.keyboardEventKeycode)),
            maskedFlags: event.flags.rawValue & ShortcutSpec.relevantModifierMask,
            isAutoRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
            nowMs: nowMs
        )
        let (decision, callback): (EventDecision, (@Sendable (ShortcutEvent) -> Void)?) =
            stateLock.withLock { state in
                guard state.isActive, !state.isRecordingShortcut else {
                    return (EventDecision(), nil)
                }
                let result = processEvent(ctx: ctx, state: &state)
                return (result, state.onEvent)
            }
        if let emitted = decision.event {
            callback?(emitted)
        }
        return decision.swallow ? nil : Unmanaged.passUnretained(event)
    }

    private func handleTapDisabled(type: CGEventType) {
        let nowMs = Int64(ProcessInfo.processInfo.systemUptime * 1_000.0)
        let snapshot: TapDisabledSnapshot? = stateLock.withLock { state in
            guard state.isActive, let runner = state.runner else { return nil }
            return TapDisabledSnapshot(
                runner: runner,
                primarySpec: state.primarySpec,
                commandSpec: state.commandSpec,
                tracked: state.held,
                onEvent: state.onEvent
            )
        }
        guard let snapshot else { return }

        snapshot.runner.reenableTap()
        let reason = type == .tapDisabledByTimeout ? "timeout" : "userInput"
        Self.logger.warning("CGEventTap re-enabled after \(reason, privacy: .public)")

        guard snapshot.tracked.hasTrackedKeys else { return }
        let probe = probeHardwareState(
            tracked: snapshot.tracked,
            primarySpec: snapshot.primarySpec,
            commandSpec: snapshot.commandSpec
        )
        let recovery = EventTapTimeoutRecovery.reconcile(
            tracked: snapshot.tracked,
            hardware: probe,
            nowMs: nowMs
        )
        stateLock.withLock { state in
            guard state.isActive else { return }
            state.held = recovery.state
        }
        for recoveredEvent in recovery.events {
            snapshot.onEvent?(recoveredEvent)
        }
    }
}
