import CoreBluetooth
import Foundation
import QuillCore

extension RemoteBLEAudioAdapter: CBCentralManagerDelegate, CBPeripheralDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard self.central === central else { return }
        applyCentralStateLocked(central.state)
    }

    func applyCentralStateLocked(_ state: CBManagerState) {
        switch state {
        case .poweredOn:
            if shouldRun {
                autoConnectAttempts = 0
                consecutiveFailures = 0
                startDiscoveryIfPoweredOn()
            }
        case .poweredOff, .resetting:
            cancelAllTimersLocked()
            resetPeripheralLocked()
            updateStatus(state: .bluetoothOff)
        case .unauthorized:
            cancelAllTimersLocked()
            resetPeripheralLocked()
            updateStatus(state: .unauthorized)
        case .unsupported:
            cancelAllTimersLocked()
            resetPeripheralLocked()
            updateStatus(state: .failed)
        case .unknown:
            break
        @unknown default:
            updateStatus(state: .failed)
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover candidate: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        guard shouldRun, self.central === central, self.peripheral == nil else { return }
        guard !rejectedIdentifiers.contains(candidate.identifier) else { return }
        let advName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let nameForCheck = advName ?? candidate.name
        if RemoteATVVProtocol.isForeignRemoteName(nameForCheck) {
            rejectedIdentifiers.insert(candidate.identifier)
            return
        }
        let advServices = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]
        let hasATVV = advServices?.contains(serviceUUID) == true
        let recognized = RemoteATVVProtocol.isRecognizedXiaomiName(advName)
            || RemoteATVVProtocol.isRecognizedXiaomiName(candidate.name)
        guard recognized || hasATVV else { return }
        connectLocked(candidate, using: central)
    }

    func centralManager(_ central: CBCentralManager, didConnect connected: CBPeripheral) {
        guard self.central === central, self.peripheral === connected else { return }
        guard shouldRun else {
            central.cancelPeripheralConnection(connected)
            return
        }
        if RemoteATVVProtocol.isForeignRemoteName(connected.name) {
            rejectedIdentifiers.insert(connected.identifier)
            central.cancelPeripheralConnection(connected)
            resetPeripheralLocked()
            startDiscoveryIfPoweredOn()
            return
        }
        updateStatus(state: .connecting, deviceName: connected.name ?? "小米遥控器 2 Pro")
        armHandshakeTimeoutLocked()
        connected.discoverServices([serviceUUID, batteryServiceUUID, deviceInfoServiceUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect failed: CBPeripheral, error: Error?) {
        guard self.central === central, self.peripheral === failed else { return }
        resetPeripheralLocked()
        scheduleReconnectLocked()
    }

    func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral disconnected: CBPeripheral,
        error: Error?
    ) {
        guard self.central === central, self.peripheral === disconnected else { return }
        resetPeripheralLocked()
        scheduleReconnectLocked()
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard shouldRun, self.peripheral === peripheral else { return }
        if error != nil {
            disconnectAndRetryLocked()
            return
        }
        guard let atvv = peripheral.services?.first(where: { $0.uuid == serviceUUID }) else {
            rejectedIdentifiers.insert(peripheral.identifier)
            disconnectAndRetryLocked()
            return
        }
        peripheral.discoverCharacteristics([transmitUUID, audioUUID, controlUUID], for: atvv)
        if let battery = peripheral.services?.first(where: { $0.uuid == batteryServiceUUID }) {
            peripheral.discoverCharacteristics([batteryLevelUUID], for: battery)
        }
        if let info = peripheral.services?.first(where: { $0.uuid == deviceInfoServiceUUID }) {
            peripheral.discoverCharacteristics([modelNumberUUID], for: info)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard shouldRun, self.peripheral === peripheral else { return }
        if handleAuxiliaryCharacteristicsLocked(peripheral: peripheral, service: service) {
            return
        }
        guard error == nil else {
            disconnectAndRetryLocked()
            return
        }
        for char in service.characteristics ?? [] {
            switch char.uuid {
            case transmitUUID:
                transmitCharacteristic = char
            case audioUUID:
                audioCharacteristic = char
                peripheral.setNotifyValue(true, for: char)
            case controlUUID:
                controlCharacteristic = char
                peripheral.setNotifyValue(true, for: char)
            default:
                break
            }
        }
        guard transmitCharacteristic != nil, audioCharacteristic != nil, controlCharacteristic != nil else {
            disconnectAndRetryLocked()
            return
        }
        requestCapabilitiesIfReadyLocked()
    }

    private func handleAuxiliaryCharacteristicsLocked(peripheral: CBPeripheral, service: CBService) -> Bool {
        if service.uuid == batteryServiceUUID {
            if let batteryChar = service.characteristics?.first(where: { $0.uuid == batteryLevelUUID }) {
                peripheral.readValue(for: batteryChar)
                if batteryChar.properties.contains(.notify) {
                    peripheral.setNotifyValue(true, for: batteryChar)
                }
            }
            return true
        }
        if service.uuid == deviceInfoServiceUUID {
            if let modelChar = service.characteristics?.first(where: { $0.uuid == modelNumberUUID }) {
                peripheral.readValue(for: modelChar)
            }
            return true
        }
        return false
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard shouldRun, self.peripheral === peripheral else { return }
        guard characteristic.uuid == audioUUID || characteristic.uuid == controlUUID else { return }
        guard error == nil, characteristic.isNotifying else {
            disconnectAndRetryLocked()
            return
        }
        subscribedUUIDs.insert(characteristic.uuid)
        requestCapabilitiesIfReadyLocked()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard shouldRun, self.peripheral === peripheral, error == nil, let data = characteristic.value else { return }
        switch characteristic.uuid {
        case audioUUID:
            handleAudioPacketLocked(data)
        case controlUUID:
            handleControlPacketLocked(data)
        case batteryLevelUUID:
            if let level = data.first.map(Int.init) {
                updateStatus(batteryPercent: level)
            }
        case modelNumberUUID:
            if let model = String(data: data, encoding: .utf8),
               RemoteATVVProtocol.usesLowNibbleFirst(modelNumber: model) {
                decoder.configure(frameSize: capabilities.frameSize, lowNibbleFirst: true)
            }
        default:
            break
        }
    }

    func requestMicrophoneOpenLocked() -> Bool {
        guard capabilitiesConfirmed, !microphoneOpened, !isStreaming else { return false }
        let cmd = RemoteATVVProtocol.microphoneOpen(
            version: capabilities.version,
            codec: capabilities.selectedCodec
        )
        guard writeCommandLocked(cmd) else { return false }
        microphoneOpened = true
        return true
    }

    @discardableResult
    func writeCommandLocked(_ data: Data) -> Bool {
        guard let peripheral, let transmitCharacteristic else { return false }
        let writeType: CBCharacteristicWriteType = transmitCharacteristic.properties.contains(.writeWithoutResponse)
            ? .withoutResponse
            : .withResponse
        if writeType == .withoutResponse && !peripheral.canSendWriteWithoutResponse {
            return false
        }
        peripheral.writeValue(data, for: transmitCharacteristic, type: writeType)
        return true
    }

    private func requestCapabilitiesIfReadyLocked() {
        guard !capabilitiesRequested,
              transmitCharacteristic != nil,
              subscribedUUIDs.contains(audioUUID),
              subscribedUUIDs.contains(controlUUID) else {
            return
        }
        capabilitiesRequested = writeCommandLocked(RemoteATVVProtocol.getCapabilitiesV10)
    }

    private func handleControlPacketLocked(_ data: Data) {
        guard let event = RemoteATVVControlEvent.parse(data) else { return }
        switch event {
        case .capabilities(let parsed):
            handleCapabilitiesLocked(parsed)
        case .micOpenRequest:
            guard acceptsVoiceAudio || isCaptureActive else { return }
            _ = requestMicrophoneOpenLocked()
        case .audioStart(let interaction, let codec, let incomingSessionID):
            handleAudioStartLocked(interaction: interaction, codec: codec, incomingSessionID: incomingSessionID)
        case .audioStop(let isTimeout):
            handleAudioStopLocked(isTimeout: isTimeout)
        case .audioSync(let predictor, let stepIndex):
            decoder.applySync(predictor: predictor, stepIndex: stepIndex)
        case .unknown:
            break
        }
    }

    private func handleCapabilitiesLocked(_ parsed: RemoteATVVCapabilities) {
        guard RemoteATVVProtocol.supportsAudio(sampleRate: parsed.sampleRate) else {
            updateStatus(state: .failed)
            disconnectAndRetryLocked()
            return
        }
        capabilities = parsed
        capabilitiesConfirmed = true
        autoConnectAttempts = 0
        consecutiveFailures = 0
        handshakeTimeoutItem?.cancel()
        handshakeTimeoutItem = nil
        decoder.configure(frameSize: parsed.frameSize)
        updateStatus(state: .ready, deviceName: peripheral?.name ?? "小米遥控器 2 Pro")
    }

    private func handleAudioStartLocked(interaction: UInt8?, codec: UInt8?, incomingSessionID: UInt8) {
        guard capabilitiesConfirmed else { return }
        if let codec {
            capabilities = RemoteATVVCapabilities(
                version: capabilities.version,
                codecs: capabilities.codecs,
                interaction: interaction ?? capabilities.interaction,
                frameSize: capabilities.frameSize,
                selectedCodec: codec,
                sampleRate: codec == 0x02 ? 16_000 : 8_000
            )
            guard RemoteATVVProtocol.supportsAudio(sampleRate: capabilities.sampleRate) else {
                disconnectAndRetryLocked()
                return
            }
        }
        sessionID = incomingSessionID
        decoder.resetStream()
        hardwareCutoffItem?.cancel()
        hardwareCutoffItem = nil
        if streamStartedAt == nil {
            streamStartedAt = ProcessInfo.processInfo.systemUptime
        }
        isStreaming = true
        updateStatus(state: .streaming)
    }

    private func handleAudioStopLocked(isTimeout: Bool) {
        isStreaming = false
        microphoneOpened = false
        decoder.resetStream()
        if capabilitiesConfirmed, peripheral?.state == .connected {
            updateStatus(state: .ready)
        }
        guard isCaptureActive else {
            streamStartedAt = nil
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let streamAge = streamStartedAt.map { max(0, now - $0) } ?? 0
        if isTimeout || streamAge >= RemoteRecordingLimit.hardwareCutoffDetectMinSeconds {
            scheduleHardwareCutoffLocked(immediate: isTimeout)
            return
        }
        // In toggle mode after early button release, try reopening while Quill capture stays active.
        guard reopenAttempts < Self.maxReopensPerCapture else { return }
        reopenAttempts += 1
        reopenItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isCaptureActive, !self.isStreaming else { return }
            _ = self.requestMicrophoneOpenLocked()
        }
        reopenItem = work
        bleQueue.asyncAfter(deadline: .now() + .milliseconds(60), execute: work)
    }

    private func scheduleHardwareCutoffLocked(immediate: Bool) {
        guard !didEmitHardwareCutoff else { return }
        hardwareCutoffItem?.cancel()
        let gen = activeGeneration
        let interruptCB = activeOnInterrupt
        let fire = { [weak self] in
            guard let self, self.isCaptureActive, !self.isStreaming, !self.didEmitHardwareCutoff else { return }
            self.didEmitHardwareCutoff = true
            self.hardwareCutoffItem = nil
            DispatchQueue.global(qos: .userInitiated).async {
                interruptCB?(gen, "遥控器单次录音已达上限 · 已自动收尾")
            }
        }
        if immediate {
            fire()
            return
        }
        let work = DispatchWorkItem(block: fire)
        hardwareCutoffItem = work
        bleQueue.asyncAfter(
            deadline: .now() + .milliseconds(RemoteRecordingLimit.hardwareCutoffGraceMilliseconds),
            execute: work
        )
    }

    private func handleAudioPacketLocked(_ data: Data) {
        guard capabilitiesConfirmed else { return }
        if !isStreaming {
            isStreaming = true
            if streamStartedAt == nil {
                streamStartedAt = ProcessInfo.processInfo.systemUptime
            }
            updateStatus(state: .streaming)
        }
        let samples = decoder.ingestAudioPacket(data)
        guard !samples.isEmpty else { return }
        if let ring = activeRing {
            _ = ring.writeFrame(
                samples: samples,
                sampleRate: RemoteATVVProtocol.supportedSampleRate,
                channelCount: 1,
                sessionEpoch: activeEpoch
            )
            return
        }
        guard acceptsVoiceAudio else { return }
        let now = ProcessInfo.processInfo.systemUptime
        preRollFrames.append((uptime: now, samples: samples))
        if preRollFrames.count > Self.maxPreRollFrames {
            preRollFrames.removeFirst(preRollFrames.count - Self.maxPreRollFrames)
        }
    }

    private func disconnectAndRetryLocked() {
        if let central, let peripheral, peripheral.state != .disconnected {
            central.cancelPeripheralConnection(peripheral)
        }
        resetPeripheralLocked()
        scheduleReconnectLocked()
    }
}
