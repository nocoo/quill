import Foundation

// Bounded FIFO pump on MainActor capping queued PCM to 640 KB (~20s @ 16kHz PCM16)
// and signaling overflow explicitly so realtime results never falsely claim .complete.
@MainActor
public final class SpeechOutboundPump {
    public static let defaultMaxQueuedBytes = 640_000

    private enum Event {
        case append(Data)
        case commitSegment
        case overflow
    }

    private let client: any RealtimeDictationClient
    private let maxQueuedBytes: Int
    private var queue: [Event] = []
    private var headIndex = 0
    private var queuedBytes = 0
    private var didSignalOverflow = false
    private var isCancelled = false
    private var isClosed = false
    private var drainTask: Task<Void, Never>?

    public init(
        client: any RealtimeDictationClient,
        maxQueuedBytes: Int = SpeechOutboundPump.defaultMaxQueuedBytes
    ) {
        self.client = client
        self.maxQueuedBytes = max(1, maxQueuedBytes)
    }

    public var currentQueuedBytes: Int { queuedBytes }
    public var overflowed: Bool { didSignalOverflow }

    public func enqueuePCM(_ data: Data) {
        guard !isCancelled, !isClosed, !data.isEmpty else { return }
        if queuedBytes + data.count > maxQueuedBytes {
            if !didSignalOverflow {
                didSignalOverflow = true
                queue.append(.overflow)
                startDrainIfNeeded()
            }
            return
        }
        queuedBytes += data.count
        queue.append(.append(data))
        startDrainIfNeeded()
    }

    public func enqueueCommitSegment() {
        guard !isCancelled, !isClosed else { return }
        queue.append(.commitSegment)
        startDrainIfNeeded()
    }

    public func flushAndStop() async {
        isClosed = true
        let task = drainTask
        await task?.value
    }

    public func cancel() {
        isCancelled = true
        isClosed = true
        queue.removeAll()
        headIndex = 0
        queuedBytes = 0
        drainTask?.cancel()
        drainTask = nil
    }

    private func startDrainIfNeeded() {
        guard drainTask == nil else { return }
        drainTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.drainLoop()
            self.drainTask = nil
        }
    }

    private func drainLoop() async {
        while !isCancelled && !Task.isCancelled {
            guard headIndex < queue.count else {
                queue.removeAll(keepingCapacity: true)
                headIndex = 0
                return
            }
            let event = queue[headIndex]
            headIndex += 1
            if headIndex >= 64 && headIndex * 2 >= queue.count {
                queue.removeFirst(headIndex)
                headIndex = 0
            }
            switch event {
            case .append(let data):
                queuedBytes = max(0, queuedBytes - data.count)
                await client.appendPCM(data)
            case .commitSegment:
                await client.commitSegment()
            case .overflow:
                await client.noteUpstreamBufferOverflow()
            }
        }
    }
}
