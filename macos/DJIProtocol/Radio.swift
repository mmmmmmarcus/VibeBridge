import Foundation

/// Incremental SPP demultiplexer for the original Mic Mini. The two framing
/// layers are independent of the boundaries of RFCOMM callbacks.
public struct Radio: Sendable {
    // First-generation SPP observation. An unreadable entry must still
    // count towards ambiguity, so the caller preserves nil channel IDs.
    public enum SerialService: Equatable, Sendable {
        case refresh, unsupported, open(UInt8)

        public static func select(_ ports: [UInt8?], canRefresh: Bool) -> Self {
            if ports.isEmpty && canRefresh { return .refresh }
            guard ports.count == 1, let port = ports[0], port == 12 else { return .unsupported }
            return .open(port)
        }
    }

    public enum Signal: Equatable, Sendable {
        case button(pressed: Bool, milliseconds: Int)
        case discontinuity(milliseconds: Int)
    }

    private var input: [UInt8] = []
    private var status: [UInt8] = []
    // A first-generation report spans 22 frames, one status byte every 5 ms.
    static let frameMS = 5
    static let reportFrames = 22
    public static let reportMS = frameMS * reportFrames
    private var previous: UInt8?
    private var lastControl: UInt8?
    private var synchronized = false
    private var elapsed = 0
    public private(set) var validReports = 0
    public private(set) var interruptions = 0
    public var bufferedBytes: Int { input.count + status.count }

    public init() {}

    /// The transport interleaves control bytes and encoded voice. Skip the
    /// payload entirely. Only CRC-checked button reports leave this parser.
    public mutating func ingest(_ data: Data, signal: (Signal) -> Void) {
        input.append(contentsOf: data)
        var cursor = 0
        defer { input.removeFirst(cursor) }
        while cursor < input.count {
            guard input[cursor] == 0xaa else {
                invalidate(signal)
                cursor += 1
                continue
            }
            guard input.count - cursor >= 3 else { return }
            let word = Int(input[cursor + 1]) * 256 + Int(input[cursor + 2])
            let frames = word >> 10
            guard frames <= 8 else {
                invalidate(signal)
                cursor += 1
                continue
            }
            let terminator = cursor + 3 + 125 * frames + (word & 0x3ff)
            guard terminator < input.count else { return }
            guard input[terminator] == 0xa5 else {
                invalidate(signal)
                cursor += 1
                continue
            }
            for i in 0..<frames {
                let base = cursor + 3 + 125 * i
                let number = input[base + 12]
                if let previous {
                    let step = number &- previous
                    if step == 0 {
                        // An exact repeat is harmless. Conflicting button
                        // data on a repeated sequence makes it ambiguous.
                        if input[base + 6] != 0x55 || input[base + 10] != 0x10 || lastControl != input[base + 11] {
                            invalidate(signal)
                        }
                        continue
                    }
                    if step != 1 { invalidate(signal) }
                }
                previous = number
                lastControl = input[base + 11]
                elapsed += Self.frameMS
                guard input[base + 6] == 0x55, input[base + 10] == 0x10 else {
                    invalidate(signal)
                    continue
                }
                collect(input[base + 11], signal)
            }
            cursor = terminator + 1
        }
    }

    private mutating func invalidate(_ signal: (Signal) -> Void) {
        status.removeAll(keepingCapacity: true)
        guard synchronized else { return }
        synchronized = false
        interruptions += 1
        signal(.discontinuity(milliseconds: elapsed))
    }

    private mutating func collect(_ byte: UInt8, _ signal: (Signal) -> Void) {
        if status.isEmpty, byte != 0x55 {
            // Checked reports are contiguous. A missed header invalidates
            // the in-flight gesture even if the next report has a good CRC.
            invalidate(signal)
            return
        }
        status.append(byte)
        guard status.count == Self.reportFrames else { return }
        if status[1] & 0x7f == UInt8(Self.reportFrames), status[7] == 1, status[8] == 0x77,
            status[12] <= 1, status[9] == Self.checksum(status[10...])
        {
            let pressed = status[12] == 1
            status.removeAll(keepingCapacity: true)
            synchronized = true
            validReports += 1
            signal(.button(pressed: pressed, milliseconds: elapsed))
        } else {
            // A candidate sync byte may itself have been in a payload.
            let suffix = Array(status.dropFirst().drop(while: { $0 != 0x55 }))
            invalidate(signal)
            status = suffix
        }
    }

    private static func checksum(_ payload: ArraySlice<UInt8>) -> UInt8 {
        var result: UInt8 = 0x77
        for octet in payload {
            result ^= octet
            for _ in 0..<8 {
                result = (result >> 1) ^ (result & 1 == 1 ? 0x8c : 0)
            }
        }
        return result
    }
}
