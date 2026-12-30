import AppKit
import HelperProtocol
import RemoteAudioProtocol
import ServiceManagement
import SwiftUI

enum HoldKey: String, CaseIterable {
    case none = "Audio only", option = "Right Option", command = "Right Command", space = "Space"

    init(_ action: ButtonAction) {
        switch action {
        case .rightOpt: self = .option
        case .rightCmd: self = .command
        case .spaceKey: self = .space
        default: self = .none
        }
    }

    func post(down: Bool) {
        let key: CGKeyCode
        let flags: CGEventFlags
        switch self {
        case .none: return
        case .option: key = 61; flags = .maskAlternate
        case .command: key = 54; flags = .maskCommand
        case .space: key = 49; flags = []
        }
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down) else { return }
        if self != .space { event.type = .flagsChanged }
        event.flags = down ? flags : []
        event.post(tap: .cghidEventTap)
    }
}

private final class Receiver: NSObject, VoiceSink {
    let deliver: @Sendable (VoiceEvent?, VoiceInputDevice?) -> Void
    let controlHandler: @Sendable (RemoteControlEvent) -> Void
    func control(_ event: Data) {
        guard let decoded = try? JSONDecoder().decode(RemoteControlEvent.self, from: event) else { return }
        controlHandler(decoded)
    }
    init(control: @escaping @Sendable (RemoteControlEvent) -> Void, deliver: @escaping @Sendable (VoiceEvent?, VoiceInputDevice?) -> Void) { self.deliver = deliver; self.controlHandler = control }
    func began(device: String) { deliver(.started, VoiceInputDevice(rawValue: device)) }
    func audio(_ packet: Data) { deliver(.packet(packet), nil) }
    func ended() { deliver(.ended, nil) }
    func disconnected() { deliver(nil, nil) }
}

enum PrivilegedHelperState {
    case ready, awaitingApproval, notRegistered, unsupported

    // A fresh install can return .notFound until the daemon has a background
    // task record. Only try to register when the app actually ships the helper.
    init(status: SMAppService.Status, bundled: Bool) {
        guard bundled else { self = .unsupported; return }
        switch status {
        case .enabled: self = .ready
        case .requiresApproval: self = .awaitingApproval
        case .notRegistered, .notFound: self = .notRegistered
        @unknown default: self = .unsupported
        }
    }

    static func isBundled(in bundle: Bundle) -> Bool {
        let contents = bundle.bundleURL.appendingPathComponent("Contents")
        return FileManager.default.isExecutableFile(atPath: contents.appendingPathComponent("MacOS/VibeBridgeHelper").path)
            && FileManager.default.isReadableFile(atPath: contents.appendingPathComponent("Library/LaunchDaemons/\(Identity.helper).plist").path)
    }
}

struct SiriReleaseDelays: Equatable {
    let glass: TimeInterval
    let aluminum: TimeInterval

    init(defaults: UserDefaults = .standard) {
        glass = VoiceReleaseBuffer.load(.siriGlass, defaults: defaults).effectiveDuration
        aluminum = VoiceReleaseBuffer.load(.siriAluminum, defaults: defaults).effectiveDuration
    }
}

@MainActor
final class SiriBridge: ObservableObject {
    @Published private(set) var status = "Off"
    @Published private(set) var armed = false
    @Published private(set) var speaking = false
    @Published private(set) var level: Float = 0
    private let service = SMAppService.daemon(plistName: Identity.helper + ".plist")
    private var connection: NSXPCConnection?
    private var session = UUID()
    var activeSession: UUID? { armed ? session : nil }
    private var activeRoute: AudioRoute?
    private var retryAfter: TimeInterval = 0
    private(set) var remoteConnected = false
    var onSetupChanged: (() -> Void)?
    private var output: VirtualMicrophone?
    private var decoder: OpusDecoder?
    private var gain = VoiceInputGain()
    private var hold = HoldKey.none
    private var watchdog: Task<Void, Never>?
    private var lastPacket = Date.distantPast
    private var drainAfter: Date?
    private var waitingForCapture = false
    private var tail: TimeInterval = 0
    private var activeDelays = SiriReleaseDelays()
    private var delayRefresh: Task<Void, Never>?

    static let shared = SiriBridge()
    var shortcut: (RemoteGeneration) -> ButtonAction = { _ in .audioOnly }
    var onControl: ((RemoteControlEvent) -> Void)?
    var onReset: (() -> Void)?
    private var suppressed = false
    private var labels = Set<String>()
    private var sessions = 0
    func capturesControls(for label: String?) -> Bool {
        guard armed, !waitingForCapture, let label else { return false }
        return labels.contains(String(label.prefix(17)))
    }
    private let helperBundled = PrivilegedHelperState.isBundled(in: .main)
    var helperState: PrivilegedHelperState {
        PrivilegedHelperState(status: service.status, bundled: helperBundled)
    }

    func setUpHelper() {
        guard !armed else { return }
        if helperState == .notRegistered {
            do { try service.register() }
            catch {
                // macOS may report a registration error while approval is pending.
                if helperState == .notRegistered {
                    status = "Helper registration failed (\((error as NSError).code)). Open VibeBridge from Applications and retry."
                    return
                }
            }
        }
        switch helperState {
        case .awaitingApproval:
            SMAppService.openSystemSettingsLoginItems()
        case .ready:
            status = "Off"
            onSetupChanged?()
        case .notRegistered:
            status = "Registration pending. Check Login Items & Extensions."
            SMAppService.openSystemSettingsLoginItems()
        case .unsupported:
            status = "Helper missing. Reinstall VibeBridge in Applications."
        }
    }

    func diagnostics(remote: String?) -> SettingsDiagnostics {
        let route = AudioRoute.current()?.name
        var state = SettingsDiagnostics()
        switch helperState {
        case .ready: state.helper = "Approved"
        case .awaitingApproval: state.helper = "Waiting for approval"
        case .notRegistered: state.helper = "Not set up"
        case .unsupported: state.helper = "Unavailable"
        }
        state.attention = status
        state.bridgeRunning = armed
        state.remoteConnected = remoteConnected
        state.setupIssues = SettingsDiagnostics.setupIssues(helper: helperState, outputDeviceName: route)
        if !armed && status == "Off" {
            state.attention = state.setupHint
        }
        state.report = .init(remoteAddress: remote, outputDevice: route,
                             voiceSessions: String(sessions), blockingIssues: [],
                             appLogAvailable: FileManager.default.fileExists(atPath: VibeBridgeLogPath))
        return state
    }

    func setVoiceSuppressed(_ value: Bool) {
        suppressed = value
        if value && speaking { finish() }
    }

    func disconnected() {
        guard remoteConnected || armed else { return }
        remoteConnected = false
        retryAfter = 0
        if armed { stop() } else { status = "Off" }
    }

    /// The helper takes both delays when it starts. Coalesce slider changes and
    /// wait for any active hold and its queued audio to finish before refreshing.
    func releaseDelayChanged() {
        guard armed else { return }
        delayRefresh?.cancel()
        delayRefresh = Task { [weak self] in
            repeat {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, self?.armed == true else { return }
            } while self?.speaking == true
            self?.onSetupChanged?()
        }
    }

    /// Only a fresh connection snapshot may open the helper. These paths never
    /// register a daemon, open Installer or ask for permissions.
    func synchronize(_ remotes: SiriRemoteConnection, recover: Bool) {
        guard !remotes.addresses.isEmpty else { disconnected(); return }
        let newlyConnected = !remoteConnected
        remoteConnected = true
        let route = AudioRoute.current()
        let delays = SiriReleaseDelays()
        let action = remotes.action(armed: armed, speaking: speaking,
                                    ready: helperState == .ready && route != nil,
                                    needsRecovery: recover || remotes.labels != labels || activeRoute != route || activeDelays != delays)
        switch action {
        case .idle:
            if newlyConnected { status = "Off" }
            return
        case .stop:
            stop()
            return
        case .restart: stop()
        case .start: break
        }
        guard let route, ProcessInfo.processInfo.systemUptime >= retryAfter else { return }
        start(route: route, labels: remotes.labels, delays: delays)
    }

    private func start(route: AudioRoute, labels: Set<String>, delays: SiriReleaseDelays) {
        self.labels = labels
        do {
            output = try VirtualMicrophone(device: route, source: .siri)
        } catch {
            stop("Cannot open \(route.name). Check the device in Audio MIDI Setup.")
            return
        }
        let token = UUID()
        session = token
        activeRoute = route
        armed = true
        waitingForCapture = true
        status = "Waiting for live Bluetooth traffic…"
        let client = NSXPCConnection(machServiceName: Identity.helper, options: .privileged)
        client.setCodeSigningRequirement(Identity.requirement(Identity.helper))
        client.remoteObjectInterface = NSXPCInterface(with: CaptureService.self)
        client.exportedInterface = NSXPCInterface(with: VoiceSink.self)
        let receiver = Receiver(control: { [weak self] control in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.session == token else { return }
                self.onControl?(control)
            }
        }) { [weak self] event, device in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.session == token else { return }
                guard let event else { self.stop("Check PacketLogger and Bluetooth capture setup."); return }
                self.receive(event, device: device)
            }
        }
        client.exportedObject = receiver
        client.interruptionHandler = { receiver.disconnected() }
        client.invalidationHandler = { receiver.disconnected() }
        connection = client
        client.resume()
        guard let proxy = client.remoteObjectProxyWithErrorHandler({ _ in receiver.disconnected() }) as? CaptureService
        else { stop("Helper unavailable."); return }
        activeDelays = delays
        proxy.start(remoteLabels: Array(labels), glassTail: delays.glass, aluminumTail: delays.aluminum) { [weak self] ok in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.session == token else { return }
                self.waitingForCapture = false
                if !ok { self.stop("Check the Apple PacketLogger installation."); return }
                if !self.speaking { self.status = "Waiting for Siri button" }
            }
        }
        let start = Date()
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard let self, self.session == token else { return }
                if self.waitingForCapture && Date().timeIntervalSince(start) > 15 {
                    self.stop("No live traffic. Check PacketLogger and Bluetooth settings.")
                    return
                }
                if self.output?.failed == true { self.stop("Audio output unavailable."); return }
                guard self.speaking else { continue }
                let now = Date()
                if let deadline = self.drainAfter {
                    if now >= deadline { self.finish() }
                } else if now.timeIntervalSince(self.lastPacket) > 3 {
                    self.finish()
                }
            }
        }
    }

    private func receive(_ event: VoiceEvent, device: VoiceInputDevice?) {
        switch event {
        case .started:
            guard !suppressed, let device, device != .soundcore else { return }
            do { decoder = try OpusDecoder() }
            catch { stop("Siri audio decoder unavailable."); return }
            gain = VoiceInputGain.load(device)
            // Glass already applies its cutoff to recorded frame numbers in the helper.
            tail = device == .siriAluminum ? activeDelays.aluminum : 0
            drainAfter = nil
            lastPacket = Date()
            if !speaking {
                sessions += 1
                let action = shortcut(device == .siriGlass ? .glassTouchSurface : .aluminumClickpad)
                hold = AXIsProcessTrusted() ? HoldKey(action) : .none
                hold.post(down: true)
            }
            speaking = true
            status = device == .siriGlass ? "Streaming · Glass" : "Streaming · Aluminum"
        case .packet(let packet):
            guard speaking, let buffer = try? decoder?.decode(packet), let data = buffer.floatChannelData?[0] else { return }
            let samples = gain.apply(Array(UnsafeBufferPointer(start: data, count: Int(buffer.frameLength))))
            output?.append(samples)
            level = samples.reduce(0) { max($0, abs($1)) }
            lastPacket = Date()
            if let deadline = drainAfter { drainAfter = max(deadline, lastPacket.addingTimeInterval(max(0.25, output?.queuedSeconds ?? 0))) }
        case .ended:
            drainAfter = Date().addingTimeInterval(max(0.25, tail, output?.queuedSeconds ?? 0))
        }
    }

    private func finish() {
        if speaking { hold.post(down: false) }
        speaking = false
        decoder = nil
        level = 0
        status = "Waiting for Siri button"
    }

    func stop(_ message: String = "Off") {
        session = UUID()
        watchdog?.cancel()
        delayRefresh?.cancel()
        finish()
        connection?.invalidate()
        connection = nil
        output?.stop()
        output = nil
        activeRoute = nil
        // A broken helper must not relaunch for each HID interface or focus event.
        retryAfter = message == "Off" ? 0 : ProcessInfo.processInfo.systemUptime + 15
        armed = false
        onReset?()
        status = message
    }
}
