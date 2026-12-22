import Foundation
import XCTest
import RemoteAudioProtocol
@testable import VibeBridge

final class BridgeTests: XCTestCase {
    func testLoopbackOnlyAndLegacyCompatibility() {
        let physical = AudioRoute(name: "MacBook Pro Speakers", uid: "builtin")
        let blackhole = AudioRoute(name: "BlackHole 2ch", uid: "BlackHole2ch_UID")
        let legacy = AudioRoute(name: "vvhisper", uid: "vvhisper_UID")
        XCTAssertNil(AudioRoute.preferred([physical, .init(name: "VibeBridge", uid: "builtin")]))
        XCTAssertEqual(AudioRoute.preferred([physical, blackhole]), blackhole)
        XCTAssertEqual(AudioRoute.preferred([blackhole, legacy]), legacy)
        XCTAssertEqual(HoldKey.none.rawValue, "Audio only")
    }

    func testRejectReplayAndBufferSplitRecords() {
        let now = Date()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MMM d HH:mm:ss.SSS"
        let current = formatter.string(from: now)
        let stale = formatter.string(from: now.addingTimeInterval(-20))
        var stream = LiveRecords(start: now.addingTimeInterval(-1))
        var received = [String]()
        for part in ["Header\n\(stale) RECV 12\n\(current) RE", "CV 34\n\(current) SEND 56\n", "\(current) RECV 78\n"] {
            stream.consume(Data(part.utf8)) { received.append($0) }
        }
        XCTAssertEqual(received, ["\(current) RECV 34", "\(current) RECV 78"])
    }

    func testGainClampsAndIsIndependent() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(24, forKey: VoiceInputGain.key(.siriGlass))
        XCTAssertEqual(VoiceInputGain.load(.siriGlass, defaults: defaults).apply([1, -1, .nan]), [1, -1, 0])
        XCTAssertEqual(VoiceInputGain.load(.soundcore, defaults: defaults).decibels, 0)
        XCTAssertEqual(VoiceInputGain.load(.siriAluminum, defaults: defaults).decibels, 0)
    }

    func testSiriQueuePreservesBurstAndZeroFills() {
        var pcm = LivePCM(capacity: 960 * 100)
        let frames = (0..<50_000).map { Float($0) }
        pcm.append(frames)
        var output = [Float](repeating: -1, count: 51_000)
        output.withUnsafeMutableBufferPointer { pcm.render(into: $0) }
        XCTAssertEqual(Array(output.prefix(frames.count)), frames)
        XCTAssertTrue(output.suffix(1000).allSatisfy { $0 == 0 })
    }
}
