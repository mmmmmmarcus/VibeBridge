import RadioFixtures
import DJIProtocol
import Testing
@testable import VibeBridge

/// Deterministic status reports, with unrelated host and transmitter epochs.
/// canSend stays false, so these tests never inspect another app or send keys.
@MainActor private final class Replay {
    private var host = 5_000
    private var device = 123_000
    private(set) var actions: [TapAction] = []
    private(set) var progress: [Int] = []
    private(set) var checks = 0
    private lazy var interaction = DJIInteraction(now: { [unowned self] in self.host })
    private let pace: Pace

    init(_ pace: Pace = .normal) {
        self.pace = pace
        interaction.reset(pace)
        interaction.canSend = { [unowned self] in self.checks += 1; return false }
        interaction.onResult = { [unowned self] action, _ in self.actions.append(action) }
        interaction.onProgress = { [unowned self] count in
            if count > 0 { self.progress.append(count) }
        }
        reconnect()
    }

    func reconnect() { interaction.reset(pace, changedDevice: true) }
    func cancel() { interaction.cancel() }

    func report(_ down: Bool = false, delay: Int = 0, hostStep: Int = 110, radioStep: Int = 110) {
        interaction.receive(.button(pressed: down, milliseconds: device), arrived: host - delay)
        host += hostStep
        device += radioStep
    }

    func receive(_ event: Radio.Signal, at time: Int) {
        host = 5_000 + time
        interaction.receive(event, arrived: host)
    }

    func gap() {
        interaction.receive(.discontinuity(milliseconds: device), arrived: host)
        host += 110
        device += 110
    }

    func idle(_ count: Int) { for _ in 0..<count { report() } }

    func taps(_ count: Int, spacing: Int = 3) {
        for _ in 0..<count {
            report(true)
            idle(spacing - 1)
        }
        idle(10)
    }
}

@MainActor @Test func firstEligibleReportAfterReconnect() {
    for (pace, firstTick) in [(Pace.fast, 4), (.normal, 5), (.relaxed, 7)] {
        for count in 1...4 {
            let replay = Replay(pace)
            replay.idle(firstTick)
            replay.taps(count)
            let expected = TapAction(rawValue: count).map { [$0] } ?? []
            #expect(replay.actions == expected)
            #expect(replay.progress.first == 1)
        }
    }
}

@MainActor @Test func reconnectNeverReinterpretsTheTailOfABurst() {
    for (pace, firstTick) in [(Pace.fast, 4), (.normal, 5), (.relaxed, 7)] {
        for first in 0..<firstTick {
            for gap in 2...firstTick {
                for count in 1...5 {
                    let replay = Replay(pace)
                    replay.idle(first)
                    replay.taps(count, spacing: gap)
                    #expect(replay.actions.isEmpty && replay.progress.isEmpty && replay.checks == 0)
                    replay.taps(1)
                    #expect(replay.actions == [.dictate])
                }
            }
        }
    }
}

@MainActor @Test func unreliableWarmupCannotArmSend() {
    let faults: [(Replay) -> Void] = [
        { $0.gap() }, { $0.report(true) }, { $0.report(delay: 170) },
        { $0.report(hostStep: 0, radioStep: 0) }, { $0.report(radioStep: -110) },
        { $0.report(radioStep: 220) }, { $0.report(hostStep: 300) },
        { $0.report(hostStep: -110) }, { $0.reconnect() },
    ]
    for fault in faults {
        let replay = Replay()
        replay.idle(4)
        fault(replay)
        replay.taps(2)
        #expect(replay.actions.isEmpty && replay.checks == 0)
        replay.taps(1)
        #expect(replay.actions == [.dictate])
    }
    let replay = Replay()
    for _ in 0..<6 { replay.report(hostStep: 0) }
    replay.taps(2)
    #expect(replay.actions.isEmpty && replay.checks == 0)
}

@MainActor @Test func thirdTapAtDeadlineAndCancellationStillPreemptSend() {
    for (pace, firstTick) in [(Pace.fast, 4), (.normal, 5), (.relaxed, 7)] {
        for cancel in [false, true] {
            let replay = Replay(pace)
            replay.idle(firstTick)
            replay.report(true)
            replay.idle(2)
            replay.report(true)
            replay.idle(firstTick - 1)
            if cancel { replay.cancel() }
            replay.taps(1)
            #expect(replay.actions == (cancel ? [] : [.undo]))
        }
    }
}

@MainActor @Test func bothClocksMustConfirmAQuietWindow() {
    for elapsed in [509, 510, 511, 550] {
        let replay = Replay()
        replay.idle(4)
        replay.report(hostStep: elapsed - 440)
        replay.taps(1)
        #expect(replay.actions == (elapsed < 510 ? [] : [.dictate]))
    }
    let slow = Replay()
    for _ in 0..<4 { slow.report(hostStep: 135) }
    slow.taps(2)  // Host advanced 540 ms, transmitter only 440 ms.
    #expect(slow.actions.isEmpty && slow.checks == 0)
}

@MainActor @Test func everyReconnectCutInATripleIsSafe() {
    for (pace, firstTick) in [(Pace.fast, 4), (.normal, 5), (.relaxed, 7)] {
        for a in 2..<firstTick {
            for b in 2...firstTick {
                let presses = [firstTick, firstTick + a, firstTick + a + b]
                for cut in 0...presses[2] + 1 {
                    let replay = Replay(pace)
                    for tick in 0...presses[2] + 10 {
                        if tick == cut { replay.reconnect() }
                        replay.report(presses.contains(tick))
                    }
                    #expect(replay.actions == (cut == 0 ? [.undo] : []))
                }
            }
        }
    }
}

@MainActor @Test func firstTripleThroughPacketDecoder() {
    // A single missing frame or a whole lost report must never produce Send.
    for version in 0...2 {
        let stream = "00000100100100000000".flatMap { report($0 == "1", version: version) }
        let bytes = packets(stream, group: 1)
        let packet = 132
        for lost in [0, 1, 22] {
            for start in 0...11 {
                var radio = Radio()
                let replay = Replay()
                for index in stream.indices {
                    if (start * 22..<(start * 22 + lost)).contains(index) { continue }
                    let offset = index * packet
                    radio.ingest(bytes.subdata(in: offset..<(offset + packet))) { event in
                        replay.receive(event, at: index * 5 - 105)
                    }
                }
                if lost == 0 { #expect(replay.actions == [.undo]) }
                #expect(!replay.actions.contains(.send))
            }
        }
    }
}

private enum Transition: CaseIterable {
    case pace, cancel, reconnectAfterCancel, reconnectFirst, repeated
}

@MainActor private extension Replay {
    func changePace(_ next: Pace, during transition: Transition) {
        switch transition {
        case .pace: interaction.reset(next)
        case .cancel:
            cancel()
            interaction.reset(next)
        case .reconnectAfterCancel:
            cancel()
            interaction.reset(next, changedDevice: true)
        case .reconnectFirst:
            reconnect()
            interaction.reset(next)
        case .repeated:
            cancel()
            interaction.reset(next)
            interaction.reset(next, changedDevice: true)
        }
    }

    func interruptedTriple(_ next: Pace, _ transition: Transition, second: Int, gap: Int, jitter: [Int]) {
        idle(10)
        let start = host
        report(true)
        host = start
        changePace(next, during: transition)
        for index in 1...(second + gap + 10) {
            host = start + index * Clicks.reportMS + jitter[index % jitter.count]
            report(index == second || index == second + gap)
        }
    }
}

/// Rebuilding recognizers can follow a settings change, cancellation or a
/// device change. Check every pace pair with independent host/device clocks.
@MainActor @Test(arguments: Pace.allCases, Pace.allCases)
func changingPaceDuringAnInterruptedTripleCannotSend(before: Pace, after: Pace) {
    let patterns = [
        [0], [0, 40, 0, -40], [0, 100, 0, -100], [0, -80, 80],
        [0, -100, -150, -50], [0, 160, 80],
    ]
    let tick = Clicks.reportMS
    for second in 2...(max(before.reportWindow, after.reportWindow) / tick) {
        for gap in 2...(after.reportWindow / tick + 1) {
            for jitter in patterns {
                for transition in Transition.allCases {
                    let replay = Replay(before)
                    replay.interruptedTriple(after, transition, second: second, gap: gap, jitter: jitter)
                    #expect(!replay.actions.contains(.send), "\(transition), taps \(second) + \(gap), \(jitter)")
                    replay.idle(10)
                    replay.taps(1)
                    #expect(replay.actions.last == .dictate)
                }
            }
        }
    }
}

/// A missing report or adjacent highs interrupt the recognizer internally.
/// By the time settings rebuild it there is no deadline left to cancel.
@MainActor @Test(arguments: Pace.allCases, Pace.allCases)
func resetPreservesRadioRejection(before: Pace, after: Pace) {
    for lost in [false, true] {
        let replay = Replay(before)
        replay.idle(10)
        replay.report(true)
        if lost { replay.gap() } else { replay.report(true) }
        replay.changePace(after, during: .pace)
        replay.idle(1)
        replay.taps(2)
        #expect(replay.actions.isEmpty)
        #expect(replay.checks == 1)
        replay.taps(1)
        #expect(replay.actions == [.dictate])
    }
}
