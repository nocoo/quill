import Foundation
import IOKit
import IOKit.hid
import IOKit.hidsystem
import QuillCore

struct RemoteVoiceMappingApplyResult: Sendable, Equatable {
    let matchedServiceCount: Int
    let appliedServiceCount: Int

    var isApplied: Bool {
        matchedServiceCount > 0 && appliedServiceCount > 0
    }
}

private struct SavedVoiceMappingEntry {
    let entry: RemoteHIDKeyMappingEntry?
}

final class RemoteVoiceKeyMapper {
    private let profile: RemoteHardwareProfile
    private let mappingKey = kIOHIDUserKeyUsageMapKey as CFString
    private var originalVoiceEntries: [UInt64: SavedVoiceMappingEntry] = [:]

    init(profile: RemoteHardwareProfile = .xiaomiRC003) {
        self.profile = profile
    }

    func connectedServiceCount() -> Int {
        matchedServices().count
    }

    @discardableResult
    func apply(destinationUsage: UInt64) -> RemoteVoiceMappingApplyResult {
        let services = matchedServices()
        guard !services.isEmpty else {
            return RemoteVoiceMappingApplyResult(matchedServiceCount: 0, appliedServiceCount: 0)
        }
        let targetEntry = RemoteHIDKeyMappingEntry(
            source: profile.voiceKeySourceUsage,
            destination: destinationUsage
        )
        var appliedCount = 0
        for item in services {
            let current = readMappings(from: item.service)
            if originalVoiceEntries[item.registryID] == nil {
                let existing = current.first { $0.source == profile.voiceKeySourceUsage }
                originalVoiceEntries[item.registryID] = SavedVoiceMappingEntry(entry: existing)
            }
            let desired = RemoteKeyMappingPolicy.applying(targetEntry, to: current)
            // Write only the single function-key entry first so macOS 15+ never drops the table
            // if unrelated letter/punctuation entries exist on the same service.
            let singleAccepted = writeMappings([targetEntry], to: item.service)
            let mergedAccepted = desired.count == 1 ? singleAccepted : writeMappings(desired, to: item.service)
            if !mergedAccepted, singleAccepted {
                _ = writeMappings(current, to: item.service)
                continue
            }
            guard mergedAccepted else { continue }
            let readback = readMappings(from: item.service)
            if readback.contains(targetEntry) {
                appliedCount += 1
            }
        }
        return RemoteVoiceMappingApplyResult(
            matchedServiceCount: services.count,
            appliedServiceCount: appliedCount
        )
    }

    func restore() {
        guard !originalVoiceEntries.isEmpty else { return }
        let services = matchedServices()
        for item in services {
            guard let saved = originalVoiceEntries[item.registryID] else { continue }
            let current = readMappings(from: item.service)
            let restored = RemoteKeyMappingPolicy.restoring(
                original: saved.entry,
                forSource: profile.voiceKeySourceUsage,
                in: current
            )
            _ = writeMappings(restored, to: item.service)
        }
        originalVoiceEntries.removeAll()
    }

    private struct MatchedService {
        let registryID: UInt64
        let service: IOHIDServiceClient
        let client: IOHIDEventSystemClient
    }

    private func matchedServices() -> [MatchedService] {
        let client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
        guard let services = IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient] else {
            return []
        }
        return services.compactMap { service in
            guard matchesProfile(service),
                  let registryID = (IOHIDServiceClientGetRegistryID(service) as? NSNumber)?.uint64Value else {
                return nil
            }
            return MatchedService(registryID: registryID, service: service, client: client)
        }
    }

    private func matchesProfile(_ service: IOHIDServiceClient) -> Bool {
        let vendor = IOHIDServiceClientCopyProperty(service, kIOHIDVendorIDKey as CFString) as? NSNumber
        let product = IOHIDServiceClientCopyProperty(service, kIOHIDProductIDKey as CFString) as? NSNumber
        return vendor?.intValue == profile.vendorID && product?.intValue == profile.productID
    }

    private func readMappings(from service: IOHIDServiceClient) -> [RemoteHIDKeyMappingEntry] {
        let raw = IOHIDServiceClientCopyProperty(service, mappingKey) as? [[String: NSNumber]] ?? []
        return raw.compactMap { dict in
            guard let src = dict[RemoteHIDKeyMappingEntry.sourceKey]?.uint64Value,
                  let dst = dict[RemoteHIDKeyMappingEntry.destinationKey]?.uint64Value else {
                return nil
            }
            return RemoteHIDKeyMappingEntry(source: src, destination: dst)
        }
    }

    private func writeMappings(
        _ entries: [RemoteHIDKeyMappingEntry],
        to service: IOHIDServiceClient
    ) -> Bool {
        let payload: [[String: NSNumber]] = entries.map { entry in
            [
                RemoteHIDKeyMappingEntry.sourceKey: NSNumber(value: entry.source),
                RemoteHIDKeyMappingEntry.destinationKey: NSNumber(value: entry.destination)
            ]
        }
        return IOHIDServiceClientSetProperty(service, mappingKey, payload as CFArray)
    }
}

private final class ServiceWatcherBox: @unchecked Sendable {
    var active = true
    let onEvent: @Sendable (Bool) -> Void

    init(onEvent: @escaping @Sendable (Bool) -> Void) {
        self.onEvent = onEvent
    }
}

private func serviceMatchedCallback(refCon: UnsafeMutableRawPointer?, iterator: io_iterator_t) {
    var count = 0
    while case let service = IOIteratorNext(iterator), service != IO_OBJECT_NULL {
        IOObjectRelease(service)
        count += 1
    }
    guard count > 0, let refCon else { return }
    let box = Unmanaged<ServiceWatcherBox>.fromOpaque(refCon).takeUnretainedValue()
    if box.active {
        box.onEvent(true)
    }
}

private func serviceTerminatedCallback(refCon: UnsafeMutableRawPointer?, iterator: io_iterator_t) {
    var count = 0
    while case let service = IOIteratorNext(iterator), service != IO_OBJECT_NULL {
        IOObjectRelease(service)
        count += 1
    }
    guard count > 0, let refCon else { return }
    let box = Unmanaged<ServiceWatcherBox>.fromOpaque(refCon).takeUnretainedValue()
    if box.active {
        box.onEvent(false)
    }
}

// Watches IORegistry attach/detach for the remote HID event service without opening the HID
// device or requiring Input Monitoring permission.
final class RemoteServiceLifecycleWatcher: @unchecked Sendable {
    private let profile: RemoteHardwareProfile
    private let queue = DispatchQueue(label: "com.nocoo.quill.remote.lifecycle", qos: .utility)
    private let onServiceChange: @Sendable (Bool) -> Void
    private var notificationPort: IONotificationPortRef?
    private var matchedIterator: io_iterator_t = IO_OBJECT_NULL
    private var terminatedIterator: io_iterator_t = IO_OBJECT_NULL
    private var retainedBox: UnsafeMutableRawPointer?

    init(
        profile: RemoteHardwareProfile = .xiaomiRC003,
        onServiceChange: @escaping @Sendable (Bool) -> Void
    ) {
        self.profile = profile
        self.onServiceChange = onServiceChange
    }

    func start() {
        queue.async { [weak self] in
            self?.startLocked()
        }
    }

    func stop() {
        queue.sync {
            stopLocked()
        }
    }

    deinit {
        stopLocked()
    }

    private func startLocked() {
        guard notificationPort == nil else { return }
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        IONotificationPortSetDispatchQueue(port, queue)
        let box = ServiceWatcherBox(onEvent: onServiceChange)
        let boxPtr = Unmanaged.passRetained(box).toOpaque()

        var matchIter: io_iterator_t = IO_OBJECT_NULL
        let matchStatus = IOServiceAddMatchingNotification(
            port,
            kIOMatchedNotification,
            makeMatchingDictionary(),
            serviceMatchedCallback,
            boxPtr,
            &matchIter
        )
        var termIter: io_iterator_t = IO_OBJECT_NULL
        let termStatus = IOServiceAddMatchingNotification(
            port,
            kIOTerminatedNotification,
            makeMatchingDictionary(),
            serviceTerminatedCallback,
            boxPtr,
            &termIter
        )
        guard matchStatus == KERN_SUCCESS, termStatus == KERN_SUCCESS else {
            if matchIter != IO_OBJECT_NULL { IOObjectRelease(matchIter) }
            if termIter != IO_OBJECT_NULL { IOObjectRelease(termIter) }
            IONotificationPortDestroy(port)
            Unmanaged<ServiceWatcherBox>.fromOpaque(boxPtr).release()
            return
        }
        notificationPort = port
        matchedIterator = matchIter
        terminatedIterator = termIter
        retainedBox = boxPtr
        drainIterator(matchIter)
        drainIterator(termIter)
    }

    private func stopLocked() {
        let boxPtr = retainedBox
        retainedBox = nil
        if let boxPtr {
            Unmanaged<ServiceWatcherBox>.fromOpaque(boxPtr).takeUnretainedValue().active = false
        }
        if matchedIterator != IO_OBJECT_NULL {
            IOObjectRelease(matchedIterator)
            matchedIterator = IO_OBJECT_NULL
        }
        if terminatedIterator != IO_OBJECT_NULL {
            IOObjectRelease(terminatedIterator)
            terminatedIterator = IO_OBJECT_NULL
        }
        if let port = notificationPort {
            IONotificationPortDestroy(port)
            notificationPort = nil
        }
        if let boxPtr {
            let address = UInt(bitPattern: boxPtr)
            queue.async {
                if let ptr = UnsafeMutableRawPointer(bitPattern: address) {
                    Unmanaged<ServiceWatcherBox>.fromOpaque(ptr).release()
                }
            }
        }
    }

    private func makeMatchingDictionary() -> CFMutableDictionary {
        let dict = IOServiceMatching("IOHIDEventService") as NSMutableDictionary
        dict[kIOHIDVendorIDKey] = NSNumber(value: profile.vendorID)
        dict[kIOHIDProductIDKey] = NSNumber(value: profile.productID)
        return dict as CFMutableDictionary
    }

    private func drainIterator(_ iterator: io_iterator_t) {
        while case let service = IOIteratorNext(iterator), service != IO_OBJECT_NULL {
            IOObjectRelease(service)
        }
    }
}
