import Foundation
import Testing
import DJIProtocol
import RadioFixtures
@testable import VibeBridge

@MainActor @Test func instantTriggerIsOptInAndPreservesAllBindings() throws {
    let domain = "test.dji.instant." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    let mic = DJIMic(defaults: defaults)
    mic.pace = .relaxed
    mic.save(Shortcut(63), for: .dictate)
    mic.save(Shortcut(36, .maskCommand), for: .send)
    let bindings = mic.bindings
    #expect(!mic.instant)
    #expect(mic.activeActions == TapAction.allCases)
    mic.instant = true
    let reopened = DJIMic(defaults: defaults)
    #expect(reopened.instant && reopened.activeActions == [.dictate])
    #expect(reopened.bindings[.dictate] == Shortcut(63))
    reopened.instant = false
    let restored = DJIMic(defaults: defaults)
    #expect(restored.activeActions == TapAction.allCases)
    #expect(restored.bindings == bindings)
    #expect(restored.pace == .relaxed)
}

@MainActor @Test func instantResetOnlyAffectsSinglePressAndRespectsConflicts() throws {
    let domain = "test.dji.reset." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    let mic = DJIMic(defaults: defaults)
    mic.save(Shortcut(63), for: .dictate)
    mic.save(.standard(.dictate), for: .send)
    mic.instant = true
    mic.resetBindings()
    #expect(mic.shortcutIssue != nil)
    #expect(mic.bindings[.dictate] == Shortcut(63))
    mic.instant = false
    mic.save(Shortcut(36, .maskCommand), for: .send)
    mic.instant = true
    mic.resetBindings()
    let restored = DJIMic(defaults: defaults)
    #expect(restored.bindings[.dictate] == .standard(.dictate))
    #expect(restored.bindings[.send] == Shortcut(36, .maskCommand))
}

// A callback records timestamps in memory. No focus queries, key posting or audio.
@MainActor @Test func instantUSBPressFiresBeforeReleaseAndDoesNotRepeat() {
    var now = 1000
    let control = DJIInteraction(now: { now })
    control.reset(.relaxed)
    control.setInstant(true)
    control.canSend = { true }
    var fired: [Int] = []
    control.onInstant = { fired.append($0) }
    control.onResult = { _, _ in Issue.record("Unexpected multi-press action") }
    control.usb(true, at: now)
    #expect(fired == [1000])
    #expect(!control.isPending)
    control.usb(true, at: now)
    control.usb(false, at: now)
    now += 60
    control.usb(true, at: now)
    control.usb(false, at: now)
    #expect(fired == [1000])
    now += 600
    control.usb(true, at: now)
    #expect(fired == [1000, 1660])
    control.usb(false, at: now)
    #expect(!control.isPending)
}

@MainActor @Test func instantRadioRequiresFreshReleasedBaseline() {
    var now = 1000
    let control = DJIInteraction(now: { now })
    control.setInstant(true)
    control.canSend = { true }
    var fired: [Int] = []
    control.onInstant = { fired.append($0) }
    for (index, down) in [true, false, true, true, false].enumerated() {
        control.receive(.button(pressed: down, milliseconds: 110 * (index + 1)), arrived: now)
        now += 110
    }
    #expect(fired == [1220])
    control.receive(.discontinuity(milliseconds: 660), arrived: now)
    now += 110
    control.receive(.button(pressed: true, milliseconds: 770), arrived: now)
    #expect(fired == [1220])
    #expect(!control.isPending)
}

@MainActor @Test func instantPracticeAndStaleUSBReportsNeverPost() {
    let control = DJIInteraction(now: { 2000 })
    control.setInstant(true)
    var results: [TapAction] = []
    control.onInstant = { _ in Issue.record("Unexpected shortcut") }
    control.onResult = { action, focus in
        #expect(focus == nil)
        results.append(action)
    }
    control.canSend = { true }
    control.previewTap()
    #expect(results == [.dictate])
    control.canSend = { false }
    control.usb(true, at: 2000)
    control.usb(false, at: 2000)
    #expect(results == [.dictate, .dictate])
    control.canSend = { true }
    control.usb(true, at: 1700)
    #expect(!control.isPending)
}

@MainActor @Test func changingModesDiscardsInFlightClicks() {
    let control = DJIInteraction(now: { 2000 })
    control.onInstant = { _ in Issue.record("Replayed a pending tap") }
    control.usb(true, at: 2000)
    control.usb(false, at: 2000)
    #expect(control.isPending)
    control.setInstant(true)
    control.canSend = { true }
    control.usb(true, at: 2000)
    #expect(!control.isPending)
    control.setInstant(false)
    control.usb(false, at: 2000)
    #expect(!control.isPending)
}

@MainActor @Test func instantOnFirstVerifiedBluetoothPacketWithoutWaitingForRelease() {
    var time = 1000
    let control = DJIInteraction(now: { time })
    control.reset(.relaxed)
    control.setInstant(true)
    control.canSend = { true }
    var posted: [Int] = []
    control.onInstant = { posted.append($0) }
    var radio = Radio()
    // Fragment a release and a press into individual 5 ms frames.
    let stream = packets(report(false) + report(true), group: 1)
    let frame = 125 + 7
    for offset in stride(from: 0, to: stream.count, by: frame) {
        #expect(posted.isEmpty)
        radio.ingest(stream.subdata(in: offset..<(offset + frame))) { signal in
            control.receive(signal, arrived: time)
        }
        time += 5
    }
    #expect(posted == [time - 5])
    #expect(!control.isPending)
}

@MainActor @Test func correctBlockReasonsWithoutPosting() throws {
    #expect(throws: DJIShortcutBlock.bridge) {
        try DJIFocus.checkTarget(pid: getpid(), secure: false, flags: [])
    }
    #expect(throws: DJIShortcutBlock.secure) {
        try DJIFocus.checkTarget(pid: 0, secure: true, flags: [])
    }
    #expect(throws: DJIShortcutBlock.modifier) {
        try DJIFocus.checkTarget(pid: 0, secure: false, flags: .maskSecondaryFn)
    }
    try DJIFocus.checkTarget(pid: 0, secure: false, flags: [])
    let domain = "test.dji.block." + UUID().uuidString
    let prefs = try #require(UserDefaults(suiteName: domain))
    defer { prefs.removePersistentDomain(forName: domain) }
    let mic = DJIMic(defaults: prefs)
    mic.menuVisible = true
    #expect(mic.inhibition == .menu)
    mic.menuVisible = false
    mic.editing = .dictate
    #expect(mic.inhibition == .editing)
    mic.editing = nil
    #expect(mic.inhibition == .unavailable)
}

@MainActor @Test func twoBluetoothPressesDispatchWithoutAnInputSession() {
    var now = 1000
    let control = DJIInteraction(now: { now })
    control.setInstant(true)
    control.canSend = { true }
    var fired = [Int]()
    control.onInstant = { fired.append($0) }
    var radio = Radio()
    let stream = packets("0100000010".flatMap { report($0 == "1") }, group: 1)
    let width = 132 * 22
    for offset in stride(from: 0, to: stream.count, by: width) {
        radio.ingest(stream.subdata(in: offset..<(offset + width))) {
            control.receive($0, arrived: now)
        }
        now += Radio.reportMS
    }
    #expect(fired == [1110, 1880])
    #expect(!control.isPending)
}

@MainActor @Test func practiceCountsEachPhysicalPressEvenWhenTheResultStaysTheSame() throws {
    var now = 1000
    let control = DJIInteraction(now: { now })
    let domain = "test.practice.presses." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    let mic = DJIMic(defaults: defaults, input: control)
    mic.instant = true
    mic.prepareControls()
    mic.page = .practice
    mic.tap()
    #expect(mic.result == .dictate && mic.screenPreview)
    #expect(mic.physicalPresses == 0 && mic.practicePulse == 1)
    for (index, bit) in "01100010".enumerated() {
        let time = index * Radio.reportMS
        now = 1200 + time
        control.receive(.button(pressed: bit == "1", milliseconds: time), arrived: now)
    }
    #expect(mic.physicalPresses == 2 && mic.practicePulse == 3)
    #expect(mic.result == .dictate && !mic.screenPreview)
    #expect(mic.taps == 0 && mic.lastShortcut == nil)
    mic.tap()
    #expect(mic.physicalPresses == 2 && mic.practicePulse == 4)
    #expect(mic.screenPreview)
    mic.closePane()
    mic.page = .practice
    #expect(mic.physicalPresses == 0 && mic.practicePulse == 0 && mic.result == nil)
}

@MainActor @Test func practiceCountsMultiPressEdgesAndIgnoresDuplicateOrStaleReports() throws {
    var now = 2000
    let control = DJIInteraction(now: { now })
    let domain = "test.practice.usb." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    let mic = DJIMic(defaults: defaults, input: control)
    mic.prepareControls()
    mic.page = .practice
    for index in 1...3 {
        control.usb(true, at: now)
        control.usb(true, at: now)
        control.usb(false, at: now)
        #expect(mic.physicalPresses == index)
        now += 200
    }
    control.usb(true, at: now - 400)
    #expect(mic.physicalPresses == 3 && mic.lastShortcut == nil)
    mic.closePane()
}
