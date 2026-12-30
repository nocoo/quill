import Foundation
import Testing
@testable import QuillCore

@Suite("Remote Control Models, Decoder, and Dispatcher Tests")
struct RemoteControlTests {
    @Test("RemoteVoiceMappingResolver resolves followPrimary for modifiers and combos")
    func voiceMappingFollowPrimary() {
        let disabled = RemoteVoiceMappingResolver.resolve(
            enabled: false,
            target: .followPrimary,
            primaryShortcut: .defaultPrimary
        )
        #expect(disabled == nil)

        let followFn = RemoteVoiceMappingResolver.resolve(
            enabled: true,
            target: .followPrimary,
            primaryShortcut: .defaultPrimary
        )
        #expect(followFn?.sourceUsage == RemoteHIDUsage.keyboardF5)
        #expect(followFn?.destinationUsage == RemoteHIDUsage.appleFn)
        #expect(followFn?.directTriggerKeyCode == nil)
        #expect(followFn?.displayLabel == "Fn")

        let followOpt = RemoteVoiceMappingResolver.resolve(
            enabled: true,
            target: .followPrimary,
            primaryShortcut: .rightOption
        )
        #expect(followOpt?.destinationUsage == RemoteHIDUsage.rightOption)
        #expect(followOpt?.directTriggerKeyCode == nil)

        let followCombo = RemoteVoiceMappingResolver.resolve(
            enabled: true,
            target: .followPrimary,
            primaryShortcut: .optionSpace
        )
        #expect(followCombo?.destinationUsage == RemoteHIDUsage.keyboardF19)
        #expect(followCombo?.directTriggerKeyCode == RemoteHIDUsage.directTriggerKeyCode)
    }

    @Test("RemoteVoiceMappingResolver resolves explicit targets and hardware profile")
    func voiceMappingExplicitTargets() {
        let explicitFn = RemoteVoiceMappingResolver.resolve(
            enabled: true,
            target: .fn,
            primaryShortcut: .optionSpace
        )
        #expect(explicitFn?.destinationUsage == RemoteHIDUsage.appleFn)
        #expect(explicitFn?.directTriggerKeyCode == nil)

        let explicitOpt = RemoteVoiceMappingResolver.resolve(
            enabled: true,
            target: .rightOption,
            primaryShortcut: .defaultPrimary
        )
        #expect(explicitOpt?.destinationUsage == RemoteHIDUsage.rightOption)

        let explicitCmd = RemoteVoiceMappingResolver.resolve(
            enabled: true,
            target: .rightCommand,
            primaryShortcut: .defaultPrimary
        )
        #expect(explicitCmd?.destinationUsage == RemoteHIDUsage.rightCommand)

        let explicitDirect = RemoteVoiceMappingResolver.resolve(
            enabled: true,
            target: .directTrigger,
            primaryShortcut: .defaultPrimary
        )
        #expect(explicitDirect?.destinationUsage == RemoteHIDUsage.keyboardF19)
        #expect(explicitDirect?.directTriggerKeyCode == RemoteHIDUsage.directTriggerKeyCode)

        for target in RemoteVoiceKeyTarget.allCases {
            #expect(!target.title.isEmpty)
        }
        #expect(RemoteHIDUsage.modifierUsage(forKeyCode: 999) == nil)
        #expect(RemoteHardwareProfile.xiaomiRC003.vendorID == 0x2717)
        #expect(RemoteHardwareProfile.xiaomiRC003.productID == 0x32B8)
    }

    @Test("RemoteKeyMappingPolicy merges and restores without clobbering unrelated entries")
    func keyMappingPolicyMergeAndRestore() {
        let unrelated = RemoteHIDKeyMappingEntry(source: 0x7000_00039, destination: 0x7000_00029)
        let oldVoice = RemoteHIDKeyMappingEntry(source: RemoteHIDUsage.keyboardF5, destination: 0x7000_0006E)
        let newVoice = RemoteHIDKeyMappingEntry(
            source: RemoteHIDUsage.keyboardF5,
            destination: RemoteHIDUsage.appleFn
        )

        let applied = RemoteKeyMappingPolicy.applying(newVoice, to: [unrelated, oldVoice])
        #expect(applied == [unrelated, newVoice])

        let restoredOriginal = RemoteKeyMappingPolicy.restoring(
            original: oldVoice,
            forSource: RemoteHIDUsage.keyboardF5,
            in: applied
        )
        #expect(restoredOriginal == [unrelated, oldVoice])

        let restoredRemoved = RemoteKeyMappingPolicy.restoring(
            original: nil,
            forSource: RemoteHIDUsage.keyboardF5,
            in: applied
        )
        #expect(restoredRemoved == [unrelated])
    }

    @Test("RemoteHIDReportDecoder parses 6-byte and 7-byte RC003 reports and rejects invalid ones")
    func hidReportDecoding() {
        let sixBytes = Data([0x3E, 0x00, 0x52, 0x00, 0x00, 0x00])
        #expect(RemoteHIDReportDecoder.decodeUsages(reportID: 1, data: sixBytes) == [0x3E, 0x52])

        let sevenBytesWithPrefix = Data([0x01, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00])
        #expect(RemoteHIDReportDecoder.decodeUsages(reportID: 1, data: sevenBytesWithPrefix) == [0x80])

        let releaseReport = Data([0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        #expect(RemoteHIDReportDecoder.decodeUsages(reportID: 1, data: releaseReport)?.isEmpty == true)

        #expect(RemoteHIDReportDecoder.decodeUsages(reportID: 6, data: sixBytes) == nil)
        #expect(RemoteHIDReportDecoder.decodeUsages(reportID: 1, data: Data()) == nil)
        #expect(RemoteHIDReportDecoder.decodeUsages(reportID: 1, data: Data([0x3E, 0x00, 0x01])) == nil)
    }

    @Test("RemoteButtonEdgeTracker emits press/release edges for all 13 buttons, deduplicates, and resets")
    func edgeTrackerLifecycle() {
        var tracker = RemoteButtonEdgeTracker()
        for button in RemoteControlButton.allCases {
            #expect(RemoteControlButton.from(hidUsage: button.hidUsage) == button)
            #expect(!button.title.isEmpty)
        }
        #expect(RemoteControlButton.from(hidUsage: 0xFFFF) == nil)

        let downEvents = tracker.ingest(usages: [0x3E, 0x52], timestampMs: 1_000)
        #expect(downEvents == [
            RemoteButtonEvent(button: .voice, phase: .down, timestampMs: 1_000),
            RemoteButtonEvent(button: .up, phase: .down, timestampMs: 1_000)
        ])

        let dupEvents = tracker.ingest(usages: [0x3E, 0x52], timestampMs: 1_010)
        #expect(dupEvents.isEmpty)

        let partialRelease = tracker.ingest(usages: [0x3E], timestampMs: 1_050)
        #expect(partialRelease == [RemoteButtonEvent(button: .up, phase: .up, timestampMs: 1_050)])

        let resetEvents = tracker.reset(at: 1_200)
        #expect(resetEvents == [RemoteButtonEvent(button: .voice, phase: .up, timestampMs: 1_200)])
        #expect(tracker.reset(at: 1_250).isEmpty)
    }

    @Test("RemoteControlActionDispatcher avoids voice double-fire and supports fallback")
    func actionDispatcherVoiceFallback() {
        let voiceDown = RemoteButtonEvent(button: .voice, phase: .down, timestampMs: 100)
        let voiceUp = RemoteButtonEvent(button: .voice, phase: .up, timestampMs: 400)
        #expect(
            RemoteControlActionDispatcher.dispatch(
                event: voiceDown,
                bindings: [],
                voiceMappingApplied: true
            ) == .none
        )
        #expect(
            RemoteControlActionDispatcher.dispatch(
                event: voiceDown,
                bindings: [],
                voiceMappingApplied: false
            ) == .fallbackDictationDown(timestampMs: 100)
        )
        #expect(
            RemoteControlActionDispatcher.dispatch(
                event: voiceUp,
                bindings: [],
                voiceMappingApplied: false
            ) == .fallbackDictationUp(timestampMs: 400)
        )
    }

    @Test("RemoteControlActionDispatcher routes reserved app launch and custom bindings")
    func actionDispatcherCustomBindings() {
        let bindings = [
            RemoteButtonBinding(button: .tv, action: .launchApplication(bundleIdentifier: "com.apple.Safari")),
            RemoteButtonBinding(button: .menu, action: .launchApplication(bundleIdentifier: "   ")),
            RemoteButtonBinding(button: .home, action: .dictationTrigger)
        ]

        let tvDown = RemoteButtonEvent(button: .tv, phase: .down, timestampMs: 500)
        let tvUp = RemoteButtonEvent(button: .tv, phase: .up, timestampMs: 600)
        #expect(
            RemoteControlActionDispatcher.dispatch(
                event: tvDown,
                bindings: bindings,
                voiceMappingApplied: true
            ) == .launchApplication(bundleIdentifier: "com.apple.Safari")
        )
        #expect(
            RemoteControlActionDispatcher.dispatch(
                event: tvUp,
                bindings: bindings,
                voiceMappingApplied: true
            ) == .none
        )

        let homeDown = RemoteButtonEvent(button: .home, phase: .down, timestampMs: 700)
        #expect(
            RemoteControlActionDispatcher.dispatch(
                event: homeDown,
                bindings: bindings,
                voiceMappingApplied: true
            ) == .fallbackDictationDown(timestampMs: 700)
        )

        let blankMenu = RemoteButtonEvent(button: .menu, phase: .down, timestampMs: 750)
        #expect(
            RemoteControlActionDispatcher.dispatch(
                event: blankMenu,
                bindings: bindings,
                voiceMappingApplied: true
            ) == .none
        )

        let unboundBack = RemoteButtonEvent(button: .back, phase: .down, timestampMs: 800)
        #expect(
            RemoteControlActionDispatcher.dispatch(
                event: unboundBack,
                bindings: bindings,
                voiceMappingApplied: true
            ) == .none
        )
    }

    @Test("QuillConfig encodes, applies, and validates remote control fields")
    func configRemoteControlRoundTrip() throws {
        let decoded = try JSONDecoder().decode(QuillConfig.self, from: Data("{}".utf8))
        #expect(decoded.remoteControlEnabled)
        #expect(decoded.remoteVoiceKeyTarget == .followPrimary)
        #expect(decoded.remoteButtonBindings.isEmpty)

        var cfg = QuillConfig()
        try cfg.apply(key: "remoteControlEnabled", value: "false")
        try cfg.apply(key: "remoteVoiceKeyTarget", value: "rightOption")
        #expect(!cfg.remoteControlEnabled && cfg.remoteVoiceKeyTarget == .rightOption)
        #expect(throws: ConfigError.self) {
            try cfg.apply(key: "remoteVoiceKeyTarget", value: "unknown")
        }

        let binding = RemoteButtonBinding(
            button: .power,
            action: .launchApplication(bundleIdentifier: "com.apple.Terminal")
        )
        #expect(binding.id == .power)
        cfg.remoteButtonBindings = [binding]
        try cfg.validate()
        let data = try JSONEncoder().encode(cfg)
        let roundTrip = try JSONDecoder().decode(QuillConfig.self, from: data)
        #expect(roundTrip.remoteButtonBindings == [binding])

        var duplicateCfg = cfg
        duplicateCfg.remoteButtonBindings = [binding, binding]
        #expect(throws: ConfigError.self) { try duplicateCfg.validate() }

        var emptyBundleCfg = cfg
        emptyBundleCfg.remoteButtonBindings = [
            RemoteButtonBinding(button: .tv, action: .launchApplication(bundleIdentifier: " "))
        ]
        #expect(throws: ConfigError.self) { try emptyBundleCfg.validate() }
    }

    @Test("RemoteConnectionStatus summary and SettingsViewModel remote hooks")
    @MainActor
    func statusSummaryAndSettingsViewModel() {
        let disconnected = RemoteConnectionStatus.disconnected
        #expect(disconnected.summaryText(enabled: false, mappingLabel: "Fn").contains("已停用"))
        #expect(disconnected.summaryText(enabled: true, mappingLabel: "Fn").contains("未检测到遥控器"))

        let pending = RemoteConnectionStatus(isDeviceConnected: true, matchedServiceCount: 1)
        #expect(pending.summaryText(enabled: true, mappingLabel: "Fn").contains("等待完成语音键映射"))

        let active = RemoteConnectionStatus(
            isDeviceConnected: true,
            matchedServiceCount: 1,
            voiceMappingApplied: true,
            inputMonitoringGranted: true,
            isCapturingAllButtons: true,
            lastCapturedEvent: RemoteButtonEvent(button: .select, phase: .down, timestampMs: 10)
        )
        #expect(active.summaryText(enabled: true, mappingLabel: "Fn").contains("已映射为 Fn"))

        final class FlagBox: @unchecked Sendable {
            var requested = false
        }
        let flag = FlagBox()
        let vm = SettingsViewModel(
            store: InMemoryConfigStore(),
            permissionsReader: {
                PermissionsSnapshot(
                    microphone: .authorized,
                    accessibilityTrusted: true,
                    postEventAccess: true,
                    hotkeyBackend: .hidTap
                )
            },
            micRequester: {},
            axPrompter: {},
            openSettings: { _ in }
        )
        #expect(vm.resolvedRemoteVoiceMapping?.destinationUsage == RemoteHIDUsage.appleFn)
        vm.remoteStatusRefresher = { active }
        vm.remoteInputMonitoringRequester = { flag.requested = true }
        vm.refreshRemoteStatus()
        #expect(vm.remoteStatus == active)
        vm.applyRemoteStatus(pending)
        #expect(vm.remoteStatus == pending)
        vm.requestRemoteInputMonitoring()
        #expect(flag.requested)
    }
}

extension RemoteControlTests {
    @Test("RemoteConfirmStopPolicy intercepts Return on refining preview for all users and on listening for remote")
    func confirmStopPolicy() {
        let check = { (enabled: Bool, connected: Bool, state: ShortcutSessionState, preview: Bool) in
            RemoteConfirmStopPolicy.shouldInterceptReturn(
                remoteEnabled: enabled,
                remoteConnected: connected,
                shortcutState: state,
                hasCommitablePreview: preview
            )
        }
        #expect(!check(false, true, .latchedListening, false))
        #expect(!check(true, false, .latchedListening, false))
        #expect(!check(false, false, .holdListening(isCommand: false), true))
        #expect(!check(true, true, .idle, false))
        #expect(!check(true, true, .holdPendingChord, false))
        #expect(!check(true, true, .awaitDoubleTap, false))
        #expect(check(true, true, .latchedListening, false))
        #expect(check(true, true, .holdListening(isCommand: false), false))
        #expect(check(false, false, .refining(isCommand: false), true))
        #expect(check(true, true, .refining(isCommand: false), true))
        #expect(!check(false, false, .refining(isCommand: false), false))
        #expect(!check(true, true, .refining(isCommand: false), false))
        #expect(!check(false, false, .refining(isCommand: true), true))
        #expect(!check(true, true, .refining(isCommand: true), true))
    }

    @Test("FeedbackCopyShortcutPolicy intercepts Command+C only on idle uncopied persistent feedback")
    func feedbackCopyPolicy() {
        #expect(FeedbackCopyShortcutPolicy.shouldInterceptCommandC(
            shortcutState: .idle,
            isPersistentFeedback: true,
            hasCopyableText: true,
            hasCopied: false
        ))
        #expect(!FeedbackCopyShortcutPolicy.shouldInterceptCommandC(
            shortcutState: .latchedListening,
            isPersistentFeedback: true,
            hasCopyableText: true,
            hasCopied: false
        ))
        #expect(!FeedbackCopyShortcutPolicy.shouldInterceptCommandC(
            shortcutState: .idle,
            isPersistentFeedback: false,
            hasCopyableText: true,
            hasCopied: false
        ))
        #expect(!FeedbackCopyShortcutPolicy.shouldInterceptCommandC(
            shortcutState: .idle,
            isPersistentFeedback: true,
            hasCopyableText: false,
            hasCopied: false
        ))
        #expect(!FeedbackCopyShortcutPolicy.shouldInterceptCommandC(
            shortcutState: .idle,
            isPersistentFeedback: true,
            hasCopyableText: true,
            hasCopied: true
        ))
    }
}
