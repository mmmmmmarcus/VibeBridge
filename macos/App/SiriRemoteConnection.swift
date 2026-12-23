import Foundation

/// A value snapshot from macOS's paired devices. A sleeping remote can leave HID
/// services behind, so the live Bluetooth link is the authority for capture.
struct PairedBluetoothDevice: Equatable, Sendable {
    let address: String
    let name: String
    let connected: Bool
}

struct SiriRemoteConnection: Equatable {
    private(set) var addresses: Set<String> = []
    private(set) var labels: Set<String> = []

    init(paired: [PairedBluetoothDevice], hidKeys: Set<String>, disconnecting: Set<String>) {
        let hid = Set(hidKeys.compactMap(RemoteInterfaceRecovery.bluetoothAddress))
        let excluded = Set(disconnecting.compactMap(RemoteInterfaceRecovery.bluetoothAddress))
        let names = paired.map { String($0.name.prefix(17)) }
        for device in paired where device.connected {
            guard let address = RemoteInterfaceRecovery.bluetoothAddress(device.address),
                  !excluded.contains(address) else { continue }
            // Standard names work before HID opens. A renamed remote must match
            // the address of a wireless interface recognized by RemoteDetector.
            let name = device.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard hid.contains(address) || name.contains("siri remote") || name.contains("apple tv remote") else { continue }
            addresses.insert(address)
            let label = String(device.name.prefix(17))
            // PacketLogger truncates labels. Never attribute ambiguous button events.
            if !label.isEmpty && names.filter({ $0 == label }).count == 1 { labels.insert(label) }
        }
    }

    enum Action { case idle, start, stop, restart }

    func action(armed: Bool, speaking: Bool, ready: Bool,
                needsRecovery: Bool) -> Action {
        guard !addresses.isEmpty, ready else { return armed ? .stop : .idle }
        if !armed { return .start }
        return needsRecovery && !speaking ? .restart : .idle
    }
}
