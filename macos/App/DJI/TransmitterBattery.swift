import Foundation

struct TransmitterBattery: Equatable, Sendable, Identifiable {
    let id: Int
    let bars: Int
    let charging: Bool

    var symbol: String {
        if charging { return "battery.100percent.bolt" }
        switch bars {
        case 1: return "battery.0percent"
        case 2, 3: return "battery.25percent"
        case 4: return "battery.50percent"
        case 5, 6: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    var label: String {
        let level = "\(bars)/7"
        if charging { return level + " · Charging" }
        return bars <= 2 ? level + " · Low" : level
    }
}

/// Mic Mini receiver v2 status pushes on USB interface 6. A read can
/// contain partial frames, several frames, or unrelated device telemetry.
/// See https://github.com/ShadowBitBasher/DJI-Mic-Control/blob/main/PROTOCOL.md
struct TransmitterBatteryParser {
    private var pending: [UInt8] = []

    /// nil means no new reading. An empty array explicitly clears disconnected TXs.
    mutating func ingest(_ data: Data) -> [TransmitterBattery]? {
        pending.append(contentsOf: data)
        var latest: [TransmitterBattery]?
        var cursor = 0
        defer { pending.removeFirst(cursor) }
        while cursor + 2 <= pending.count {
            let size = Int(pending[cursor + 1])
            guard pending[cursor] == 0x55, [54, 86, 118].contains(size) else {
                cursor += 1
                continue
            }
            guard cursor + size <= pending.count else { break }
            let frame = Array(pending[cursor..<(cursor + size)])
            guard frame[2] == 4, frame[9...11].elementsEqual([0x5b, 3, 3]),
                  Int(frame[12]) == size - 16, Self.validCRC(frame) else {
                cursor += 1
                continue
            }
            cursor += size
            latest = Self.readings(frame)
        }
        return latest
    }

    private static func readings(_ frame: [UInt8]) -> [TransmitterBattery]? {
        var batteries: [TransmitterBattery] = []
        var mask = frame[44]
        for base in stride(from: 52, to: frame.count - 2, by: 32) {
            let id = Int(frame[base + 1])
            guard frame[base] == 2, frame[base + 5] == 26, (1...2).contains(id) else { return nil }
            let bit = UInt8(1 << (id - 1))
            guard mask & bit != 0 else { return nil }
            mask &= ~bit
            let flags = frame[base + 7]
            let gauge = Int((flags >> 2) & 7)
            // The wire scale is reversed. Zero has no established meaning.
            if gauge != 0 {
                batteries.append(.init(id: id, bars: 8 - gauge, charging: flags & 2 != 0))
            }
        }
        // During handover the mask can lead the corresponding slot by one tick.
        guard mask == 0 else { return nil }
        return batteries.sorted { $0.id < $1.id }
    }

    private static func validCRC(_ frame: [UInt8]) -> Bool {
        var crc: UInt16 = 0x3692
        for byte in frame {
            crc ^= UInt16(byte)
            for _ in 0..<8 {
                crc = (crc >> 1) ^ (crc & 1 == 0 ? 0 : 0x8408)
            }
        }
        return crc == 0
    }
}
