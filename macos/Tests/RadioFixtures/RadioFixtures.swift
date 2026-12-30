import Foundation

// Report bytes published by jtc268 and MicFlow (see THIRD_PARTY_NOTICES.md).
// There is no captured voice in these fixtures.
private let reports = [
    (
        "55 16 05 2D 19 00 00 01 77 59 02 20 00 01 00 20 00 00 00 00 00 00",
        "55 16 05 2C 19 00 00 01 77 97 02 20 01 01 00 20 00 00 00 00 00 00"
    ),
    (
        "55 16 05 04 19 00 00 01 77 E6 00 00 00 05 00 08 00 00 00 00 00 00",
        "55 16 05 07 19 00 00 01 77 28 00 00 01 05 00 08 00 00 00 00 00 00"
    ),
    (
        "55 16 05 01 19 00 00 01 77 94 10 00 00 04 00 08 00 00 00 00 00 00",
        "55 16 05 08 19 00 00 01 77 5A 10 00 01 04 00 08 00 00 00 00 00 00"
    ),
]

public func report(_ down: Bool, version: Int = 1) -> [UInt8] {
    (down ? reports[version].1 : reports[version].0).split(separator: " ").map { UInt8($0, radix: 16)! }
}

public func packets(
    _ stream: [UInt8], group: Int = 5
) -> Data {
    var result = Data()
    for base in stride(from: 0, to: stream.count, by: group) {
        let count = min(group, stream.count - base)
        result.append(contentsOf: [0xaa, UInt8(count << 2), 3])
        for index in base..<(base + count) {
            result.append(contentsOf: [
                0, 0, 0, 0, 0, 0, 0x55, 0, 0, 0, 0x10, stream[index], UInt8(truncatingIfNeeded: index),
            ])
            result.append(contentsOf: repeatElement(UInt8(0), count: 111))
            result.append(0)
        }
        result.append(contentsOf: [0xaa, 0x55, 0xa5, 0xa5])
    }
    return result
}
