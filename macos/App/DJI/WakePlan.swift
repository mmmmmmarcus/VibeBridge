/// Absolute monotonic deadlines. Device and IO notifications are the normal
/// path. The slow inventory pass catches missed notifications. A live radio
/// gets a cheap heartbeat check without enumerating paired devices every time.
nonisolated struct WakePlan: Equatable {
    enum Work { case inventory, heartbeat }
    let work: Work
    let deadline: Int

    static func next(
        enabled: Bool, lastInventory: Int, searchingUSB: Bool, observing: Bool,
        heartbeat: Int? = nil, radioRetry: Int? = nil, usbRetry: Int? = nil
    ) -> Self? {
        guard enabled else { return nil }
        let safety = lastInventory + (observing ? (searchingUSB ? 2_000 : 30_000) : 1_000)
        let scan = [radioRetry, usbRetry].compactMap { $0 }.min().map { min(safety, $0) } ?? safety
        if let heartbeat, heartbeat < scan {
            return Self(work: .heartbeat, deadline: heartbeat)
        }
        return Self(work: .inventory, deadline: scan)
    }
}
