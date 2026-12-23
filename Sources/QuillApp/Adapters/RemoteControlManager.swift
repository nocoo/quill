import AppKit
import Foundation
import QuillCore

@MainActor
final class RemoteControlManager {
    private let profile: RemoteHardwareProfile
    private let isTestMode: Bool
    private let mapper: RemoteVoiceKeyMapper
    private let captureAdapter: RemoteHIDCaptureAdapter
    let bleAudioAdapter: RemoteBLEAudioAdapter
    private var lifecycleWatcher: RemoteServiceLifecycleWatcher?
    private var wakeObserver: NSObjectProtocol?
    private var retryTasks: [Task<Void, Never>] = []
    private var currentConfig = QuillConfig()
    private var isStarted = false
    private var lastCapturedEvent: RemoteButtonEvent?
    private var voiceMappingApplied = false
    private var matchedServiceCount = 0

    var isSessionActive: (() -> Bool)?
    var shouldFallbackConfirmStop: (() -> Bool)?
    var onStatusChanged: ((RemoteConnectionStatus) -> Void)?
    var onButtonEvent: ((RemoteButtonEvent) -> Void)?
    var onFallbackDictationEvent: ((ShortcutEvent) -> Void)?

    private(set) var status: RemoteConnectionStatus = .disconnected {
        didSet {
            guard oldValue != status else { return }
            onStatusChanged?(status)
        }
    }

    init(
        profile: RemoteHardwareProfile = .xiaomiRC003,
        isTestMode: Bool
    ) {
        self.profile = profile
        self.isTestMode = isTestMode
        self.mapper = RemoteVoiceKeyMapper(profile: profile)
        self.captureAdapter = RemoteHIDCaptureAdapter(profile: profile)
        self.bleAudioAdapter = RemoteBLEAudioAdapter(isTestMode: isTestMode)
        self.bleAudioAdapter.onStatusChanged = { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.publishStatus()
            }
        }
    }

    private var wantsBLEMic: Bool {
        currentConfig.microphoneMode == .specific
            && currentConfig.selectedMicrophoneUID == AudioInputDeviceInfo.xiaomiRemoteBLEUID
    }

    var bleMicrophoneDevice: AudioInputDeviceInfo? {
        guard currentConfig.remoteControlEnabled else { return nil }
        let ble = bleAudioAdapter.currentStatus
        return AudioInputDeviceInfo.xiaomiRemoteBLE(name: "小米遥控器 2 Pro", isAlive: ble.isReady)
    }

    func reconnectAudio() {
        guard !isTestMode else { return }
        if bleAudioAdapter.currentStatus.state == .unauthorized,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth") {
            NSWorkspace.shared.open(url)
            return
        }
        bleAudioAdapter.reconnectNow()
        publishStatus()
    }

    func start(config: QuillConfig) {
        currentConfig = config
        isStarted = true
        guard !isTestMode else {
            publishStatus()
            return
        }
        startLifecycleWatcher()
        startWakeObserver()
        applyConfiguration(config)
    }

    func updateConfiguration(_ config: QuillConfig) {
        currentConfig = config
        guard isStarted, !isTestMode else {
            publishStatus()
            return
        }
        applyConfiguration(config)
    }

    func refreshStatus() -> RemoteConnectionStatus {
        guard !isTestMode else {
            publishStatus()
            return status
        }
        if isStarted, currentConfig.remoteControlEnabled {
            syncCaptureSession()
            if !(isSessionActive?() ?? false) {
                applyVoiceMappingNow()
            } else {
                matchedServiceCount = mapper.connectedServiceCount()
            }
        } else {
            matchedServiceCount = mapper.connectedServiceCount()
        }
        publishStatus()
        return status
    }

    func requestInputMonitoringPermission() {
        guard !isTestMode else { return }
        _ = RemoteHIDCaptureAdapter.requestInputMonitoringAccess()
        if !RemoteHIDCaptureAdapter.isInputMonitoringGranted,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
        _ = refreshStatus()
    }

    func stop() {
        isStarted = false
        cancelRetryTasks()
        stopWakeObserver()
        lifecycleWatcher?.stop()
        lifecycleWatcher = nil
        captureAdapter.stop()
        bleAudioAdapter.stop()
        if !isTestMode {
            mapper.restore()
        }
        voiceMappingApplied = false
        matchedServiceCount = 0
        publishStatus()
    }

    private func applyConfiguration(_ config: QuillConfig) {
        cancelRetryTasks()
        guard config.remoteControlEnabled else {
            captureAdapter.stop()
            bleAudioAdapter.stop()
            mapper.restore()
            voiceMappingApplied = false
            matchedServiceCount = mapper.connectedServiceCount()
            publishStatus()
            return
        }
        // Apply the single-entry UserKeyMapping before opening IOHIDManager capture.
        if !(isSessionActive?() ?? false) {
            applyVoiceMappingNow()
        }
        syncCaptureSession()
        bleAudioAdapter.start(acceptsVoiceAudio: wantsBLEMic)
        publishStatus()
    }

    private func applyVoiceMappingNow() {
        guard let resolved = RemoteVoiceMappingResolver.resolve(
            enabled: currentConfig.remoteControlEnabled,
            target: currentConfig.remoteVoiceKeyTarget,
            primaryShortcut: currentConfig.primaryShortcut,
            profile: profile
        ) else {
            mapper.restore()
            voiceMappingApplied = false
            matchedServiceCount = mapper.connectedServiceCount()
            return
        }
        let result = mapper.apply(destinationUsage: resolved.destinationUsage)
        matchedServiceCount = result.matchedServiceCount
        voiceMappingApplied = result.isApplied
    }

    private func syncCaptureSession() {
        guard currentConfig.remoteControlEnabled else {
            captureAdapter.stop()
            return
        }
        guard RemoteHIDCaptureAdapter.isInputMonitoringGranted else {
            captureAdapter.stop()
            return
        }
        if !captureAdapter.isRunning {
            _ = captureAdapter.start(
                onEvent: { [weak self] event in
                    Task { @MainActor [weak self] in
                        self?.handleCapturedButtonEvent(event)
                    }
                },
                onDevicePresenceChanged: { [weak self] attached in
                    Task { @MainActor [weak self] in
                        self?.handleServiceChange(attached: attached)
                    }
                }
            )
        }
    }

    private func handleCapturedButtonEvent(_ event: RemoteButtonEvent) {
        lastCapturedEvent = event
        if event.button == .voice && event.phase == .down && wantsBLEMic && !bleAudioAdapter.currentStatus.isReady {
            bleAudioAdapter.reconnectIfNeeded(allowActiveScan: true)
        }
        publishStatus()
        onButtonEvent?(event)

        if event.button == .select, event.phase == .down, shouldFallbackConfirmStop?() == true {
            onFallbackDictationEvent?(.uiStopTap)
            return
        }

        let effect = RemoteControlActionDispatcher.dispatch(
            event: event,
            bindings: currentConfig.remoteButtonBindings,
            voiceMappingApplied: voiceMappingApplied
        )
        switch effect {
        case .none:
            break
        case .fallbackDictationDown(let timestampMs):
            onFallbackDictationEvent?(.nonModifierPrimaryDown(nowMs: timestampMs))
        case .fallbackDictationUp(let timestampMs):
            onFallbackDictationEvent?(.primaryUp(nowMs: timestampMs, doubleTapEnabled: true))
        case .launchApplication(let bundleIdentifier):
            launchApplication(bundleIdentifier: bundleIdentifier)
        }
    }

    private func launchApplication(bundleIdentifier: String) {
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: appURL, configuration: config)
    }

    private func startLifecycleWatcher() {
        lifecycleWatcher?.stop()
        let watcher = RemoteServiceLifecycleWatcher(profile: profile) { [weak self] attached in
            Task { @MainActor [weak self] in
                self?.handleServiceChange(attached: attached)
            }
        }
        watcher.start()
        lifecycleWatcher = watcher
    }

    private func handleServiceChange(attached: Bool) {
        guard isStarted, !isTestMode else { return }
        guard currentConfig.remoteControlEnabled else {
            matchedServiceCount = mapper.connectedServiceCount()
            publishStatus()
            return
        }
        if attached {
            if !(isSessionActive?() ?? false) {
                applyVoiceMappingNow()
            }
            scheduleBoundedReapply()
            syncCaptureSession()
            if !bleAudioAdapter.currentStatus.isReady {
                bleAudioAdapter.reconnectIfNeeded(allowActiveScan: wantsBLEMic)
            }
        } else {
            matchedServiceCount = mapper.connectedServiceCount()
            if matchedServiceCount == 0 {
                voiceMappingApplied = false
            }
        }
        publishStatus()
    }

    private func startWakeObserver() {
        stopWakeObserver()
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isStarted, self.currentConfig.remoteControlEnabled else { return }
                self.scheduleBoundedReapply()
            }
        }
    }

    private func stopWakeObserver() {
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
    }

    // Re-apply mapping on bounded delays after wake or Bluetooth reconnect because macOS
    // rebuilds the DriverKit HID event service slightly after the wake/attach event fires.
    private func scheduleBoundedReapply() {
        cancelRetryTasks()
        for delay in RemoteVoiceMappingResolver.wakeRetryDelaysSeconds {
            let task = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled,
                      let self,
                      self.isStarted,
                      self.currentConfig.remoteControlEnabled,
                      !(self.isSessionActive?() ?? false) else {
                    return
                }
                self.applyVoiceMappingNow()
                self.syncCaptureSession()
                if !self.bleAudioAdapter.currentStatus.isReady {
                    self.bleAudioAdapter.reconnectIfNeeded(allowActiveScan: self.wantsBLEMic)
                }
                self.publishStatus()
            }
            retryTasks.append(task)
        }
    }

    private func cancelRetryTasks() {
        for task in retryTasks {
            task.cancel()
        }
        retryTasks.removeAll()
    }

    private func publishStatus() {
        let granted = !isTestMode && RemoteHIDCaptureAdapter.isInputMonitoringGranted
        let ble = bleAudioAdapter.currentStatus
        status = RemoteConnectionStatus(
            isDeviceConnected: matchedServiceCount > 0 || ble.isReady,
            matchedServiceCount: matchedServiceCount,
            voiceMappingApplied: voiceMappingApplied,
            inputMonitoringGranted: granted,
            isCapturingAllButtons: captureAdapter.isRunning,
            lastCapturedEvent: lastCapturedEvent,
            audioLinkState: ble.state,
            audioDeviceName: ble.deviceName,
            batteryPercent: ble.batteryPercent
        )
    }
}
