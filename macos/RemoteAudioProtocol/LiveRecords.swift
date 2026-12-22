import Foundation

/// PacketLogger replays buffered records first. Ignore history and partial lines,
/// including across midnight. Do not persist any Bluetooth traffic.
public struct LiveRecords {
    private var pending = Data()
    private var overflow = false
    private let start: Date
    private let format: DateFormatter
    private var live = false

    public init(start: Date = Date()) {
        self.start = start
        format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "MMM d HH:mm:ss.SSS yyyy"
    }

    public mutating func consume(_ bytes: Data, receive: (String) -> Void) {
        for part in bytes.split(separator: 10, omittingEmptySubsequences: false).dropLast() {
            append(part)
            defer { pending.removeAll(keepingCapacity: true); overflow = false }
            guard !overflow, let line = String(data: pending, encoding: .utf8) else { continue }
            if !live {
                let fields = line.split(separator: " ", maxSplits: 3)
                guard fields.count >= 3 else { continue }
                let year = Calendar.current.component(.year, from: Date())
                guard let date = format.date(from: fields.prefix(3).joined(separator: " ") + " \(year)"),
                      date >= start, date <= Date().addingTimeInterval(1) else { continue }
                live = true
            }
            if line.contains(" RECV ") { receive(line) }
        }
        let tail = bytes.lastIndex(of: 10).map { bytes.index(after: $0) } ?? bytes.startIndex
        append(bytes[tail...])
    }

    private mutating func append(_ bytes: Data) {
        if pending.count + bytes.count > 65536 { overflow = true }
        if !overflow { pending.append(bytes) }
    }
}
