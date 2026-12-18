import AppKit
import Carbon
import Foundation
import QuillCore

final class CGEventTapAdapter: @unchecked Sendable {
    private var tapPort: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var primaryBinding: ShortcutBinding = .functionKey
    private var commandBinding: ShortcutBinding = .controlOptionSpace
    private var isModifierPressed = false
    private var isEscapeActive = false
    private var onEvent: (@Sendable (ShortcutEvent) -> Void)?

    private(set) var backendStatus: HotkeyBackendStatus = .unavailable

    func start(
        primary: ShortcutBinding,
        command: ShortcutBinding,
        onEvent: @escaping @Sendable (ShortcutEvent) -> Void
    ) -> HotkeyBackendStatus {
        stop()
        primaryBinding = primary
        commandBinding = command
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

    func updateBindings(primary: ShortcutBinding, command: ShortcutBinding) {
        primaryBinding = primary
        commandBinding = command
    }

    func setEscapeActive(_ active: Bool) {
        isEscapeActive = active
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
        isEscapeActive = false
        backendStatus = .unavailable
    }

    private func handleCGEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tapPort { CGEvent.tapEnable(tap: tapPort, enable: true) }
            isModifierPressed = false
            return Unmanaged.passUnretained(event)
        }
        if event.getIntegerValueField(.eventSourceUserData) == AXPasteboardAdapter.quillEventMarker {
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
        if type == .flagsChanged {
            return handleFlagsChanged(keyCode: keyCode, flags: event.flags, nowMs: nowMs, event: event)
        }
        if type == .keyDown || type == .keyUp {
            return handleKeyEvent(type: type, keyCode: keyCode, flags: event.flags, nowMs: nowMs, event: event)
        }
        return Unmanaged.passUnretained(event)
    }

    private func handleFlagsChanged(
        keyCode: Int,
        flags: CGEventFlags,
        nowMs: Int64,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        guard let target = targetModifierKeyCode(for: primaryBinding), keyCode == target else {
            if isModifierPressed {
                onEvent?(.otherKeyOrMouse(nowMs: nowMs))
            }
            return Unmanaged.passUnretained(event)
        }
        let pressed = isModifierFlagActive(for: primaryBinding, flags: flags)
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
        if type == .keyDown && isCommandCombo(keyCode: keyCode, flags: flags) {
            onEvent?(.commandShortcutDown(hasReadableSelection: false, nowMs: nowMs))
            return nil
        }
        if isPrimaryKeyCombo(keyCode: keyCode, flags: flags) {
            if type == .keyDown {
                onEvent?(.nonModifierPrimaryDown(nowMs: nowMs))
            } else {
                onEvent?(.primaryUp(nowMs: nowMs, doubleTapEnabled: true))
            }
            return nil
        }
        if type == .keyDown && isModifierPressed {
            onEvent?(.otherKeyOrMouse(nowMs: nowMs))
        }
        return Unmanaged.passUnretained(event)
    }

    private func targetModifierKeyCode(for binding: ShortcutBinding) -> Int? {
        switch binding {
        case .functionKey: return kVK_Function
        case .rightOption: return kVK_RightOption
        case .rightCommand: return kVK_RightCommand
        default: return nil
        }
    }

    private func isModifierFlagActive(for binding: ShortcutBinding, flags: CGEventFlags) -> Bool {
        switch binding {
        case .functionKey: return flags.contains(.maskSecondaryFn)
        case .rightOption: return flags.contains(.maskAlternate)
        case .rightCommand: return flags.contains(.maskCommand)
        default: return false
        }
    }

    private func isPrimaryKeyCombo(keyCode: Int, flags: CGEventFlags) -> Bool {
        switch primaryBinding {
        case .f5Key:
            let noMods = flags.isDisjoint(with: [.maskCommand, .maskAlternate, .maskControl, .maskShift])
            return noMods && (keyCode == kVK_F5 || keyCode == 176)
        case .optionSpace:
            return keyCode == kVK_Space && flags.contains(.maskAlternate) && !flags.contains(.maskControl)
        default:
            return false
        }
    }

    private func isCommandCombo(keyCode: Int, flags: CGEventFlags) -> Bool {
        guard commandBinding == .controlOptionSpace else { return false }
        return keyCode == kVK_Space && flags.contains(.maskControl) && flags.contains(.maskAlternate)
    }
}
