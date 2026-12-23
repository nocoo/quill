import Foundation
import QuillCore
import Testing

@Suite("RemoteATVVProtocol")
struct RemoteATVVProtocolTests {
    @Test("ATVV command builders, sample rate checks, and Xiaomi/foreign name matching")
    func protocolCommandsAndNames() {
        #expect(RemoteATVVProtocol.supportsAudio(sampleRate: 16_000))
        #expect(!RemoteATVVProtocol.supportsAudio(sampleRate: 8_000))
        #expect(RemoteATVVProtocol.getCapabilitiesV10 == Data([0x0A, 0x01, 0x00, 0x00, 0x03, 0x03]))
        #expect(RemoteATVVProtocol.microphoneOpen(version: 0x0100, codec: 0x02) == Data([0x0C, 0x00]))
        #expect(RemoteATVVProtocol.microphoneOpen(version: 0x0004, codec: 0x02) == Data([0x0C, 0x00, 0x02]))
        #expect(RemoteATVVProtocol.microphoneClose(version: 0x0100, sessionID: 7) == Data([0x0D, 7]))
        #expect(RemoteATVVProtocol.microphoneClose(version: 0x0004, sessionID: 7) == Data([0x0D]))
        #expect(RemoteATVVProtocol.microphoneExtend(version: 0x0100, sessionID: 5) == Data([0x0E, 5]))
        #expect(RemoteATVVProtocol.microphoneExtend(version: 0x0004, sessionID: 5) == nil)

        #expect(RemoteATVVProtocol.isRecognizedXiaomiName("小米蓝牙语音遥控器"))
        #expect(RemoteATVVProtocol.isRecognizedXiaomiName("  Xiaomi_Bluetooth-Remote  2 Pro "))
        #expect(RemoteATVVProtocol.isRecognizedXiaomiName("MI RC"))
        #expect(!RemoteATVVProtocol.isRecognizedXiaomiName(nil))
        #expect(!RemoteATVVProtocol.isRecognizedXiaomiName("   "))
        #expect(!RemoteATVVProtocol.isRecognizedXiaomiName("Chromecast Remote"))

        #expect(RemoteATVVProtocol.isForeignRemoteName("Chromecast_Remote"))
        #expect(RemoteATVVProtocol.isForeignRemoteName("Remote-G10"))
        #expect(!RemoteATVVProtocol.isForeignRemoteName("小米蓝牙遥控器2 Pro"))
        #expect(!RemoteATVVProtocol.isForeignRemoteName(nil))

        #expect(RemoteATVVProtocol.usesLowNibbleFirst(modelNumber: "arn9-v2"))
        #expect(!RemoteATVVProtocol.usesLowNibbleFirst(modelNumber: "RC003"))
    }

    @Test("ATVVCapabilities and ATVVControlEvent parse v1.0, legacy v0.4, sync, start, stop, and invalid payloads")
    func capabilitiesAndControlParsing() {
        let capsV1 = RemoteATVVCapabilities.parse(Data([0x0B, 0x01, 0x00, 0x02, 0x03, 0x00, 0x78]))
        #expect(capsV1 == RemoteATVVCapabilities.defaultV10)

        let capsShift = RemoteATVVCapabilities.parse(Data([0x0B, 0x01, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x00]))
        #expect(capsShift?.selectedCodec == 0x02 && capsShift?.frameSize == 120 && capsShift?.sampleRate == 16_000)

        let capsLegacy = RemoteATVVCapabilities.parse(Data([0x0B, 0x00, 0x04, 0x00, 0x01, 0x00, 0x50, 0x00, 0x00]))
        #expect(capsLegacy?.selectedCodec == 0x01 && capsLegacy?.sampleRate == 8_000 && capsLegacy?.frameSize == 80)

        #expect(RemoteATVVCapabilities.parse(Data([0x0B, 0x00, 0x04, 0x00, 0x01, 0x00, 0x50])) == nil)
        #expect(RemoteATVVCapabilities.parse(Data([0x01, 0x01, 0x00, 0x02, 0x03, 0x00, 0x78])) == nil)

        #expect(RemoteATVVControlEvent.parse(Data()) == nil)
        #expect(RemoteATVVControlEvent.parse(Data([0x08])) == .micOpenRequest)
        #expect(
            RemoteATVVControlEvent.parse(Data([0x04, 0x03, 0x02, 0x09]))
                == .audioStart(interaction: 0x03, codec: 0x02, sessionID: 0x09)
        )
        #expect(RemoteATVVControlEvent.parse(Data([0x00, 0x00])) == .audioStop(isTimeout: false))
        #expect(RemoteATVVControlEvent.parse(Data([0x00, 0x08])) == .audioStop(isTimeout: true))

        let negPredictor = UInt16(bitPattern: Int16(-1_234))
        let syncData = Data([0x0A, 0x00, 0x00, 0x00, UInt8(negPredictor >> 8), UInt8(negPredictor & 0xFF), 12])
        #expect(RemoteATVVControlEvent.parse(syncData) == .audioSync(predictor: -1_234, stepIndex: 12))
        #expect(RemoteATVVControlEvent.parse(Data([0x0A, 0x00, 0x00])) == nil)
        #expect(RemoteATVVControlEvent.parse(Data([0x7F])) == .unknown(0x7F))
    }

    @Test("IMA-ADPCM decoder and ATVVAudioDecoder handle nibble order, framing, sync, and smoothing")
    func adpcmAndAudioDecoderPipeline() {
        var high = RemoteIMAADPCMDecoder(lowNibbleFirst: false)
        var low = RemoteIMAADPCMDecoder(lowNibbleFirst: true)
        let bytes = Data([0x19, 0x2A, 0x7F, 0x80, 0x0F, 0xF0])
        let highSamples = high.decode(bytes)
        let lowSamples = low.decode(bytes)
        #expect(highSamples.count == bytes.count * 2)
        #expect(lowSamples.count == bytes.count * 2)
        #expect(highSamples != lowSamples)

        high.reset(predictor: 99_999, stepIndex: 999)
        #expect(high.predictor == 32_767 && high.stepIndex == 88)
        high.reset(predictor: -99_999, stepIndex: -5)
        #expect(high.predictor == -32_768 && high.stepIndex == 0)

        var pipeline = RemoteATVVAudioDecoder(frameSize: 4)
        #expect(pipeline.ingestAudioPacket(Data()).isEmpty)
        #expect(pipeline.ingestAudioPacket(Data([0x12, 0x34])).isEmpty)
        #expect(pipeline.pendingByteCount == 2)

        pipeline.applySync(predictor: 500, stepIndex: 10)
        #expect(pipeline.pendingByteCount == 0)
        let out = pipeline.ingestAudioPacket(Data([0x12, 0x34, 0x56, 0x78, 0x9A]))
        #expect(out.count == 8)
        #expect(out.allSatisfy { $0 >= -1.0 && $0 <= 1.0 })
        #expect(pipeline.pendingByteCount == 1)

        pipeline.configure(frameSize: 6, lowNibbleFirst: true)
        #expect(pipeline.frameSize == 6 && pipeline.lowNibbleFirst)
        pipeline.resetStream()
        #expect(pipeline.pendingByteCount == 0)
        #expect(RemoteATVVAudioDecoder.smoothThreePoint([10, 20]) == [10, 20])
        #expect(RemoteATVVAudioDecoder.smoothThreePoint([0, 400, 0]) == [0, 200, 0])

        #expect(RemoteATVVAudioDecoder.applyVoiceGain(0.05, gain: 8.0) == 0.4)
        let softPos = RemoteATVVAudioDecoder.applyVoiceGain(0.12, gain: 8.0)
        let softNeg = RemoteATVVAudioDecoder.applyVoiceGain(-0.12, gain: 8.0)
        #expect(softPos > 0.85 && softPos < 0.96 && softNeg < -0.85 && softNeg > -0.96)
        #expect(RemoteATVVAudioDecoder.applyVoiceGain(0.5, gain: 8.0) <= 1.0)
        #expect(RemoteATVVProtocol.defaultVoiceGain == 8.0)
    }

    @Test("BLE mic device integrates with MicrophoneSelectionResolver and RemoteConnectionStatus summaries")
    @MainActor
    func bleMicSelectionAndStatusSummaries() {
        let builtIn = AudioInputDeviceInfo(uid: "builtin", name: "Built-in", isBuiltIn: true, isDefault: true)
        let bleReady = AudioInputDeviceInfo.xiaomiRemoteBLE(name: "小米遥控器（BLE）", isAlive: true)
        let bleOffline = AudioInputDeviceInfo.xiaomiRemoteBLE(name: "小米遥控器（BLE）", isAlive: false)

        #expect(bleReady.isRemoteBLE && bleReady.isBluetooth)
        #expect(
            MicrophoneSelectionResolver.resolve(
                mode: .autoBuiltIn,
                selectedUID: nil,
                devices: [bleReady, builtIn]
            ).device?.uid == "builtin"
        )
        let specificReady = MicrophoneSelectionResolver.resolve(
            mode: .specific,
            selectedUID: AudioInputDeviceInfo.xiaomiRemoteBLEUID,
            devices: [builtIn, bleReady]
        )
        #expect(specificReady.device?.uid == AudioInputDeviceInfo.xiaomiRemoteBLEUID && !specificReady.didFallback)

        let specificOffline = MicrophoneSelectionResolver.resolve(
            mode: .specific,
            selectedUID: AudioInputDeviceInfo.xiaomiRemoteBLEUID,
            devices: [builtIn, bleOffline]
        )
        #expect(specificOffline.device?.uid == "builtin" && specificOffline.didFallback)

        let allStates: [RemoteAudioLinkState] = [
            .disabled, .bluetoothOff, .unauthorized, .searching, .connecting, .ready, .streaming, .failed
        ]
        for state in allStates {
            #expect(!state.title.isEmpty)
            let status = RemoteConnectionStatus(
                isDeviceConnected: state == .ready,
                audioLinkState: state,
                audioDeviceName: "小米遥控器",
                batteryPercent: 85
            )
            #expect(!status.audioSummaryText(enabled: true).isEmpty)
            #expect(status.isAudioReady == (state == .ready || state == .streaming))
        }
        #expect(RemoteConnectionStatus.disconnected.audioSummaryText(enabled: false).contains("无需虚拟声卡"))
        #expect(RemoteHardwareProfile.xiaomiRC003.displayName.contains("2 Pro"))
        #expect(AudioInputDeviceInfo.xiaomiRemoteBLE(isAlive: true).name.contains("2 Pro"))
    }

    @Test("IslandViewModel computes remote recording countdown and last-10s warning boundary")
    @MainActor
    func islandRemoteCountdownAndWarning() {
        let island = IslandViewModel()
        _ = island.beginPresentation(phase: .listeningCompact, geometry: nil)
        #expect(island.remainingRecordingSeconds == nil && !island.isRecordingLimitWarning)

        island.recordingTimeLimitSeconds = RemoteRecordingLimit.safeLimitSeconds
        island.elapsedSeconds = 0
        #expect(island.remainingRecordingSeconds == RemoteRecordingLimit.safeLimitSeconds)
        #expect(!island.isRecordingLimitWarning)

        island.elapsedSeconds = RemoteRecordingLimit.safeLimitSeconds - RemoteRecordingLimit.warningThresholdSeconds - 1
        #expect(!island.isRecordingLimitWarning)

        island.elapsedSeconds = RemoteRecordingLimit.safeLimitSeconds - RemoteRecordingLimit.warningThresholdSeconds
        #expect(island.remainingRecordingSeconds == RemoteRecordingLimit.warningThresholdSeconds)
        #expect(island.isRecordingLimitWarning && island.borderAlert == .warning)

        island.elapsedSeconds = RemoteRecordingLimit.safeLimitSeconds - RemoteRecordingLimit.criticalThresholdSeconds
        #expect(island.remainingRecordingSeconds == RemoteRecordingLimit.criticalThresholdSeconds)
        #expect(island.isRecordingLimitWarning && island.borderAlert == .critical)

        island.elapsedSeconds = RemoteRecordingLimit.safeLimitSeconds + 3
        #expect(island.remainingRecordingSeconds == 0 && island.borderAlert == .critical)

        island.recordingTimeLimitSeconds = nil
        island.noAudioWarning = true
        #expect(island.borderAlert == .warning)
        island.noAudioWarning = false
        island.isBatchFallback = true
        #expect(island.borderAlert == .warning)
        island.isBatchFallback = false
        let noticeGen = island.showTransientNotice("fallback")
        #expect(island.borderAlert == .warning)
        island.clearTransientNoticeIfCurrent(noticeGen)
        #expect(island.borderAlert == .none)
        island.spectrum = AudioSpectrumFrame(bands: [0, 0, 0, 0, 0, 0, 0], level: 0, isAudioAlive: false)
        #expect(island.borderAlert == .critical)

        island.phase = .refining
        #expect(!island.isRecordingLimitWarning && island.borderAlert == .none)

        _ = island.showFeedback(message: "err", tone: .error, geometry: nil)
        #expect(island.borderAlert == .critical)
        _ = island.showFeedback(message: "warn", tone: .warning, geometry: nil)
        #expect(island.borderAlert == .warning)
        _ = island.showFeedback(message: "done", tone: .info, geometry: nil)
        #expect(island.borderAlert == .none)
        #expect(island.recordingTimeLimitSeconds == nil && island.remainingRecordingSeconds == nil)
        island.phase = .hidden
        #expect(island.borderAlert == .none)
    }
}
