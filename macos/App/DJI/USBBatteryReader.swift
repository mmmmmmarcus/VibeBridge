import Foundation
import IOUSBHost
import DJIProtocol
import os

/// Read only the vendor interface while a battery display is visible.
/// No USB configuration changes, device seizure, writes, or audio/HID access.
final class USBBatteryReader: Sendable {
    private static let queue = DispatchQueue(label: "com.vibebridge.dji.battery", qos: .utility)
    private let cancelled = OSAllocatedUnfairLock(initialState: false)
    private var stopped: Bool { cancelled.withLock { $0 } }
    let location: UInt32
    typealias Update = @MainActor @Sendable ([TransmitterBattery]?) -> Void

    init(location: UInt32) { self.location = location }

    func cancel() { cancelled.withLock { $0 = true } }

    func start(_ update: @escaping Update) {
        Self.queue.async { [weak self] in
            guard let self, !self.stopped else { return }
            try? self.read(update)
            guard !self.stopped else { return }
            // Another app may own the interface. Leave button handling alone.
            self.publish(nil, update)
            Self.queue.asyncAfter(deadline: .now() + 5) { [weak self] in self?.start(update) }
        }
    }

    private func publish(_ value: [TransmitterBattery]?, _ update: @escaping Update) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.stopped else { return }
            update(value)
        }
    }

    private func read(_ update: @escaping Update) throws {
        guard location != 0, let match = IOServiceMatching("IOUSBHostInterface") else { return }
        (match as NSMutableDictionary)[kIOPropertyMatchKey] = [
            "idVendor": Shutter.vendor, "idProduct": Shutter.product,
            "bInterfaceClass": 255, "bInterfaceSubClass": 240, "bInterfaceNumber": 6,
            "locationID": Int(location)
        ]
        let service = IOServiceGetMatchingService(kIOMainPortDefault, match)
        guard service != IO_OBJECT_NULL else { return }
        defer { IOObjectRelease(service) }
        let interface = try IOUSBHostInterface(__ioService: service, options: [], queue: nil, interestHandler: nil)
        defer { interface.destroy() }
        let pipe = try interface.copyPipe(withAddress: 0x86)
        guard let buffer = NSMutableData(length: 64) else { return }
        var parser = TransmitterBatteryParser()
        let opened = uptimeMS()
        var lastStatus = opened
        var previous: [TransmitterBattery]?
        while !stopped {
            var count = 0
            try pipe.__sendIORequest(with: buffer, bytesTransferred: &count, completionTimeout: 1.5)
            let now = uptimeMS()
            guard (1...64).contains(count), now - lastStatus < 3_500 else { return }
            // Discard the burst of old reports queued before the interface opened.
            guard now - opened >= 100,
                  let current = parser.ingest(Data(bytes: buffer.bytes, count: count)) else { continue }
            lastStatus = now
            if current != previous {
                previous = current
                publish(current, update)
            }
        }
    }
}
