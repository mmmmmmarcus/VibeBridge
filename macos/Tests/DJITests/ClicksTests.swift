import Testing
@testable import DJIProtocol

private func tap(_ clicks: inout Clicks, _ start: Int, duration: Int = 45) {
    clicks.update(pressed: true, at: start)
    clicks.update(pressed: true, at: start + 5)
    clicks.update(pressed: false, at: start + duration)
    clicks.update(pressed: false, at: start + duration + 1)
}

@Test func singleAndDoubleWaitForQuiet() {
    var clicks = Clicks()
    tap(&clicks, 0)
    #expect(clicks.resolve(at: 399) == nil)
    #expect(clicks.resolve(at: 400) == .dictate)
    #expect(clicks.resolve(at: 401) == nil)
    tap(&clicks, 800)
    tap(&clicks, 1080)
    #expect(clicks.resolve(at: 1480) == nil)
    #expect(clicks.resolve(at: 1589) == nil)
    #expect(clicks.resolve(at: 1590) == .send)
    #expect(clicks.resolve(at: 1600) == nil)
}

@Test func thirdDownPreemptsSendBeforeRelease() {
    for gap in 80...510 {
        var clicks = Clicks()
        tap(&clicks, 10)
        tap(&clicks, 300)
        clicks.update(pressed: true, at: 300 + gap)
        #expect(clicks.resolve(at: 810) == nil)
        clicks.update(pressed: false, at: 850)
        #expect(clicks.resolve(at: clicks.deadline!) == .undo)
    }
}

@Test func rejectsUnsafeSequences() {
    var clicks = Clicks()
    tap(&clicks, 0)
    tap(&clicks, 160)
    tap(&clicks, 320)
    tap(&clicks, 480)
    #expect(clicks.resolve(at: 900) == nil)
    tap(&clicks, 1800)
    tap(&clicks, 2100, duration: 701)
    #expect(clicks.resolve(at: 3000) == nil)
    tap(&clicks, 4000)
    tap(&clicks, 4067)
    #expect(clicks.resolve(at: 4577) == nil)
    tap(&clicks, 6000)
    tap(&clicks, 6200)
    #expect(clicks.resolve(at: 7100) == nil)
}

@Test func interruptionsNeverCommitTheTail() {
    var clicks = Clicks()
    tap(&clicks, 0)
    clicks.interrupt(at: 120)
    tap(&clicks, 240)
    tap(&clicks, 560)
    #expect(clicks.resolve(at: 1070) == nil)
    tap(&clicks, 2000)
    #expect(clicks.resolve(at: 2400) == .dictate)
    clicks.update(pressed: true, at: 3000)
    #expect(clicks.resolve(at: 3700) == nil)
    clicks.update(pressed: false, at: 3950)
    #expect(clicks.resolve(at: 4200) == nil)
}

@Test func bothConsumerUsagesRepresentOneShutter() {
    var key = Shutter()
    #expect(key.edge(page: 7, usage: 233, pressed: true) == nil)
    #expect(key.edge(page: 12, usage: 0xe2, pressed: true) == nil)
    #expect(key.edge(page: 12, usage: 233, pressed: true) == true)
    #expect(key.edge(page: 12, usage: 234, pressed: true) == nil)
    #expect(key.edge(page: 12, usage: 233, pressed: false) == nil)
    #expect(key.edge(page: 12, usage: 234, pressed: false) == false)
    #expect(key.edge(page: 12, usage: 233, pressed: false) == nil)
}

@Test func priority() {
    #expect(Preference.automatic.select(bluetooth: true, usb: true) == .bluetooth)
    #expect(Preference.automatic.select(bluetooth: false, usb: true) == .usb)
    #expect(Preference.bluetooth.select(bluetooth: false, usb: true) == nil)
    #expect(Preference.usb.select(bluetooth: true, usb: true) == .usb)
    #expect(Preference.automatic.select(bluetooth: false, usb: false) == nil)
}

@Test func fourOrMoreAndPressBoundariesCannotBecomeDouble() {
    for pace in Pace.allCases {
        for n in 4...14 {
            for gap in [80,110,pace.rawValue-1,pace.rawValue] {
                var clicks = Clicks(pace:pace)
                for index in 0..<n {
                    tap(&clicks, 200+index*gap)
                }
                let final = 200+(n-1)*gap+pace.rawValue+110
                #expect(clicks.resolve(at:final) == nil)
                #expect(clicks.resolve(at:final+1) == nil)
            }
        }
        for elapsed in [700,701,10_000] {
            var clicks = Clicks(pace:pace)
            tap(&clicks,100)
            tap(&clicks,300,duration:elapsed)
            #expect(clicks.resolve(at:300+elapsed+250) == nil)
        }
    }
}

@Test func interruptedOrReorderedReportsNeverFlushAnOldSequence() {
    for time in [0,1,120,166,189] {
        var clicks = Clicks()
        tap(&clicks,80)
        tap(&clicks,210)
        clicks.update(pressed:true,at:time)
        #expect(clicks.resolve(at:720) == nil)
    }
    var clicks = Clicks()
    tap(&clicks,100)
    tap(&clicks,300)
    #expect(clicks.resolve(at:810) == .send)
    for now in 810...1210 { #expect(clicks.resolve(at:now) == nil) }
}

@Test func oldHIDEventsCannotRearmReturn() {
    var interrupted = Clicks()
    tap(&interrupted, 100, duration: 20)
    interrupted.interrupt(at: 400)
    tap(&interrupted, 300, duration: 20)
    tap(&interrupted, 830, duration: 20) // still inside the 400...910 guard
    tap(&interrupted, 1050, duration: 20)
    #expect(interrupted.resolve(at: 1560) == nil)

    var resolved = Clicks()
    tap(&resolved, 80, duration: 320)
    #expect(resolved.resolve(at: 558) == .dictate)
    tap(&resolved, 430, duration: 20)
    tap(&resolved, 620, duration: 20)
    #expect(resolved.resolve(at: 1130) == nil)

    var staleTimer = Clicks()
    tap(&staleTimer, 0)
    staleTimer.update(pressed: false, at: 650)
    #expect(staleTimer.resolve(at: 400) == nil)
    #expect(staleTimer.deadline == nil)
}

@Test func sampledWindowsAndFinalTickPriority() {
    for (pace, ticks) in [(Pace.fast, 3), (.normal, 4), (.relaxed, 6)] {
        #expect(Clicks.reportMS == 110)
        #expect(pace.reportWindow == ticks * 110)
        for third in [false, true] {
            var radio = RadioClicks(pace: pace)
            var actions = [TapAction]()
            let deadline = 3 + ticks + 1
            for index in 0...(deadline + ticks + 2) {
                let positive = index == 1 || index == 3 || (third && index == deadline)
                if let action = radio.consume(.button(pressed: positive, milliseconds: (index + 1) * 110)) {
                    actions.append(action)
                    #expect(index == (third ? deadline + ticks : deadline))
                }
            }
            #expect(actions == (third ? [.undo] : [.send]))
        }
    }
}

@Test func firstGenerationDiscoveryNames() {
    for name in ["DJI Mic Mini", "DJIMicMini-123ABC", " DJI Mic Mini - 82C069 ", "DJI Mic Mini (123xyz)"] {
        #expect(MiniName.matches(name))
    }
    for name in ["DJI Mic Mini 2", "DJI Mic Mini 2S - 012345", "DJIMicMini-2S", "DJI Mic Mini (2)",
                 "DJI Mic Mini - 2 - 123ABC", "DJI Mic Mini-", "DJI Mic Mini_12345", "DJI Mic Mini-1234 5"] {
        #expect(!MiniName.matches(name))
    }
}
