import AppKit
import XCTest
import RemoteAudioProtocol
@testable import VibeBridge

final class BridgeTests: XCTestCase {
    @MainActor func testDeviceTitlesFitOnOneLineWithoutShrinkingSettingsPane() {
        let insets = 4 * SettingsMetrics.md + SettingsMetrics.rowIcon + 2 * SettingsMetrics.lg
        let available = SettingsMetrics.sidebarWidth - insets
        let font = NSFont.preferredFont(forTextStyle: .body)
        for tab in SettingsTab.deviceTabs {
            XCTAssertFalse(tab.title.contains("\n"))
            let width = (tab.title as NSString).size(withAttributes: [.font: font]).width
            XCTAssertLessThanOrEqual(ceil(width), available, tab.title)
        }
        XCTAssertEqual(SettingsWindowController.size.width - SettingsMetrics.sidebarWidth, 530)
    }

    func testPrefersVibeBridgeAndFallsBackToBlackHole() {
        let physical = AudioRoute(name: "MacBook Pro Speakers", uid: "builtin")
        let blackhole = AudioRoute(name: "BlackHole 2ch", uid: "BlackHole2ch_UID")
        let bridge = AudioRoute(name: "VibeBridge", uid: "VibeBridge_UID")
        XCTAssertNil(AudioRoute.preferred([physical, .init(name: bridge.name, uid: "builtin"),
                                           .init(name: "Other", uid: bridge.uid),
                                           .init(name: "Other", uid: "Other_UID")]))
        XCTAssertEqual(AudioRoute.preferred([physical, blackhole]), blackhole)
        XCTAssertEqual(AudioRoute.preferred([blackhole, bridge]), bridge)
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

extension BridgeTests {
    func testOnlyThirdPartySiriActionsAreOffered() {
        let choices = ButtonAction.allCases.filter(\.isAssignableToSiriButton)
        XCTAssertEqual(choices.map { HoldKey($0) }, [.space, .command, .option, .none])
        XCTAssertEqual(SettingsTab.allCases, [.remoteGlass, .remote, .soundcore, .dji, .about])
    }

    func testRemoteControlEventsRequireKnownSourceAndFreshPress() throws {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy MMM d HH:mm:ss.SSS"
        let now = try XCTUnwrap(format.date(from: "2026 Sep 25 01:37:55.330"))
        let line = "Sep 25 01:37:55.303 Siri Remote 0x004B RECV 4B 20 09 00 05 00 04 00 1B 39 00 00 01"
        var parser = PacketLoggerButtonParser()
        let labels: Set<String> = ["Siri Remote"]
        XCTAssertTrue(parser.controls(line: line, labels: ["Other"], now: now).isEmpty)
        XCTAssertTrue(parser.controls(line: line, labels: labels, now: now.addingTimeInterval(4)).isEmpty)
        let event = try XCTUnwrap(parser.controls(line: line, labels: labels, now: now).first)
        XCTAssertTrue(parser.controls(line: line, labels: labels, now: now).isEmpty)
        let payload = try JSONEncoder().encode(event)
        guard case .button(let edge) = try JSONDecoder().decode(RemoteControlEvent.self, from: payload) else {
            return XCTFail("Expected a button press")
        }
        XCTAssertTrue(edge.pressed)
        XCTAssertEqual(edge.button, "playPause")
    }
}
