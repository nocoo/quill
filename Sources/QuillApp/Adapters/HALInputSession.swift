import AudioToolbox
import CoreAudio
import Foundation
import QuillCore

final class HALInputSession: @unchecked Sendable {
    private static let maxFrames: UInt32 = 4_096
    private static let maxConsecutiveRenderErrors = 10

    struct StartReport: Sendable {
        let deviceUID: String?
        let deviceName: String?
        let didFallback: Bool
    }

    struct StartContext {
        let ring: AudioRingBuffer
        let sessionEpoch: UInt64
        let generation: UInt64
        let onInterrupt: (@Sendable (UInt64, String) -> Void)?
    }

    private let listenerQueue = DispatchQueue(label: "com.nocoo.quill.audio.hal.events", qos: .utility)
    private let listenerLock = NSLock()
    private var listenerEpoch: UInt64 = 0
    private var audioUnit: AudioUnit?
    private var monitoredDeviceID: AudioDeviceID?
    private var aliveListener: AudioObjectPropertyListenerBlock?
    private var rateListener: AudioObjectPropertyListenerBlock?
    private var boundNominalRate: Double = 0
    private var renderBuffer: UnsafeMutablePointer<Float32>?
    private var renderBufferCapacity: Int = 0
    private var downmixScratch: UnsafeMutablePointer<Float>
    private var channelCount: UInt32 = 1
    private var sampleRate: Double = 48_000
    private var activeRing: AudioRingBuffer?
    private var activeEpoch: UInt64 = 0
    private var activeGeneration: UInt64 = 0
    private var consecutiveRenderErrors = 0
    private var didReportRenderFailure = false
    private var onInterrupt: (@Sendable (UInt64, String) -> Void)?

    private(set) var activeDeviceUID: String?
    private(set) var activeDeviceName: String?

    init(scratch: UnsafeMutablePointer<Float>) {
        self.downmixScratch = scratch
    }

    deinit {
        stopAndDispose()
    }

    func start(
        mode: MicrophoneMode,
        selectedUID: String?,
        context: StartContext
    ) throws -> StartReport {
        stopAndDispose()
        let devices = AudioInputDeviceManager.listInputDevices()
        let ordered = MicrophoneSelectionResolver.orderedCandidates(
            mode: mode,
            selectedUID: selectedUID,
            devices: devices
        )
        let currentPID = getpid()
        var lastError: Error = AudioCaptureStartError.invalidInputFormat
        var attemptedAny = false
        for (index, candidate) in ordered.candidates.enumerated() {
            guard let targetID = AudioInputDeviceManager.deviceID(forUID: candidate.uid),
                  AudioInputDeviceManager.isDeviceAlive(targetID) else {
                continue
            }
            if let hogPID = AudioInputDeviceManager.hoggingPID(for: targetID), hogPID != currentPID {
                lastError = AudioCaptureStartError.engineStartFailed("麦克风正被其他应用独占")
                continue
            }
            attemptedAny = true
            do {
                return try startSingleDevice(
                    targetID: targetID,
                    fallbackCandidate: candidate,
                    didFallback: ordered.primaryMissed || index > 0,
                    context: context
                )
            } catch {
                lastError = error
                stopAndDispose()
            }
        }
        if !attemptedAny, let fallbackID = AudioInputDeviceManager.defaultInputDeviceID(),
           AudioInputDeviceManager.isDeviceAlive(fallbackID) {
            return try startSingleDevice(
                targetID: fallbackID,
                fallbackCandidate: nil,
                didFallback: ordered.primaryMissed,
                context: context
            )
        }
        throw lastError
    }

    func stopAndDispose() {
        // Remove HAL listeners before stopping/disposing AudioUnit to prevent AB-BA lock inversion.
        removeDeviceListeners()
        if let unit = audioUnit {
            AudioOutputUnitStop(unit)
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
            audioUnit = nil
        }
        if let renderBuffer {
            renderBuffer.deinitialize(count: renderBufferCapacity)
            renderBuffer.deallocate()
            self.renderBuffer = nil
            renderBufferCapacity = 0
        }
        activeRing = nil
        onInterrupt = nil
        activeDeviceUID = nil
        activeDeviceName = nil
        consecutiveRenderErrors = 0
        didReportRenderFailure = false
    }

    private static let renderCallback: AURenderCallback = { refCon, flags, timeStamp, bus, frames, _ in
        let session = Unmanaged<HALInputSession>.fromOpaque(refCon).takeUnretainedValue()
        return session.handleRender(
            ioActionFlags: flags,
            inTimeStamp: timeStamp,
            inBusNumber: bus,
            frameCount: frames
        )
    }

    private func handleRender(
        ioActionFlags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
        inTimeStamp: UnsafePointer<AudioTimeStamp>,
        inBusNumber: UInt32,
        frameCount: UInt32
    ) -> OSStatus {
        guard let unit = audioUnit,
              let renderBuffer,
              let ring = activeRing,
              frameCount > 0 else {
            return noErr
        }
        let clampedFrames = min(frameCount, Self.maxFrames)
        let channels = Int(channelCount)
        let byteSize = UInt32(Int(clampedFrames) * channels * MemoryLayout<Float32>.size)
        var bufferList = AudioBufferList(
            mNumberBuffers: 1,
            mBuffers: AudioBuffer(
                mNumberChannels: channelCount,
                mDataByteSize: byteSize,
                mData: UnsafeMutableRawPointer(renderBuffer)
            )
        )
        let status = AudioUnitRender(unit, ioActionFlags, inTimeStamp, inBusNumber, clampedFrames, &bufferList)
        guard status == noErr else {
            consecutiveRenderErrors += 1
            if consecutiveRenderErrors >= Self.maxConsecutiveRenderErrors, !didReportRenderFailure {
                didReportRenderFailure = true
                let cb = onInterrupt
                let gen = activeGeneration
                listenerQueue.async { cb?(gen, "麦克风信号中断 · 已自动收尾") }
            }
            return status
        }
        consecutiveRenderErrors = 0
        AudioDownmixer.downmixInterleaved(
            source: renderBuffer,
            channelCount: channels,
            frameCount: Int(clampedFrames),
            into: downmixScratch
        )
        let ptr = UnsafeBufferPointer(start: downmixScratch, count: Int(clampedFrames))
        _ = ring.writeFrame(
            samples: ptr,
            sampleRate: sampleRate,
            channelCount: UInt16(channels),
            sessionEpoch: activeEpoch
        )
        return noErr
    }
}

private extension HALInputSession {
    func startSingleDevice(
        targetID: AudioDeviceID,
        fallbackCandidate: AudioInputDeviceInfo?,
        didFallback: Bool,
        context: StartContext
    ) throws -> StartReport {
        let unit = try createHALInputUnit()
        self.audioUnit = unit
        try bindInputDevice(targetID, to: unit)
        let format = try configureFormats(on: unit)
        guard format.mSampleRate > 0, format.mChannelsPerFrame > 0 else {
            throw AudioCaptureStartError.invalidInputFormat
        }
        self.sampleRate = format.mSampleRate
        self.channelCount = format.mChannelsPerFrame
        self.boundNominalRate = AudioInputDeviceManager.nominalSampleRate(for: targetID) ?? format.mSampleRate
        self.activeRing = context.ring
        self.activeEpoch = context.sessionEpoch
        self.activeGeneration = context.generation
        self.consecutiveRenderErrors = 0
        self.didReportRenderFailure = false
        self.onInterrupt = context.onInterrupt
        allocateRenderBuffer(channels: format.mChannelsPerFrame)
        try installRenderCallback(on: unit)
        let initStatus = AudioUnitInitialize(unit)
        guard initStatus == noErr else {
            throw AudioCaptureStartError.engineStartFailed("AudioUnitInitialize (\(initStatus))")
        }
        let startStatus = AudioOutputUnitStart(unit)
        guard startStatus == noErr else {
            throw AudioCaptureStartError.engineStartFailed("AudioOutputUnitStart (\(startStatus))")
        }
        let actualID = currentDeviceID(on: unit) ?? targetID
        let uid = AudioInputDeviceManager.deviceUID(for: actualID) ?? fallbackCandidate?.uid
        let name = AudioInputDeviceManager.deviceName(for: actualID) ?? fallbackCandidate?.name
        self.activeDeviceUID = uid
        self.activeDeviceName = name
        installDeviceListeners(on: actualID, generation: context.generation, onInterrupt: context.onInterrupt)
        return StartReport(deviceUID: uid, deviceName: name, didFallback: didFallback)
    }

    func installDeviceListeners(
        on deviceID: AudioDeviceID,
        generation: UInt64,
        onInterrupt: (@Sendable (UInt64, String) -> Void)?
    ) {
        removeDeviceListeners()
        let token = listenerLock.withLock {
            listenerEpoch &+= 1
            return listenerEpoch
        }
        monitoredDeviceID = deviceID
        let expectedRate = boundNominalRate
        var aliveAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let aliveBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self, self.isListenerTokenActive(token),
                  !AudioInputDeviceManager.isDeviceAlive(deviceID) else { return }
            onInterrupt?(generation, "麦克风已断开 · 已自动收尾")
        }
        if AudioObjectAddPropertyListenerBlock(deviceID, &aliveAddr, listenerQueue, aliveBlock) == noErr {
            aliveListener = aliveBlock
        }
        var rateAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let rateBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self, self.isListenerTokenActive(token),
                  let newRate = AudioInputDeviceManager.nominalSampleRate(for: deviceID),
                  abs(newRate - expectedRate) > 1.0 else { return }
            onInterrupt?(generation, "麦克风采样率变化 · 已自动收尾")
        }
        if AudioObjectAddPropertyListenerBlock(deviceID, &rateAddr, listenerQueue, rateBlock) == noErr {
            rateListener = rateBlock
        }
    }

    func isListenerTokenActive(_ token: UInt64) -> Bool {
        listenerLock.withLock { listenerEpoch == token }
    }

    func removeDeviceListeners() {
        listenerLock.withLock { listenerEpoch &+= 1 }
        guard let deviceID = monitoredDeviceID else { return }
        if let aliveListener {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceIsAlive,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(deviceID, &addr, listenerQueue, aliveListener)
            self.aliveListener = nil
        }
        if let rateListener {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyNominalSampleRate,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(deviceID, &addr, listenerQueue, rateListener)
            self.rateListener = nil
        }
        monitoredDeviceID = nil
    }

    func createHALInputUnit() throws -> AudioUnit {
        var desc = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        guard let component = AudioComponentFindNext(nil, &desc) else {
            throw AudioCaptureStartError.engineStartFailed("HALOutput unavailable")
        }
        var instance: AudioUnit?
        let createStatus = AudioComponentInstanceNew(component, &instance)
        guard createStatus == noErr, let unit = instance else {
            throw AudioCaptureStartError.engineStartFailed("AudioComponentInstanceNew (\(createStatus))")
        }
        var enableInput: UInt32 = 1
        let inStatus = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_EnableIO,
            kAudioUnitScope_Input,
            1,
            &enableInput,
            UInt32(MemoryLayout<UInt32>.size)
        )
        var disableOutput: UInt32 = 0
        let outStatus = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_EnableIO,
            kAudioUnitScope_Output,
            0,
            &disableOutput,
            UInt32(MemoryLayout<UInt32>.size)
        )
        guard inStatus == noErr, outStatus == noErr else {
            AudioComponentInstanceDispose(unit)
            throw AudioCaptureStartError.engineStartFailed("EnableIO failed (\(inStatus)/\(outStatus))")
        }
        return unit
    }

    func bindInputDevice(_ deviceID: AudioDeviceID, to unit: AudioUnit) throws {
        var dev = deviceID
        let status = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &dev,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        guard status == noErr else {
            throw AudioCaptureStartError.engineStartFailed("CurrentDevice (\(status))")
        }
        var maxSlice = Self.maxFrames
        _ = AudioUnitSetProperty(
            unit,
            kAudioUnitProperty_MaximumFramesPerSlice,
            kAudioUnitScope_Global,
            0,
            &maxSlice,
            UInt32(MemoryLayout<UInt32>.size)
        )
    }

    func configureFormats(on unit: AudioUnit) throws -> AudioStreamBasicDescription {
        var nativeFormat = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let getStatus = AudioUnitGetProperty(
            unit,
            kAudioUnitProperty_StreamFormat,
            kAudioUnitScope_Input,
            1,
            &nativeFormat,
            &size
        )
        guard getStatus == noErr, nativeFormat.mSampleRate > 0, nativeFormat.mChannelsPerFrame > 0 else {
            throw AudioCaptureStartError.invalidInputFormat
        }
        let channels = nativeFormat.mChannelsPerFrame
        let bytesPerSample = UInt32(MemoryLayout<Float32>.size)
        var callbackFormat = AudioStreamBasicDescription(
            mSampleRate: nativeFormat.mSampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: bytesPerSample * channels,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerSample * channels,
            mChannelsPerFrame: channels,
            mBitsPerChannel: bytesPerSample * 8,
            mReserved: 0
        )
        let setStatus = AudioUnitSetProperty(
            unit,
            kAudioUnitProperty_StreamFormat,
            kAudioUnitScope_Output,
            1,
            &callbackFormat,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        )
        guard setStatus == noErr else {
            throw AudioCaptureStartError.engineStartFailed("StreamFormat (\(setStatus))")
        }
        return callbackFormat
    }

    func allocateRenderBuffer(channels: UInt32) {
        let capacity = Int(Self.maxFrames) * Int(channels)
        let ptr = UnsafeMutablePointer<Float32>.allocate(capacity: capacity)
        ptr.initialize(repeating: 0, count: capacity)
        renderBuffer = ptr
        renderBufferCapacity = capacity
    }

    func installRenderCallback(on unit: AudioUnit) throws {
        var callback = AURenderCallbackStruct(
            inputProc: Self.renderCallback,
            inputProcRefCon: Unmanaged.passUnretained(self).toOpaque()
        )
        let status = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_SetInputCallback,
            kAudioUnitScope_Global,
            0,
            &callback,
            UInt32(MemoryLayout<AURenderCallbackStruct>.size)
        )
        guard status == noErr else {
            throw AudioCaptureStartError.engineStartFailed("SetInputCallback (\(status))")
        }
    }

    func currentDeviceID(on unit: AudioUnit) -> AudioDeviceID? {
        var dev = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioUnitGetProperty(
            unit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &dev,
            &size
        )
        return status == noErr && dev != kAudioObjectUnknown ? dev : nil
    }
}
