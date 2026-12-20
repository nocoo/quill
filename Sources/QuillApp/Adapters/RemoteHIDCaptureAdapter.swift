import Darwin
import Foundation
import IOKit
import IOKit.hid
import QuillCore

private enum MachMonotonicClock {
    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    static func milliseconds(fromMachTicks ticks: UInt64) -> Int64 {
        let numer = UInt64(timebase.numer)
        let denom = UInt64(timebase.denom == 0 ? 1 : timebase.denom)
        let nanos: UInt64
        if numer == denom {
            nanos = ticks
        } else {
            let scaled = Double(ticks) * Double(numer) / Double(denom)
            nanos = scaled.isFinite && scaled > 0 ? UInt64(min(scaled, Double(UInt64.max))) : 0
        }
        return Int64(clamping: nanos / 1_000_000)
    }

    static func nowMilliseconds() -> Int64 {
        milliseconds(fromMachTicks: mach_continuous_time())
    }
}

private final class HIDCaptureBox: @unchecked Sendable {
    private static let reportBufferSize = 64

    var active = true
    var tracker = RemoteButtonEdgeTracker()
    let queue: DispatchQueue
    let onEvent: @Sendable (RemoteButtonEvent) -> Void
    let onDevicePresenceChanged: @Sendable (Bool) -> Void
    private var deviceChannels: [UInt: IOHIDDevice] = [:]

    init(
        queue: DispatchQueue,
        onEvent: @escaping @Sendable (RemoteButtonEvent) -> Void,
        onDevicePresenceChanged: @escaping @Sendable (Bool) -> Void
    ) {
        self.queue = queue
        self.onEvent = onEvent
        self.onDevicePresenceChanged = onDevicePresenceChanged
    }

    // macOS 27 can stop delivering manager-level reports after UserKeyMapping is written.
    // Open a parallel GCD-scheduled per-device report channel and let RemoteButtonEdgeTracker deduplicate.
    func attachPerDeviceChannel(for matchedDevice: IOHIDDevice) {
        let key = UInt(bitPattern: Unmanaged.passUnretained(matchedDevice).toOpaque())
        guard deviceChannels[key] == nil else { return }
        let service = IOHIDDeviceGetService(matchedDevice)
        guard service != IO_OBJECT_NULL,
              let perDevice = IOHIDDeviceCreate(kCFAllocatorDefault, service) else {
            return
        }
        guard IOHIDDeviceOpen(perDevice, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else {
            return
        }
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: Self.reportBufferSize)
        buffer.initialize(repeating: 0, count: Self.reportBufferSize)
        let retainedSelf = Unmanaged.passRetained(self).toOpaque()
        let selfAddress = UInt(bitPattern: retainedSelf)
        let bufferAddress = UInt(bitPattern: buffer)
        nonisolated(unsafe) let retainedDevice = perDevice
        IOHIDDeviceRegisterInputReportWithTimeStampCallback(
            perDevice,
            buffer,
            Self.reportBufferSize,
            hidCaptureReportCallback,
            retainedSelf
        )
        IOHIDDeviceSetDispatchQueue(perDevice, queue)
        IOHIDDeviceSetCancelHandler(perDevice) {
            if let bufPtr = UnsafeMutablePointer<UInt8>(bitPattern: bufferAddress) {
                bufPtr.deinitialize(count: Self.reportBufferSize)
                bufPtr.deallocate()
            }
            if let ctxPtr = UnsafeMutableRawPointer(bitPattern: selfAddress) {
                Unmanaged<HIDCaptureBox>.fromOpaque(ctxPtr).release()
            }
            _ = retainedDevice
        }
        IOHIDDeviceActivate(perDevice)
        deviceChannels[key] = perDevice
    }

    func detachPerDeviceChannel(for removedDevice: IOHIDDevice) {
        let key = UInt(bitPattern: Unmanaged.passUnretained(removedDevice).toOpaque())
        guard let perDevice = deviceChannels.removeValue(forKey: key) else { return }
        IOHIDDeviceClose(perDevice, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDDeviceCancel(perDevice)
    }

    func detachAllPerDeviceChannels() {
        let devices = Array(deviceChannels.values)
        deviceChannels.removeAll()
        for perDevice in devices {
            IOHIDDeviceClose(perDevice, IOOptionBits(kIOHIDOptionsTypeNone))
            IOHIDDeviceCancel(perDevice)
        }
    }
}

private func hidCaptureMatchedCallback(
    context: UnsafeMutableRawPointer?,
    result: IOReturn,
    sender: UnsafeMutableRawPointer?,
    device: IOHIDDevice
) {
    guard result == kIOReturnSuccess, let context else { return }
    let box = Unmanaged<HIDCaptureBox>.fromOpaque(context).takeUnretainedValue()
    guard box.active else { return }
    box.attachPerDeviceChannel(for: device)
    box.onDevicePresenceChanged(true)
}

private func hidCaptureRemovedCallback(
    context: UnsafeMutableRawPointer?,
    result: IOReturn,
    sender: UnsafeMutableRawPointer?,
    device: IOHIDDevice
) {
    guard let context else { return }
    let box = Unmanaged<HIDCaptureBox>.fromOpaque(context).takeUnretainedValue()
    box.detachPerDeviceChannel(for: device)
    guard box.active else { return }
    let released = box.tracker.reset(at: MachMonotonicClock.nowMilliseconds())
    for event in released {
        box.onEvent(event)
    }
    box.onDevicePresenceChanged(false)
}

private let hidCaptureReportCallback: IOHIDReportWithTimeStampCallback = { ctx, res, _, _, id, buf, len, ts in
    guard res == kIOReturnSuccess, len > 0, let ctx else { return }
    let box = Unmanaged<HIDCaptureBox>.fromOpaque(ctx).takeUnretainedValue()
    guard box.active else { return }
    let data = Data(bytes: buf, count: len)
    guard let usages = RemoteHIDReportDecoder.decodeUsages(reportID: id, data: data) else {
        return
    }
    let timestampMs = MachMonotonicClock.milliseconds(fromMachTicks: ts)
    let events = box.tracker.ingest(usages: usages, timestampMs: timestampMs)
    for event in events {
        box.onEvent(event)
    }
}

// Captures raw HID input reports for all buttons on the Xiaomi remote using the modern
// DispatchQueue-based IOHIDManager lifecycle. Never prompts TCC automatically.
final class RemoteHIDCaptureAdapter: @unchecked Sendable {
    private let profile: RemoteHardwareProfile
    private let queue = DispatchQueue(label: "com.nocoo.quill.remote.hid.capture", qos: .userInteractive)
    private let stateLock = NSLock()
    private var activeManager: IOHIDManager?
    private var activeBox: HIDCaptureBox?

    init(profile: RemoteHardwareProfile = .xiaomiRC003) {
        self.profile = profile
    }

    static var isInputMonitoringGranted: Bool {
        IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
    }

    @discardableResult
    static func requestInputMonitoringAccess() -> Bool {
        IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
    }

    var isRunning: Bool {
        stateLock.withLock { activeManager != nil }
    }

    @discardableResult
    func start(
        onEvent: @escaping @Sendable (RemoteButtonEvent) -> Void,
        onDevicePresenceChanged: @escaping @Sendable (Bool) -> Void
    ) -> Bool {
        guard Self.isInputMonitoringGranted else { return false }
        return stateLock.withLock {
            if activeManager != nil { return true }
            let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
            let matching: [String: Any] = [
                kIOHIDVendorIDKey as String: profile.vendorID,
                kIOHIDProductIDKey as String: profile.productID
            ]
            IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)
            let openStatus = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
            guard openStatus == kIOReturnSuccess else {
                return false
            }

            let box = HIDCaptureBox(
                queue: queue,
                onEvent: onEvent,
                onDevicePresenceChanged: onDevicePresenceChanged
            )
            let boxPtr = Unmanaged.passRetained(box).toOpaque()
            let boxAddress = UInt(bitPattern: boxPtr)
            nonisolated(unsafe) let retainedManager = manager
            IOHIDManagerRegisterDeviceMatchingCallback(manager, hidCaptureMatchedCallback, boxPtr)
            IOHIDManagerRegisterDeviceRemovalCallback(manager, hidCaptureRemovedCallback, boxPtr)
            IOHIDManagerRegisterInputReportWithTimeStampCallback(manager, hidCaptureReportCallback, boxPtr)
            IOHIDManagerSetDispatchQueue(manager, queue)
            IOHIDManagerSetCancelHandler(manager) {
                if let ptr = UnsafeMutableRawPointer(bitPattern: boxAddress) {
                    Unmanaged<HIDCaptureBox>.fromOpaque(ptr).release()
                }
                _ = retainedManager
            }
            IOHIDManagerActivate(manager)
            activeManager = manager
            activeBox = box
            return true
        }
    }

    func stop() {
        let pair: (IOHIDManager, HIDCaptureBox)? = stateLock.withLock {
            guard let manager = activeManager, let box = activeBox else { return nil }
            activeManager = nil
            activeBox = nil
            return (manager, box)
        }
        guard let (manager, box) = pair else { return }
        nonisolated(unsafe) let closingManager = manager
        queue.async {
            box.active = false
            box.detachAllPerDeviceChannels()
            let held = box.tracker.reset(at: MachMonotonicClock.nowMilliseconds())
            for event in held {
                box.onEvent(event)
            }
            IOHIDManagerClose(closingManager, IOOptionBits(kIOHIDOptionsTypeNone))
            IOHIDManagerCancel(closingManager)
        }
    }

    deinit {
        stop()
    }
}
