import CoreAudio
import Foundation
import IOKit
import IOKit.hid
import DJIProtocol

/// Scope the HID manager to the unique USB port and consumer-control
/// collection. Input value filters alone do not limit exclusive access.
@MainActor
final class USB {
    enum State: Equatable { case off, waiting, needsAccess, busy, live }
    enum Inventory: Equatable {
        case missing, multiple, single(location: UInt32?, entryID: UInt64)

        // A port can be reused between inventory polls. The registry ID
        // distinguishes a physical replug even at the same location.
        var entryID: UInt64? {
            if case let .single(_, id) = self { return id }
            return nil
        }
        var attached: Bool {
            if case .single = self { return true }
            return false
        }
    }
    struct Disconnect {
        private var excluded: UInt64?

        mutating func release(_ inventory: Inventory) { excluded = inventory.entryID }

        func excludes(_ inventory: Inventory) -> Bool {
            excluded != nil && inventory.entryID == excluded
        }
    }

    var changed: () -> Void = {}
    var invalidTime: () -> Void = {}
    private var location: UInt32?
    var edge: (Bool, Int) -> Void = { _, _ in }
    private var manager: IOHIDManager?
    private var source: IOHIDDevice?
    private var shutter = Shutter()
    private var retryAt = 0
    var checkAt: Int? { state == .busy ? retryAt : nil }
    private(set) var state: State = .off {
        didSet { if oldValue != state { changed() } }
    }

    static var allowed: Bool {
        IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
    }

    static var needsPrompt: Bool {
        IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeUnknown
    }

    static func request() { _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent) }

    static var inventory: Inventory {
        guard let description = IOServiceMatching("IOUSBHostDevice") else { return .missing }
        (description as NSMutableDictionary)[kIOPropertyMatchKey] = [
            "idVendor": Shutter.vendor, "idProduct": Shutter.product
        ]
        var iterator: io_iterator_t = IO_OBJECT_NULL
        guard IOServiceGetMatchingServices(kIOMainPortDefault, description, &iterator) == KERN_SUCCESS else {
            return .missing
        }
        defer { IOObjectRelease(iterator) }
        let first = IOIteratorNext(iterator)
        guard first != IO_OBJECT_NULL else { return .missing }
        defer { IOObjectRelease(first) }
        let another = IOIteratorNext(iterator)
        if another != IO_OBJECT_NULL { IOObjectRelease(another); return .multiple }
        let port = IORegistryEntryCreateCFProperty(
            first, "locationID" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber
        var entryID: UInt64 = 0
        guard IOIteratorIsValid(iterator) != 0,
              IORegistryEntryGetRegistryEntryID(first, &entryID) == KERN_SUCCESS else { return .missing }
        return .single(location: port?.uint32Value == 0 ? nil : port?.uint32Value, entryID: entryID)
    }

    func refresh(_ inventory: Inventory) {
        guard case .single(let port?, _) = inventory, port != 0 else { stop(.waiting); return }
        if let location, location != port { stop(.waiting) }
        guard Self.allowed else { stop(.needsAccess); return }
        guard uptimeMS() >= retryAt else { return }
        // A callback can report an error after IOHIDManagerOpen succeeded.
        // Tear that manager down outside its callback before trying again.
        if state == .busy, manager != nil { stop(.waiting) }
        guard manager == nil else { return }
        let m = IOHIDManagerCreate(kCFAllocatorDefault, 0)
        IOHIDManagerSetDeviceMatching(
            m,
            [
                kIOHIDVendorIDKey: Shutter.vendor, kIOHIDProductIDKey: Shutter.product,
                kIOHIDPrimaryUsagePageKey: 12, kIOHIDPrimaryUsageKey: 1,
                kIOHIDTransportKey: "USB", kIOHIDLocationIDKey: port,
            ] as CFDictionary)
        IOHIDManagerSetInputValueMatchingMultiple(
            m,
            [0xe9, 0xea].map {
                [kIOHIDElementUsagePageKey: 12, kIOHIDElementUsageKey: $0]
            } as CFArray)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(
            m,
            { context, result, _, device in
                guard let context else { return }
                MainActor.assumeIsolated {
                    let usb = Unmanaged<USB>.fromOpaque(context).takeUnretainedValue()
                    guard usb.manager != nil, usb.source == nil else { return }
                    guard result == kIOReturnSuccess else { usb.failed(); return }
                    usb.source = device
                    usb.state = .live
                }
            }, context)
        IOHIDManagerRegisterDeviceRemovalCallback(
            m,
            { context, _, _, device in
                guard let context else { return }
                MainActor.assumeIsolated {
                    let usb = Unmanaged<USB>.fromOpaque(context).takeUnretainedValue()
                    guard usb.source == device else { return }
                    usb.source = nil
                    usb.shutter = Shutter()
                    usb.state = .waiting
                }
            }, context)
        IOHIDManagerRegisterInputValueCallback(
            m,
            { context, result, _, value in
                guard let context else { return }
                MainActor.assumeIsolated {
                    let usb = Unmanaged<USB>.fromOpaque(context).takeUnretainedValue()
                    guard usb.manager != nil else { return }
                    guard result == kIOReturnSuccess else { usb.failed(); return }
                    usb.handle(value)
                }
            }, context)
        location = port
        manager = m
        state = .waiting
        IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        guard IOHIDManagerOpen(m, IOOptionBits(kIOHIDOptionsTypeSeizeDevice)) == kIOReturnSuccess else {
            stop(.busy)
            retryAt = uptimeMS() + 3_000
            return
        }
    }

    private func failed() {
        retryAt = uptimeMS() + 3_000
        state = .busy
    }

    private func handle(_ value: IOHIDValue) {
        let element = IOHIDValueGetElement(value)
        guard state == .live, IOHIDElementGetDevice(element) == source else { return }
        let page = IOHIDElementGetUsagePage(element)
        let usage = IOHIDElementGetUsage(element)
        if let pressed = shutter.edge(page: page, usage: usage, pressed: IOHIDValueGetIntegerValue(value) != 0) {
            let ticks = IOHIDValueGetTimeStamp(value)
            guard ticks != 0 else { invalidTime(); return }
            let ms = Int(AudioConvertHostTimeToNanos(ticks) / 1_000_000)
            edge(pressed, ms)
        }
    }

    func stop(_ reason: State = .off) {
        retryAt = 0
        if let manager {
            self.manager = nil
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        location = nil
        source = nil
        shutter = Shutter()
        state = reason
    }
}
