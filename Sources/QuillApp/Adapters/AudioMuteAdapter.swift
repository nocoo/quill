import CoreAudio
import Foundation

@MainActor
final class AudioMuteAdapter {
    private struct SavedMuteState {
        let deviceID: AudioDeviceID
        let deviceUID: String?
        let mutedElements: [AudioObjectPropertyElement]
    }

    private let isTestMode: Bool
    private var savedStates: [SavedMuteState] = []
    private var isRecording = false
    private var muteGeneration: UInt64 = 0
    private var retryTask: Task<Void, Never>?
    private var defaultDeviceListener: AudioObjectPropertyListenerBlock?
    private var devicesListListener: AudioObjectPropertyListenerBlock?
    var onRestoreFailed: (@MainActor () -> Void)?

    init(isTestMode: Bool) {
        self.isTestMode = isTestMode
    }

    deinit {
        retryTask?.cancel()
    }

    func muteForRecordingIfNeeded(enabled: Bool) {
        guard !isTestMode else { return }
        retryTask?.cancel()
        retryTask = nil
        removeDeviceListeners()
        muteGeneration &+= 1
        isRecording = enabled
        guard enabled else { return }
        guard let deviceID = Self.defaultOutputDeviceID() else { return }
        let uid = Self.deviceUID(for: deviceID)
        let existingIdx = savedStates.firstIndex { state in
            if let uid, let existingUID = state.deviceUID { return uid == existingUID }
            return state.deviceID == deviceID
        }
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
        guard !changed.isEmpty else { return }
        if let idx = existingIdx {
            let merged = Array(Set(savedStates[idx].mutedElements + changed)).sorted()
            savedStates[idx] = SavedMuteState(deviceID: deviceID, deviceUID: uid, mutedElements: merged)
        } else {
            savedStates.append(SavedMuteState(deviceID: deviceID, deviceUID: uid, mutedElements: changed))
        }
    }

    @discardableResult
    func restoreIfNeeded() -> Bool {
        isRecording = false
        retryTask?.cancel()
        retryTask = nil
        let ok = attemptRestoreOnce()
        if ok {
            removeDeviceListeners()
            return true
        }
        let gen = muteGeneration
        installDeviceListenersIfNeeded(for: gen)
        scheduleDelayedRetries(for: gen)
        return false
    }

    private func attemptRestoreOnce() -> Bool {
        guard !isTestMode, !isRecording, !savedStates.isEmpty else { return savedStates.isEmpty }
        var remaining: [SavedMuteState] = []
        for state in savedStates {
            let targetID: AudioDeviceID
            if let uid = state.deviceUID {
                guard let resolved = Self.deviceID(forUID: uid) else {
                    remaining.append(state)
                    continue
                }
                targetID = resolved
            } else {
                targetID = state.deviceID
            }
            var pending = state.mutedElements
            pending.removeAll { Self.setMute(false, deviceID: targetID, element: $0) }
            if !pending.isEmpty {
                remaining.append(SavedMuteState(deviceID: targetID, deviceUID: state.deviceUID, mutedElements: pending))
            }
        }
        savedStates = remaining
        if savedStates.isEmpty {
            removeDeviceListeners()
            return true
        }
        return false
    }

    private func scheduleDelayedRetries(for gen: UInt64) {
        let delaysMs: [UInt64] = [250, 600, 1_200]
        retryTask = Task { @MainActor [weak self] in
            for delay in delaysMs {
                try? await Task.sleep(nanoseconds: delay * 1_000_000)
                guard !Task.isCancelled, let self,
                      !self.isRecording, self.muteGeneration == gen, !self.savedStates.isEmpty else { return }
                if self.attemptRestoreOnce() { return }
            }
            guard !Task.isCancelled, let self,
                  !self.isRecording, self.muteGeneration == gen, !self.savedStates.isEmpty else { return }
            self.onRestoreFailed?()
        }
    }

    private func installDeviceListenersIfNeeded(for gen: UInt64) {
        removeDeviceListeners()
        defaultDeviceListener = addSystemListener(selector: kAudioHardwarePropertyDefaultOutputDevice, gen: gen)
        devicesListListener = addSystemListener(selector: kAudioHardwarePropertyDevices, gen: gen)
    }

    private func addSystemListener(
        selector: AudioObjectPropertySelector,
        gen: UInt64
    ) -> AudioObjectPropertyListenerBlock? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in
                guard let self, !self.isRecording, self.muteGeneration == gen else { return }
                _ = self.attemptRestoreOnce()
            }
        }
        return AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            DispatchQueue.main,
            block
        ) == noErr ? block : nil
    }

    private func removeDeviceListeners() {
        if let block = defaultDeviceListener {
            defaultDeviceListener = nil
            removeSystemListener(selector: kAudioHardwarePropertyDefaultOutputDevice, block: block)
        }
        if let block = devicesListListener {
            devicesListListener = nil
            removeSystemListener(selector: kAudioHardwarePropertyDevices, block: block)
        }
    }

    private func removeSystemListener(
        selector: AudioObjectPropertySelector,
        block: @escaping AudioObjectPropertyListenerBlock
    ) {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            DispatchQueue.main,
            block
        )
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

    private static func deviceUID(for deviceID: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var uid: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &uid)
        guard status == noErr, let cf = uid?.takeUnretainedValue() else { return nil }
        return cf as String
    }

    private static func deviceID(forUID uid: String) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDeviceForUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(0)
        var cfUID: CFString = uid as CFString
        let status = withUnsafeMutablePointer(to: &cfUID) { uidPtr in
            withUnsafeMutablePointer(to: &deviceID) { idPtr in
                var translation = AudioValueTranslation(
                    mInputData: uidPtr,
                    mInputDataSize: UInt32(MemoryLayout<CFString>.size),
                    mOutputData: idPtr,
                    mOutputDataSize: UInt32(MemoryLayout<AudioDeviceID>.size)
                )
                var size = UInt32(MemoryLayout<AudioValueTranslation>.size)
                return AudioObjectGetPropertyData(
                    AudioObjectID(kAudioObjectSystemObject),
                    &address,
                    0,
                    nil,
                    &size,
                    &translation
                )
            }
        }
        guard status == noErr, deviceID != kAudioObjectUnknown else { return nil }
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
