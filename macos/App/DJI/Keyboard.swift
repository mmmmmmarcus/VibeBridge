@preconcurrency import ApplicationServices
import AppKit
import Carbon.HIToolbox
import IOKit.hidsystem
import DJIProtocol

@MainActor
extension Shortcut {
    var keycaps: [String] {
        if standalone != nil {
            return [
                [
                    54: "Right ⌘", 55: "Left ⌘", 56: "Left ⇧",
                    58: "Left ⌥", 59: "Left ⌃",
                    60: "Right ⇧", 61: "Right ⌥", 62: "Right ⌃",
                    63: "fn",
                ][key] ?? "fn"
            ]
        }
        var caps: [String] = []
        if flags.contains(.maskControl) { caps.append("⌃") }
        if flags.contains(.maskAlternate) { caps.append("⌥") }
        if flags.contains(.maskShift) { caps.append("⇧") }
        if flags.contains(.maskCommand) { caps.append("⌘") }
        let symbols: [UInt16: String] = [
            36: "↩", 48: "⇥", 49: "Space", 51: "⌫", 53: "Esc", 64: "F17", 71: "Clear", 76: "⌤",
            79: "F18", 80: "F19",
            90: "F20",
            96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8", 101: "F9", 103: "F11", 105: "F13", 106: "F16",
            107: "F14", 109: "F10", 111: "F12", 113: "F15", 114: "Help", 115: "↖", 116: "⇞", 117: "⌦",
            118: "F4", 119: "↘", 120: "F2", 121: "⇟", 122: "F1", 123: "←", 124: "→", 125: "↓", 126: "↑",
        ]
        return caps + [symbols[key] ?? translatedKey()]
    }

    /// VoiceOver should pronounce a shortcut even when its punctuation
    /// setting skips the modifier glyphs or the Return arrow.
    var spoken: String {
        let names: [Character: String] = [
            "⌃": "Control", "⌥": "Option", "⇧": "Shift", "⌘": "Command", "↩": "Return", "⌤": "Enter",
            "⇥": "Tab", "⌫": "Delete", "⌦": "Forward Delete", "↖": "Home", "↘": "End",
            "⇞": "Page Up", "⇟": "Page Down",
            "←": "Left Arrow", "→": "Right Arrow", "↓": "Down Arrow",
            "↑": "Up Arrow",
        ]
        return keycaps.map { cap in
            cap.map { names[$0] ?? String($0) }.joined()
        }.joined(separator: ", ")
    }

    private func translatedKey() -> String {
        let fallback = "Key \(String(key))"
        guard let input = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
            let raw = TISGetInputSourceProperty(input, kTISPropertyUnicodeKeyLayoutData)
        else { return fallback }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return fallback }
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        var state: UInt32 = 0
        var length = 0
        var result = [UniChar](repeating: 0, count: 8)
        let status = UCKeyTranslate(
            layout, key, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
            OptionBits(kUCKeyTranslateNoDeadKeysMask), &state, result.count, &length, &result)
        guard status == noErr, length > 0 else { return fallback }
        return String(utf16CodeUnits: result, count: length).uppercased()
    }
}

enum DJIShortcutBlock: String, Error {
    case bridge = "Click a text field in another app first."
    case menu = "Close the menu before pressing the button."
    case editing = "Finish recording the shortcut first."
    case access = "Allow Accessibility for VibeBridge."
    case secure = "Secure input is active."
    case modifier = "Release the keyboard modifiers first."
    case changed = "Keyboard, mouse or focus changed during the press."
    case focus = "Click a text field and try again."
    case late = "The button report expired. Try again."
    case unavailable = "Check the button connection and try again."
    case creation = "Could not create the keyboard shortcut."
}

/// This only holds object identities for one gesture. No value, selected text,
/// screen contents or clipboard is requested from any application.
@MainActor
struct DJIFocus {
    let pid: pid_t
    let window: AXUIElement
    let element: AXUIElement

    // Counts and elapsed time only. No key codes or mouse coordinates.
    // This also catches edits inside one shared accessibility element.
    private let inputStamp: [UInt32]
    private static let interactions: [CGEventType] = [
        .leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .keyUp, .flagsChanged, .scrollWheel,
    ]
    private static func activity() -> [UInt32] {
        interactions.map {
            CGEventSource.counterForEventType(.combinedSessionState, eventType: $0)
        }
    }

    // A button report may have been waiting behind a user interaction on
    // the main queue. Reject it even if both focus snapshots would match.
    static func quiet(since arrival: Int, now: Int, age: (CGEventType) -> TimeInterval) -> Bool {
        guard arrival >= 0, arrival <= now + 1, now - arrival < 170 else { return false }
        let elapsed = Double(max(0, now - arrival) + 1) / 1000
        return interactions.allSatisfy { age($0) > elapsed }
    }

    static var allowed: Bool {
        #if DVM_SDK_27_3 || (SWIFT_PACKAGE && compiler(>=6.4.4))
            if #available(macOS 27.3, *) {
                let scope = kAXTrustedCheckOptionTargetBundleIdentifier as String
                return AXIsProcessTrustedWithOptions([scope: kAXTrustedCheckTargetAllApplications] as CFDictionary)
                    || CGPreflightPostEventAccess()
            }
        #endif
        return AXIsProcessTrusted() || CGPreflightPostEventAccess()
    }

    static func request() {
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        var options: [String: Any] = [prompt: true]
        #if DVM_SDK_27_3 || (SWIFT_PACKAGE && compiler(>=6.4.4))
            if #available(macOS 27.3, *) {
                options[kAXTrustedCheckOptionTargetBundleIdentifier as String] = kAXTrustedCheckTargetAllApplications
            }
        #endif
        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    static func checkTarget(pid: pid_t, secure: Bool, flags: CGEventFlags) throws(DJIShortcutBlock) {
        guard !secure else { throw .secure }
        guard pid != getpid() else { throw .bridge }
        guard flags.intersection(Shortcut.mask.union(.maskSecondaryFn)).isEmpty else { throw .modifier }
    }

    private static func context(since arrival: Int?) throws(DJIShortcutBlock) -> (pid: pid_t, stamp: [UInt32]) {
        guard allowed else { throw .access }
        guard let app = NSWorkspace.shared.frontmostApplication, !app.isTerminated else { throw .focus }
        try checkTarget(pid: app.processIdentifier, secure: IsSecureEventInputEnabled(),
                        flags: CGEventSource.flagsState(.combinedSessionState))
        let stamp = activity()
        if let arrival,
            !quiet(
                since: arrival, now: uptimeMS(),
                age: {
                    CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0)
                })
        {
            throw uptimeMS() - arrival >= 170 ? .late : .changed
        }
        return (app.processIdentifier, stamp)
    }

    static func current(since arrival: Int? = nil) throws(DJIShortcutBlock) -> DJIFocus {
        let started = uptimeMS()
        let (pid, stamp) = try context(since: arrival)
        let target = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(target, 0.04)
        var trustworthy = true
        func identity(_ name: String) -> AXUIElement? {
            var ref: CFTypeRef?
            let code = AXUIElementCopyAttributeValue(target, name as CFString, &ref)
            if code == .apiDisabled || code == .cannotComplete || code == .invalidUIElement {
                trustworthy = false
            }
            guard code == .success, let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
            return (ref as! AXUIElement)
        }
        let window = identity(kAXFocusedWindowAttribute)
        let element = identity(kAXFocusedUIElementAttribute)
        guard trustworthy, let window, let element else { throw .focus }
        guard uptimeMS() - started < 100 else { throw .late }
        guard stamp == activity(), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        else { throw .changed }
        return DJIFocus(pid: pid, window: window, element: element, inputStamp: stamp)
    }

    /// Construct the entire chord before posting anything, including releases.
    static func events(for shortcut: Shortcut) -> [CGEvent] {
        guard let source = CGEventSource(stateID: .privateState) else { return [] }
        var sequence: [CGEvent] = []
        for step in shortcut.strokes {
            guard
                let event = CGEvent(
                    keyboardEventSource: source, virtualKey: step.key,
                    keyDown: step.pressed)
            else { return [] }
            if step.modifier { event.type = .flagsChanged }
            event.flags = step.flags
            // Some input methods distinguish the two Option keys by the device
            // flag as well as by key code. Preserve the existing Fn event.
            if step.pressed && shortcut.standalone != nil && step.key == 61 {
                event.flags.insert(CGEventFlags(rawValue: UInt64(NX_DEVICERALTKEYMASK)))
            }
            sequence.append(event)
        }
        return sequence
    }

    // Only a modifier by itself can skip editor identity queries. An immediate
    // Return or any other editing shortcut must still pass both focus checks.
    static func sendInstant(_ shortcut: Shortcut, since arrival: Int) throws(DJIShortcutBlock) {
        guard shortcut.standalone != nil else {
            return try current(since: arrival).send(shortcut)
        }
        let (pid, stamp) = try context(since: arrival)
        try post(shortcut, pid: pid, stamp: stamp, started: arrival)
    }

    func send(_ shortcut: Shortcut) throws(DJIShortcutBlock) {
        let started = uptimeMS()
        let end = try Self.current()
        guard pid == end.pid, window == end.window, element == end.element,
            inputStamp == end.inputStamp
        else { throw .changed }
        try Self.post(shortcut, pid: pid, stamp: inputStamp, started: started)
    }

    private static func post(_ shortcut: Shortcut, pid: pid_t, stamp: [UInt32], started: Int) throws(DJIShortcutBlock) {
        let sequence = events(for: shortcut)
        guard !sequence.isEmpty else { throw .creation }
        guard activity() == stamp, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        else { throw .changed }
        guard uptimeMS() - started < 100 else { throw .late }
        for event in sequence { event.post(tap: .cghidEventTap) }
    }
}
