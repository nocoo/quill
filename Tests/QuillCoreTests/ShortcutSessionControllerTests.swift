import QuillCore
import Testing

@Suite("ShortcutSessionController")
struct ShortcutSessionControllerTests {
    @Test("menu clicks start hands-free and stop without a physical key release", arguments: ActivationMode.allCases)
    func menuControls(mode: ActivationMode) {
        var ctrl = ShortcutSessionController()
        #expect(ctrl.handle(.uiStartTap, activationMode: mode) == .latchToHandsFree(generation: 1))
        #expect(ctrl.handle(.uiStartTap, activationMode: mode) == .none)
        #expect(ctrl.handle(.uiStopTap, activationMode: mode) == .finishAndTranscribe(isCommand: false, generation: 1))
        #expect(ctrl.handle(.uiStopTap, activationMode: mode) == .commitStreamingNow(generation: 1))
        #expect(ctrl.state == .idle)

        _ = ctrl.handle(.nonModifierPrimaryDown(nowMs: 400), activationMode: mode)
        #expect(ctrl.handle(.uiStopTap, activationMode: mode) == .finishAndTranscribe(isCommand: false, generation: 2))
        #expect(ctrl.handle(.primaryUp(nowMs: 460, doubleTapEnabled: true)) == .none)
        #expect(ctrl.state == .refining(isCommand: false))
    }

    @Test("modifier primary uses 120ms zero-network grace window and blocks late command upgrade")
    func chordGraceWindowAndNoLateUpgrade() {
        var ctrl = ShortcutSessionController()
        #expect(ctrl.handle(.modifierPrimaryDown(nowMs: 0)) == .startLocalBufferOnly(graceWindowMs: 120))
        #expect(ctrl.state == .holdPendingChord)
        #expect(ctrl.sessionGeneration == 0)

        let reject = ctrl.handle(.commandChordCompleted(hasReadableSelection: false, nowMs: 60))
        #expect(reject == .rejectCommandBeforeNetwork)
        #expect(ctrl.state == .idle)
        #expect(ctrl.sessionGeneration == 0)

        _ = ctrl.handle(.modifierPrimaryDown(nowMs: 200))
        #expect(ctrl.handle(.commandChordCompleted(hasReadableSelection: true, nowMs: 250)) ==
            .startNetworkSession(isCommand: true, generation: 1))
        #expect(ctrl.handle(.primaryUp(nowMs: 500, doubleTapEnabled: true)) ==
            .finishAndTranscribe(isCommand: true, generation: 1))
        #expect(ctrl.handle(.sessionFinished) == .none)

        _ = ctrl.handle(.modifierPrimaryDown(nowMs: 1_000))
        #expect(ctrl.handle(.chordGraceTimeout(nowMs: 1_120)) ==
            .promoteToLockedDictationAndConnect(generation: 2))
        #expect(ctrl.handle(.commandChordCompleted(hasReadableSelection: true, nowMs: 1_200)) ==
            .ignoreLateCommandUpgrade)
        #expect(ctrl.handle(.escapeDown(isAutoRepeat: true)) == .none)
        #expect(ctrl.handle(.escapeDown(isAutoRepeat: false)) == .cancelImmediately(generation: 3))
        #expect(ctrl.state == .idle)
    }

    @Test("combo abort, double-tap latch, short accidental tap, and command precheck")
    func fullTruthTable() {
        var ctrl = ShortcutSessionController()
        #expect(ctrl.handle(.commandShortcutDown(hasReadableSelection: false, nowMs: 0)) ==
            .rejectCommandBeforeNetwork)
        #expect(ctrl.handle(.modifierPrimaryDown(nowMs: 100)) == .startLocalBufferOnly(graceWindowMs: 120))
        #expect(ctrl.handle(.otherKeyOrMouse(nowMs: 130)) == .abortAsComboKey)
        #expect(ctrl.state == .idle)

        #expect(ctrl.handle(.nonModifierPrimaryDown(nowMs: 200)) ==
            .startNetworkSession(isCommand: false, generation: 1))
        #expect(ctrl.handle(.primaryUp(nowMs: 300, doubleTapEnabled: true)) == .armDoubleTapTimer(windowMs: 280))
        #expect(ctrl.handle(.doubleTapTimeout(usableSpeechMs: 80)) == .discardAccidentalTap)
        #expect(ctrl.state == .idle)

        _ = ctrl.handle(.modifierPrimaryDown(nowMs: 500))
        #expect(ctrl.handle(.primaryUp(nowMs: 580, doubleTapEnabled: true)) == .armDoubleTapTimer(windowMs: 280))
        #expect(ctrl.handle(.modifierPrimaryDown(nowMs: 700)) == .latchToHandsFree(generation: 2))
        #expect(ctrl.handle(.uiStopTap) == .finishAndTranscribe(isCommand: false, generation: 2))
        _ = ctrl.handle(.sessionFinished)

        _ = ctrl.handle(.modifierPrimaryDown(nowMs: 1_000))
        #expect(ctrl.handle(.primaryUp(nowMs: 1_050, doubleTapEnabled: true)) == .armDoubleTapTimer(windowMs: 280))
        #expect(ctrl.handle(.doubleTapTimeout(usableSpeechMs: 240)) == .discardAccidentalTap)
        #expect(ctrl.state == .idle)

        _ = ctrl.handle(.modifierPrimaryDown(nowMs: 1_400))
        #expect(ctrl.handle(.chordGraceTimeout(nowMs: 1_530)) == .promoteToLockedDictationAndConnect(generation: 3))
        #expect(ctrl.handle(.primaryUp(nowMs: 1_650, doubleTapEnabled: true)) == .armDoubleTapTimer(windowMs: 280))
        #expect(ctrl.handle(.doubleTapTimeout(usableSpeechMs: 240)) ==
            .finishAndTranscribe(isCommand: false, generation: 3))
    }

    @Test("toggle mode starts on first press/tap and finishes on second press while preserving chords")
    func toggleModeFlow() {
        var ctrl = ShortcutSessionController()
        #expect(ctrl.handle(.modifierPrimaryDown(nowMs: 0), activationMode: .toggle) ==
            .startLocalBufferOnly(graceWindowMs: 120))
        #expect(ctrl.handle(.otherKeyOrMouse(nowMs: 40), activationMode: .toggle) == .abortAsComboKey)
        #expect(ctrl.state == .idle)

        #expect(ctrl.handle(.modifierPrimaryDown(nowMs: 200), activationMode: .toggle) ==
            .startLocalBufferOnly(graceWindowMs: 120))
        #expect(ctrl.handle(.primaryUp(nowMs: 260, doubleTapEnabled: true), activationMode: .toggle) ==
            .latchToHandsFree(generation: 1))
        #expect(ctrl.state == .latchedListening)
        #expect(ctrl.handle(.otherKeyOrMouse(nowMs: 500), activationMode: .toggle) == .none)
        #expect(ctrl.handle(.modifierPrimaryDown(nowMs: 900), activationMode: .toggle) ==
            .finishAndTranscribe(isCommand: false, generation: 1))
        _ = ctrl.handle(.sessionFinished, activationMode: .toggle)

        #expect(ctrl.handle(.nonModifierPrimaryDown(nowMs: 1_200), activationMode: .toggle) ==
            .latchToHandsFree(generation: 2))
        #expect(ctrl.handle(.primaryUp(nowMs: 1_250, doubleTapEnabled: true), activationMode: .toggle) == .none)
        #expect(ctrl.handle(.nonModifierPrimaryDown(nowMs: 1_800), activationMode: .toggle) ==
            .finishAndTranscribe(isCommand: false, generation: 2))
        _ = ctrl.handle(.sessionFinished, activationMode: .toggle)

        #expect(ctrl.handle(.modifierPrimaryDown(nowMs: 2_000), activationMode: .toggle) ==
            .startLocalBufferOnly(graceWindowMs: 120))
        #expect(ctrl.handle(.chordGraceTimeout(nowMs: 2_120), activationMode: .toggle) ==
            .latchToHandsFree(generation: 3))
        #expect(ctrl.handle(.escapeDown(isAutoRepeat: false), activationMode: .toggle) ==
            .cancelImmediately(generation: 4))
        var cfg = QuillConfig()
        #expect(cfg.activationMode == .toggle)
        #expect((try? cfg.apply(key: "activationMode", value: "hold")) != nil)
        #expect(cfg.activationMode == .hold)
    }

    @Test("tap timeout while remote or primary key is still held never cancels toggle or hold dictation")
    func tapTimeoutPreservesHeldKeysWithoutCancelling() {
        let tracked = EventTapHeldState(pressedPrimaryKeyCode: RemoteHIDUsage.directTriggerKeyCode)
        #expect(tracked.hasTrackedKeys)
        let stillHeld = EventTapTimeoutRecovery.reconcile(
            tracked: tracked,
            hardware: EventTapHardwareProbe(isPrimaryKeyDown: true),
            nowMs: 25_000
        )
        #expect(stillHeld.state == tracked)
        #expect(stillHeld.events.isEmpty)

        var toggleCtrl = ShortcutSessionController()
        #expect(toggleCtrl.handle(.nonModifierPrimaryDown(nowMs: 0), activationMode: .toggle) ==
            .latchToHandsFree(generation: 1))
        let releasedDuringStall = EventTapTimeoutRecovery.reconcile(
            tracked: tracked,
            hardware: EventTapHardwareProbe(isPrimaryKeyDown: false),
            nowMs: 25_000
        )
        #expect(releasedDuringStall.state == EventTapHeldState())
        #expect(releasedDuringStall.events == [.primaryUp(nowMs: 25_000, doubleTapEnabled: false)])
        for event in releasedDuringStall.events {
            #expect(toggleCtrl.handle(event, activationMode: .toggle) == .none)
        }
        #expect(toggleCtrl.state == .latchedListening)
    }

    @Test("tap timeout finishes hold dictation cleanly when key released during stall and reconciles command keys")
    func tapTimeoutReconcilesHoldAndCommandKeys() {
        var holdCtrl = ShortcutSessionController()
        #expect(holdCtrl.handle(.modifierPrimaryDown(nowMs: 0), activationMode: .hold) ==
            .startLocalBufferOnly(graceWindowMs: 120))
        #expect(holdCtrl.handle(.chordGraceTimeout(nowMs: 130), activationMode: .hold) ==
            .promoteToLockedDictationAndConnect(generation: 1))

        let modHeld = EventTapHeldState(isPrimaryModifierPressed: true)
        let stillDown = EventTapTimeoutRecovery.reconcile(
            tracked: modHeld,
            hardware: EventTapHardwareProbe(isPrimaryModifierDown: true),
            nowMs: 10_000
        )
        #expect(stillDown.events.isEmpty)
        #expect(stillDown.state.isPrimaryModifierPressed)

        let released = EventTapTimeoutRecovery.reconcile(
            tracked: modHeld,
            hardware: EventTapHardwareProbe(isPrimaryModifierDown: false),
            nowMs: 10_500
        )
        #expect(released.events == [.primaryUp(nowMs: 10_500, doubleTapEnabled: false)])
        #expect(holdCtrl.handle(released.events[0], activationMode: .hold) ==
            .finishAndTranscribe(isCommand: false, generation: 1))
        #expect(holdCtrl.state == .refining(isCommand: false))

        let mixed = EventTapHeldState(
            isPrimaryModifierPressed: true,
            pressedPrimaryKeyCode: 80,
            isCommandModifierPressed: true,
            pressedCommandKeyCode: 49,
            suppressedConfirmKeyCode: 36,
            suppressedCopyKeyCode: 8
        )
        let allReleased = EventTapTimeoutRecovery.reconcile(
            tracked: mixed,
            hardware: EventTapHardwareProbe(),
            nowMs: 20_000
        )
        #expect(!allReleased.state.hasTrackedKeys)
        #expect(allReleased.events == [
            .primaryUp(nowMs: 20_000, doubleTapEnabled: false),
            .commandShortcutUp(nowMs: 20_000)
        ])

        let confirmStillDown = EventTapTimeoutRecovery.reconcile(
            tracked: EventTapHeldState(suppressedConfirmKeyCode: 36, suppressedCopyKeyCode: 8),
            hardware: EventTapHardwareProbe(isSuppressedConfirmKeyDown: true, isSuppressedCopyKeyDown: true),
            nowMs: 21_000
        )
        #expect(confirmStillDown.state.suppressedConfirmKeyCode == 36)
        #expect(confirmStillDown.state.suppressedCopyKeyCode == 8)
        #expect(confirmStillDown.events.isEmpty)

        var idleCtrl = ShortcutSessionController()
        #expect(idleCtrl.handle(.copyFeedbackShortcutDown(isAutoRepeat: false)) == .none)
    }
}
