import SwiftUI
import DJIProtocol

struct DJIPane: View {
    @Bindable var mic: DJIMic

    var body: some View {
        SettingsPane(title: "DJI Mic Mini") {
            Section {
                Picker("DJI Mic Mini", selection: $mic.page) {
                    ForEach(DJIMic.Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            }
            switch mic.page {
            case .device:
                device
                    .onAppear { mic.devicePageVisible = true }
                    .onDisappear { mic.devicePageVisible = false }
            case .shortcuts: shortcuts
            case .practice: practice
            }
        }
        .background(DJIKeyRecorder(hub: mic, recording: mic.editing))
        .onAppear { mic.refresh() }
        .onDisappear { mic.closePane() }
    }

    @ViewBuilder private var device: some View {
        Section {
            SettingsRow(title: mic.status, statusDot: mic.link == nil ? .secondary : .green) {
                if let link = mic.disconnectTarget {
                    Button("Disconnect") { mic.disconnect() }
                        .accessibilityIdentifier("settings.dji.disconnect")
                        .help(link == .usb
                            ? "Release button controls and battery monitoring. USB audio stays available."
                            : "Disconnect this transmitter from the Mac, including Bluetooth audio.")
                } else if mic.canReconnect {
                    Button("Reconnect") { mic.reconnect() }
                        .accessibilityIdentifier("settings.dji.reconnect")
                }
            }
            Picker("Connection", selection: $mic.preference) {
                Text("Prefer Bluetooth").tag(Preference.automatic)
                Text("Bluetooth Only").tag(Preference.bluetooth)
                Text("USB Only").tag(Preference.usb)
            }
            if mic.showTransmitterPicker {
                Picker("Transmitter", selection: $mic.transmitter) {
                    Text("Automatic").tag("")
                    if !mic.transmitter.isEmpty && !mic.transmitters.contains(where: { $0.id == mic.transmitter }) {
                        Text("Selected transmitter unavailable").tag(mic.transmitter)
                    }
                    ForEach(mic.transmitters) { device in
                        Text(device.name + (device.connected ? "" : " · Offline")).tag(device.id)
                    }
                }
            }
            if mic.preference != .usb {
                SettingsRow(title: "Bluetooth", subtitle: mic.radioState == .live ? mic.deviceName : mic.bluetoothStatus) {
                    if !mic.bluetoothAccess {
                        Button("Allow Access…") { mic.grantBluetooth() }
                    } else {
                        Button("Bluetooth Settings…") { mic.settings("com.apple.BluetoothSettings") }
                        if !mic.canReconnect && [.unsupported, .retrying, .interrupted].contains(mic.radioState) {
                            Button("Retry") { mic.reconnect() }
                        }
                    }
                }
            }
            if mic.showUSB {
                SettingsRow(title: "USB Receiver", subtitle: mic.usbConnectionIssue) {
                    if !mic.usbAttached {
                        Text("Not connected").foregroundStyle(.secondary)
                    } else if mic.usbState == .busy {
                        Button("Retry") { mic.reconnect() }
                    } else if !mic.usbAccess {
                        Button("Allow Input Monitoring…") { mic.grantUSB() }
                    } else {
                        Text(mic.link == .usb ? "Connected" : "Attached").foregroundStyle(.secondary)
                    }
                }
            }
            ForEach(mic.batteries) { tx in
                SettingsRow(title: "Transmitter \(tx.id) Battery") {
                    let tint: Color = tx.charging || tx.bars > 2 ? .green : .orange
                    HStack(spacing: 8) {
                        Text(tx.label).monospacedDigit()
                        if tx.charging { Image(systemName: "bolt.fill").foregroundStyle(.green) }
                        HStack(spacing: 2) {
                            ForEach(1...7, id: \.self) { step in
                                RoundedRectangle(cornerRadius: 1.5)
                                    .fill(step <= tx.bars ? tint : .secondary.opacity(0.2))
                                    .frame(width: 5, height: 12)
                            }
                        }
                        .accessibilityHidden(true)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(tx.label)
                }
            }
            if let last = mic.lastShortcut {
                SettingsRow(title: "Last Shortcut", subtitle: mic.shortcutBlock?.rawValue) {
                    Text(last)
                }
            }
            if let ms = mic.dispatchMS {
                LabeledContent("Report to Shortcut", value: "\(ms) ms")
            }
            if mic.showsShortcutAccess && !mic.accessibility {
                SettingsRow(title: "Pairing Button") {
                    Button("Allow Accessibility…") { mic.grantAccessibility() }
                }
            }
        } footer: {
            if let hint = mic.hint, hint != mic.usbConnectionIssue { Text(hint) }
            Text("Buttons only. Select the DJI Mic Mini or its USB receiver as the microphone in your voice app. Keep the transmitter LED on.")
            if mic.preference != .usb {
                Text("For Bluetooth, leave the receiver in its case. If button reports pause during dictation, use the keyboard shortcut to stop.")
            }
        }
    }

    @ViewBuilder private var shortcuts: some View {
        Section {
            Toggle("Instant Trigger", isOn: $mic.instant)
                .accessibilityIdentifier("settings.dji.instant")
            if !mic.instant {
                Picker("Press Speed", selection: $mic.pace) {
                    Text("Fast").tag(Pace.fast)
                    Text("Normal").tag(Pace.normal)
                    Text("Relaxed").tag(Pace.relaxed)
                }.pickerStyle(.segmented)
            }
        } footer: {
            if mic.instant {
                Text("The first press triggers dictation immediately. Double and triple presses are disabled. Turn this off to restore them.")
            } else {
                Text("Wait up to \(mic.pace.rawValue) ms between presses. Turn on Instant Trigger to use a single press without waiting for more taps.")
            }
        }
        Section {
            ForEach(mic.activeActions, id: \.self) { action in
                let recording = mic.editing == action
                SettingsRow(title: action.label + " · " + action.name) {
                    Button(recording ? "Press keys…  Esc to cancel" : mic.bindings[action].keycaps.joined()) {
                        mic.shortcutIssue = nil
                        mic.editing = recording ? nil : action
                    }
                    .accessibilityLabel(action.label + " press, " + action.name)
                    .accessibilityValue(recording ? "Recording" : mic.bindings[action].spoken)
                }
            }
            if let issue = mic.shortcutIssue { Text(issue).foregroundStyle(.red) }
            SettingsListActions {
                Button(mic.instant ? "Reset Single Press" : "Restore Defaults") { mic.resetBindings() }
                    .disabled(mic.editing != nil || mic.activeActions.allSatisfy { mic.bindings[$0] == .standard($0) })
                Button("Try in Practice…") { mic.page = .practice }
            }
        } header: { Text("Pairing Button") } footer: {
            Text("Set the toggle shortcut in your voice app to \(mic.bindings[.dictate].keycaps.joined()).")
            if !mic.instant {
                Text("Double sends Return by default and may submit a message. Try all three gestures in Practice first.")
            }
        }
    }

    private var practice: some View {
        Section {
            VStack(spacing: 8) {
                HStack {
                    Circle().fill(mic.link == nil ? Color.secondary : .green)
                        .frame(width: 7, height: 7).accessibilityHidden(true)
                    Text(mic.status)
                    Spacer()
                    Text("Physical presses: \(mic.physicalPresses)")
                        .monospacedDigit()
                        .fontWeight(.semibold)
                        .accessibilityIdentifier("settings.dji.practice.physicalPresses")
                }
                PracticeMic(pulse: mic.practicePulse, instant: mic.instant, tap: mic.tap)
                HStack(spacing: 8) {
                    ForEach(mic.activeActions, id: \.self) { action in
                        let selected = mic.result == action
                        let active = selected || mic.taps == action.rawValue
                        VStack(spacing: 4) {
                            HStack(spacing: 4) {
                                if selected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(Color.accentColor)
                                        .accessibilityHidden(true)
                                }
                                Text(action.label)
                            }.font(.caption)
                            Text(action.name).font(.headline)
                            Text(mic.bindings[action].keycaps.joined()).lineLimit(1).minimumScaleFactor(0.6)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 8)
                        .background(active ? Color.accentColor.opacity(0.16) : SettingsMetrics.controlSurface,
                                    in: RoundedRectangle(cornerRadius: 10))
                        .overlay {
                            if selected {
                                RoundedRectangle(cornerRadius: 10)
                                    .strokeBorder(Color.accentColor, lineWidth: 1.5)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityValue(selected ? (mic.screenPreview ? "Screen preview" : "Recognized") : "")
                    }
                }
                if mic.result != nil {
                    Text(mic.screenPreview ? "On-screen preview" : "Pairing button recognized")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                } else {
                    Text(mic.link == nil ? "Waiting for the physical button connection" : "Press the pairing button")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Button("Finish Practice") { mic.page = .shortcuts }
            }.frame(maxWidth: .infinity)
        } footer: {
            if mic.link == nil, let hint = mic.hint { Text(hint) }
            if mic.instant {
                Text("Click the mic to preview a single press. Only the physical button adds to the count. Practice sends no shortcuts.")
            } else {
                Text("Click the mic or press the pairing button about 0.3 seconds apart. Practice sends no shortcuts. Check that three presses show Undo. A missed press could trigger Send outside Practice.")
            }
        }
    }
}

struct DJIDiagnosticsSection: View {
    let mic: DJIMic
    var body: some View {
        Section("DJI Mic Mini") {
            LabeledContent("Connection", value: mic.status)
            LabeledContent("Connection Retries", value: String(mic.reconnects))
            LabeledContent("Interrupted Reports", value: String(mic.interruptedReports))
        }
    }
}
