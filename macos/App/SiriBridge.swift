import AppKit
import HelperProtocol
import RemoteAudioProtocol
import ServiceManagement
import SwiftUI

enum HoldKey: String, CaseIterable {
    case none = "Audio only", option = "Right Option", command = "Right Command", space = "Space"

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
    init(_ deliver: @escaping @Sendable (VoiceEvent?, VoiceInputDevice?) -> Void) { self.deliver = deliver }
    func began(device: String) { deliver(.started, VoiceInputDevice(rawValue: device)) }
    func audio(_ packet: Data) { deliver(.packet(packet), nil) }
    func ended() { deliver(.ended, nil) }
    func disconnected() { deliver(nil, nil) }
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

    func start(_ route: AudioRoute, key: HoldKey) {
        guard !armed else { return }
        guard key == .none || AXIsProcessTrusted() else {
            status = "Allow Accessibility for shortcuts, or select Audio only."
            return
        }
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
        hold = key
        armed = true
        waitingForCapture = true
        status = "Waiting for live Bluetooth traffic…"
        let client = NSXPCConnection(machServiceName: Identity.helper, options: .privileged)
        client.setCodeSigningRequirement(Identity.requirement(Identity.helper))
        client.remoteObjectInterface = NSXPCInterface(with: CaptureService.self)
        client.exportedInterface = NSXPCInterface(with: VoiceSink.self)
        let receiver = Receiver { [weak self] event, device in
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
        proxy.start(glassTail: VoiceReleaseBuffer.load(.siriGlass).effectiveDuration, aluminumTail: aluminumTail) { [weak self] ok in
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
            guard let device, device != .soundcore else { return }
            do { decoder = try OpusDecoder() }
            catch { stop("Siri audio decoder unavailable."); return }
            gain = VoiceInputGain.load(device)
            tail = device == .siriAluminum ? aluminumTail : 0
            drainAfter = nil
            lastPacket = Date()
            if !speaking { hold.post(down: true) }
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
        status = message
    }
}
