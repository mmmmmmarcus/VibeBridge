import Foundation
import XCTest
import RemoteAudioProtocol

final class VoiceReleaseBufferTests: XCTestCase {
    func testIndependentDefaultsAndSliderRange() throws {
        let name = "VibeBridge.ReleaseBufferTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        for device in VoiceInputDevice.allCases {
            XCTAssertEqual(VoiceReleaseBuffer.load(device, defaults: defaults).effectiveDuration, 1)
        }
        defaults.set(false, forKey: VoiceInputDevice.siriGlass.enabledKey)
        defaults.set(0.7, forKey: VoiceInputDevice.soundcore.durationKey)
        XCTAssertEqual(VoiceReleaseBuffer.load(.siriGlass, defaults: defaults).effectiveDuration, 0)
        XCTAssertEqual(VoiceReleaseBuffer.load(.soundcore, defaults: defaults).effectiveDuration, 0.7)
        XCTAssertEqual(VoiceReleaseBuffer.load(.siriAluminum, defaults: defaults).effectiveDuration, 1)
        for step in 1...20 {
            let value = Double(step) / 10
            XCTAssertEqual(VoiceReleaseBuffer(duration: value).duration, value)
        }
        for bad in [0, -1, 3, .nan, .infinity] {
            XCTAssertEqual(VoiceReleaseBuffer(duration: bad).duration, 1)
        }
    }
}
