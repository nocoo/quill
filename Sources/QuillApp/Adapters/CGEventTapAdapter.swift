import AppKit
import Carbon
import Foundation
import QuillCore

final class CGEventTapAdapter: @unchecked Sendable {
    private var tapPort: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var primarySpec: ShortcutSpec = .defaultPrimary
    private var commandSpec: ShortcutSpec = .defaultCommand
    private var remoteTriggerKeyCode: Int?
    private var pendingBindings: (primary: ShortcutSpec, command: ShortcutSpec)?
    private var isModifierPressed = false
    private var isCommandModifierPressed = false
    private var pressedPrimaryKeyCode: Int?
    private var pressedCommandKeyCode: Int?
    private var isEscapeActive = false
    private var isConfirmStopActive = false
    private var suppressedConfirmKeyCode: Int?
    private var isRecordingShortcut = false
    private var onEvent: (@Sendable (ShortcutEvent) -> Void)?

    private(set) var backendStatus: HotkeyBackendStatus = .unavailable

    func start(
        primary: ShortcutSpec,
        command: ShortcutSpec,
        onEvent: @escaping @Sendable (ShortcutEvent) -> Void
    ) -> HotkeyBackendStatus {
        stop()
        primarySpec = primary
        commandSpec = command
        self.onEvent = onEvent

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
            tapPort = hid
            backendStatus = .hidTap
        } else if let session = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: callback,
            userInfo: refcon
        ) {
            tapPort = session
            backendStatus = .sessionTapFallback
        } else {
            backendStatus = .unavailable
            return .unavailable
        }

        if let tapPort {
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tapPort, 0)
            runLoopSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            CGEvent.tapEnable(tap: tapPort, enable: true)
        }
        return backendStatus
    }

    func updateBindings(primary: ShortcutSpec, command: ShortcutSpec) {
        if isEscapeActive {
            pendingBindings = (primary, command)
            return
        }
        guard primary != primarySpec || command != commandSpec else { return }
        primarySpec = primary
        commandSpec = command
        isModifierPressed = false
        isCommandModifierPressed = false
        pressedPrimaryKeyCode = nil
        pressedCommandKeyCode = nil
    }

    func updateRemoteTriggerKeyCode(_ keyCode: Int?) {
        guard remoteTriggerKeyCode != keyCode else { return }
        if let current = remoteTriggerKeyCode, pressedPrimaryKeyCode == current {
            pressedPrimaryKeyCode = nil
        }
        remoteTriggerKeyCode = keyCode
    }

    func setEscapeActive(_ active: Bool) {
        isEscapeActive = active
        if !active, let pendingBindings {
            self.pendingBindings = nil
            updateBindings(primary: pendingBindings.primary, command: pendingBindings.command)
        }
    }

    func setConfirmStopActive(_ active: Bool) {
        isConfirmStopActive = active
    }

    func setRecordingShortcut(_ active: Bool) {
        guard active != isRecordingShortcut else { return }
        isRecordingShortcut = active
        isModifierPressed = false
        isCommandModifierPressed = false
        pressedPrimaryKeyCode = nil
        pressedCommandKeyCode = nil
    }

    func stop() {
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
            self.runLoopSource = nil
        }
        if let tapPort {
            CGEvent.tapEnable(tap: tapPort, enable: false)
            CFMachPortInvalidate(tapPort)
            self.tapPort = nil
        }
        isModifierPressed = false
        isCommandModifierPressed = false
        pressedPrimaryKeyCode = nil
        pressedCommandKeyCode = nil
        isEscapeActive = false
        isConfirmStopActive = false
        suppressedConfirmKeyCode = nil
        isRecordingShortcut = false
        pendingBindings = nil
        backendStatus = .unavailable
    }

    private func handleCGEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            let hadActivePress = isModifierPressed || pressedPrimaryKeyCode != nil
            if let tapPort { CGEvent.tapEnable(tap: tapPort, enable: true) }
            isModifierPressed = false
            pressedPrimaryKeyCode = nil
            if hadActivePress && isEscapeActive {
                onEvent?(.escapeDown(isAutoRepeat: false))
            }
            return Unmanaged.passUnretained(event)
        }
        if isRecordingShortcut ||
            event.getIntegerValueField(.eventSourceUserData) == AXPasteboardAdapter.quillEventMarker {
            return Unmanaged.passUnretained(event)
        }
        let nowMs = Int64(ProcessInfo.processInfo.systemUptime * 1_000.0)
        if type == .leftMouseDown {
            if isModifierPressed {
                onEvent?(.otherKeyOrMouse(nowMs: nowMs))
            }
            return Unmanaged.passUnretained(event)
        }
        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
        if type == .keyDown && keyCode == kVK_Escape && isEscapeActive {
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            onEvent?(.escapeDown(isAutoRepeat: isRepeat))
            return nil
        }
        if handleConfirmStopKey(type: type, keyCode: keyCode, event: event) {
            return nil
        }
        if type == .flagsChanged {
            return handleFlagsChanged(keyCode: keyCode, flags: event.flags, nowMs: nowMs, event: event)
        }
        if type == .keyDown || type == .keyUp {
            return handleKeyEvent(type: type, keyCode: keyCode, flags: event.flags, nowMs: nowMs, event: event)
        }
        return Unmanaged.passUnretained(event)
    }

    private func handleConfirmStopKey(type: CGEventType, keyCode: Int, event: CGEvent) -> Bool {
        if type == .keyUp, let suppressed = suppressedConfirmKeyCode, keyCode == suppressed {
            suppressedConfirmKeyCode = nil
            return true
        }
        guard type == .keyDown, isConfirmStopActive, keyCode == kVK_Return else {
            return false
        }
        let masked = event.flags.rawValue & ShortcutSpec.relevantModifierMask
        let allowedHeldModifier = primarySpec.kind == .modifierOnly
            && masked == ShortcutSpec.modifierFlag(for: primarySpec.keyCode)
        guard masked == 0 || allowedHeldModifier else {
            return false
        }
        suppressedConfirmKeyCode = keyCode
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        if !isRepeat {
            onEvent?(.uiStopTap)
        }
        return true
    }

    private func handleFlagsChanged(
        keyCode: Int,
        flags: CGEventFlags,
        nowMs: Int64,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        let masked = flags.rawValue & ShortcutSpec.relevantModifierMask
        if commandSpec.kind == .modifierOnly && keyCode == commandSpec.keyCode {
            let cmdActive = (masked & ShortcutSpec.modifierFlag(for: commandSpec.keyCode)) != 0
            if cmdActive && !isCommandModifierPressed {
                isCommandModifierPressed = true
                onEvent?(.commandShortcutDown(hasReadableSelection: false, nowMs: nowMs))
            } else if !cmdActive && isCommandModifierPressed {
                isCommandModifierPressed = false
                onEvent?(.commandShortcutUp(nowMs: nowMs))
            }
            return Unmanaged.passUnretained(event)
        }
        guard primarySpec.kind == .modifierOnly, keyCode == primarySpec.keyCode else {
            if isModifierPressed {
                onEvent?(.otherKeyOrMouse(nowMs: nowMs))
            }
            return Unmanaged.passUnretained(event)
        }
        let flag = ShortcutSpec.modifierFlag(for: primarySpec.keyCode)
        let pressed = (masked & flag) != 0
        if pressed && !isModifierPressed {
            isModifierPressed = true
            onEvent?(.modifierPrimaryDown(nowMs: nowMs))
        } else if !pressed && isModifierPressed {
            isModifierPressed = false
            onEvent?(.primaryUp(nowMs: nowMs, doubleTapEnabled: true))
        }
        return Unmanaged.passUnretained(event)
    }

    private func handleKeyEvent(
        type: CGEventType,
        keyCode: Int,
        flags: CGEventFlags,
        nowMs: Int64,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        let masked = flags.rawValue & ShortcutSpec.relevantModifierMask
        if type == .keyUp, let trackedCmd = pressedCommandKeyCode, keyCode == trackedCmd {
            pressedCommandKeyCode = nil
            onEvent?(.commandShortcutUp(nowMs: nowMs))
            return nil
        }
        if type == .keyDown && matchesKeyCombo(spec: commandSpec, keyCode: keyCode, maskedFlags: masked) {
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            if !isRepeat {
                pressedCommandKeyCode = keyCode
                onEvent?(.commandShortcutDown(hasReadableSelection: false, nowMs: nowMs))
            }
            return nil
        }
        if type == .keyUp, let tracked = pressedPrimaryKeyCode, keyCode == tracked {
            pressedPrimaryKeyCode = nil
            onEvent?(.primaryUp(nowMs: nowMs, doubleTapEnabled: true))
            return nil
        }
        if let remoteCode = remoteTriggerKeyCode, keyCode == remoteCode {
            return handleRemoteTriggerKey(type: type, keyCode: keyCode, nowMs: nowMs, event: event)
        }
        if type == .keyDown && matchesKeyCombo(spec: primarySpec, keyCode: keyCode, maskedFlags: masked) {
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            if !isRepeat {
                pressedPrimaryKeyCode = keyCode
                onEvent?(.nonModifierPrimaryDown(nowMs: nowMs))
            }
            return nil
        }
        if matchesKeyCombo(spec: primarySpec, keyCode: keyCode, maskedFlags: masked) {
            pressedPrimaryKeyCode = nil
            onEvent?(.primaryUp(nowMs: nowMs, doubleTapEnabled: true))
            return nil
        }
        if type == .keyDown && isModifierPressed {
            onEvent?(.otherKeyOrMouse(nowMs: nowMs))
        }
        return Unmanaged.passUnretained(event)
    }

    private func handleRemoteTriggerKey(
        type: CGEventType,
        keyCode: Int,
        nowMs: Int64,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        if type == .keyDown {
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            if !isRepeat {
                pressedPrimaryKeyCode = keyCode
                onEvent?(.nonModifierPrimaryDown(nowMs: nowMs))
            }
            return nil
        }
        pressedPrimaryKeyCode = nil
        onEvent?(.primaryUp(nowMs: nowMs, doubleTapEnabled: true))
        return nil
    }

    private func matchesKeyCombo(spec: ShortcutSpec, keyCode: Int, maskedFlags: UInt64) -> Bool {
        guard spec.kind == .keyCombo else { return false }
        let codeMatches = keyCode == spec.keyCode || (spec.keyCode == kVK_F5 && keyCode == 176)
        return codeMatches && maskedFlags == spec.modifiers
    }
}
