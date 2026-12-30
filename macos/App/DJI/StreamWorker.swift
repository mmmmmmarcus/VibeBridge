import Foundation
import DJIProtocol
import os

nonisolated func uptimeMS() -> Int { Int(ProcessInfo.processInfo.systemUptime * 1000) }

/// Parse only button status on a bounded queue. Never route or decode voice.
nonisolated final class StreamWorker: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.vibebridge.dji.radio", qos: .userInitiated)
    private let capacity = DispatchSemaphore(value: 32)
    private let overloaded = OSAllocatedUnfairLock(initialState: false)
    static let maxPacket = 65536
    private var radio = Radio()
    private var lastPacket: Int?
    private let deliver: @MainActor @Sendable (Event) -> Void
    enum Event: Sendable {
        case signal(Radio.Signal, arrived: Int)
        case stalled
    }

    init(deliver: @escaping @MainActor @Sendable (Event) -> Void) {
        self.deliver = deliver
    }

    private func publish(_ event: Event) {
        DispatchQueue.main.async { [deliver] in deliver(event) }
    }

    func receive(_ data: Data, at time: Int) {
        guard !data.isEmpty, data.count <= Self.maxPacket, capacity.wait(timeout: .now()) == .success else {
            // One discontinuity replaces an unbounded backlog. Retire all
            // already queued reports until the worker catches up.
            let notify = overloaded.withLock { flag in defer { flag = true }; return !flag }
            if notify {
                publish(.stalled)
                queue.async { [self] in
                    radio = Radio()
                    lastPacket = nil
                    overloaded.withLock { $0 = false }
                }
            }
            return
        }
        queue.async { [self] in
            defer { capacity.signal() }
            guard !overloaded.withLock({ $0 }) else { return }
            let late = abs(uptimeMS() - time) >= 170
            if late || lastPacket.map({ time - $0 > 260 }) == true {
                publish(.stalled)
                radio = Radio()
            }
            lastPacket = time
            guard !late else { return }
            radio.ingest(data) { signal in
                publish(.signal(signal, arrived: time))
            }
        }
    }
}
