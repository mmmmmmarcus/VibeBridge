import Foundation
import RemoteAudioProtocol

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

/// One settings card per physical device. Keep the exact HID key for release and
/// the normalized, paired Bluetooth address for battery reads and link closure.
struct ConnectedRemote: Identifiable, Equatable, Sendable {
    let id: String
    let deviceKey: String
    let generation: RemoteGeneration
    let name: String
    let uniqueName: Bool

    var displayName: String {
        uniqueName ? name : "\(name.isEmpty ? "Siri Remote" : name) · \(id.suffix(4).uppercased())"
    }

    static func resolve(paired: [PairedBluetoothDevice], generations: [String: RemoteGeneration],
                        connected: Set<String>) -> [ConnectedRemote] {
        let keys = generations.keys.sorted()
        return paired.compactMap { device -> ConnectedRemote? in
            guard device.connected, let address = RemoteInterfaceRecovery.bluetoothAddress(device.address),
                  connected.contains(address),
                  let key = keys.first(where: { RemoteInterfaceRecovery.bluetoothAddress($0) == address }),
                  let generation = generations[key], generation != .unknown else { return nil }
            let unique = !device.name.isEmpty && paired.filter { $0.name == device.name }.count == 1
            return ConnectedRemote(id: address, deviceKey: key, generation: generation,
                                   name: device.name, uniqueName: unique)
        }.sorted { $0.id < $1.id }
    }
}
