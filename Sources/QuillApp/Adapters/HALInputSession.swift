import AudioToolbox
import CoreAudio
import Foundation
import QuillCore

final class HALInputSession: @unchecked Sendable {
    private static let maxFrames: UInt32 = 4_096

    private var audioUnit: AudioUnit?
    private var renderBuffer: UnsafeMutablePointer<Float32>?
    private var renderBufferCapacity: Int = 0
    private var downmixScratch: UnsafeMutablePointer<Float>
    private var channelCount: UInt32 = 1
    private var sampleRate: Double = 48_000
    private var activeRing: AudioRingBuffer?
    private var activeEpoch: UInt64 = 0

    private(set) var activeDeviceUID: String?
    private(set) var activeDeviceName: String?

    init(scratch: UnsafeMutablePointer<Float>) {
        self.downmixScratch = scratch
    }

    deinit {
        stopAndDispose()
    }

    struct StartReport: Sendable {
        let deviceUID: String?
        let deviceName: String?
        let didFallback: Bool
    }

    func start(
        mode: MicrophoneMode,
        selectedUID: String?,
        ring: AudioRingBuffer,
        sessionEpoch: UInt64
    ) throws -> StartReport {
        stopAndDispose()
        let devices = AudioInputDeviceManager.listInputDevices()
        let resolved = MicrophoneSelectionResolver.resolve(
            mode: mode,
            selectedUID: selectedUID,
            devices: devices
        )
        let targetID = resolved.device.flatMap { AudioInputDeviceManager.deviceID(forUID: $0.uid) }
            ?? AudioInputDeviceManager.defaultInputDeviceID()
        guard let targetID else {
            throw AudioCaptureStartError.invalidInputFormat
        }
        let unit = try createHALInputUnit()
        self.audioUnit = unit
        do {
            try bindInputDevice(targetID, to: unit)
            let format = try configureFormats(on: unit)
            guard format.mSampleRate > 0, format.mChannelsPerFrame > 0 else {
                throw AudioCaptureStartError.invalidInputFormat
            }
            self.sampleRate = format.mSampleRate
            self.channelCount = format.mChannelsPerFrame
            self.activeRing = ring
            self.activeEpoch = sessionEpoch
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
            let uid = AudioInputDeviceManager.deviceUID(for: actualID) ?? resolved.device?.uid
            let name = AudioInputDeviceManager.deviceName(for: actualID) ?? resolved.device?.name
            self.activeDeviceUID = uid
            self.activeDeviceName = name
            return StartReport(deviceUID: uid, deviceName: name, didFallback: resolved.didFallback)
        } catch {
            stopAndDispose()
            throw error
        }
    }

    func stopAndDispose() {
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
        activeDeviceUID = nil
        activeDeviceName = nil
    }

    private func createHALInputUnit() throws -> AudioUnit {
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

    private func bindInputDevice(_ deviceID: AudioDeviceID, to unit: AudioUnit) throws {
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

    private func configureFormats(on unit: AudioUnit) throws -> AudioStreamBasicDescription {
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

    private func allocateRenderBuffer(channels: UInt32) {
        let capacity = Int(Self.maxFrames) * Int(channels)
        let ptr = UnsafeMutablePointer<Float32>.allocate(capacity: capacity)
        ptr.initialize(repeating: 0, count: capacity)
        renderBuffer = ptr
        renderBufferCapacity = capacity
    }

    private func installRenderCallback(on unit: AudioUnit) throws {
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

    private func currentDeviceID(on unit: AudioUnit) -> AudioDeviceID? {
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
        guard status == noErr else { return status }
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
