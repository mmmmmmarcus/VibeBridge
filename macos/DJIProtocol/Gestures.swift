/// Milliseconds on a monotonic clock. Bluetooth advances on checked status reports,
/// USB advances on HID timestamps plus a one-shot timer. No wall-clock deadlines.
public enum TapAction: Int, Sendable, CaseIterable, Codable {
    case dictate = 1, send, undo
}

public enum Pace: Int, Sendable, CaseIterable, Codable {
    case fast = 320, normal = 400, relaxed = 600

    public var reportWindow: Int {
        let tick = Clicks.reportMS
        return ((rawValue + tick - 1) / tick) * tick
    }
}

public struct Clicks: Sendable {
    public private(set) var count = 0
    public private(set) var isDown = false
    public private(set) var deadline: Int?
    private var downTime = 0
    private var lastTime = 0
    private var blockedUntil = -1
    private let interval: Int

    public static let reportMS = Radio.reportMS

    public init(pace: Pace = .normal, sampled: Bool = false) {
        interval = sampled ? pace.reportWindow : pace.rawValue
    }

    /// A rejected gesture can still be in its quiet interval with no deadline.
    public func isBlocked(at time: Int) -> Bool { time <= blockedUntil }

    /// An interruption may amputate the first press of a triple. Require a
    /// complete quiet interval so its last two presses cannot become Return.
    public mutating func interrupt(at now: Int) {
        reset()
        // A delayed HID edge must never shorten an existing quiet interval.
        lastTime = max(lastTime, now)
        blockedUntil = lastTime + interval + Self.reportMS
    }

    private mutating func reset() {
        count = 0
        isDown = false
        deadline = nil
    }

    /// Level reports are intentional. Holding a button cannot auto-repeat.
    /// New edges always win over a deadline at the same timestamp.
    public mutating func update(pressed: Bool, at now: Int) {
        guard now >= lastTime else { interrupt(at: lastTime); return }
        lastTime = now
        if isBlocked(at: now) {
            if pressed { interrupt(at: now) }
            return
        }
        guard pressed != isDown else { return }
        if pressed {
            if let deadline, now > deadline {
                // A delayed timer or a stalled main queue cannot replay an action.
                interrupt(at: now)
                return
            }
            guard count < 3, count == 0 || now - downTime >= 80 else {
                interrupt(at: now)
                return
            }
            downTime = now
            isDown = true
            deadline = now + 700
        } else {
            guard now - downTime < 700 else { interrupt(at: now); return }
            isDown = false
            count += 1
            // Count from the leading edge, but always leave room after release.
            // One extra entire DJI status cycle protects the double/triple boundary.
            let grace = count == 2 ? Self.reportMS : 0
            deadline = max(downTime + interval, now + 140) + grace
        }
    }

    public mutating func resolve(at now: Int) -> TapAction? {
        guard let deadline, now >= deadline else { return nil }
        guard now >= lastTime, !isDown, now - deadline <= 150 else {
            interrupt(at: now)
            return nil
        }
        lastTime = now
        defer { reset() }
        return TapAction(rawValue: count)
    }
}

/// A physical consumer report can expose either volume usage, or both together.
/// Only a transition of the union represents a button edge.
public struct Shutter: Sendable {
    public static let vendor = 0x2ca3
    public static let product = 0x4011
    private var active: Set<UInt32> = []
    public init() {}

    public mutating func edge(page: UInt32, usage: UInt32, pressed: Bool) -> Bool? {
        guard page == 0x0c, usage == 0xe9 || usage == 0xea else { return nil }
        let previous = !active.isEmpty
        if pressed { active.insert(usage) } else { active.remove(usage) }
        return previous == !active.isEmpty ? nil : !active.isEmpty
    }
}

public enum Link: String, Sendable { case bluetooth, usb }
public enum Preference: String, CaseIterable, Sendable {
    case automatic, bluetooth, usb

    public func select(bluetooth: Bool, usb: Bool) -> Link? {
        if self != .usb, bluetooth { return .bluetooth }
        if self != .bluetooth, usb { return .usb }
        return nil
    }
}

/// No wall-clock timer can commit Return on Bluetooth. Only a fresh, checked
/// idle report can confirm that the third press wasn't lost to a stalled link.
public struct RadioClicks: Sendable {
    public private(set) var clicks: Clicks
    public private(set) var ready = false
    private var lastTime = 0

    public init(pace: Pace = .normal) {
        clicks = Clicks(pace: pace, sampled: true)
    }

    // Only device reports can establish quiet on the sampled path.
    public var isBlocked: Bool { clicks.isBlocked(at: lastTime) }

    public mutating func interrupt() {
        clicks.interrupt(at: lastTime)
        ready = false
    }

    public mutating func consume(_ signal: Radio.Signal) -> TapAction? {
        switch signal {
        case .discontinuity(let time):
            lastTime = time
            interrupt()
        case .button(let pressed, let time):
            let gap = lastTime != 0 && time - lastTime != Clicks.reportMS
            lastTime = time
            if gap { interrupt() }
            guard ready else {
                if pressed { clicks.interrupt(at: time) }
                ready = !pressed
                return nil
            }
            // Adjacent positive samples could mean a hold or two taps.
            // Never collapse an ambiguous triple into a send.
            if pressed && clicks.isDown { interrupt(); return nil }
            clicks.update(pressed: pressed, at: time)
            return clicks.resolve(at: time)
        }
        return nil
    }
}
