import SwiftUI
import RemoteAudioProtocol

struct SoundcorePane: View {
    @ObservedObject private var microphone = SoundcoreManager.shared
    var body: some View {
        SettingsPane(title: "Soundcore Work") {
            Section {
                SettingsRow(title: "Connection", statusDot: microphone.ready ? .green : .gray) {
                    Text(microphone.ready ? "Connected" : microphone.status).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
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
            }
            if !microphone.ready, !microphone.connecting, let error = microphone.connectionError {
                Section { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            }
            VoiceInputGainSection(device: .soundcore)
        }
    }
}

struct SoundcoreDiagnosticsSection: View {
    @ObservedObject private var microphone = SoundcoreManager.shared
    var body: some View {
        Section {
            LabeledContent("Connection", value: microphone.status)
            if let info = microphone.info { LabeledContent("Firmware", value: info.firmware) }
            if microphone.frameCount > 0 {
                LabeledContent("Audio Received", value: String(format: "%.1f seconds", Double(microphone.frameCount) * 0.02))
            }
        } header: { Text("Soundcore Work") } footer: {
            Text("VibeBridge processes audio in memory. Soundcore may save recordings on the device.")
        }
        if let error = microphone.audioError ?? microphone.connectionError {
            Section { Text(error).foregroundStyle(.red).textSelection(.enabled) }
        }
    }
}
