import CoreAudio
import Foundation

@MainActor
final class AudioMuteAdapter {
    private struct SavedMuteState {
        let deviceID: AudioDeviceID
        let mutedElements: [AudioObjectPropertyElement]
    }

    private let isTestMode: Bool
    private var savedState: SavedMuteState?

    init(isTestMode: Bool) {
        self.isTestMode = isTestMode
    }

    func muteForRecordingIfNeeded(enabled: Bool) {
        guard !isTestMode, enabled, savedState == nil else { return }
        guard let deviceID = Self.defaultOutputDeviceID() else { return }
        let candidates = Self.mutableOutputElements(for: deviceID)
        guard !candidates.isEmpty else { return }

        var changed: [AudioObjectPropertyElement] = []
        for element in candidates {
            guard let isMuted = Self.isMuted(deviceID: deviceID, element: element), !isMuted else {
                continue
            }
            if Self.setMute(true, deviceID: deviceID, element: element) {
                changed.append(element)
            }
        }
        if !changed.isEmpty {
            savedState = SavedMuteState(deviceID: deviceID, mutedElements: changed)
        }
    }

    @discardableResult
    func restoreIfNeeded() -> Bool {
        guard !isTestMode, let state = savedState else { return true }
        var pending = state.mutedElements
        for _ in 0..<2 {
            pending.removeAll { Self.setMute(false, deviceID: state.deviceID, element: $0) }
            if pending.isEmpty {
                savedState = nil
                return true
            }
        }
        savedState = SavedMuteState(deviceID: state.deviceID, mutedElements: pending)
        return false
    }

    private static func defaultOutputDeviceID() -> AudioDeviceID? {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        guard status == noErr, deviceID != kAudioObjectUnknown else {
            return nil
        }
        return deviceID
    }

    private static func mutableOutputElements(for deviceID: AudioDeviceID) -> [AudioObjectPropertyElement] {
        let main = AudioObjectPropertyElement(kAudioObjectPropertyElementMain)
        if isMuteSettable(deviceID: deviceID, element: main) {
            return [main]
        }
        return [AudioObjectPropertyElement(1), AudioObjectPropertyElement(2)].filter {
            isMuteSettable(deviceID: deviceID, element: $0)
        }
    }

    private static func isMuteSettable(deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> Bool {
        var address = muteAddress(element: element)
        guard AudioObjectHasProperty(deviceID, &address) else { return false }
        var settable = DarwinBoolean(false)
        let status = AudioObjectIsPropertySettable(deviceID, &address, &settable)
        return status == noErr && settable.boolValue
    }

    private static func isMuted(deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> Bool? {
        var address = muteAddress(element: element)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value)
        guard status == noErr else { return nil }
        return value != 0
    }

    private static func setMute(_ muted: Bool, deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> Bool {
        var address = muteAddress(element: element)
        var value: UInt32 = muted ? 1 : 0
        let size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &value) == noErr
    }

    private static func muteAddress(element: AudioObjectPropertyElement) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: element
        )
    }
}
