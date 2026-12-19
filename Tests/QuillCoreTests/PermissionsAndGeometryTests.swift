import QuillCore
import Testing

@Suite("PermissionsAndGeometry")
struct PermissionsAndGeometryTests {
    @Test("five-dimension permissions avoid blind startup prompts and keep manual fallback")
    func permissionsModel() {
        let initial = PermissionsSnapshot(
            microphone: .notDetermined,
            accessibilityTrusted: true,
            postEventAccess: false,
            hotkeyBackend: .unavailable,
            attribution: .appGUI
        )
        #expect(!initial.canCaptureRealAudio)
        #expect(!initial.canInsertAtCursor)
        #expect(!initial.canInterceptGlobalHotkey)
        #expect(!initial.isFullyReady)

        var machine = PermissionsStateMachine(initial: initial)
        #expect(machine.startupActions().isEmpty)
        #expect(machine.canRunManualSession())
        #expect(machine.actionForMicrophoneButton() == .requestMicrophoneAccess)
        #expect(machine.actionForAccessibilityButton() == .none)

        machine.refresh(
            PermissionsSnapshot(
                microphone: .denied,
                accessibilityTrusted: false,
                postEventAccess: true,
                hotkeyBackend: .sessionTapFallback
            )
        )
        #expect(machine.actionForMicrophoneButton() == .openMicrophoneSettings)
        #expect(machine.actionForAccessibilityButton() == .promptAccessibilityTrust)
        #expect(machine.snapshot.canInterceptGlobalHotkey)

        machine.refresh(
            PermissionsSnapshot(
                microphone: .authorized,
                accessibilityTrusted: true,
                postEventAccess: true,
                hotkeyBackend: .hidTap
            )
        )
        #expect(machine.snapshot.isFullyReady)
        #expect(machine.actionForMicrophoneButton() == .none)
    }

    @Test("notch geometry flips Quartz Y using screens[0] and handles external non-notch screens")
    func notchGeometry() {
        let primary = ScreenDescriptor(
            displayID: 1,
            frame: RectValue(x: 0, y: 0, width: 1_512, height: 982),
            visibleFrame: RectValue(x: 0, y: 64, width: 1_512, height: 880),
            safeAreaTop: 38,
            auxiliaryTopLeft: RectValue(x: 0, y: 944, width: 660, height: 38),
            auxiliaryTopRight: RectValue(x: 852, y: 944, width: 660, height: 38)
        )
        let external = ScreenDescriptor(
            displayID: 2,
            frame: RectValue(x: 1_512, y: -100, width: 2_560, height: 1_440),
            visibleFrame: RectValue(x: 1_512, y: -100, width: 2_560, height: 1_416)
        )

        let pickedExternal = NotchGeometryResolver.selectTargetScreen(
            screens: [primary, external],
            displayMode: .followFocusedScreen,
            focusedWindowQuartzBounds: RectValue(x: 1_700, y: 100, width: 800, height: 600),
            mouseLocation: nil
        )
        #expect(pickedExternal?.displayID == 2)

        let pickedPrimary = NotchGeometryResolver.selectTargetScreen(
            screens: [primary, external],
            displayMode: .primaryScreen,
            focusedWindowQuartzBounds: RectValue(x: 1_700, y: 100, width: 800, height: 600),
            mouseLocation: (x: 2_000, y: 300)
        )
        #expect(pickedPrimary?.displayID == 1)

        let pickedMouse = NotchGeometryResolver.selectTargetScreen(
            screens: [primary, external],
            displayMode: .followFocusedScreen,
            focusedWindowQuartzBounds: nil,
            mouseLocation: (x: 2_000, y: 300)
        )
        #expect(pickedMouse?.displayID == 2)
        #expect(
            NotchGeometryResolver.selectTargetScreen(
                screens: [],
                displayMode: .followFocusedScreen,
                focusedWindowQuartzBounds: nil,
                mouseLocation: nil
            ) == nil
        )
    }

    @Test("notch geometry produces notched and external pill frames")
    func notchFrames() {
        let primary = ScreenDescriptor(
            displayID: 1,
            frame: RectValue(x: 0, y: 0, width: 1_512, height: 982),
            visibleFrame: RectValue(x: 0, y: 64, width: 1_512, height: 880),
            safeAreaTop: 38,
            auxiliaryTopLeft: RectValue(x: 0, y: 944, width: 660, height: 38),
            auxiliaryTopRight: RectValue(x: 852, y: 944, width: 660, height: 38)
        )
        let external = ScreenDescriptor(
            displayID: 2,
            frame: RectValue(x: 1_512, y: -100, width: 2_560, height: 1_440),
            visibleFrame: RectValue(x: 1_512, y: -100, width: 2_560, height: 1_416)
        )
        let notchGeo = NotchGeometryResolver.resolveGeometry(for: primary)
        #expect(notchGeo.isNotched && notchGeo.notchWidth == 192 && notchGeo.notchHeight == 38)
        #expect(notchGeo.panelFrame.width == NotchGeometryResolver.panelWidth
            && notchGeo.panelFrame.height == NotchGeometryResolver.panelHeight)
        #expect(notchGeo.topShoulderRadius == 10)

        let extGeo = NotchGeometryResolver.resolveGeometry(for: external)
        #expect(!extGeo.isNotched && extGeo.topShoulderRadius == 0)
        #expect(extGeo.topEdgeY == external.visibleFrame.maxY - 6.0)
    }

    @Test("demo mock engine emits smooth kinetic preview steps and tokens")
    func demoMockEngine() {
        let defaultEngine = DemoMockEngine()
        #expect(defaultEngine.previewSteps().count == 13)
        #expect(defaultEngine.finalizedText() == QuillConfig.defaultDemoPhrase)

        let custom = DemoMockEngine(phrase: "Hello Quill!")
        #expect(custom.previewSteps().last?.confirmed == "Hello Quill!")
        #expect(DemoMockEngine(phrase: "").previewSteps().isEmpty)

        let tokens = StreamingTokenSegmenter.tokens(
            from: RealtimeTranscriptPreview(confirmed: "你好 Quill ", hypothesis: "测试")
        )
        #expect(tokens.map(\.text) == ["你", "好", " ", "Quill", " ", "测", "试"])
        #expect(tokens.filter(\.isConfirmed).count == 5)
        #expect(tokens.filter { !$0.isConfirmed }.count == 2)
    }
}
