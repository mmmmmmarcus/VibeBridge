import AppKit
import Testing
import DJIProtocol
@testable import VibeBridge

@Test func originalTransmitterNamesOnly() {
    #expect(MiniName.matches("DJI Mic Mini - 82C069"))
    #expect(MiniName.matches("DJIMicMini-123ABC"))
    #expect(MiniName.matches("DJI Mic Mini"))
    #expect(!MiniName.matches("DJI Mic Mini 2 - 123456"))
    #expect(!MiniName.matches("DJI Mic Mini 2S - 123456"))
    #expect(!MiniName.matches("other DJI Mic Mini"))
}

@MainActor @Test func offlinePracticeRemainsIsolated() async throws {
    // Keep the simulated triple independent of other tests occupying MainActor.
    var time = 10_000
    let control = DJIInteraction(now: { time })
    var fired: [TapAction] = []
    control.onResult = { action, focus in
        #expect(focus == nil)
        fired.append(action)
    }
    control.canSend = { true }  // Synthetic clicks never take a real snapshot.
    for index in 1...3 {
        control.previewTap()
        control.receive(.button(pressed: false, milliseconds: index * 110), arrived: time)
        if index < 3 { time += 124 }
    }
    time += Pace.normal.rawValue + 18
    try await awaitDelivery { !control.isPending }
    #expect(fired == [.undo])
}

@MainActor @Test func usbCancelWhileAwaitingThirdTap() async throws {
    let control = DJIInteraction()
    var fired = false
    control.onResult = { _, _ in fired = true }
    for _ in 0..<2 {
        control.usb(true, at: uptimeMS())
        control.usb(false, at: uptimeMS())
        try await Task.sleep(for: .milliseconds(142))
    }
    control.cancel()
    try await Task.sleep(for: .milliseconds(580))
    #expect(!fired)
}

@MainActor @Test func switchingTransportsDropsPendingSequence() {
    // Keep the original device timestamps even when another test occupies the main actor.
    var time = 10_000
    let control = DJIInteraction(now: { time })
    var fired: [TapAction] = []
    control.onResult = { action, _ in fired.append(action) }
    for (index, down) in [false, true, false].enumerated() {
        control.receive(.button(pressed: down, milliseconds: 110 * (index + 1)), arrived: time)
        time += 110
    }
    #expect(control.isPending)
    control.reset(.normal, changedDevice: true)
    for _ in 0..<2 {
        control.usb(true, at: time)
        control.usb(false, at: time)
        #expect(!control.isPending)
        time += 112
    }
    #expect(fired.isEmpty)
}

@MainActor @Test func timeoutsNeverPlayBackActions() {
    let control = DJIInteraction()
    var fired: [TapAction] = []
    control.onResult = { action, _ in fired.append(action) }
    for (index, bit) in "010010000000".enumerated() {
        let signal = Radio.Signal.button(pressed: bit == "1", milliseconds: 110 * (index + 1))
        control.receive(signal, arrived: uptimeMS() - (index == 5 ? 300 : 0))
    }
    #expect(fired.isEmpty)
}

@MainActor @Test func reconnectionAtTheTailOfATriple() {
    let control = DJIInteraction()
    var fired: [TapAction] = []
    control.onResult = { gesture, _ in fired.append(gesture) }
    control.reset(.normal, changedDevice: true)
    for (index, bit) in "010010000000".enumerated() {
        let signal = Radio.Signal.button(pressed: bit == "1", milliseconds: 110 * (index + 1))
        control.receive(signal, arrived: uptimeMS())
    }
    #expect(fired.isEmpty)
}

@MainActor @Test func staleFirstPressCannotBecomeDouble() {
    let control = DJIInteraction()
    var fired: [TapAction] = []
    control.onResult = { gesture, _ in fired.append(gesture) }
    for (index, bit) in "100100100000000".enumerated() {
        // The radio clock may have been running for minutes before the app
        // became active. Don't compare it directly to the host's uptime.
        let signal = Radio.Signal.button(pressed: bit == "1", milliseconds: 400_000 + 110 * index)
        control.receive(signal, arrived: uptimeMS() - (index == 0 ? 600 : 0))
    }
    #expect(fired.isEmpty)
}

@MainActor @Test func settingsPersistIndependently() throws {
    let domain = "test.dji-vibe-mic." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    let first = DJIMic(defaults: defaults)
    #expect(first.link == nil)
    defaults.set(false, forKey: "dji.enabled") // Old Pause Listening preference.
    defaults.set(9, forKey: "dji.gain") // Preserve old preferences without using them.
    first.pace = .fast
    first.preference = .usb
    first.save(Shortcut(13, [.maskControl, .maskShift]), for: .send)
    let second = DJIMic(defaults: defaults)
    #expect(second.link == nil && second.status == "USB disconnected")
    #expect(defaults.integer(forKey: "dji.gain") == 9)
    #expect(second.pace == .fast)
    #expect(second.preference == .usb)
    #expect(second.bindings[.send].key == 13)
    #expect(second.bindings[.undo] == Shortcut.standard(.undo))
    #expect(second.bindings[.dictate] == Shortcut.standard(.dictate))
    second.resetBindings()
    #expect(DJIMic(defaults: defaults).bindings[.send] == Shortcut.standard(.send))
}

@MainActor @Test func menuOnlyShowsLiveDJILinks() {
    let menu = NSMenu()
    MenuBarManager.finishDeviceSection(in: menu, djiLink: nil, target: nil)
    #expect(menu.items.isEmpty)

    menu.addItem(withTitle: "Soundcore Work", action: nil, keyEquivalent: "")
    MenuBarManager.finishDeviceSection(in: menu, djiLink: nil, target: nil)
    #expect(menu.items.map(\.title) == ["Soundcore Work", ""])
    #expect(menu.items.last?.isSeparatorItem == true)

    for (link, title) in [(Link.usb, "USB connected"), (.bluetooth, "Bluetooth connected")] {
        menu.removeAllItems()
        MenuBarManager.finishDeviceSection(in: menu, djiLink: link, target: nil)
        #expect(menu.items.map(\.title) == ["DJI Mic Mini · " + title, ""])
        #expect(menu.items.first?.submenu?.items.map(\.title) == ["DJI Mic Mini Settings…", "Disconnect"])
        #expect(menu.items.last?.isSeparatorItem == true)
    }
}

@MainActor @Test func reopeningSettingsRestoresPaneWithoutArmingTheTestButton() throws {
    let domain = "test.dji-vibe-mic." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    let hub = DJIMic(defaults: defaults)
    #expect(hub.link == nil && !hub.canReconnect)
    #expect(!hub.showUSB && !hub.showTransmitterPicker)
    hub.preference = .usb
    #expect(hub.showUSB)
    hub.page = .shortcuts
    hub.editing = .send
    hub.page = .practice
    #expect(hub.editing == nil && hub.practicing)
    hub.closePane()
    #expect(!hub.practicing && hub.page == .device)
    let reopened = DJIMic(defaults: defaults)
    #expect(!reopened.practicing)
    #expect(!reopened.ready && !reopened.canReconnect)
    #expect(reopened.diagnosticSummary.contains("Buttons only"))
}

@MainActor @Test func validButBackloggedBluetoothCannotSend() {
    let control = DJIInteraction()
    var results = [TapAction]()
    control.onResult = { action, _ in results.append(action) }
    // Every report is logically valid, but a half-second sequence arrived
    // in one scheduler turn. Do not replay the past as a fresh double.
    let stamp = uptimeMS()
    for (index, bit) in "0100100000000".enumerated() {
        control.receive(.button(pressed:bit == "1",milliseconds:110*(index+1)),arrived:stamp)
    }
    #expect(results.isEmpty)
    #expect(!control.isPending)
}

@MainActor @Test func ambiguousTransmittersDoNotTakeControl() {
    #expect(Bluetooth.choose(connected:["a","b"],preferred:"",pinned:nil) == nil)
    #expect(Bluetooth.choose(connected:["a"],preferred:"",pinned:nil) == "a")
    #expect(Bluetooth.choose(connected:["b"],preferred:"",pinned:"a") == nil)
    #expect(Bluetooth.choose(connected:["b","a"],preferred:"",pinned:"a") == "a")
    #expect(Bluetooth.choose(connected:["b","a"],preferred:"b",pinned:"a") == "b")
    #expect(Bluetooth.choose(connected:["a"],preferred:"b",pinned:nil) == nil)
}

@MainActor @Test func diagnosticsContainNoPersonalOrHardwareIdentifiers() {
    let domain = "test.safe."+UUID().uuidString
    let prefs = UserDefaults(suiteName:domain)!
    defer { prefs.removePersistentDomain(forName:domain) }
    prefs.set("PRIVATE_IDENTIFIER",forKey:"dji.transmitter")
    let hub = DJIMic(defaults:prefs)
    let report = hub.diagnosticSummary
    #expect(report.contains("Retries 0"))
    #expect(!report.contains("PRIVATE_IDENTIFIER"))
    #expect(!report.contains("/Users/"))
    #expect(!report.contains("http"))
    #expect(report.split(separator:"\n").count == 2)
}

@MainActor @Test func cancelThenResetCannotTurnTailOfTripleIntoSend() {
    // The two subsequent edges must land inside the interrupted gesture,
    // even when another test occupies the main actor for a full click window.
    var time = 10_000
    let control = DJIInteraction(now: { time })
    var actions: [TapAction] = []
    control.onResult = { action, _ in actions.append(action) }
    for index in 0..<3 {
        control.usb(true, at: time)
        control.usb(false, at: time)
        if index == 0 {
            control.cancel()
            control.reset(.normal)
        }
        #expect(!control.isPending)
        time += 200
    }
    #expect(actions.isEmpty)
}

@MainActor @Test func usbResetPreservesRejectionAfterBounce() {
    let control = DJIInteraction(now: { 10_100 })
    var candidates = 0
    control.canSend = { candidates += 1; return false }
    control.usb(true, at: 10_000)
    control.usb(false, at: 10_020)
    control.usb(true, at: 10_030) // too soon to be a second tap
    #expect(!control.isPending)
    control.reset(.fast)
    control.usb(false, at: 10_050)
    control.usb(true, at: 10_230)
    #expect(!control.isPending)
    #expect(candidates == 1)
    control.cancel()
}

@MainActor @Test func manualUSBDisconnectOnlyExcludesTheCurrentAttachment() {
    let receiver = USB.Inventory.single(location: 123, entryID: 1)
    var disconnect = USB.Disconnect()
    #expect(!disconnect.excludes(receiver))
    disconnect.release(receiver)
    #expect(disconnect.excludes(receiver))
    #expect(!disconnect.excludes(.missing))
    #expect(!disconnect.excludes(.multiple))
    #expect(disconnect.excludes(receiver))
    #expect(!disconnect.excludes(.single(location: 123, entryID: 2)))
    #expect(!disconnect.excludes(.single(location: 456, entryID: 3)))
    disconnect = USB.Disconnect()
    #expect(!disconnect.excludes(receiver))
}

@MainActor @Test func disconnectTargetsTheActiveTransportEvenDuringHandover() {
    #expect(DJIMic.disconnectTarget(link: .usb, radio: .connecting) == .usb)
    #expect(DJIMic.disconnectTarget(link: .usb, radio: .interrupted) == .usb)
    #expect(DJIMic.disconnectTarget(link: .bluetooth, radio: .live) == .bluetooth)
    #expect(DJIMic.disconnectTarget(link: nil, radio: .interrupted) == .bluetooth)
    #expect(DJIMic.disconnectTarget(link: nil, radio: .connecting) == .bluetooth)
    for state in [Bluetooth.State.disconnected, .waiting, .off, .ambiguous, .notPaired, .needsAccess] {
        #expect(DJIMic.disconnectTarget(link: nil, radio: state) == nil)
    }
}
