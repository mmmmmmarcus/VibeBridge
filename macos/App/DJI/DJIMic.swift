import AppKit
import CoreBluetooth
import Observation
import DJIProtocol

extension Link {
    var connectionStatus: String { self == .usb ? "USB connected" : "Bluetooth connected" }
}

extension TapAction {
    var name: String {
        switch self {
        case .dictate: "Dictate"
        case .send: "Send"
        case .undo: "Undo"
        }
    }
    var label: String {
        switch self {
        case .dictate: "Single"
        case .send: "Double"
        case .undo: "Triple"
        }
    }
}

@Observable
@MainActor
final class DJIMic {
    @ObservationIgnored private let bluetooth = Bluetooth()
    @ObservationIgnored private let usb = USB()
    @ObservationIgnored private let input: DJIInteraction
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var lockTokens: [NSObjectProtocol] = []
    @ObservationIgnored private var lifecycleActive = false
    @ObservationIgnored private var promptedForAccessibility = false
    var showsShortcutAccess: Bool { link != nil && !suspended }
    static let shared = DJIMic()
    private(set) var reconnects = 0
    private(set) var interruptedReports = 0
    private enum Suspension { case session, displays, system, lock }
    private var suspensions: Set<Suspension> = []
    private var suspended: Bool { !suspensions.isEmpty }
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var lastInventory = 0
    @ObservationIgnored private var closingDevices = false
    var preference: Preference {
        didSet {
            defaults.set(preference.rawValue, forKey: "dji.link")
            reconnect()
        }
    }
    var transmitter: String {
        didSet {
            defaults.set(transmitter, forKey: "dji.transmitter")
            reconnect()
        }
    }
    var instant: Bool {
        didSet {
            defaults.set(instant, forKey: "dji.instant")
            editing = nil
            shortcutIssue = nil
            lastShortcut = nil
            shortcutBlock = nil
            dispatchMS = nil
            input.setInstant(instant)
        }
    }
    var activeActions: [TapAction] { instant ? [.dictate] : TapAction.allCases }
    private(set) var lastShortcut: String?
    private(set) var shortcutBlock: DJIShortcutBlock?
    private(set) var dispatchMS: Int?

    var pace: Pace {
        didSet {
            defaults.set(pace.rawValue, forKey: "dji.pace")
            input.reset(pace)
        }
    }
    private var usbDisconnect = USB.Disconnect()
    private var usbDisconnected: Bool { usbDisconnect.excludes(usbInventory) }
    // A Bluetooth channel can still be open when button reports stall.
    // Keep Disconnect available in Settings without enabling shortcuts.
    var disconnectTarget: Link? {
        Self.disconnectTarget(link: link, radio: radioState)
    }

    static func disconnectTarget(link: Link?, radio: Bluetooth.State) -> Link? {
        if let link { return link }
        return radio == .interrupted || radio == .connecting ? .bluetooth : nil
    }

    var canReconnect: Bool { disconnectTarget == nil && (usbDisconnected || radioState == .disconnected) }
    private(set) var bindings: Bindings
    private(set) var radioState: Bluetooth.State = .off
    private(set) var transmitters: [Bluetooth.Transmitter] = []
    private(set) var deviceName = "DJI Mic Mini"
    private(set) var usbState: USB.State = .off
    private(set) var usbInventory: USB.Inventory = .missing
    var usbAttached: Bool { usbInventory.attached }
    private(set) var accessibility = false
    private(set) var bluetoothAccess = false
    private(set) var usbAccess = false
    @ObservationIgnored var onLinkChange: (() -> Void)?
    private(set) var link: Link?
    var menuVisible = false { didSet { input.cancel(); syncBatteryReader() } }
    var settingsVisible = false { didSet { syncBatteryReader() } }
    var devicePageVisible = false { didSet { syncBatteryReader() } }
    @ObservationIgnored private var batteryReader: USBBatteryReader?
    @ObservationIgnored var onBatteryChange: (() -> Void)?
    private(set) var batteries: [TransmitterBattery] = [] {
        didSet { if batteries != oldValue { onBatteryChange?() } }
    }

    private func syncBatteryReader() {
        let location: UInt32?
        if link == .usb, menuVisible || (settingsVisible && devicePageVisible),
           case let .single(port?, _) = usbInventory {
            location = port
        } else {
            location = nil
        }
        guard location != batteryReader?.location else { return }
        batteryReader?.cancel()
        batteryReader = nil
        batteries = []
        guard let location else { return }
        let reader = USBBatteryReader(location: location)
        batteryReader = reader
        reader.start { [weak self] in self?.batteries = $0 ?? [] }
    }

    var showUSB: Bool { preference == .usb || (preference == .automatic && usbInventory != .missing) }
    var showTransmitterPicker: Bool {
        preference != .usb && (transmitters.count > 1 || !transmitter.isEmpty || radioState == .ambiguous)
    }
    private(set) var practicing = false {
        didSet {
            input.reset(pace)
            result = nil
            physicalPresses = 0
            practicePulse = 0
            screenPreview = false
            if oldValue && !practicing { refreshShortcutAccess() }
        }
    }
    private(set) var physicalPresses = 0
    private(set) var practicePulse = 0
    private(set) var screenPreview = false
    private(set) var taps = 0
    private(set) var result: TapAction?
    var editing: TapAction? { didSet { input.cancel() } }
    var shortcutIssue: String?
    enum Page: String, CaseIterable { case device = "Device", shortcuts = "Shortcuts", practice = "Practice" }
    var page = Page.device {
        didSet {
            editing = nil
            shortcutIssue = nil
            practicing = page == .practice
        }
    }

    func closePane() {
        editing = nil
        shortcutIssue = nil
        if practicing { page = .device }
        input.cancel()
    }

    init(defaults: UserDefaults = .standard, input: DJIInteraction? = nil) {
        self.input = input ?? DJIInteraction()
        self.defaults = defaults
        preference = Preference(rawValue: defaults.string(forKey: "dji.link") ?? "") ?? .automatic
        transmitter = defaults.string(forKey: "dji.transmitter") ?? ""
        instant = defaults.bool(forKey: "dji.instant")
        pace = Pace(rawValue: defaults.integer(forKey: "dji.pace")) ?? .normal
        if let data = defaults.data(forKey: "dji.shortcuts"),
            let decoded = try? JSONDecoder().decode([TapAction: Shortcut].self, from: data)
        {
            bindings = Bindings(decoded)
        } else {
            bindings = Bindings()
        }
    }

    var ready: Bool { showsShortcutAccess && accessibility }

    var bluetoothStatus: String {
        if suspended { return "Suspended" }
        if !bluetoothAccess { return "Not allowed" }
        switch radioState {
        case .needsAccess: return "Not allowed"
        case .poweredOff: return "Bluetooth off"
        case .ambiguous: return "Select a transmitter"
        case .connecting: return "Connecting…"
        case .retrying: return "Reconnecting…"
        case .interrupted: return "Waiting for button reports"
        case .unsupported: return "Unsupported channel"
        case .disconnected: return "Disconnected from VibeBridge"
        case .live: return "Connected"
        default: return "Not connected"
        }
    }

    var status: String {
        if suspended { return "Suspended" }
        if let link { return link.connectionStatus }
        if disconnectTarget == .bluetooth { return bluetoothStatus }
        if canReconnect { return "Disconnected" }
        if preference != .bluetooth {
            switch usbInventory {
            case .multiple: return "Multiple USB receivers"
            case .single(location: nil, entryID: _): return "Check USB connection"
            default: break
            }
        }
        if preference == .usb || (usbAttached && preference != .bluetooth) {
            if usbState == .busy { return "USB in use" }
            if usbState == .needsAccess { return "USB not allowed" }
            if usbAttached { return "Connecting USB…" }
            return "USB disconnected"
        }
        if !bluetoothAccess { return "Bluetooth not allowed" }
        return bluetoothStatus
    }

    var usbConnectionIssue: String? {
        switch usbInventory {
        case .multiple: "Connect just one USB receiver."
        case .single(location: nil, entryID: _): "Check the receiver and the USB data cable."
        default: nil
        }
    }

    var hint: String? {
        if suspended { return nil }
        if link != nil {
            if !accessibility { return "Allow shortcuts to be sent to the active text field." }
            return nil
        }
        if radioState == .disconnected {
            return "The transmitter is still connected to macOS. Disconnect it in Bluetooth Settings or reconnect to VibeBridge."
        }
        if canReconnect && usbDisconnected { return "Reconnect or unplug and reinsert the receiver to restore button controls." }
        if preference != .bluetooth, let usbConnectionIssue { return usbConnectionIssue }
        if usbState == .needsAccess { return "Allow Input Monitoring to use the transmitter’s pairing button over USB." }
        if usbState == .busy { return "Button input from the receiver is unavailable. Retrying automatically." }
        if preference == .usb { return "Connect the receiver to your Mac with a USB data cable." }
        if radioState == .interrupted {
            return "Button reports paused. If dictation is running, use the keyboard shortcut to stop it."
        }
        if !bluetoothAccess { return "Allow Bluetooth access to connect your DJI Mic Mini." }
        switch radioState {
        case .ambiguous: return "Choose a transmitter or leave just one connected."
        case .poweredOff: return "The transmitter will reconnect when you turn on Bluetooth."
        case .connecting: return "Checking the transmitter’s pairing button signal."
        case .retrying: return "Keep the transmitter on. It will reconnect automatically."
        case .unsupported: return "Only the standard serial port on the first DJI Mic Mini is supported."
        default: return "Hold the pairing button for about 2 seconds, then connect the transmitter in Bluetooth settings."
        }
    }

    func prepareControls() {
        input.reset(pace)
        input.setInstant(instant)
        input.onInstant = { [weak self] time in
            guard let self, self.instant else { return }
            do throws(DJIShortcutBlock) {
                try DJIFocus.sendInstant(self.bindings[.dictate], since: time)
                self.dispatchMS = max(0, uptimeMS() - time)
                self.recordShortcut(.dictate)
            } catch {
                self.recordShortcut(.dictate, block: error)
            }
        }
        input.canSend = { [weak self] in
            guard let self else { return false }
            return self.inhibition == nil
        }
        input.onProgress = { [weak self] count in
            guard let self, self.taps != count else { return }
            // Count accepted leading edges only. In instant mode a release
            // can arrive in the same SwiftUI update as the press.
            if self.practicing && count > self.taps {
                self.screenPreview = self.input.isPreview
                if !self.screenPreview { self.physicalPresses += 1 }
                self.practicePulse += 1
            }
            self.taps = count
            if count > 0 { self.result = nil }
        }
        input.onResult = { [weak self] gesture, focus in
            guard let self else { return }
            if self.practicing {
                self.result = gesture
            } else {
                guard let focus else {
                    self.recordShortcut(gesture, block: self.inhibition ?? .changed)
                    return
                }
                do throws(DJIShortcutBlock) {
                    try focus.get().send(self.bindings[gesture])
                    self.recordShortcut(gesture)
                } catch {
                    self.recordShortcut(gesture, block: error)
                }
            }
        }
    }

    var inhibition: DJIShortcutBlock? {
        if menuVisible { return .menu }
        if editing != nil { return .editing }
        if practicing || !showsShortcutAccess { return .unavailable }
        if !accessibility { return .access }
        return ready ? nil : .unavailable
    }

    private func recordShortcut(_ gesture: TapAction, block: DJIShortcutBlock? = nil) {
        if block != nil || !instant { dispatchMS = nil }
        shortcutBlock = block
        let outcome = block == nil ? "Posted" : "Blocked"
        lastShortcut = "\(gesture.label) · \(bindings[gesture].keycaps.joined()) · \(outcome)"
    }

    func start() {
        guard !lifecycleActive else { return }
        lifecycleActive = true
        prepareControls()
        bluetooth.changed = { [weak self] in
            guard let self, !self.refreshing else { return }
            self.sync()
            // Immediately release or reacquire the HID interface on handover.
            DispatchQueue.main.async { [weak self] in self?.refresh() }
        }
        usb.changed = { [weak self] in
            guard let self, !self.refreshing else { return }
            self.sync()
            if self.usbState == .waiting {
                DispatchQueue.main.async { [weak self] in self?.refresh() }
            }
        }
        bluetooth.received = { [weak self] event in
            guard let self, self.link == .bluetooth else { return }
            switch event {
            case .signal(let signal, let arrived):
                if case .discontinuity = signal { self.interruptedReports &+= 1 }
                self.input.receive(signal, arrived: arrived)
            case .stalled: self.input.reset(self.pace)
            }
        }
        usb.invalidTime = { [weak self] in
            guard let self, self.link == .usb else { return }
            self.input.reset(self.pace, changedDevice: true)
        }
        usb.edge = { [weak self] down, time in
            if self?.link == .usb { self?.input.usb(down, at: time) }
        }
        let center = NSWorkspace.shared.notificationCenter
        func listen(_ event: NSNotification.Name, _ action: @escaping @MainActor @Sendable (DJIMic) -> Void) {
            let token = center.addObserver(forName: event, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { action(self) } }
            }
            observers.append(token)
        }
        listen(NSWorkspace.didActivateApplicationNotification) { hub in
            hub.input.cancel()
        }
        // Locking the console need not put a display to sleep. These
        // notifications complement the workspace sleep and session events.
        for locked in [true, false] {
            let name = Notification.Name(locked ? "com.apple.screenIsLocked" : "com.apple.screenIsUnlocked")
            let token = DistributedNotificationCenter.default().addObserver(forName: name, object: nil, queue: .main)
            {
                [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if locked {
                        self.suspensions.insert(.lock)
                        self.stopDevices()
                    } else {
                        self.suspensions.remove(.lock)
                        if !self.suspended { self.refresh() }
                    }
                }
            }
            lockTokens.append(token)
        }
        let transitions: [(Suspension, Notification.Name, Notification.Name)] = [
            (.system, NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification),
            (.displays, NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification),
            (
                .session, NSWorkspace.sessionDidResignActiveNotification,
                NSWorkspace.sessionDidBecomeActiveNotification
            ),
        ]
        for (reason, sleep, wake) in transitions {
            listen(sleep) { hub in
                hub.suspensions.insert(reason)
                hub.stopDevices()
            }
            listen(wake) { hub in
                hub.suspensions.remove(reason)
                if !hub.suspended { hub.refresh() }
            }
        }
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 { suspensions.insert(.displays) }
        refresh()
    }

    func stop() {
        lifecycleActive = false
        ticker?.invalidate()
        ticker = nil
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers.removeAll()
        lockTokens.forEach { DistributedNotificationCenter.default().removeObserver($0) }
        lockTokens.removeAll()
        stopDevices()
    }

    private var monitoring: Bool { lifecycleActive && !suspended && !closingDevices }

    private func scheduleCheck() {
        ticker?.invalidate()
        ticker = nil
        let btObserved = preference == .usb || !bluetoothAccess || bluetooth.watchingConnections
        guard
            let plan = WakePlan.next(
                enabled: monitoring, lastInventory: lastInventory, searchingUSB: preference != .bluetooth && link == nil,
                observing: btObserved,
                heartbeat: bluetooth.heartbeat, radioRetry: bluetooth.checkAt,
                usbRetry: usb.checkAt
            )
        else { return }
        let delay = max(0.05, Double(plan.deadline - uptimeMS()) / 1000)
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.monitoring else { return }
                if plan.work == .heartbeat {
                    self.bluetooth.checkHealth()
                    self.scheduleCheck()
                } else {
                    self.refresh()
                }
            }
        }
        timer.tolerance = min(delay * 0.1, 2)
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func stopDevices() {
        closingDevices = true
        refreshing = true
        input.reset(pace)
        bluetooth.stop()
        usb.stop()
        refreshing = false
        sync()
        closingDevices = false
    }

    func disconnect() {
        guard let target = disconnectTarget, !refreshing else { return }
        // Suppress immediate USB fallback in automatic mode as well. Only
        // the current receiver attachment is excluded, never its next plug.
        usbDisconnect.release(usbInventory)
        refreshing = true
        input.reset(pace, changedDevice: true)
        usb.stop()
        if target == .bluetooth { bluetooth.disconnect() }
        refreshing = false
        sync()
        refresh()
    }

    func reconnect() {
        usbDisconnect = USB.Disconnect()
        guard lifecycleActive else { return }
        stopDevices()
        bluetooth.retry()
        refresh()
    }

    func refresh() {
        guard monitoring, !refreshing else { return }
        refreshing = true
        lastInventory = uptimeMS()
        bluetoothAccess = preference != .usb && Bluetooth.allowed
        usbAccess = preference != .bluetooth && USB.allowed
        let inventory: USB.Inventory = preference == .bluetooth ? .missing : USB.inventory
        if inventory != usbInventory, link == .usb { input.reset(pace, changedDevice: true) }
        usbInventory = inventory
        if preference != .usb {
            bluetooth.refresh(preferred: transmitter)
        } else {
            bluetooth.stop()
        }
        if preference != .bluetooth && bluetooth.state != .live && !usbDisconnected {
            usb.refresh(usbInventory)
        } else {
            usb.stop()
        }
        refreshing = false
        sync(refreshAccess: true)
    }

    private func sync(refreshAccess: Bool = false) {
        guard !refreshing else { return }
        if (radioState != .retrying && bluetooth.state == .retrying)
            || (usbState != .busy && usb.state == .busy)
        {
            reconnects &+= 1
        }
        if radioState != .interrupted && bluetooth.state == .interrupted { interruptedReports &+= 1 }
        radioState = bluetooth.state
        usbState = usb.state
        transmitters = bluetooth.devices
        deviceName = bluetooth.name
        let usbLive = usbState == .live
        let btLive = radioState == .live
        let next = preference.select(bluetooth: btLive, usb: usbLive)
        let changed = link != next
        if changed {
            input.reset(pace, changedDevice: true)
            link = next
            onLinkChange?()
        }
        syncBatteryReader()
        if changed || refreshAccess || !showsShortcutAccess { refreshShortcutAccess() }
        scheduleCheck()
    }

    // A physical link can become ready during practice or setup. Defer
    // even the non-prompting check until shortcuts can be used again.
    private func refreshShortcutAccess() {
        guard showsShortcutAccess else {
            if accessibility { accessibility = false }
            return
        }
        guard !practicing, !closingDevices else { return }
        let trusted = DJIFocus.allowed
        if accessibility != trusted { input.cancel(); accessibility = trusted }
    }

    func tap() {
        guard practicing else { return }
        input.previewTap()
    }

    func save(_ shortcut: Shortcut, for gesture: TapAction) {
        guard shortcut.valid else { shortcutIssue = "Use a modifier with a letter or number."; return }
        guard bindings.assign(shortcut, to: gesture) else {
            shortcutIssue = instant
                ? "A saved multi-press action uses this shortcut. Turn off Instant Trigger to edit it."
                : "Another action already uses that shortcut."
            return
        }
        defaults.set(try? JSONEncoder().encode(bindings.stored), forKey: "dji.shortcuts")
        editing = nil
        shortcutIssue = nil
        input.reset(pace)
    }

    func resetBindings() {
        if instant {
            save(.standard(.dictate), for: .dictate)
            return
        }
        bindings = Bindings()
        defaults.removeObject(forKey: "dji.shortcuts")
        editing = nil
        shortcutIssue = nil
        input.reset(pace)
    }

    func grantBluetooth() {
        if CBManager.authorization == .notDetermined {
            bluetooth.requestAccess()
        } else {
            settings("com.apple.preference.security?Privacy_Bluetooth")
        }
    }

    func grantAccessibility() {
        guard showsShortcutAccess, !accessibility, !practicing else { return }
        if promptedForAccessibility {
            settings("com.apple.preference.security?Privacy_Accessibility")
        } else {
            promptedForAccessibility = true
            DJIFocus.request()
        }
    }

    func grantUSB() {
        if USB.needsPrompt {
            USB.request()
        } else {
            settings("com.apple.preference.security?Privacy_ListenEvent")
        }
    }

    var diagnosticSummary: String {
        "DJI Mic Mini: \(status) · Buttons only\nRetries \(reconnects) · signal gaps \(interruptedReports)"
    }

    func settings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:" + pane) { NSWorkspace.shared.open(url) }
    }
}
