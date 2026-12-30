import Foundation
@testable import QuillCore
import Testing

@Suite("MicrophoneQuickPicker")
struct MicrophoneQuickPickerTests {
    @Test("builds menu items with mode presets, tags, deduplication, and disconnected fallback")
    func buildMenuItems() {
        let builtIn = AudioInputDeviceInfo(uid: "builtin", name: "MacBook Pro Mic", isBuiltIn: true, isDefault: true)
        let wired = AudioInputDeviceInfo(
            uid: "usb-1",
            name: "Studio USB",
            isBuiltIn: false,
            isDefault: false,
            transport: .wired
        )
        let duplicateWired = AudioInputDeviceInfo(
            uid: "usb-1",
            name: "Studio USB Dup",
            isBuiltIn: false,
            isDefault: false,
            transport: .wired
        )
        let bleAlive = AudioInputDeviceInfo.xiaomiRemoteBLE(isAlive: true)
        let bleOffline = AudioInputDeviceInfo.xiaomiRemoteBLE(name: "Offline Remote", isAlive: false)

        let items = MicrophoneQuickMenuBuilder.buildItems(
            mode: .autoBuiltIn,
            selectedUID: nil,
            devices: [builtIn, wired, duplicateWired, bleAlive]
        )
        #expect(items == [
            MicrophoneQuickMenuItem(option: .autoBuiltIn, title: "自动优先内建"),
            MicrophoneQuickMenuItem(option: .systemDefault, title: "跟随系统默认"),
            MicrophoneQuickMenuItem(option: .specific(uid: "builtin"), title: "MacBook Pro Mic · 内建/默认"),
            MicrophoneQuickMenuItem(option: .specific(uid: "usb-1"), title: "Studio USB"),
            MicrophoneQuickMenuItem(
                option: .specific(uid: AudioInputDeviceInfo.xiaomiRemoteBLEUID),
                title: "小米遥控器 2 Pro · BLE"
            )
        ])

        let offlineBLEItems = MicrophoneQuickMenuBuilder.buildItems(
            mode: .specific,
            selectedUID: "  missing-device-uid-1234567890  ",
            devices: [bleOffline]
        )
        #expect(offlineBLEItems.count == 4)
        #expect(offlineBLEItems[2] == MicrophoneQuickMenuItem(
            option: .specific(uid: "missing-device-uid-1234567890"),
            title: "未连接 · missing-device-u"
        ))
        #expect(offlineBLEItems[3] == MicrophoneQuickMenuItem(
            option: .specific(uid: AudioInputDeviceInfo.xiaomiRemoteBLEUID),
            title: "Offline Remote · 未连接"
        ))
    }

    @Test("resolves current selection across modes and empty specific UIDs")
    func currentSelectionResolution() {
        let builtIn = AudioInputDeviceInfo(uid: "builtin", name: "MacBook Mic", isBuiltIn: true, isDefault: false)
        let airPods = AudioInputDeviceInfo(
            uid: "airpods",
            name: "AirPods",
            isBuiltIn: false,
            isDefault: true,
            transport: .bluetooth
        )

        #expect(MicrophoneQuickMenuBuilder.currentSelection(
            mode: .autoBuiltIn,
            selectedUID: "airpods",
            devices: [builtIn, airPods]
        ) == .autoBuiltIn)

        #expect(MicrophoneQuickMenuBuilder.currentSelection(
            mode: .systemDefault,
            selectedUID: "airpods",
            devices: [builtIn, airPods]
        ) == .systemDefault)

        #expect(MicrophoneQuickMenuBuilder.currentSelection(
            mode: .specific,
            selectedUID: "  airpods  ",
            devices: [builtIn, airPods]
        ) == .specific(uid: "airpods"))

        #expect(MicrophoneQuickMenuBuilder.currentSelection(
            mode: .specific,
            selectedUID: "   ",
            devices: [airPods, builtIn]
        ) == .specific(uid: "builtin"))

        #expect(MicrophoneQuickMenuBuilder.currentSelection(
            mode: .specific,
            selectedUID: nil,
            devices: []
        ) == .autoBuiltIn)
    }

    @Test("SettingsViewModel selects quick microphone options and persists config")
    @MainActor
    func settingsViewModelSelectMicrophoneOption() throws {
        let store = InMemoryConfigStore()
        let builtIn = AudioInputDeviceInfo(uid: "builtin", name: "MacBook Mic", isBuiltIn: true, isDefault: false)
        let usb = AudioInputDeviceInfo(
            uid: "usb-1",
            name: "Studio USB",
            isBuiltIn: false,
            isDefault: true,
            transport: .wired
        )
        let vm = SettingsViewModel(
            store: store,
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
            openSettings: { _ in },
            microphonesReader: { [builtIn, usb] }
        )

        #expect(vm.config.microphoneMode == .autoBuiltIn)
        #expect(vm.resolvedMicrophoneName == "MacBook Mic")

        vm.selectMicrophoneOption(.specific(uid: "usb-1"))
        #expect(vm.config.microphoneMode == .specific)
        #expect(vm.config.selectedMicrophoneUID == "usb-1")
        #expect(vm.resolvedMicrophoneName == "Studio USB")
        let persistedSpecific = try store.loadConfig()
        #expect(persistedSpecific.microphoneMode == .specific && persistedSpecific.selectedMicrophoneUID == "usb-1")

        vm.selectMicrophoneOption(.systemDefault)
        #expect(vm.config.microphoneMode == .systemDefault)
        #expect(vm.resolvedMicrophoneName == "Studio USB")

        vm.selectMicrophoneOption(.autoBuiltIn)
        #expect(vm.config.microphoneMode == .autoBuiltIn)
        #expect(vm.resolvedMicrophoneName == "MacBook Mic")
    }
}
