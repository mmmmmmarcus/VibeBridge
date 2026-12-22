import AppKit
import HelperProtocol
import RemoteAudioProtocol
import SwiftUI

@main
enum Launch {
    @MainActor static func main() {
        do {
            // Share only the process lock with the retired app. Both products own
            // the same hardware and must never run their audio bridges together.
            let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                appropriateFor: nil, create: true).appendingPathComponent("com.viberemote.app", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let owner = try SingleInstanceOwnership(url: directory.appendingPathComponent("instance.lock"))
            guard owner.acquired else {
                if let existing = NSRunningApplication.runningApplications(withBundleIdentifier: Identity.app)
                    .first(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
                    existing.activate(options: [])
                } else {
                    let alert = NSAlert()
                    alert.messageText = "Voice devices are in use"
                    alert.informativeText = "Quit vvhisper before opening VibeBridge."
                    alert.runModal()
                }
                return
            }
            withExtendedLifetime(owner) { BridgeApp.main() }
        } catch { exit(1) }
    }
}

@MainActor
private final class Delegate: NSObject, NSApplicationDelegate {
    let sound = SoundcoreManager.shared
    let siri = SiriBridge()
    func applicationDidFinishLaunching(_ notification: Notification) { sound.start() }
    func applicationWillTerminate(_ notification: Notification) {
        siri.stop()
        sound.shutdown()
    }
}

private struct BridgeApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate
    var body: some Scene {
        MenuBarExtra {
            BridgePanel(sound: delegate.sound, siri: delegate.siri)
        } label: {
            StatusIcon(sound: delegate.sound, siri: delegate.siri)
        }.menuBarExtraStyle(.window)
    }
}

private struct StatusIcon: View {
    @ObservedObject var sound: SoundcoreManager
    @ObservedObject var siri: SiriBridge
    var body: some View {
        let active = sound.bridging || siri.speaking
        Image(systemName: active ? "mic.fill" : (siri.armed ? "waveform.circle.fill" : "waveform.circle"))
            .accessibilityLabel(active ? "VibeBridge streaming" : "VibeBridge")
    }
}

private struct BridgePanel: View {
    @ObservedObject var sound: SoundcoreManager
    @ObservedObject var siri: SiriBridge
    @State private var route: AudioRoute?
    @AppStorage("siriShortcut") private var key: HoldKey = .none
    @State private var tuning = false
    @State private var source = VoiceInputDevice.siriGlass
    @GestureState private var holding = false
    @State private var startedHold = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("VibeBridge", systemImage: "waveform.circle.fill").font(.title2.bold())
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q")
            }
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(route?.name ?? "Virtual microphone missing").bold()
                    Text(route == nil ? "Install BlackHole 2ch to route audio." : "Choose this input in your voice app.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button { route = .current() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Refresh audio devices").disabled(sound.bridging || siri.armed)
            }.padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
            siriSection
            Divider()
            soundSection
            Divider()
            DisclosureGroup("Microphone settings", isExpanded: $tuning) {
                Picker("Device", selection: $source) {
                    Text("Siri · Black Glass").tag(VoiceInputDevice.siriGlass)
                    Text("Siri · Aluminum").tag(VoiceInputDevice.siriAluminum)
                    Text("Soundcore Work").tag(VoiceInputDevice.soundcore)
                }
                Tuning(device: source).id(source)
            }.disabled(siri.armed || sound.bridging)
        }
        .padding(18).frame(width: 360)
        .onAppear { if !siri.armed && !sound.bridging { route = .current() } }
        .onDisappear { endHold() }
    }

    private var siriSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Siri Remote", systemImage: "av.remote").font(.headline)
                Spacer()
                Button(siri.armed ? "Stop" : "Enable") {
                    if siri.armed { siri.stop() }
                    else if !sound.bridging, let route { siri.start(route, key: key) }
                }.disabled(!siri.armed && (route == nil || sound.bridging))
            }
            Text(siri.status).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if siri.speaking { ProgressView(value: Double(min(1, siri.level))) }
            Picker("Hold Siri", selection: $key) {
                ForEach(HoldKey.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.disabled(siri.armed)
            if !siri.armed {
                Text("Uses Apple PacketLogger to read live Bluetooth traffic while enabled.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var soundSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Soundcore Work", systemImage: "mic").font(.headline)
                if let battery = sound.info?.battery { Text("\(battery)%").foregroundStyle(.secondary) }
                Spacer()
                if sound.ready || sound.connecting {
                    Button(sound.ready ? "Disconnect" : "Cancel") { sound.disconnect() }
                } else if sound.scanning {
                    Button("Stop search") { sound.stopSearching() }
                } else {
                    Button("Search") { sound.scan() }
                }
            }
            Text(sound.status).foregroundStyle(.secondary)
            if let error = sound.error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            if sound.ready {
                if sound.bridging { ProgressView(value: Double(min(1, sound.level * 5))) }
                HStack {
                    Button(sound.bridging ? "Stop microphone" : "Start microphone") {
                        if sound.bridging { sound.stopStream() }
                        else if !siri.armed, let route { sound.startStream(to: route) }
                    }.buttonStyle(.borderedProminent)
                    Text("Hold to talk").padding(.horizontal, 10).padding(.vertical, 5)
                        .background(holding ? Color.accentColor : Color.secondary.opacity(0.14), in: Capsule())
                        .gesture(DragGesture(minimumDistance: 0).updating($holding) { _, state, _ in state = true })
                        .onChange(of: holding) { _, down in
                            if !down { endHold(); return }
                            guard !siri.armed, let route else { return }
                            if sound.bridging { startedHold = sound.resumeHold() }
                            else { sound.startStream(to: route); startedHold = sound.bridging }
                        }
                }.disabled(!sound.bridging && (siri.armed || route == nil))
            } else if !sound.connecting {
                ForEach(sound.devices) { device in
                    Button("Connect \(device.name) · \(device.rssi) dBm") { sound.connect(device) }
                }
            }
        }
    }

    private func endHold() {
        if startedHold { startedHold = false; sound.releaseHold() }
    }
}

private struct Tuning: View {
    @AppStorage var gain: Double
    @AppStorage var enabled: Bool
    @AppStorage var duration: Double

    init(device: VoiceInputDevice) {
        _gain = AppStorage(wrappedValue: 0, VoiceInputGain.key(device))
        _enabled = AppStorage(wrappedValue: true, device.enabledKey)
        _duration = AppStorage(wrappedValue: 1, device.durationKey)
    }

    var body: some View {
        VStack {
            Slider(value: $gain, in: 0...24, step: 1) { Text("Gain  +\(Int(gain)) dB") }
            Toggle("Release buffer", isOn: $enabled)
            Slider(value: $duration, in: 0.1...2, step: 0.1) {
                Text("\(duration, specifier: "%.1f") s")
            }.disabled(!enabled)
        }.monospacedDigit()
    }
}
