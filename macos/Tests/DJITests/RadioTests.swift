import Foundation
import Testing
@testable import DJIProtocol

import RadioFixtures

private func replay(_ data: Data, chunk: Int) -> (Radio, [TapAction]) {
    var radio = Radio()
    var clicks = RadioClicks()
    var gestures: [TapAction] = []
    for position in stride(from: 0, to: data.count, by: chunk) {
        radio.ingest(data[position..<min(position + chunk, data.count)]) { signal in
            if let result = clicks.consume(signal) { gestures.append(result) }
        }
    }
    return (radio, gestures)
}

@Test(arguments: [0, 1, 2]) func fragmentedMessagesAndWraparound(version: Int) {
    let bits = "0100000001001000000010010010000000"
    let bytes = bits.flatMap { report($0 == "1", version: version) }
    for size in [1, 5, 8] {
        let data = packets(bytes, group: size)
        for width in [1, 3, 73, 997, data.count] {
            let (state, gestures) = replay(data, chunk: width)
            #expect(state.validReports == bits.count)
            #expect(state.bufferedBytes == 0)
            #expect(state.interruptions == 0)
            #expect(gestures == [.dictate, .send, .undo])
        }
    }
}

@Test func rejectsCorruptOrLostThirdPress() {
    let bits = "0100100100000000"
    for bad in [1, 4, 7] {
        var bytes = bits.flatMap { report($0 == "1") }
        bytes[22 * bad + 9] ^= 0x80
        let (state, gestures) = replay(packets(bytes), chunk: 91)
        #expect(state.interruptions == 1)
        #expect(gestures.isEmpty)
    }
    let data = packets(bits.flatMap { report($0 == "1") }, group: 1)
    let lost = 132 * (22 * 7 + 2)
    var broken = data
    broken.removeSubrange(lost..<(lost + 132))
    #expect(replay(broken, chunk: 117).1.isEmpty)
    var malformed = data
    malformed[lost + 131] = 0
    #expect(replay(malformed, chunk: 918).1.isEmpty)
}

@Test func staleOrAmbiguousReports() {
    for bits in ["10000000", "10010010000000", "0110010000000", "0100100", "01010101000000000"] {
        #expect(replay(packets(bits.flatMap { report($0 == "1") }), chunk: 41).1.isEmpty)
    }
}

@Test func boundedResynchronization() {
    var radio = Radio()
    radio.ingest(Data(repeating: 0xaa, count: 50_000)) { _ in Issue.record("spurious report") }
    #expect(radio.bufferedBytes < 2028)
    var events: [Radio.Signal] = []
    radio.ingest(packets(report(false))) { events.append($0) }
    #expect(events == [.button(pressed: false, milliseconds: 110)])
}

@Test func lossAtAnyPositionOfATripleNeverSends() {
    let reports = "01001001000000000"
    let data = packets(reports.flatMap { report($0 == "1") }, group: 1)
    // Remove one 5 ms audio/status frame at each position from the start of
    // the first pulse to the end of the third, or remove a whole pulse.
    for length in [1, 22] {
        for index in 22..<(22 * 8) {
            var damaged = data
            damaged.removeSubrange((132 * index)..<(132 * (index + length)))
            let (_, actions) = replay(damaged, chunk: 779)
            #expect(!actions.contains(.send), "lost \(length) frame(s) at \(index)")
        }
    }
}

@Test func duplicateAudioFramesDoNotAddTapsOrDelayDeadlines() {
    let bits = "010100000001010100000000"
    let data = packets(bits.flatMap { report($0 == "1") }, group: 1)
    var duplicates = Data()
    for offset in stride(from: 0, to: data.count, by: 132) {
        let frame = data[offset..<(offset + 132)]
        duplicates.append(frame)
        duplicates.append(frame)
    }
    let (state, actions) = replay(duplicates, chunk: 346)
    #expect(state.validReports == bits.count)
    #expect(state.interruptions == 0)
    #expect(actions == [.send, .undo])
}

@Test func conflictingDuplicateOrReorderedFrameInvalidatesDouble() {
    let bytes = packets("0100100000000000".flatMap { report($0 == "1") },group:1)
    for n in [22,42,61,83,106,120,155] {
        let start=132*n
        var frame = Data(bytes[start..<(start+132)])
        frame[14] ^= 1
        var duplicate = bytes
        duplicate.insert(contentsOf:frame,at:start+132)
        let (decoder, gestures) = replay(duplicate,chunk:75)
        #expect(decoder.interruptions > 0)
        #expect(!gestures.contains(.send))
        var reordered = bytes
        reordered.replaceSubrange(start..<(start+264),with:bytes[(start+132)..<(start+264)]+bytes[start..<(start+132)])
        #expect(!replay(reordered,chunk:281).1.contains(.send))
    }
}

@Test func wireEnvelopeIsBounded() {
    var radio = Radio()
    var envelope = packets([UInt8](repeating: 0, count: 8), group: 8)
    envelope.replaceSubrange(1..<3, with: [0x23, 0xff])
    envelope.insert(contentsOf: [UInt8](repeating: 0, count: 1020), at: envelope.count - 1)
    #expect(envelope.count == 2027)
    radio.ingest(envelope.dropLast()) { _ in Issue.record("Incomplete packet") }
    #expect(radio.bufferedBytes == 2026)
    radio.ingest(envelope.suffix(1)) { _ in Issue.record("Unexpected button") }
    #expect(radio.bufferedBytes == 0)
}

@Test func allProtectedSingleBitErrorsInvalidateStatus() {
    for version in 0...2 {
        for pressed in [true, false] {
            let good = report(pressed, version: version)
            for bit in 0..<(12 * 8) {
                var bad = good
                bad[10 + bit / 8] ^= UInt8(1 << (bit % 8))
                let (state, actions) = replay(packets(report(false) + bad), chunk: 201)
                #expect(state.validReports == 1)
                #expect(state.interruptions == 1)
                #expect(actions.isEmpty)
            }
        }
    }
}

@Test func voicePayloadBytesCannotAffectButtonEvents() {
    let bits = "01001000000000"
    var stream = packets(bits.flatMap { report($0 == "1") }, group: 1)
    for base in stride(from: 0, to: stream.count, by: 132) {
        // Fill the skipped payload with convincing framing and press bytes.
        for byte in 0..<111 { stream[base + 16 + byte] = [0xaa, 0x55, 1, 0xa5][byte % 4] }
    }
    let (radio, actions) = replay(stream, chunk: 53)
    #expect(radio.validReports == bits.count)
    #expect(radio.bufferedBytes == 0)
    #expect(actions == [.send])
}
