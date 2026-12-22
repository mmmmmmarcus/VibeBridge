import AppKit
import HelperProtocol
import RemoteAudioProtocol
import ServiceManagement
import SwiftUI
import IOBluetooth
import CoreBluetooth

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

enum PrivilegedHelperState { case ready, awaitingApproval, notRegistered, unsupported }

struct MicrophoneBridgeStatus {
    let running: Bool
    let outputDeviceName: String?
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
    private var output: VirtualMicrophone?
    private var decoder: OpusDecoder?
    private var gain = VoiceInputGain()
    private var hold = HoldKey.none
    private var watchdog: Task<Void, Never>?
    private var lastPacket = Date.distantPast
    private var drainAfter: Date?
    private var waitingForCapture = false
    private var tail: TimeInterval = 0
    private var aluminumTail: TimeInterval = 0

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
    var helperState: PrivilegedHelperState {
        switch service.status {
        case .enabled: return .ready
        case .requiresApproval: return .awaitingApproval
        case .notRegistered: return .notRegistered
        default: return .unsupported
        }
    }

    func setUpHelper() {
        do {
            if service.status == .notRegistered { try service.register() }
            if service.status != .enabled { SMAppService.openSystemSettingsLoginItems() }
        } catch { status = "Check the installed app and helper approval." }
    }

    func menuStatus() -> MicrophoneBridgeStatus {
        MicrophoneBridgeStatus(running: armed, outputDeviceName: AudioRoute.current()?.name)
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
        state.setupIssues = SettingsDiagnostics.setupIssues(helper: helperState, outputDeviceName: route)
        state.report = .init(remoteAddress: remote, outputDevice: route,
                             voiceSessions: String(sessions), blockingIssues: [],
                             appLogAvailable: FileManager.default.fileExists(atPath: VibeBridgeLogPath))
        return state
    }

    func setVoiceSuppressed(_ value: Bool) {
        suppressed = value
        if value && speaking { finish() }
    }

    func recoverIfArmed() {
        guard armed, !speaking else { return }
        stop()
        toggle()
    }

    private static func remoteLabels() -> Set<String> {
        guard CBManager.authorization == .allowedAlways else { return [] }
        let devices = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
        let names = devices.compactMap { $0.name }.map { String($0.prefix(17)) }
        return Set(devices.compactMap { device in
            guard let name = device.name, name.lowercased().contains("remote") || name.lowercased().contains("siri") else { return nil }
            let label = String(name.prefix(17))
            return names.filter { $0 == label }.count == 1 ? label : nil
        })
    }

    func toggle() {
        if armed { stop(); return }
        guard !SoundcoreManager.shared.microphoneActive else { status = "Stop Soundcore Work first."; return }
        guard let route = AudioRoute.current() else { status = "Install the VibeBridge audio driver or BlackHole 2ch."; return }
        labels = Self.remoteLabels()
        do {
            if service.status == .notRegistered { try service.register() }
            guard service.status == .enabled else {
                status = "Approve VibeBridge under Login Items & Extensions, then retry."
                SMAppService.openSystemSettingsLoginItems()
                return
            }
            output = try VirtualMicrophone(device: route, siri: true)
        } catch {
            status = "Check the installed app, helper approval and audio device."
            return
        }
        let token = UUID()
        session = token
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
        aluminumTail = VoiceReleaseBuffer.load(.siriAluminum).effectiveDuration
        proxy.start(remoteLabels: Array(labels), glassTail: VoiceReleaseBuffer.load(.siriGlass).effectiveDuration, aluminumTail: aluminumTail) { [weak self] ok in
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
            tail = device == .siriAluminum ? aluminumTail : 0
            drainAfter = nil
            lastPacket = Date()
            if !speaking {
                sessions += 1
                let action = shortcut(device == .siriGlass ? .glassTouchSurface : .aluminumClickpad)
                hold = AXIsProcessTrusted() ? HoldKey(action) : .none
                hold.post(down: true)
            }
            speaking = true
            status = device == .siriGlass ? "Streaming · Black Glass" : "Streaming · Aluminum"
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
        finish()
        connection?.invalidate()
        connection = nil
        output?.stop()
        output = nil
        armed = false
        onReset?()
        status = message
    }
}
