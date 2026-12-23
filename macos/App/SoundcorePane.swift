import SwiftUI
import RemoteAudioProtocol

struct SoundcorePane: View {
    let outputDevice: String?
    let installDriver: () -> Void
    @ObservedObject private var microphone = SoundcoreManager.shared
    @ObservedObject private var siri = SiriBridge.shared
    var body: some View {
        SettingsPane(title: "Soundcore Work") {
            Section {
                SettingsRow(title: "Connection", statusDot: microphone.ready ? .green : .gray) {
                    Text(microphone.status).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                }
                if let info = microphone.info {
                    if let battery = info.battery { LabeledContent("Battery", value: "\(battery)%") }
                    if let battery = info.caseBattery { LabeledContent("Case Battery", value: "\(battery)%") }
                }
                if microphone.ready || microphone.connecting {
                    Button("Disconnect") { microphone.disconnect() }
                } else {
                    Button(microphone.scanning ? "Stop Searching" : "Find Soundcore Work") {
                        if microphone.scanning { microphone.stopSearching() } else { microphone.scan() }
                    }
                    if microphone.canReconnect && !microphone.scanning {
                        Button("Reconnect") { microphone.resumeReconnect() }
                    }
                    ForEach(microphone.devices) { device in
                        SettingsRow(title: device.name, subtitle: device.rssi == 0 ? "Connected to this Mac" : "Nearby · \(device.rssi) dBm") { Button("Connect") { microphone.connect(device) } }
                    }
                }
            } footer: {
                Text("After connecting once, VibeBridge reconnects when Soundcore Work is nearby and available. Disconnect pauses automatic reconnect until you choose Reconnect or reopen VibeBridge. Keep the phone Bluetooth connection off; its app pairing can stay intact.")
            }
            Section {
                if outputDevice == nil && !microphone.bridging {
                    SettingsRow(title: "Virtual Microphone", subtitle: "Install the included audio driver to stream to another app.") {
                        Button("Install Driver…", action: installDriver)
                    }
                } else {
                    Toggle("Use as Virtual Microphone", isOn: Binding(
                        get: { microphone.bridging }, set: { microphone.setSystemInput($0) }
                    ))
                    .disabled(siri.armed || !microphone.ready || (microphone.microphoneActive && !microphone.bridging))
                }
                if microphone.bridging {
                    ProgressView(value: Double(min(1, microphone.level * 10)))
                        .accessibilityLabel("Soundcore input level")
                }
            } footer: {
                Text("Choose \(outputDevice ?? "VibeBridge") in your voice app. Streaming continues until you turn it off or disconnect. The device may keep a recording.")
            }
            if siri.armed { Text("Stop the Siri Remote microphone before using Soundcore Work.") }
            Section {
                SoundcoreHoldButton().disabled(outputDevice == nil && !microphone.bridging)
            } header: { Text("Hold or Tap to Talk") }
            VoiceInputGainSection(device: .soundcore)
            VoiceReleaseBufferSection(device: .soundcore)
            if let error = microphone.error {
                Section { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            }
        }
    }
}

struct SoundcoreDiagnosticsSection: View {
    @ObservedObject private var microphone = SoundcoreManager.shared
    @ObservedObject private var siri = SiriBridge.shared
    var body: some View {
            Section {
                LabeledContent("Connection", value: microphone.status)
                if let info = microphone.info { LabeledContent("Firmware", value: info.firmware) }
                Button("Test Microphone for 8 Seconds") { microphone.testMicrophone() }
                    .disabled(siri.armed || !microphone.ready || microphone.microphoneActive)
                if microphone.frameCount > 0 {
                    LabeledContent("Audio Received", value: String(format: "%.1f seconds", Double(microphone.frameCount) * 0.02))
                }
                if microphone.microphoneActive {
                    ProgressView(value: Double(min(1, max(0, microphone.level * 10))))
                        .accessibilityLabel("Microphone level")
                    Button("Cancel Voice Input") { microphone.stopStream() }
                }
            } header: { Text("Soundcore Work") } footer: {
                Text("Audio stays in memory in VibeBridge; Soundcore’s firmware may retain a recording on the device.")
            }
            if let error = microphone.error {
                Section { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            }
    }
}
struct SoundcoreHotkeyGesture {
    enum Effect: Equatable { case none, begin, latch, stop, cancel }
    static let tapDuration: TimeInterval = 0.22
    private(set) var handsFree = false
    private var downAt: TimeInterval?
    private var stopOnRelease = false

    mutating func reset() { self = Self() }

    mutating func press(at time: TimeInterval) -> Effect {
        guard downAt == nil else { return .none }
        downAt = time
        stopOnRelease = handsFree
        return handsFree ? .none : .begin
    }

    mutating func release(at time: TimeInterval) -> Effect {
        guard let start = downAt else { return .none }
        downAt = nil
        if stopOnRelease {
            reset()
            return .stop
        }
        if time >= start, time - start <= Self.tapDuration {
            handsFree = true
            return .latch
        }
        reset()
        return .stop
    }

    mutating func interrupt() -> Effect {
        let preserveListening = handsFree && stopOnRelease
        downAt = nil
        stopOnRelease = false
        if preserveListening { return .none }
        reset()
        return .cancel
    }
}

private struct SoundcoreHoldButton: View {
    @ObservedObject private var microphone = SoundcoreManager.shared
    @ObservedObject private var siri = SiriBridge.shared
    @GestureState private var down = false
    @State private var gesture = SoundcoreHotkeyGesture()
    @State private var ownsHold = false

    var body: some View {
        Text(gesture.handsFree ? "Tap to stop" : "Hold to talk or tap for hands-free")
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(down || gesture.handsFree ? Color.accentColor : Color.secondary.opacity(0.14), in: Capsule())
            .gesture(DragGesture(minimumDistance: 0).updating($down) { _, value, _ in value = true })
            .disabled(siri.armed || !microphone.ready || (microphone.microphoneActive && !ownsHold))
            .onChange(of: down) { _, pressed in
                let now = ProcessInfo.processInfo.systemUptime
                let effect = pressed ? gesture.press(at: now) : gesture.release(at: now)
                switch effect {
                case .begin:
                    if microphone.bridging { ownsHold = microphone.resumeHold() }
                    else { microphone.setSystemInput(true); ownsHold = microphone.bridging }
                    if !ownsHold { gesture.reset() }
                case .stop: if ownsHold { microphone.releaseHold() }
                default: break
                }
            }
            .onChange(of: microphone.bridging) { _, active in
                if !active { ownsHold = false; gesture.reset() }
            }
            .onDisappear {
                if ownsHold { microphone.stopStream() }
                ownsHold = false
                gesture.reset()
            }
    }
}
