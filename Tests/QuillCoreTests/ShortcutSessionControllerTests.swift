import QuillCore
import Testing

@Suite("ShortcutSessionController")
struct ShortcutSessionControllerTests {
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
        #expect(ctrl.handle(.doubleTapTimeout(usableSpeechMs: 240)) ==
            .finishAndTranscribe(isCommand: false, generation: 3))
    }
}
