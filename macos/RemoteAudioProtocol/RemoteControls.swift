import Foundation

package enum RemoteGeneration: String, Sendable, CaseIterable, Codable {
    /// 1st generation — A1513 / A1844, thin aluminum body with the black glass touch
    /// surface. Six buttons: Menu, TV/Home, Play/Pause, Siri, Volume Up, Volume Down.
    /// No Power button and no Mute button.
    case glassTouchSurface

    /// 2nd/3rd generation — A2540 / A2859, thicker body with the aluminum clickpad ring.
    /// Adds Power and Mute and moves Siri to the side of the remote.
    case aluminumClickpad

    /// Nothing is connected, or the interface set does not look like either family. Treated
    /// as the newer remote everywhere a decision is forced, because that path degrades
    /// gracefully on older hardware while the reverse does not.
    case unknown
}

/// Passive aluminum-remote FC reports. Wire layout documented by
/// https://github.com/azais-corentin/siri-remote/blob/main/src/decoder.rs
/// No HID/GATT ownership changes are needed alongside microphone capture.
package struct RemoteTextTouchFrame: Equatable, Sendable, Codable {
    package let sender: UInt64
    package let time: Date
    package let generation: RemoteGeneration
    package let count: Int
    package let x: Int
    package let y: Int

    package init(sender: UInt64, time: Date, generation: RemoteGeneration, count: Int, x: Int, y: Int) {
        self.sender = sender
        self.time = time
        self.generation = generation
        self.count = count
        self.x = x
        self.y = y
    }

    package static func decode(_ bytes: [UInt8], sender: UInt64, time: Date) -> Self? {
        guard [11, 18].contains(bytes.count), bytes[0] == 0x32 else { return nil }
        var points: [(Int, Int)] = []
        for offset in stride(from: 4, to: bytes.count, by: 7) {
            // Hover is the physical lift edge, often before the contact ellipse zeros.
            guard bytes[offset + 6] & 2 == 0,
                  bytes[offset + 3] != 0 || bytes[offset + 4] != 0 || bytes[offset + 5] != 0 else { continue }
            let packed = Int(bytes[offset]) | Int(bytes[offset + 1]) << 8 | Int(bytes[offset + 2]) << 16
            func signed(_ v: Int) -> Int { v & 0x800 == 0 ? v : v - 4096 }
            points.append((signed(packed & 0xfff), signed((packed >> 12) & 0xfff)))
        }
        return Self(sender: sender, time: time, generation: .aluminumClickpad, count: points.count,
                    x: points.first?.0 ?? 0, y: points.first?.1 ?? 0)
    }

    /// Black-glass A1513 touch reports arrive on the same 0x0023 ATT
    /// characteristic as voice. Only the documented 13/20-byte 0x32 reports
    /// reach this decoder, so 99-byte Opus frames cannot be mistaken for touch.
    package static func decodeGlass(_ bytes: [UInt8], sender: UInt64, time: Date) -> Self? {
        guard [13, 20].contains(bytes.count), bytes[2] == 0x32 else { return nil }
        var points: [(Int, Int)] = []
        for offset in stride(from: 6, to: bytes.count, by: 7) {
            // The black-glass firmware keeps byte 0 at one on its final lift
            // reports. The contact ellipse and pressure at offsets 3...5 of the
            // finger record are the reliable physical-contact edge instead.
            guard bytes[offset + 3] != 0 || bytes[offset + 4] != 0 || bytes[offset + 5] != 0 else { continue }
            // Keep coordinates on roughly the same raw scale as the aluminum
            // report so the shared travel and movement thresholds feel alike.
            let x = Int(bytes[offset]) + 255 * Int(bytes[offset + 1] & 0x07) - 230
            let wrappedY = (bytes[offset + 2] & 0x80 != 0
                            ? Int(bytes[offset + 2])
                            : Int(bytes[offset + 2]) + 255) - 188
            points.append((x, wrappedY * 15))
        }
        return Self(sender: sender, time: time, generation: .glassTouchSurface,
                    count: points.count, x: points.first?.0 ?? 0, y: points.first?.1 ?? 0)
    }
}

enum PacketLoggerLineRoute: Equatable, Sendable {
    case buttons
    case touch
    case irrelevant

    static func classify(_ line: String) -> Self {
        classifyASCII(line.utf8)
    }

    static func classify(_ bytes: Data.SubSequence) -> Self {
        classifyASCII(bytes)
    }

    private static func classifyASCII<S: Sequence>(_ bytes: S) -> Self where S.Element == UInt8 {
        var window: UInt64 = 0
        for byte in bytes {
            window = ((window << 8) | UInt64(byte)) & 0x00FF_FFFF_FFFF_FFFF
            switch window {
            case 0x20_31_42_20_33_39_20: return .buttons // " 1B 39 "
            case 0x20_31_42_20_32_33_20,               // " 1B 23 "
                 0x20_31_42_20_33_44_20: return .touch // " 1B 3D "
            default: break
            }
        }
        return .irrelevant
    }
}

/// Aluminum remote report FB: mute is bit 7, play/pause bit 8 in its HID
/// descriptor. Captured ATT characteristic 0039 carries that same 16-bit mask.
/// Old-remote 0023 reports are never interpreted as button masks; only their
/// narrowly framed 0x32 touch payloads are decoded by `touch` below.
package struct PacketLoggerButtonParser {
    package init() {}
    package struct Edge: Equatable, Sendable, Codable {
        package let button: String
        package let pressed: Bool
        package let sender: UInt64
        package let capturedAt: Date
        package let deviceLabel: String
    }
    private var masks: [UInt16: UInt16] = [:]
    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM d HH:mm:ss.SSS yyyy"
        return f
    }()

    package mutating func events(line: String, allowedLabels: Set<String>, now: Date) -> [Edge] {
        guard let split = line.range(of: " RECV ") else { return [] }
        let header = line[..<split.lowerBound].split(whereSeparator: { $0.isWhitespace })
        guard header.count >= 5 else { return [] }
        let label = header.dropFirst(3).dropLast().joined(separator: " ")
        guard allowedLabels.contains(label) else { return [] }
        let hex = line[split.upperBound...].split(whereSeparator: { $0.isWhitespace })
        guard hex.count == 13 else { return [] }
        let bytes = hex.compactMap { UInt8($0, radix: 16) }
        guard bytes.count == hex.count, bytes.count == 13,
              bytes[1] & 0xf0 == 0x20, Array(bytes[2...10]) == [9, 0, 5, 0, 4, 0, 0x1b, 0x39, 0] else { return [] }
        let handle = UInt16(bytes[0]) | UInt16(bytes[1] & 0x0f) << 8
        guard UInt16(header.last!.dropFirst(2), radix: 16) == handle else { return [] }
        let year = Calendar.current.component(.year, from: now)
        guard let stamp = formatter.date(from: "\(header[0]) \(header[1]) \(header[2]) \(year)"),
              now.timeIntervalSince(stamp) >= -0.03, now.timeIntervalSince(stamp) <= 3 else { return [] }
        let mask = UInt16(bytes[11]) | UInt16(bytes[12]) << 8
        let previous = masks[handle] ?? 0
        if masks.count > 16 { masks.removeAll() }
        masks[handle] = mask
        let edges: [Edge] = [("playPause", UInt16(0x100)), ("mute", UInt16(0x80)), ("back", UInt16(0x40)), ("tv", UInt16(0x01)), ("volumeUp", UInt16(0x02)), ("volumeDown", UInt16(0x04))].compactMap { button, bit in
            guard (previous ^ mask) & bit != 0 else { return nil }
            return Edge(button: button, pressed: mask & bit != 0,
                        sender: UInt64(handle) + 1, capturedAt: stamp, deviceLabel: label)
        }
        // One BLE report can contain multiple transitions. Establish the menu hold
        // before chord downs, and release it after them, regardless of descriptor order.
        func priority(_ edge: Edge) -> Int { edge.button == "mute" ? (edge.pressed ? 0 : 2) : 1 }
        return edges.sorted { priority($0) < priority($1) }
    }

    package func touch(line: String, allowedLabels: Set<String>, now: Date) -> RemoteTextTouchFrame? {
        guard let split = line.range(of: " RECV ") else { return nil }
        let header = line[..<split.lowerBound].split(whereSeparator: { $0.isWhitespace })
        guard header.count >= 5, allowedLabels.contains(header.dropFirst(3).dropLast().joined(separator: " ")) else { return nil }
        let hex = line[split.upperBound...].split(whereSeparator: { $0.isWhitespace })
        // Only the two generations' documented touch frame sizes can reach the
        // decoder. Voice/media records do not need hex conversion or date parsing.
        guard [22, 29, 24, 31].contains(hex.count) else { return nil }
        let b = hex.compactMap { UInt8($0, radix: 16) }
        guard b.count == hex.count, b.count >= 11, b[1] & 0xf0 == 0x20,
              Int(b[2]) == b.count - 4, b[3] == 0, Int(b[4]) == b.count - 8,
              Array(b[5...8]) == [0, 4, 0, 0x1b] else { return nil }
        let handle = UInt16(b[0]) | UInt16(b[1] & 15) << 8
        guard UInt16(header.last!.dropFirst(2), radix: 16) == handle,
              let stamp = formatter.date(from: "\(header[0]) \(header[1]) \(header[2]) \(Calendar.current.component(.year, from: now))"),
              // PacketLogger's capture clock can lead the app's wall clock: live
              // records on this Mac arrived 80–93 ms "in the future". The former
              // 30 ms bound silently dropped every touch. Allow bounded clock skew
              // without widening stale replay acceptance or rewriting frame times
              // (batched frames must keep their original gesture intervals).
              now.timeIntervalSince(stamp) >= -0.18, now.timeIntervalSince(stamp) <= 0.18 else { return nil }
        let payload = Array(b[11...])
        switch (b[9], b[10]) {
        case (0x3d, 0):
            return RemoteTextTouchFrame.decode(payload, sender: UInt64(handle) + 1, time: stamp)
        case (0x23, 0):
            return RemoteTextTouchFrame.decodeGlass(payload, sender: UInt64(handle) + 1, time: stamp)
        default:
            return nil
        }
    }

}

package enum RemoteControlEvent: Codable, Sendable {
    case button(PacketLoggerButtonParser.Edge)
    case touch(RemoteTextTouchFrame)
}

extension PacketLoggerButtonParser {
    package mutating func controls(line: String, labels: Set<String>, now: Date) -> [RemoteControlEvent] {
        guard !labels.isEmpty else { return [] }
        switch PacketLoggerLineRoute.classify(line) {
        case .buttons: return events(line: line, allowedLabels: labels, now: now).map(RemoteControlEvent.button)
        case .touch:
            guard let frame = touch(line: line, allowedLabels: labels, now: now) else { return [] }
            return [.touch(frame)]
        case .irrelevant: return []
        }
    }
}
