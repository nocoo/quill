import CoreBluetooth
import Foundation
import QuillCore

struct RemoteBLECaptureStart: Sendable, Equatable {
    let deviceName: String
    let hardwareStreamStartUptime: TimeInterval
    let safeDurationLimitSeconds: Int
}

struct RemoteBLEAudioStatusSnapshot: Sendable, Equatable {
    let state: RemoteAudioLinkState
    let deviceName: String?
    let batteryPercent: Int?

    static let disabled = RemoteBLEAudioStatusSnapshot(state: .disabled, deviceName: nil, batteryPercent: nil)

    var isReady: Bool {
        state == .ready || state == .streaming
    }
}

final class RemoteBLEAudioAdapter: NSObject, @unchecked Sendable {
    static let scanWindowSeconds: TimeInterval = 10
    static let handshakeTimeoutSeconds: TimeInterval = 8
    static let maxPreRollFrames = 40
    static let maxPreRollAgeSeconds: TimeInterval = 0.6
    static let maxReopensPerCapture = 8
    static let maxAutoScanAttempts = 2
    static let reconnectDelays: [TimeInterval] = [4]

    let bleQueue = DispatchQueue(label: "ai.hexly.quill.remote.ble", qos: .userInteractive)
    private let statusLock = NSLock()
    private let isTestMode: Bool

    let serviceUUID = CBUUID(string: RemoteATVVProtocol.serviceUUID)
    let transmitUUID = CBUUID(string: RemoteATVVProtocol.transmitUUID)
    let audioUUID = CBUUID(string: RemoteATVVProtocol.audioUUID)
    let controlUUID = CBUUID(string: RemoteATVVProtocol.controlUUID)
    let batteryServiceUUID = CBUUID(string: RemoteATVVProtocol.batteryServiceUUID)
    let batteryLevelUUID = CBUUID(string: RemoteATVVProtocol.batteryLevelUUID)
    let deviceInfoServiceUUID = CBUUID(string: RemoteATVVProtocol.deviceInfoServiceUUID)
    let modelNumberUUID = CBUUID(string: RemoteATVVProtocol.modelNumberUUID)

    var central: CBCentralManager?
    var peripheral: CBPeripheral?
    var transmitCharacteristic: CBCharacteristic?
    var audioCharacteristic: CBCharacteristic?
    var controlCharacteristic: CBCharacteristic?
    var subscribedUUIDs = Set<CBUUID>()
    var rejectedIdentifiers = Set<UUID>()
    var shouldRun = false
    var acceptsVoiceAudio = false
    var allowActiveScanOnce = false
    var autoConnectAttempts = 0
    var capabilitiesRequested = false
    var capabilitiesConfirmed = false
    var capabilities = RemoteATVVCapabilities.defaultV10
    var decoder = RemoteATVVAudioDecoder()
    var sessionID: UInt8 = 0
    var microphoneOpened = false
    var isStreaming = false
    var consecutiveFailures = 0
    var reopenAttempts = 0

    var scanTimeoutItem: DispatchWorkItem?
    var handshakeTimeoutItem: DispatchWorkItem?
    var reconnectItem: DispatchWorkItem?
    var reopenItem: DispatchWorkItem?
    var hardwareCutoffItem: DispatchWorkItem?

    var activeRing: AudioRingBuffer?
    var activeEpoch: UInt64 = 0
    var activeGeneration: UInt64 = 0
    var activeOnInterrupt: (@Sendable (UInt64, String) -> Void)?
    var isCaptureActive = false
    var streamStartedAt: TimeInterval?
    var didEmitHardwareCutoff = false
    var preRollFrames: [(uptime: TimeInterval, samples: [Float])] = []

    private var cachedStatus: RemoteBLEAudioStatusSnapshot = .disabled
    var onStatusChanged: (@Sendable (RemoteBLEAudioStatusSnapshot) -> Void)?

    init(isTestMode: Bool) {
        self.isTestMode = isTestMode
        super.init()
    }

    var currentStatus: RemoteBLEAudioStatusSnapshot {
        statusLock.withLock { cachedStatus }
    }

    func start(acceptsVoiceAudio: Bool) {
        bleQueue.async { [weak self] in
            guard let self else { return }
            guard !self.isTestMode else {
                self.acceptsVoiceAudio = acceptsVoiceAudio
                self.publishStatus(.disabled)
                return
            }
            if self.shouldRun {
                self.applyAcceptsVoiceAudioLocked(acceptsVoiceAudio)
                return
            }
            self.acceptsVoiceAudio = acceptsVoiceAudio
            self.shouldRun = true
            self.consecutiveFailures = 0
            self.autoConnectAttempts = 0
            self.allowActiveScanOnce = false
            self.rejectedIdentifiers.removeAll()
            self.ensureCentralAndDiscover()
        }
    }

    func setAcceptsVoiceAudio(_ accepts: Bool) {
        bleQueue.async { [weak self] in
            self?.applyAcceptsVoiceAudioLocked(accepts)
        }
    }

    private func applyAcceptsVoiceAudioLocked(_ accepts: Bool) {
        let changed = acceptsVoiceAudio != accepts
        acceptsVoiceAudio = accepts
        if !accepts && !isCaptureActive {
            preRollFrames.removeAll(keepingCapacity: false)
            scanTimeoutItem?.cancel()
            scanTimeoutItem = nil
            reconnectItem?.cancel()
            reconnectItem = nil
            if central?.isScanning == true {
                central?.stopScan()
            }
            if peripheral == nil && currentStatus.state == .searching {
                updateStatus(state: .standby)
            }
        } else if accepts && changed && shouldRun && peripheral == nil && !currentStatus.isReady {
            autoConnectAttempts = 0
            consecutiveFailures = 0
            ensureCentralAndDiscover()
        }
    }

    func stop() {
        bleQueue.async { [weak self] in
            guard let self else { return }
            self.shouldRun = false
            self.acceptsVoiceAudio = false
            self.allowActiveScanOnce = false
            self.autoConnectAttempts = 0
            self.endCaptureLocked(sendClose: true)
            self.cancelAllTimersLocked()
            self.central?.stopScan()
            if let central = self.central, let peripheral = self.peripheral, peripheral.state != .disconnected {
                central.cancelPeripheralConnection(peripheral)
            }
            self.resetPeripheralLocked()
            self.central?.delegate = nil
            self.central = nil
            self.publishStatus(.disabled)
        }
    }

    func reconnectIfNeeded(allowActiveScan: Bool = false) {
        bleQueue.async { [weak self] in
            guard let self, self.shouldRun, !self.isTestMode else { return }
            guard !self.currentStatus.isReady, self.peripheral == nil, self.central?.isScanning != true else {
                return
            }
            self.consecutiveFailures = 0
            self.autoConnectAttempts = 0
            if allowActiveScan { self.allowActiveScanOnce = true }
            self.ensureCentralAndDiscover()
        }
    }

    func reconnectNow() {
        bleQueue.async { [weak self] in
            guard let self, self.shouldRun, !self.isTestMode else { return }
            guard !self.currentStatus.isReady else { return }
            self.consecutiveFailures = 0
            self.autoConnectAttempts = 0
            self.allowActiveScanOnce = true
            self.cancelAllTimersLocked()
            self.central?.stopScan()
            if let central = self.central, let peripheral = self.peripheral, peripheral.state != .disconnected {
                central.cancelPeripheralConnection(peripheral)
            }
            self.resetPeripheralLocked()
            self.ensureCentralAndDiscover()
        }
    }

    func beginCapture(
        ring: AudioRingBuffer,
        sessionEpoch: UInt64,
        generation: UInt64,
        onInterrupt: (@Sendable (UInt64, String) -> Void)?
    ) -> RemoteBLECaptureStart? {
        bleQueue.sync {
            guard shouldRun, capabilitiesConfirmed, peripheral?.state == .connected else {
                return nil
            }
            let now = ProcessInfo.processInfo.systemUptime
            reopenItem?.cancel()
            reopenItem = nil
            hardwareCutoffItem?.cancel()
            hardwareCutoffItem = nil
            didEmitHardwareCutoff = false
            reopenAttempts = 0
            activeRing = ring
            activeEpoch = sessionEpoch
            activeGeneration = generation
            activeOnInterrupt = onInterrupt
            isCaptureActive = true
            let oldestPreRoll = preRollFrames.first { now - $0.uptime <= Self.maxPreRollAgeSeconds }?.uptime
            let effectiveStart: TimeInterval
            if let started = streamStartedAt, now - started <= 3.0 {
                effectiveStart = started
            } else if let oldestPreRoll {
                effectiveStart = oldestPreRoll
                streamStartedAt = oldestPreRoll
            } else {
                effectiveStart = now
                if isStreaming { streamStartedAt = now }
            }
            flushPreRollLocked(into: ring, epoch: sessionEpoch)
            if !isStreaming && !microphoneOpened {
                _ = requestMicrophoneOpenLocked()
            }
            return RemoteBLECaptureStart(
                deviceName: "小米遥控器 2 Pro",
                hardwareStreamStartUptime: effectiveStart,
                safeDurationLimitSeconds: RemoteRecordingLimit.safeLimitSeconds
            )
        }
    }

    func endCapture() {
        bleQueue.async { [weak self] in
            self?.endCaptureLocked(sendClose: true)
        }
    }

    func publishStatus(_ snapshot: RemoteBLEAudioStatusSnapshot) {
        let changed = statusLock.withLock { () -> Bool in
            guard cachedStatus != snapshot else { return false }
            cachedStatus = snapshot
            return true
        }
        guard changed else { return }
        onStatusChanged?(snapshot)
    }

    func updateStatus(
        state: RemoteAudioLinkState? = nil,
        deviceName: String?? = nil,
        batteryPercent: Int?? = nil
    ) {
        let current = currentStatus
        let next = RemoteBLEAudioStatusSnapshot(
            state: state ?? current.state,
            deviceName: deviceName ?? current.deviceName,
            batteryPercent: batteryPercent ?? current.batteryPercent
        )
        publishStatus(next)
    }
}

extension RemoteBLEAudioAdapter {
    func ensureCentralAndDiscover() {
        if let central {
            if central.state == .poweredOn {
                startDiscoveryIfPoweredOn()
            } else {
                applyCentralStateLocked(central.state)
            }
            return
        }
        let manager = CBCentralManager(
            delegate: self,
            queue: bleQueue,
            options: [CBCentralManagerOptionShowPowerAlertKey: false]
        )
        central = manager
        if manager.state == .poweredOn {
            startDiscoveryIfPoweredOn()
        }
    }

    func startDiscoveryIfPoweredOn() {
        guard shouldRun, let central, central.state == .poweredOn, peripheral == nil else { return }
        cancelAllTimersLocked()
        let connected = central.retrieveConnectedPeripherals(withServices: [serviceUUID])
        if let candidate = connected.first(where: { candidate in
            !rejectedIdentifiers.contains(candidate.identifier)
                && !RemoteATVVProtocol.isForeignRemoteName(candidate.name)
        }) {
            guard autoConnectAttempts < Self.maxAutoScanAttempts else {
                allowActiveScanOnce = false
                if currentStatus.state != .bluetoothOff && currentStatus.state != .unauthorized {
                    updateStatus(state: .standby)
                }
                return
            }
            autoConnectAttempts += 1
            connectLocked(candidate, using: central)
            return
        }
        let permitScan = acceptsVoiceAudio || allowActiveScanOnce
        guard permitScan, autoConnectAttempts < Self.maxAutoScanAttempts else {
            allowActiveScanOnce = false
            if currentStatus.state != .bluetoothOff && currentStatus.state != .unauthorized {
                updateStatus(state: .standby)
            }
            return
        }
        autoConnectAttempts += 1
        updateStatus(state: .searching)
        central.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.shouldRun, self.peripheral == nil else { return }
            self.central?.stopScan()
            self.scheduleReconnectLocked()
        }
        scanTimeoutItem = work
        bleQueue.asyncAfter(deadline: .now() + Self.scanWindowSeconds, execute: work)
    }

    func connectLocked(_ candidate: CBPeripheral, using central: CBCentralManager) {
        central.stopScan()
        scanTimeoutItem?.cancel()
        scanTimeoutItem = nil
        peripheral = candidate
        candidate.delegate = self
        updateStatus(state: .connecting, deviceName: candidate.name ?? "小米遥控器 2 Pro")
        armHandshakeTimeoutLocked()
        central.connect(candidate, options: nil)
    }

    func armHandshakeTimeoutLocked() {
        handshakeTimeoutItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.shouldRun, !self.capabilitiesConfirmed else { return }
            if let central = self.central, let peripheral = self.peripheral {
                central.cancelPeripheralConnection(peripheral)
            }
            self.resetPeripheralLocked()
            self.scheduleReconnectLocked()
        }
        handshakeTimeoutItem = work
        bleQueue.asyncAfter(deadline: .now() + Self.handshakeTimeoutSeconds, execute: work)
    }

    func scheduleReconnectLocked() {
        guard shouldRun else { return }
        reconnectItem?.cancel()
        let permitScan = acceptsVoiceAudio || allowActiveScanOnce
        guard permitScan, autoConnectAttempts < Self.maxAutoScanAttempts else {
            allowActiveScanOnce = false
            if currentStatus.state != .bluetoothOff && currentStatus.state != .unauthorized {
                updateStatus(state: .standby)
            }
            return
        }
        let index = min(consecutiveFailures, Self.reconnectDelays.count - 1)
        let delay = Self.reconnectDelays[index]
        consecutiveFailures += 1
        if currentStatus.state != .bluetoothOff && currentStatus.state != .unauthorized {
            updateStatus(state: .searching)
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.shouldRun, self.peripheral == nil else { return }
            self.startDiscoveryIfPoweredOn()
        }
        reconnectItem = work
        bleQueue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func resetPeripheralLocked() {
        let hadCapture = isCaptureActive
        let interruptCB = activeOnInterrupt
        let gen = activeGeneration
        endCaptureLocked(sendClose: false)
        peripheral?.delegate = nil
        peripheral = nil
        transmitCharacteristic = nil
        audioCharacteristic = nil
        controlCharacteristic = nil
        subscribedUUIDs.removeAll()
        capabilitiesRequested = false
        capabilitiesConfirmed = false
        capabilities = .defaultV10
        decoder.resetStream()
        sessionID = 0
        microphoneOpened = false
        isStreaming = false
        if hadCapture {
            DispatchQueue.global(qos: .userInitiated).async {
                interruptCB?(gen, "小米遥控器 2 Pro 蓝牙已断开 · 已自动收尾")
            }
        }
    }

    func cancelAllTimersLocked() {
        scanTimeoutItem?.cancel()
        scanTimeoutItem = nil
        handshakeTimeoutItem?.cancel()
        handshakeTimeoutItem = nil
        reconnectItem?.cancel()
        reconnectItem = nil
        reopenItem?.cancel()
        reopenItem = nil
        hardwareCutoffItem?.cancel()
        hardwareCutoffItem = nil
    }

    private func flushPreRollLocked(into ring: AudioRingBuffer, epoch: UInt64) {
        let now = ProcessInfo.processInfo.systemUptime
        let fresh = preRollFrames.filter { now - $0.uptime <= Self.maxPreRollAgeSeconds }
        preRollFrames.removeAll(keepingCapacity: true)
        for frame in fresh {
            _ = ring.writeFrame(
                samples: frame.samples,
                sampleRate: RemoteATVVProtocol.supportedSampleRate,
                channelCount: 1,
                sessionEpoch: epoch
            )
        }
    }

    private func endCaptureLocked(sendClose: Bool) {
        reopenItem?.cancel()
        reopenItem = nil
        hardwareCutoffItem?.cancel()
        hardwareCutoffItem = nil
        didEmitHardwareCutoff = false
        streamStartedAt = nil
        reopenAttempts = 0
        activeRing = nil
        activeEpoch = 0
        activeGeneration = 0
        activeOnInterrupt = nil
        isCaptureActive = false
        preRollFrames.removeAll(keepingCapacity: true)
        if sendClose && (microphoneOpened || isStreaming) {
            _ = writeCommandLocked(RemoteATVVProtocol.microphoneClose(
                version: capabilities.version,
                sessionID: sessionID
            ))
        }
        microphoneOpened = false
        isStreaming = false
        decoder.resetStream()
        if capabilitiesConfirmed, peripheral?.state == .connected {
            updateStatus(state: .ready)
        }
    }
}
