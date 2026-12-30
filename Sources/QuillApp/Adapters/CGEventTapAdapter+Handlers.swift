import Carbon
import Foundation
import QuillCore

extension CGEventTapAdapter {
    func probeHardwareState(
        tracked: EventTapHeldState,
        primarySpec: ShortcutSpec,
        commandSpec: ShortcutSpec
    ) -> EventTapHardwareProbe {
        let flags = CGEventSource.flagsState(.hidSystemState).rawValue
        let primaryModDown = tracked.isPrimaryModifierPressed
            && isModifierPhysicallyDown(primarySpec, flags: flags)
        let primaryKeyDown = tracked.pressedPrimaryKeyCode.map {
            CGEventSource.keyState(.hidSystemState, key: CGKeyCode($0))
        } ?? false
        let commandModDown = tracked.isCommandModifierPressed
            && isModifierPhysicallyDown(commandSpec, flags: flags)
        let commandKeyDown = tracked.pressedCommandKeyCode.map {
            CGEventSource.keyState(.hidSystemState, key: CGKeyCode($0))
        } ?? false
        let confirmKeyDown = tracked.suppressedConfirmKeyCode.map {
            CGEventSource.keyState(.hidSystemState, key: CGKeyCode($0))
        } ?? false
        let copyKeyDown = tracked.suppressedCopyKeyCode.map {
            CGEventSource.keyState(.hidSystemState, key: CGKeyCode($0))
        } ?? false
        return EventTapHardwareProbe(
            isPrimaryModifierDown: primaryModDown,
            isPrimaryKeyDown: primaryKeyDown,
            isCommandModifierDown: commandModDown,
            isCommandKeyDown: commandKeyDown,
            isSuppressedConfirmKeyDown: confirmKeyDown,
            isSuppressedCopyKeyDown: copyKeyDown
        )
    }

    func isModifierPhysicallyDown(_ spec: ShortcutSpec, flags: UInt64) -> Bool {
        let keyDown = CGEventSource.keyState(.hidSystemState, key: CGKeyCode(spec.keyCode))
        let flagDown = (flags & ShortcutSpec.modifierFlag(for: spec.keyCode)) != 0
        return keyDown || flagDown
    }

    func processEvent(ctx: KeyEventContext, state: inout TapState) -> EventDecision {
        if ctx.type == .leftMouseDown {
            let emitted: ShortcutEvent? = state.held.isPrimaryModifierPressed ? .otherKeyOrMouse(nowMs: ctx.nowMs) : nil
            return EventDecision(swallow: false, event: emitted)
        }
        if ctx.type == .keyDown && ctx.keyCode == kVK_Escape && state.isEscapeActive {
            return EventDecision(swallow: true, event: .escapeDown(isAutoRepeat: ctx.isAutoRepeat))
        }
        if let copyDecision = handleCopyShortcutKey(ctx: ctx, state: &state) {
            return copyDecision
        }
        if let confirmDecision = handleConfirmStopKey(ctx: ctx, state: &state) {
            return confirmDecision
        }
        if ctx.type == .flagsChanged {
            return handleFlagsChanged(ctx: ctx, state: &state)
        }
        if ctx.type == .keyDown || ctx.type == .keyUp {
            return handleKeyEvent(ctx: ctx, state: &state)
        }
        return EventDecision()
    }

    private func handleCopyShortcutKey(ctx: KeyEventContext, state: inout TapState) -> EventDecision? {
        if ctx.type == .keyUp, let suppressed = state.held.suppressedCopyKeyCode, ctx.keyCode == suppressed {
            state.held.suppressedCopyKeyCode = nil
            return EventDecision(swallow: true)
        }
        guard ctx.type == .keyDown,
              state.isCopyShortcutActive,
              !state.held.isPrimaryModifierPressed,
              ctx.keyCode == kVK_ANSI_C,
              ctx.maskedFlags == ShortcutSpec.modifierCommand else {
            return nil
        }
        state.held.suppressedCopyKeyCode = ctx.keyCode
        let emitted: ShortcutEvent? = ctx.isAutoRepeat ? nil : .copyFeedbackShortcutDown(isAutoRepeat: false)
        return EventDecision(swallow: true, event: emitted)
    }

    private func handleConfirmStopKey(ctx: KeyEventContext, state: inout TapState) -> EventDecision? {
        if ctx.type == .keyUp, let suppressed = state.held.suppressedConfirmKeyCode, ctx.keyCode == suppressed {
            state.held.suppressedConfirmKeyCode = nil
            return EventDecision(swallow: true)
        }
        let isReturnKey = ctx.keyCode == kVK_Return || ctx.keyCode == kVK_ANSI_KeypadEnter
        guard ctx.type == .keyDown, state.isConfirmStopActive, isReturnKey else {
            return nil
        }
        let allowedHeldModifier = state.primarySpec.kind == .modifierOnly
            && ctx.maskedFlags == ShortcutSpec.modifierFlag(for: state.primarySpec.keyCode)
        guard ctx.maskedFlags == 0 || allowedHeldModifier else {
            return nil
        }
        state.held.suppressedConfirmKeyCode = ctx.keyCode
        return EventDecision(swallow: true, event: ctx.isAutoRepeat ? nil : .uiStopTap)
    }

    private func handleFlagsChanged(ctx: KeyEventContext, state: inout TapState) -> EventDecision {
        if state.commandSpec.kind == .modifierOnly && ctx.keyCode == state.commandSpec.keyCode {
            let cmdActive = (ctx.maskedFlags & ShortcutSpec.modifierFlag(for: state.commandSpec.keyCode)) != 0
            if cmdActive && !state.held.isCommandModifierPressed {
                state.held.isCommandModifierPressed = true
                return EventDecision(event: .commandShortcutDown(hasReadableSelection: false, nowMs: ctx.nowMs))
            }
            if !cmdActive && state.held.isCommandModifierPressed {
                state.held.isCommandModifierPressed = false
                return EventDecision(event: .commandShortcutUp(nowMs: ctx.nowMs))
            }
            return EventDecision()
        }
        guard state.primarySpec.kind == .modifierOnly, ctx.keyCode == state.primarySpec.keyCode else {
            let emitted: ShortcutEvent? = state.held.isPrimaryModifierPressed ? .otherKeyOrMouse(nowMs: ctx.nowMs) : nil
            return EventDecision(event: emitted)
        }
        let pressed = (ctx.maskedFlags & ShortcutSpec.modifierFlag(for: state.primarySpec.keyCode)) != 0
        if pressed && !state.held.isPrimaryModifierPressed {
            state.held.isPrimaryModifierPressed = true
            return EventDecision(event: .modifierPrimaryDown(nowMs: ctx.nowMs))
        }
        if !pressed && state.held.isPrimaryModifierPressed {
            state.held.isPrimaryModifierPressed = false
            return EventDecision(event: .primaryUp(nowMs: ctx.nowMs, doubleTapEnabled: true))
        }
        return EventDecision()
    }

    private func handleKeyEvent(ctx: KeyEventContext, state: inout TapState) -> EventDecision {
        if let commandDecision = handleCommandKeyEvent(ctx: ctx, state: &state) {
            return commandDecision
        }
        if ctx.type == .keyUp, let tracked = state.held.pressedPrimaryKeyCode, ctx.keyCode == tracked {
            state.held.pressedPrimaryKeyCode = nil
            return EventDecision(swallow: true, event: .primaryUp(nowMs: ctx.nowMs, doubleTapEnabled: true))
        }
        if let remoteCode = state.remoteTriggerKeyCode, ctx.keyCode == remoteCode {
            return handleRemoteTriggerKey(ctx: ctx, state: &state)
        }
        if matchesKeyCombo(spec: state.primarySpec, keyCode: ctx.keyCode, maskedFlags: ctx.maskedFlags) {
            return handlePrimaryComboKey(ctx: ctx, state: &state)
        }
        if ctx.type == .keyDown && state.held.isPrimaryModifierPressed {
            return EventDecision(event: .otherKeyOrMouse(nowMs: ctx.nowMs))
        }
        return EventDecision()
    }

    private func handleCommandKeyEvent(ctx: KeyEventContext, state: inout TapState) -> EventDecision? {
        if ctx.type == .keyUp, let trackedCmd = state.held.pressedCommandKeyCode, ctx.keyCode == trackedCmd {
            state.held.pressedCommandKeyCode = nil
            return EventDecision(swallow: true, event: .commandShortcutUp(nowMs: ctx.nowMs))
        }
        guard ctx.type == .keyDown,
              matchesKeyCombo(spec: state.commandSpec, keyCode: ctx.keyCode, maskedFlags: ctx.maskedFlags) else {
            return nil
        }
        guard !ctx.isAutoRepeat else { return EventDecision(swallow: true) }
        state.held.pressedCommandKeyCode = ctx.keyCode
        return EventDecision(swallow: true, event: .commandShortcutDown(hasReadableSelection: false, nowMs: ctx.nowMs))
    }

    private func handlePrimaryComboKey(ctx: KeyEventContext, state: inout TapState) -> EventDecision {
        if ctx.type == .keyDown {
            guard !ctx.isAutoRepeat else { return EventDecision(swallow: true) }
            state.held.pressedPrimaryKeyCode = ctx.keyCode
            return EventDecision(swallow: true, event: .nonModifierPrimaryDown(nowMs: ctx.nowMs))
        }
        state.held.pressedPrimaryKeyCode = nil
        return EventDecision(swallow: true, event: .primaryUp(nowMs: ctx.nowMs, doubleTapEnabled: true))
    }

    private func handleRemoteTriggerKey(ctx: KeyEventContext, state: inout TapState) -> EventDecision {
        if ctx.type == .keyDown {
            if !ctx.isAutoRepeat {
                state.held.pressedPrimaryKeyCode = ctx.keyCode
                return EventDecision(swallow: true, event: .nonModifierPrimaryDown(nowMs: ctx.nowMs))
            }
            return EventDecision(swallow: true)
        }
        state.held.pressedPrimaryKeyCode = nil
        return EventDecision(swallow: true, event: .primaryUp(nowMs: ctx.nowMs, doubleTapEnabled: true))
    }

    private func matchesKeyCombo(spec: ShortcutSpec, keyCode: Int, maskedFlags: UInt64) -> Bool {
        guard spec.kind == .keyCombo else { return false }
        let codeMatches = keyCode == spec.keyCode || (spec.keyCode == kVK_F5 && keyCode == 176)
        return codeMatches && maskedFlags == spec.modifiers
    }
}
