import Foundation
import DJIProtocol

/// The physical and practice paths share the recognizers. Only physical input
/// can take a snapshot, and a practice session can never use an old snapshot.
@MainActor
final class DJIInteraction {
    private let now: @MainActor () -> Int
    private var radio = RadioClicks()
    private var timed = Clicks()
    private var pending: Task<Void, Never>?
    typealias Target = Result<DJIFocus, DJIShortcutBlock>
    private var focus: Target?
    private var previewOnly = false
    private var lastSource: Source?
    var isPreview: Bool { lastSource == .preview }
    private var pace = Pace.normal
    private var interruptedUntil = 0
    private var warmup: RadioWarmup?
    private var radioStart: (host: Int, device: Int)?
    private var lastRadioRelease: (host: Int, device: Int)?
    private var instantDown = false
    private var lastPress: Int?
    private(set) var instant = false
    var onInstant: (Int) -> Void = { _ in }

    func setInstant(_ enabled: Bool) {
        guard instant != enabled else { return }
        reset(pace, changedDevice: lastSource != nil)
        instant = enabled
    }

    // Dispatch on the leading edge. Debouncing only rejects subsequent presses,
    // so the first one never waits for release or a multi-press timeout.
    private func instantEdge(_ pressed: Bool, at time: Int) {
        guard pressed != instantDown else { return }
        instantDown = pressed
        guard pressed else { onProgress(0); return }
        let previous = lastPress
        lastPress = max(time, previous ?? time)
        if let previous, time - previous < 300 { return }
        onProgress(1)
        if lastSource == .preview || !canSend() {
            onResult(.dictate, nil)
        } else {
            onInstant(time)
        }
    }
    var isPending: Bool { timed.deadline != nil || radio.clicks.deadline != nil }

    enum Source { case bluetooth, usb, preview }
    var canSend: () -> Bool = { false }
    var onProgress: (Int) -> Void = { _ in }
    var onResult: (TapAction, Target?) -> Void = { _, _ in }

    init(now: @escaping @MainActor () -> Int = uptimeMS) { self.now = now }

    private func quarantine(at time: Int, pace: Pace) {
        // Device ticks round the window up naturally. The host may have
        // slight jitter and must independently establish the full interval.
        let requested = max(self.pace.rawValue, pace.rawValue) + Clicks.reportMS
        let quiet = max(warmup?.quiet ?? 0, requested)
        interruptedUntil = max(interruptedUntil, time + quiet)
        warmup = RadioWarmup(quiet: quiet)
    }

    func reset(_ pace: Pace, changedDevice: Bool = false) {
        // A new receiver or a wake-up may expose only the tail of a triple.
        // Wait out one quiet interval before arming a physical source.
        // A cancel followed by a slower preset must also extend the guard.
        // A faster preset cannot release the tail of a slower gesture.
        // Gaps, ambiguous levels and HID bounce clear the deadline before
        // reset. Rebuilding must not discard their remaining quiet interval.
        let time = now()
        let rejected = radio.isBlocked || (lastSource == .usb && timed.isBlocked(at: time))
        if changedDevice || isPending || rejected || (warmup != nil && self.pace != pace) {
            quarantine(at: time, pace: pace)
        }
        self.pace = pace
        instantDown = false
        lastRadioRelease = nil
        lastPress = nil
        pending?.cancel()
        focus = nil
        radioStart = nil
        lastSource = nil
        timed = Clicks(pace: pace)
        radio = RadioClicks(pace: pace)
        onProgress(0)
    }

    func cancel() {
        // Closing settings can also rebuild the recognizers. A later reset
        // cannot infer the quiet period from an already cancelled gesture.
        if isPending { quarantine(at: now(), pace: pace) }
        radioStart = nil
        if timed.deadline != nil { timed.interrupt(at: now()) }
        if radio.clicks.deadline != nil { radio.interrupt() }
        pending?.cancel()
        focus = nil
        onProgress(0)
    }

    private func begin(_ source: Source) {
        if lastSource != source {
            reset(pace)
            lastSource = source
        }
    }

    private func progress(_ clicks: Clicks, first: Bool, arrived: Int) {
        if first, clicks.isDown {
            previewOnly = lastSource == .preview || !canSend()
            focus = nil
            if !previewOnly {
                do throws(DJIShortcutBlock) { focus = .success(try DJIFocus.current(since: arrived)) }
                catch { focus = .failure(error) }
            }
        }
        onProgress(clicks.count + (clicks.isDown ? 1 : 0))
        if clicks.deadline == nil { focus = nil }
    }

    private func finish(_ gesture: TapAction) {
        onProgress(0)
        onResult(gesture, previewOnly || !canSend() ? nil : focus)
        focus = nil
    }

    func receive(_ event: Radio.Signal, arrived: Int) {
        // Idle telemetry must not cancel clicks on the on-screen test button.
        if lastSource == .preview && timed.deadline != nil { return }
        begin(.bluetooth)
        guard abs(now() - arrived) < 170 else {
            reset(pace, changedDevice: true)
            return
        }
        if var window = warmup {
            // Prime the recognizer with real releases during the guard.
            // A blocked press is never replayed or used to capture focus.
            guard window.accepts(event, arrived: arrived, notBefore: interruptedUntil) else {
                warmup = window
                // Only the last verified release can be a baseline. The
                // window already accounts for gaps and rejected presses.
                radio = RadioClicks(pace: pace)
                lastRadioRelease = nil
                if case .button(false, let device) = event {
                    lastRadioRelease = (arrived, device)
                    _ = radio.consume(event)
                }
                return
            }
            warmup = nil
        }
        if instant {
            guard case .button(let down, let device) = event else {
                reset(pace, changedDevice: true)
                return
            }
            let release = lastRadioRelease
            lastRadioRelease = down ? nil : (arrived, device)
            if down {
                guard let release, device - release.device == Clicks.reportMS,
                      (0..<280).contains(arrived - release.host) else { return }
            }
            instantEdge(down, at: arrived)
            return
        }
        let first = radio.clicks.deadline == nil
        if case .button(let pressed, let device) = event {
            if first && pressed { radioStart = (arrived, device) }
            // Even CRC-valid frames can arrive in a stale backlog. Do not
            // let a burst of old history stand in for a real quiet interval.
            if let start = radioStart, abs((arrived - start.host) - (device - start.device)) >= 170 {
                reset(pace, changedDevice: true)
                return
            }
        }
        if let result = radio.consume(event) {
            finish(result)
        } else {
            progress(radio.clicks, first: first, arrived: arrived)
        }
        if radio.clicks.deadline == nil { radioStart = nil }
    }

    func usb(_ pressed: Bool, at time: Int) {
        if lastSource == .preview && timed.deadline != nil { return }
        begin(.usb)
        if time <= interruptedUntil {
            if pressed { quarantine(at: time, pace: pace) }
            return
        }
        guard abs(now() - time) < 170 else { reset(pace, changedDevice: true); return }
        // The HID timestamp has satisfied the host guard. A physical
        // handover starts a fresh guard for the next radio connection.
        warmup = nil
        timedEdge(pressed, time)
    }

    func previewTap() {
        begin(.preview)
        let time = now()
        timedEdge(true, time)
        timedEdge(false, time)
    }

    private func timedEdge(_ pressed: Bool, _ time: Int) {
        if instant { instantEdge(pressed, at: time); return }
        pending?.cancel()
        let first = timed.deadline == nil
        timed.update(pressed: pressed, at: time)
        progress(timed, first: first, arrived: time)
        guard let deadline = timed.deadline else { return }
        pending = Task { [weak self, now] in
            // Let queued USB input stamped just before the deadline run first.
            do { try await Task.sleep(for: .milliseconds(max(1, deadline + 18 - now()))) } catch { return }
            guard let self, !Task.isCancelled else { return }
            if let result = self.timed.resolve(at: now()) { self.finish(result) } else { self.cancel() }
        }
    }
}

/// Both clocks must see an uninterrupted quiet interval. Device time alone
/// can race through a backlog, while host time alone can span a radio gap.
private struct RadioWarmup {
    let quiet: Int
    private var firstIdle: (host: Int, device: Int)?
    private var last: (host: Int, device: Int)?

    init(quiet: Int) { self.quiet = quiet }

    mutating func accepts(_ signal: Radio.Signal, arrived: Int, notBefore: Int) -> Bool {
        guard case .button(let down, let device) = signal else {
            firstIdle = nil
            last = nil
            return false
        }
        if let last, device - last.device != Clicks.reportMS || arrived < last.host
            || abs((arrived - last.host) - Clicks.reportMS) >= 170
        {
            firstIdle = nil
        }
        last = (arrived, device)
        if let start = firstIdle {
            let hostSpan = arrived - start.host
            let deviceSpan = device - start.device
            if abs(hostSpan - deviceSpan) >= 170 {
                firstIdle = nil
            } else if arrived >= notBefore && hostSpan >= quiet && deviceSpan >= quiet {
                return true
            }
        }
        if down { firstIdle = nil } else if firstIdle == nil { firstIdle = last }
        return false
    }
}
