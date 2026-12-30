import CoreGraphics
import Testing
import DJIProtocol
@testable import VibeBridge

// These are real Core Graphics events. None are posted to the user's session.
@MainActor @Test func generatedEventsIncludeEveryRelease() {
    let defaults = Bindings()
    let custom = [
        Shortcut(61), Shortcut(63), Shortcut(36, [.maskCommand, .maskShift]),
        Shortcut(9, Shortcut.mask), Shortcut(122),
    ]
    for key in TapAction.allCases.map({ defaults[$0] }) + custom {
        let events = DJIFocus.events(for: key)
        #expect(events.count == key.strokes.count)
        #expect(events.last?.flags == [])
        for (event, step) in zip(events, key.strokes) {
            let expected: CGEventType = step.modifier ? .flagsChanged : (step.pressed ? .keyDown : .keyUp)
            #expect(event.type == expected)
            #expect(event.getIntegerValueField(.keyboardEventKeycode) == Int64(step.key))
            if key.key == 61 && step.pressed {
                #expect(event.flags.rawValue == CGEventFlags.maskAlternate.rawValue | 0x40)
            } else {
                #expect(event.flags == step.flags)
            }
            #expect(event.getIntegerValueField(.keyboardEventAutorepeat) == 0)
        }
    }
    #expect(DJIFocus.events(for: Shortcut(0)).isEmpty)
    #expect(DJIFocus.events(for: Shortcut(57)).isEmpty)
}

@MainActor @Test func shortcutDescriptionsDoNotDependOnPunctuation() {
    #expect(Shortcut.standard(.dictate).spoken == "Control, Option, D")
    #expect(Shortcut.standard(.send).spoken == "Return")
    #expect(Shortcut.standard(.undo).spoken == "Command, Z")
    #expect(Shortcut(61).spoken == "Right Option")
    #expect(Shortcut(49, Shortcut.mask).spoken == "Control, Option, Shift, Command, Space")
}

@MainActor @Test func inputBetweenHardwareArrivalAndFocusSnapshotCancels() {
    for kind: CGEventType in [
        .leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .keyUp, .flagsChanged, .scrollWheel,
    ] {
        #expect(!DJIFocus.quiet(since: 100, now: 185) { $0 == kind ? 0.030 : 5 })
    }
    #expect(!DJIFocus.quiet(since: 100, now: 185) { _ in 0.086 })
    #expect(DJIFocus.quiet(since: 100, now: 185) { _ in 0.120 })
    #expect(!DJIFocus.quiet(since: 100, now: 270) { _ in 5 })
    #expect(!DJIFocus.quiet(since: 200, now: 185) { _ in 5 })
    #expect(!DJIFocus.quiet(since: 100, now: 185) { _ in .nan })
}
