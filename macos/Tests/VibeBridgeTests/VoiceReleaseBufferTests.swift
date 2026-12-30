import Foundation
import XCTest
import RemoteAudioProtocol
@testable import VibeBridge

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

    func testSiriHelperUsesIndependentSavedDelays() throws {
        let name = "VibeBridge.SiriDelays.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let original = SiriReleaseDelays(defaults: defaults)
        XCTAssertEqual(original.aluminum, 1)
        XCTAssertEqual(original.glass, 1)
        defaults.set(2.0, forKey: VoiceInputDevice.soundcore.durationKey)
        XCTAssertEqual(SiriReleaseDelays(defaults: defaults), original)
        defaults.set(0.6, forKey: VoiceInputDevice.siriGlass.durationKey)
        defaults.set(false, forKey: VoiceInputDevice.siriAluminum.enabledKey)
        let changed = SiriReleaseDelays(defaults: defaults)
        XCTAssertEqual(changed.glass, 0.6)
        XCTAssertEqual(changed.aluminum, 0)
        XCTAssertNotEqual(changed, original)
    }

    func testSoundcoreAcceptsOnlyTheConfiguredTailAndResumes() {
        var release = SoundcoreRelease()
        XCTAssertTrue(release.acceptsAudio(at: 9))
        release.pause(at: 10, delay: VoiceReleaseBuffer())
        XCTAssertTrue(release.paused)
        release.pause(at: 10.5, delay: VoiceReleaseBuffer(duration: 2))
        XCTAssertTrue(release.acceptsAudio(at: 10.99))
        XCTAssertFalse(release.acceptsAudio(at: 11))
        release.resume()
        XCTAssertFalse(release.paused)
        XCTAssertTrue(release.acceptsAudio(at: 12))
        release.pause(at: 13, delay: VoiceReleaseBuffer(enabled: false))
        XCTAssertFalse(release.acceptsAudio(at: 13))
    }

    func testSoundcoreFinalBurstPreservesQueuedSpeechAndRestoresLiveLimit() {
        var pcm = LivePCM()
        let queued = (0..<(10 * LivePCM.packet)).map(Float.init)
        pcm.append(queued)
        let tail = (0..<16_000).map { Float($0 + queued.count) }
        pcm.reserveTail(tail.count)
        pcm.append(tail)
        pcm.reserveTail(0)
        let expected = Array(queued.suffix(8 * LivePCM.packet)) + tail
        var output = [Float](repeating: 0, count: expected.count)
        output.withUnsafeMutableBufferPointer { pcm.render(into: $0) }
        XCTAssertEqual(output, expected)
        pcm.append(queued)
        XCTAssertEqual(pcm.count, 8 * LivePCM.packet)
    }

    func testSoundcoreQuickRepressCancelsPreviousDeadline() {
        var release = SoundcoreRelease()
        release.pause(at: 20, delay: VoiceReleaseBuffer())
        release.resume()
        release.pause(at: 20.5, delay: VoiceReleaseBuffer(duration: 1.5))
        XCTAssertTrue(release.acceptsAudio(at: 21))
        XCTAssertFalse(release.acceptsAudio(at: 22))
    }
}
