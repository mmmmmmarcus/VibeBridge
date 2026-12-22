import RemoteAudioProtocol
//
//  RemoteGeneration.swift
//  VibeBridge
//
//  Tells the two Siri Remote hardware families apart and captures every behavioral
//  difference between them in one place.
//

import Foundation

/// One HID interface as macOS presents it. macOS splits a HID-over-GATT remote into one
/// `IOHIDDevice` per top-level collection, so a single physical remote shows up as several
/// of these; classification therefore works on the whole set, never one interface.
struct RemoteInterfaceDescriptor: Equatable, Sendable {
    /// Identifies the *physical* remote. macOS reports the Bluetooth address here for
    /// wireless remotes and an Apple serial for one attached over Lightning.
    let deviceKey: String
    let productName: String?
    let productID: Int
    let transport: String?
    let usagePage: Int
    let usage: Int
    let maxInputReportSize: Int
    let maxFeatureReportSize: Int
    var hardwareRevision: String? = nil

    var isBluetooth: Bool {
        transport?.lowercased().contains("bluetooth") ?? false
    }
}

/// Shared idle duration for both remote families, measured independently per physical remote.
enum RemoteIdleTimeout: Int, CaseIterable, Sendable {
    case fiveMinutes = 300
    case fifteenMinutes = 900
    case thirtyMinutes = 1_800
    case never = 0

    // Keep the original key so upgrading also preserves the user's existing Never choice.
    static let defaultsKey = "firstGenerationIdleTimeoutSeconds"
    static let defaultValue: RemoteIdleTimeout = .fiveMinutes

    var title: String {
        switch self {
        case .fiveMinutes: return "After 5 Minutes"
        case .fifteenMinutes: return "After 15 Minutes"
        case .thirtyMinutes: return "After 30 Minutes"
        case .never: return "Never"
        }
    }

    var interval: TimeInterval? {
        self == .never ? nil : TimeInterval(rawValue)
    }

    static func load(from defaults: UserDefaults = .standard) -> RemoteIdleTimeout {
        guard defaults.object(forKey: defaultsKey) != nil,
              let value = RemoteIdleTimeout(rawValue: defaults.integer(forKey: defaultsKey)) else {
            return defaultValue
        }
        return value
    }
}

/// Per-physical-remote idle state. Interfaces for one remote arrive independently, so the
/// tracker keys by Bluetooth address and emits at most one disconnect request per idle period.
struct RemoteIdleTracker: Sendable {
    private struct Entry: Sendable {
        var lastActivity: TimeInterval
        var disconnectRequested = false
    }

    private var entries: [String: Entry] = [:]

    mutating func synchronize(deviceKeys: Set<String>, now: TimeInterval) {
        entries = entries.filter { deviceKeys.contains($0.key) }
        for key in deviceKeys where entries[key] == nil {
            entries[key] = Entry(lastActivity: now)
        }
    }

    mutating func recordActivity(deviceKey: String, now: TimeInterval) {
        entries[deviceKey] = Entry(lastActivity: now)
    }

    mutating func reset(now: TimeInterval) {
        for key in entries.keys {
            entries[key] = Entry(lastActivity: now)
        }
    }

    mutating func takeDueDisconnects(now: TimeInterval, timeout: TimeInterval?) -> [String] {
        guard let timeout else { return [] }
        var due: [String] = []
        for (key, entry) in entries where !entry.disconnectRequested && now - entry.lastActivity >= timeout {
            entries[key]?.disconnectRequested = true
            due.append(key)
        }
        return due.sorted()
    }

    func shouldKeepAlive(deviceKey: String) -> Bool {
        entries[deviceKey]?.disconnectRequested == false
    }

    var isEmpty: Bool { entries.isEmpty }
}

/// The two Siri Remote hardware families VibeBridge supports.
///
/// Button profiles differ by generation. Audio collection availability must also be checked
/// per physical device; report size alone is not a reliable generation discriminator.
extension RemoteGeneration {
    /// Unknown devices (including Lightning-only charging interfaces) must not be kept awake
    /// or disconnected by the idle policy merely because they resemble a remote.
    var supportsIdleConnectionManagement: Bool {
        self == .glassTouchSurface || self == .aluminumClickpad
    }

    var displayName: String {
        switch self {
        case .glassTouchSurface: return "1st-gen Siri Remote (glass touch surface)"
        case .aluminumClickpad: return "2nd/3rd-gen Siri Remote (aluminum clickpad)"
        case .unknown: return "Siri Remote (generation unknown)"
        }
    }

    var shortName: String {
        switch self {
        case .glassTouchSurface: return "1st-gen"
        case .aluminumClickpad: return "2nd/3rd-gen"
        case .unknown: return "unknown"
        }
    }

    /// Whether this remote has a physical Mute button. The 1st-gen remote does not, so its
    /// button profile moves the mute button's roles onto TV and Play/Pause.
    var hasMuteButton: Bool { self != .glassTouchSurface }

    /// Whether this remote has a physical Power button. The 1st-gen remote does not.
    var hasPowerButton: Bool { self != .glassTouchSurface }
}

extension RemoteGeneration {
    /// How the remote's microphone audio reaches us.
    enum MicrophoneTransport: String, Sendable {
        /// Prefer the dedicated Consumer/0x04 collection. This describes the attempted HID
        /// path, not proof that macOS delivers voice reports to user space.
        case directHIDAudioCollection

        /// Fallback for old remotes without a dedicated collection. The input handler checks
        /// actual collections first; confirmed hardware 0A00 also exposes Consumer/0x04.
        case hidReportSniffing
    }

    var microphoneTransport: MicrophoneTransport {
        switch self {
        case .glassTouchSurface: return .hidReportSniffing
        case .aluminumClickpad, .unknown: return .directHIDAudioCollection
        }
    }

    /// Smallest input report worth feeding to the audio parser. Button reports on the 1st-gen
    /// remote are 2–4 bytes; a 20 ms wideband Opus frame plus its length byte never is.
    static let minimumSniffedReportSize = 16
}

// MARK: - Button profile

extension RemoteGeneration {
    /// Resolve the configurable action for the physical source remote, including when both
    /// generations are connected. Keep the physical button name for release bookkeeping.
    func action(for button: String, defaultAction: ButtonAction, siriAction: ButtonAction) -> ButtonAction {
        if button == "siri" {
            return siriAction
        }
        return defaultAction
    }

    /// Buttons this remote does not have, so the menu can stop advertising them.
    var absentButtonKeys: Set<String> {
        switch self {
        case .glassTouchSurface: return ["mute", "power"]
        case .aluminumClickpad, .unknown: return []
        }
    }
}

// MARK: - Classification

extension RemoteGeneration {
    /// Report size is only a fallback: macOS also advertises 209-byte proxy reports on
    /// the physically confirmed black-glass remote (product 0x026D, hardware 0A00).
    static let largeReportThreshold = 64

    /// Classify one physical remote from all of its HID interfaces.
    static func classify(interfaces: [RemoteInterfaceDescriptor]) -> RemoteGeneration {
        // Lightning charging interfaces have no usable buttons, regardless of report size
        // or a recognized hardware revision. They must never become the active remote.
        let wireless = interfaces.filter { $0.isBluetooth }
        guard !wireless.isEmpty else { return .unknown }

        // Observed on the user's black-glass remote on 2026-09-13, including the 209-byte
        // Consumer audio collection. Do not generalize the revision to other product IDs.
        if wireless.contains(where: {
            $0.productID == 0x026D && $0.hardwareRevision?.uppercased() == "0A00"
        }) {
            return .glassTouchSurface
        }

        if wireless.contains(where: { $0.maxInputReportSize >= largeReportThreshold })
            || wireless.contains(where: { $0.maxFeatureReportSize >= largeReportThreshold }) {
            return .aluminumClickpad
        }
        return .glassTouchSurface
    }

    /// Classify every physical remote in a mixed interface list, keyed by `deviceKey`.
    static func classifyAll(
        interfaces: [RemoteInterfaceDescriptor]
    ) -> [String: RemoteGeneration] {
        Dictionary(grouping: interfaces, by: { $0.deviceKey })
            .mapValues { classify(interfaces: $0) }
    }

    /// The remote the app should treat as active when several are attached at once — which is
    /// the normal state while testing, with one remote paired over Bluetooth and another
    /// plugged in to charge. A wireless remote always wins; a cabled one is never usable.
    static func primary(interfaces: [RemoteInterfaceDescriptor]) -> RemoteGeneration {
        ranked(interfaces: interfaces).first?.generation ?? .unknown
    }

    /// The name macOS publishes for the same physical remote `primary` picks. HID's product
    /// string comes from the Bluetooth name — it is the string PacketLogger device labels are
    /// matched against — so this is what the user sees in Bluetooth settings, including a
    /// rename. A remote whose interfaces disagree, or report nothing, has no name to show.
    static func primaryName(interfaces: [RemoteInterfaceDescriptor]) -> String? {
        guard let device = ranked(interfaces: interfaces).first else { return nil }
        let names = Set(device.interfaces.compactMap { interface -> String? in
            let name = (interface.productName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? nil : name
        })
        return names.count == 1 ? names.first : nil
    }

    /// Attached remotes, best first: wireless over charging-only, then the richest interface
    /// set, then a stable tiebreak so the menu does not flip between two equal remotes.
    private static func ranked(
        interfaces: [RemoteInterfaceDescriptor]
    ) -> [(key: String, interfaces: [RemoteInterfaceDescriptor], generation: RemoteGeneration)] {
        Dictionary(grouping: interfaces, by: { $0.deviceKey })
            .map { (key: $0.key, interfaces: $0.value, generation: classify(interfaces: $0.value)) }
            .filter { $0.generation != .unknown }
            .sorted { left, right in
                let leftWireless = left.interfaces.contains { $0.isBluetooth }
                let rightWireless = right.interfaces.contains { $0.isBluetooth }
                if leftWireless != rightWireless { return leftWireless }
                if left.interfaces.count != right.interfaces.count {
                    return left.interfaces.count > right.interfaces.count
                }
                return left.key < right.key
            }
    }
}
