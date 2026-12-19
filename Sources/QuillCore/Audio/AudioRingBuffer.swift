import Foundation
import ObjCAudioExceptionBridge

public struct AudioFrameHeader: Sendable, Equatable {
    public let seq: UInt64
    public let sessionEpoch: UInt64
    public let engineEpoch: UInt64
    public let sampleRate: Double
    public let channelCount: UInt16
    public let sampleCount: Int

    public init(
        seq: UInt64,
        sessionEpoch: UInt64,
        engineEpoch: UInt64,
        sampleRate: Double,
        channelCount: UInt16,
        sampleCount: Int
    ) {
        self.seq = seq
        self.sessionEpoch = sessionEpoch
        self.engineEpoch = engineEpoch
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.sampleCount = sampleCount
    }
}

public struct AudioRingFrame: Sendable, Equatable {
    public let header: AudioFrameHeader
    public let samples: [Float]

    public init(header: AudioFrameHeader, samples: [Float]) {
        self.header = header
        self.samples = samples
    }
}

// Pre-allocated lock-free SPSC ring using C11 acquire/release atomics for macOS 14+ compatibility.
// Full-ring policy strictly drops newest frame and never overwrites unread consumer slots.
public final class AudioRingBuffer: @unchecked Sendable {
    public let capacity: Int
    public let maxSamplesPerFrame: Int

    private let headers: UnsafeMutablePointer<AudioFrameHeader>
    private let sampleStorage: UnsafeMutablePointer<Float>
    private let writeSeqPtr: UnsafeMutablePointer<UInt64>
    private let readSeqPtr: UnsafeMutablePointer<UInt64>
    private let droppedNewPtr: UnsafeMutablePointer<UInt64>
    private let sessionEpochPtr: UnsafeMutablePointer<UInt64>
    private let engineEpochPtr: UnsafeMutablePointer<UInt64>

    public init(capacity: Int = 128, maxSamplesPerFrame: Int = 4_096) {
        precondition(capacity > 0, "AudioRingBuffer capacity must be positive")
        precondition(maxSamplesPerFrame > 0, "maxSamplesPerFrame must be positive")
        self.capacity = capacity
        self.maxSamplesPerFrame = maxSamplesPerFrame

        let emptyHeader = AudioFrameHeader(
            seq: 0,
            sessionEpoch: 0,
            engineEpoch: 0,
            sampleRate: 0,
            channelCount: 0,
            sampleCount: 0
        )
        headers = .allocate(capacity: capacity)
        headers.initialize(repeating: emptyHeader, count: capacity)

        sampleStorage = .allocate(capacity: capacity * maxSamplesPerFrame)
        sampleStorage.initialize(repeating: 0, count: capacity * maxSamplesPerFrame)

        writeSeqPtr = .allocate(capacity: 1)
        writeSeqPtr.initialize(to: 0)
        readSeqPtr = .allocate(capacity: 1)
        readSeqPtr.initialize(to: 0)
        droppedNewPtr = .allocate(capacity: 1)
        droppedNewPtr.initialize(to: 0)
        sessionEpochPtr = .allocate(capacity: 1)
        sessionEpochPtr.initialize(to: 1)
        engineEpochPtr = .allocate(capacity: 1)
        engineEpochPtr.initialize(to: 1)
    }

    deinit {
        headers.deinitialize(count: capacity)
        headers.deallocate()
        sampleStorage.deinitialize(count: capacity * maxSamplesPerFrame)
        sampleStorage.deallocate()
        writeSeqPtr.deallocate()
        readSeqPtr.deallocate()
        droppedNewPtr.deallocate()
        sessionEpochPtr.deallocate()
        engineEpochPtr.deallocate()
    }

    public var currentSessionEpoch: UInt64 {
        QuillAtomicLoadAcquireU64(sessionEpochPtr)
    }

    public var currentEngineEpoch: UInt64 {
        QuillAtomicLoadAcquireU64(engineEpochPtr)
    }

    public var droppedNewFrames: UInt64 {
        QuillAtomicLoadAcquireU64(droppedNewPtr)
    }

    public var writeSequence: UInt64 {
        QuillAtomicLoadAcquireU64(writeSeqPtr)
    }

    public var readSequence: UInt64 {
        QuillAtomicLoadAcquireU64(readSeqPtr)
    }

    @discardableResult
    public func writeFrame(
        samples: UnsafeBufferPointer<Float>,
        sampleRate: Double,
        channelCount: UInt16,
        sessionEpoch expectedSessionEpoch: UInt64? = nil
    ) -> Bool {
        let count = samples.count
        guard count > 0, count <= maxSamplesPerFrame, sampleRate > 0, channelCount > 0 else {
            return false
        }
        let sessionEpoch = expectedSessionEpoch ?? QuillAtomicLoadAcquireU64(sessionEpochPtr)
        if expectedSessionEpoch != nil, sessionEpoch != QuillAtomicLoadAcquireU64(sessionEpochPtr) {
            return false
        }
        let writeSeq = QuillAtomicLoadAcquireU64(writeSeqPtr)
        let readSeq = QuillAtomicLoadAcquireU64(readSeqPtr)
        if writeSeq &- readSeq >= UInt64(capacity) {
            _ = QuillAtomicFetchAddRelaxedU64(droppedNewPtr, 1)
            return false
        }

        let slot = Int(writeSeq % UInt64(capacity))
        let base = sampleStorage.advanced(by: slot * maxSamplesPerFrame)
        if let src = samples.baseAddress {
            base.update(from: src, count: count)
        }
        let engineEpoch = QuillAtomicLoadAcquireU64(engineEpochPtr)
        headers[slot] = AudioFrameHeader(
            seq: writeSeq,
            sessionEpoch: sessionEpoch,
            engineEpoch: engineEpoch,
            sampleRate: sampleRate,
            channelCount: channelCount,
            sampleCount: count
        )
        QuillAtomicStoreReleaseU64(writeSeqPtr, writeSeq &+ 1)
        return true
    }

    @discardableResult
    public func writeFrame(
        samples: [Float],
        sampleRate: Double,
        channelCount: UInt16,
        sessionEpoch: UInt64? = nil
    ) -> Bool {
        samples.withUnsafeBufferPointer { buffer in
            writeFrame(
                samples: buffer,
                sampleRate: sampleRate,
                channelCount: channelCount,
                sessionEpoch: sessionEpoch
            )
        }
    }

    public func readNext() -> AudioRingFrame? {
        let readSeq = QuillAtomicLoadAcquireU64(readSeqPtr)
        let writeSeq = QuillAtomicLoadAcquireU64(writeSeqPtr)
        guard readSeq < writeSeq else {
            return nil
        }
        let slot = Int(readSeq % UInt64(capacity))
        let header = headers[slot]
        let base = sampleStorage.advanced(by: slot * maxSamplesPerFrame)
        let copied = Array(UnsafeBufferPointer(start: base, count: header.sampleCount))
        QuillAtomicStoreReleaseU64(readSeqPtr, readSeq &+ 1)
        return AudioRingFrame(header: header, samples: copied)
    }

    public func drain(through sealedWriteSeq: UInt64? = nil, activeSessionEpoch: UInt64? = nil) -> [AudioRingFrame] {
        let limit = sealedWriteSeq ?? QuillAtomicLoadAcquireU64(writeSeqPtr)
        let epochFilter = activeSessionEpoch ?? QuillAtomicLoadAcquireU64(sessionEpochPtr)
        var frames: [AudioRingFrame] = []
        while QuillAtomicLoadAcquireU64(readSeqPtr) < limit {
            guard let frame = readNext() else { break }
            if frame.header.sessionEpoch == epochFilter {
                frames.append(frame)
            }
        }
        return frames
    }

    public func sealForFinish() -> (sealedWriteSeq: UInt64, sessionEpoch: UInt64) {
        (QuillAtomicLoadAcquireU64(writeSeqPtr), QuillAtomicLoadAcquireU64(sessionEpochPtr))
    }

    @discardableResult
    public func advanceSessionEpoch() -> UInt64 {
        QuillAtomicFetchAddRelaxedU64(sessionEpochPtr, 1) &+ 1
    }

    @discardableResult
    public func advanceEngineEpoch() -> UInt64 {
        QuillAtomicFetchAddRelaxedU64(engineEpochPtr, 1) &+ 1
    }
}
