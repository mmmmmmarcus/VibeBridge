import AppKit
@preconcurrency import CoreBluetooth
import SwiftUI
import RemoteAudioProtocol

/// Soundcore and Siri each supply a queue to the same Core Audio device.
/// Only a verified connection can start streaming. Respect a pause on the device.
enum SoundcoreRouting {
    enum Action: Equatable { case idle, stop, route(AudioRoute) }

    static func action(ready: Bool, paused: Bool, preferred: AudioRoute?, active: AudioRoute?) -> Action {
        guard ready, !paused, let preferred else { return active == nil ? .idle : .stop }
        return preferred == active ? .idle : .route(preferred)
    }
}

/// A device pause can arrive ahead of the last packets of the current transfer.
/// A second pause never extends the deadline. A resume starts a new window.
struct SoundcoreRelease {
    private(set) var deadline: TimeInterval?
    var paused: Bool { deadline != nil }

    mutating func pause(at now: TimeInterval, delay: VoiceReleaseBuffer) {
        if !paused { deadline = now + delay.effectiveDuration }
    }

    mutating func resume() { deadline = nil }

    func acceptsAudio(at now: TimeInterval) -> Bool {
        guard let deadline else { return true }
        return now < deadline
    }
}

/// One connection owner for Soundcore Work. CoreBluetooth and all transport state live
/// on the main actor; view construction never requests Bluetooth or starts a microphone.
@MainActor
final class SoundcoreManager: NSObject, ObservableObject, @preconcurrency CBCentralManagerDelegate,
                              @preconcurrency CBPeripheralDelegate {
    static let shared = SoundcoreManager()
    struct Device: Identifiable {
        let id: UUID
        let name: String
        let rssi: Int
        let peripheral: CBPeripheral
        let address: Data?
    }
    @Published private(set) var devices: [Device] = []
    @Published private(set) var status = "Not connected"
    @Published private(set) var scanning = false
    @Published private(set) var connecting = false
    @Published private(set) var ready = false
    @Published private(set) var info: SoundcoreProtocol.DeviceInfo?
    private var systemInput: VirtualMicrophone?
    private var release = SoundcoreRelease()
    private var releaseTask: Task<Void, Never>?
    @Published private(set) var frameCount = 0
    @Published private(set) var connectionError: String?
    @Published private(set) var audioError: String?
    private static let rememberedDeviceKey = "soundcoreVerifiedDevice"
    private var reconnect = SoundcoreReconnectPolicy(identity: UserDefaults.standard.data(forKey: SoundcoreManager.rememberedDeviceKey)
        .flatMap { try? JSONDecoder().decode(SoundcoreReconnectPolicy.Identity.self, from: $0) })
    private var reconnectTask: Task<Void, Never>?
    private var automaticScan = false
    private var shuttingDown = false
    private var connectionDevice: Device?
    var canReconnect: Bool { reconnect.identity != nil }
    private var advertisedIDs: [Data: UUID] = [:]
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var writer: CBCharacteristic?
    private var parser = SoundcoreProtocol.Parser()
    private var crypto = SoundcoreProtocol.Crypto()
    private var writes: [Data] = []
    private var writing = false
    private var pendingScan = false
    private var connectionGeneration = UUID()
    private var capture: SoundcoreAudioSource?
    private var audioID: UInt32?
    private var headReady = false
    private var liveWindow = SoundcoreProtocol.LiveWindow(discardBefore: 0)
    private var baseline = SoundcoreProtocol.CaptureBaseline()
    private var transport = SoundcoreProtocol.LiveTransport()
    private var preparingAudio = false
    private var devicePaused = false
    private var preparedCapture = SoundcoreProtocol.PreparedCapture()
    private var idleBaseline: SoundcoreProtocol.CaptureBaseline?
    private var idleBaselineRevision: UInt64 = 0
    private var lastAudio = Date.distantPast
    private var recoveringAudio = false
    private var audioRecoveryTask: Task<Void, Never>?
    private var session = UUID()
    private var scanTimeout: Task<Void, Never>?
    private var connectionTimeout: Task<Void, Never>?
    private var connectionStart: Task<Void, Never>?
    private var audioTimeout: Task<Void, Never>?

    func start() {
        guard reconnect.enabled else { return }
        scheduleReconnect(after: 0)
    }

    func shutdown() {
        shuttingDown = true
        disconnect()
    }

    func resumeReconnect() {
        reconnect.resume()
        scheduleReconnect(after: 0)
    }

    func stopSearching() {
        reconnect.pause()
        reconnectTask?.cancel()
        stopScan()
    }

    private func scheduleReconnect(after seconds: Int) {
        guard reconnect.enabled, !shuttingDown, !ready, !connecting else { return }
        reconnectTask?.cancel()
        status = "Waiting for Soundcore Work…"
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.reconnect.enabled, !self.shuttingDown else { return }
            self.requestScan(automatically: true)
        }
    }

    func scan() {
        reconnect.resume()
        reconnectTask?.cancel()
        requestScan(automatically: false)
    }

    private func requestScan(automatically: Bool) {
        guard !connecting, !ready, !shuttingDown else { return }
        automaticScan = automatically
        connectionError = nil
        audioError = nil
        pendingScan = true
        if central == nil {
            status = "Checking Bluetooth…"
            central = CBCentralManager(delegate: self, queue: nil,
                                      options: [CBCentralManagerOptionShowPowerAlertKey: false])
        } else if central?.state == .poweredOn { beginScan() }
        else { updateBluetoothState() }
    }

    private func beginScan() {
        pendingScan = false
        devices = []
        advertisedIDs = [:]
        central?.stopScan()
        scanning = true
        status = automaticScan ? "Waiting for Soundcore Work…" : "Searching for Soundcore Work…"
        // macOS can omit D3200 scan responses when filtering by service in the OS.
        // Open scan with the reference software filter.
        central?.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: !automaticScan])
        for device in central?.retrieveConnectedPeripherals(withServices: [CBUUID(string: SoundcoreProtocol.service)]) ?? [] {
            add(device, name: device.name ?? "Soundcore Work", rssi: 0)
            if connecting { break }
        }
        guard scanning else { return }
        scanTimeout?.cancel()
        scanTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled, let self else { return }
            self.stopScan()
            self.status = self.devices.isEmpty ? "No Soundcore Work found. Wake it and try again." : "Choose your Soundcore Work"
            self.scheduleReconnect(after: 3)
        }
    }

    func stopScan() {
        pendingScan = false
        central?.stopScan()
        scanTimeout?.cancel()
        scanTimeout = nil
        scanning = false
        if !ready && !connecting { status = devices.isEmpty ? "Not connected" : "Choose your Soundcore Work" }
    }

    func connect(_ device: Device, automatically: Bool = false) {
        guard !connecting, !ready, !shuttingDown else { return }
        if !automatically { reconnect.resume() }
        reconnectTask?.cancel()
        stopScan()
        connectionDevice = device
        connectionError = nil
        audioError = nil
        info = nil
        connecting = true
        status = "Connecting…"
        connectionGeneration = UUID()
        peripheral = device.peripheral
        device.peripheral.delegate = self
        // Reference _stopScanAndWait: stop scanning and let CoreBluetooth
        // settle before opening GATT. Disconnect invalidates this attempt.
        let generation = connectionGeneration
        connectionStart?.cancel()
        connectionStart = Task { [weak self] in
            guard let self else { return }
            let deadline = Date().addingTimeInterval(3)
            while self.central?.isScanning == true, Date() < deadline {
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled, self.connectionGeneration == generation else { return }
            }
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, self.connectionGeneration == generation else { return }
            guard let central = self.central, central.state == .poweredOn, !central.isScanning else {
                self.failConnection("Bluetooth scanning did not stop. Search again and reconnect.")
                return
            }
            central.connect(device.peripheral)
            self.armConnectionTimeout()
        }
    }

    private func armConnectionTimeout() {
        let generation = connectionGeneration
        connectionTimeout?.cancel()
        connectionTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(25))
            guard !Task.isCancelled, let self, self.connectionGeneration == generation, !self.ready else { return }
            self.failConnection("Soundcore connection timed out. Search again to refresh nearby devices.")
        }
    }

    func disconnect() {
        reconnect.pause()
        reconnectTask?.cancel()
        stopScan()
        stopStream()
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        resetConnection()
        status = "Not connected"
    }

    private func resetConnection() {
        audioRecoveryTask?.cancel()
        audioRecoveryTask = nil
        recoveringAudio = false
        connectionStart?.cancel()
        connectionStart = nil
        connectionTimeout?.cancel()
        connectionGeneration = UUID()
        audioTimeout?.cancel()
        systemInput?.stop()
        systemInput = nil
        capture = nil
        releaseTask?.cancel()
        releaseTask = nil
        release.resume()
        frameCount = 0
        audioID = nil
        headReady = false
        peripheral?.delegate = nil
        peripheral = nil
        connectionDevice = nil
        writer = nil
        parser = SoundcoreProtocol.Parser()
        crypto = SoundcoreProtocol.Crypto()
        transport.finish()
        preparingAudio = false
        devicePaused = false
        preparedCapture.invalidate()
        idleBaseline = nil
        writes = []
        writing = false
        ready = false
        connecting = false
        info = nil
    }

    private func failConnection(_ message: String) {
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        resetConnection()
        devices = []
        connectionError = message
        status = "Connection failed"
        scheduleReconnect(after: reconnect.retryDelay())
    }

    func refresh() { if ready { send(1, 1) } }
    func centralManagerDidUpdateState(_ central: CBCentralManager) { updateBluetoothState() }
    private func updateBluetoothState() {
        guard let central else { return }
        if central.state == .poweredOn {
            if pendingScan { beginScan() }
            else if !scanning { scheduleReconnect(after: 0) }
            return
        }
        if central.state == .unknown || central.state == .resetting { status = "Checking Bluetooth…"; return }
        reconnectTask?.cancel()
        stopScan()
        resetConnection()
        status = central.state == .unauthorized ? "Allow Bluetooth in System Settings › Privacy & Security."
                                               : "Turn on Bluetooth to connect Soundcore Work."
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard scanning else { return }
        let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? [])
            + (advertisementData[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID] ?? [])
            + Array((advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data] ?? [:]).keys)
        let name = SoundcoreProtocol.discoveryName(
            advertised: advertisementData[CBAdvertisementDataLocalNameKey] as? String,
            peripheral: peripheral.name)
        let manufacturer = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data ?? Data()
        guard SoundcoreProtocol.discoveryMatch(name: name, services: services.map(\.uuidString), manufacturer: manufacturer) != nil else { return }
        let connectable = (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue
        let address = manufacturer.count >= 6 ? Data(manufacturer.prefix(6)) : nil
        add(peripheral, name: name ?? "Soundcore Work", rssi: RSSI.intValue, address: address, connectable: connectable != false)
    }
    private func add(_ peripheral: CBPeripheral, name: String, rssi: Int, address: Data? = nil, connectable: Bool = true) {
        // CoreBluetooth can expose transient identifiers for one D3200; its advertised
        // six-byte address deduplicates the picker without logging that identifier.
        let id = address.flatMap { advertisedIDs[$0] } ?? peripheral.identifier
        if let address { advertisedIDs[address] = id }
        let device = Device(id: id, name: name, rssi: rssi, peripheral: peripheral, address: address)
        if let index = devices.firstIndex(where: { $0.id == device.id }) { devices[index] = device }
        else { devices.append(device) }
        if automaticScan, connectable, reconnect.enabled,
           reconnect.identity?.matches(peripheralID: peripheral.identifier, address: address) == true {
            connect(device, automatically: true)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral == self.peripheral else { return }
        status = "Discovering microphone…"
        peripheral.discoverServices([CBUUID(string: SoundcoreProtocol.service)])
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard peripheral == self.peripheral else { return }
        failConnection("Could not connect to Soundcore Work. Keep it awake and close to the Mac.")
    }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard peripheral == self.peripheral else { return }
        resetConnection()
        status = "Disconnected. Wake Soundcore Work and reconnect."
        scheduleReconnect(after: 3)
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral == self.peripheral else { return }
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == CBUUID(string: SoundcoreProtocol.service) }) else {
            failConnection("This device does not expose the Soundcore Work microphone service.")
            return
        }
        peripheral.discoverCharacteristics([CBUUID(string: SoundcoreProtocol.write), CBUUID(string: SoundcoreProtocol.notify)], for: service)
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral == self.peripheral else { return }
        guard error == nil,
              let writer = service.characteristics?.first(where: { $0.uuid == CBUUID(string: SoundcoreProtocol.write) }),
              let reader = service.characteristics?.first(where: { $0.uuid == CBUUID(string: SoundcoreProtocol.notify) }),
              writer.properties.contains(.write), reader.properties.contains(.notify) else {
            failConnection("Soundcore microphone characteristics are unavailable on this firmware.")
            return
        }
        self.writer = writer
        peripheral.setNotifyValue(true, for: reader)
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral == self.peripheral else { return }
        guard error == nil, characteristic.isNotifying else { failConnection("Soundcore notifications could not start."); return }
        status = "Preparing secure microphone…"
        send(1, 1)
        send(0x2E, 1, crypto.publicKey)
    }

    private func send(_ type: UInt8, _ command: UInt8, _ payload: [UInt8] = []) {
        guard writer != nil, let peripheral else { return }
        let data = SoundcoreProtocol.command(type, command, payload)
        let maximum = peripheral.maximumWriteValueLength(for: .withResponse)
        guard maximum > 0, writes.count < 64 else { failConnection("Soundcore write queue is unavailable."); return }
        for offset in stride(from: 0, to: data.count, by: maximum) {
            writes.append(Data(data[offset..<min(offset + maximum, data.count)]))
        }
        drainWrites()
    }
    private func drainWrites() {
        guard !writing, !writes.isEmpty, let peripheral, let writer else { return }
        writing = true
        peripheral.writeValue(writes.removeFirst(), for: writer, type: .withResponse)
    }
    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral == self.peripheral else { return }
        guard error == nil else { failConnection("Soundcore did not accept a microphone command."); return }
        // Preserve command order, including fragments, without blocking the main actor.
        let generation = connectionGeneration
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            guard let self, self.connectionGeneration == generation else { return }
            self.writing = false
            self.drainWrites()
        }
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral == self.peripheral, characteristic.uuid == CBUUID(string: SoundcoreProtocol.notify) else { return }
        guard error == nil, let data = characteristic.value else { failConnection("Soundcore audio connection was interrupted."); return }
        for packet in parser.append(data) {
            do { try receive(packet) }
            catch { failAudio(error.localizedDescription) }
        }
    }

    private func receive(_ packet: SoundcoreProtocol.Packet) throws {
        let p = packet.payload
        switch (packet.type, packet.command) {
        case (1, 1):
            guard packet.succeeded, let parsed = SoundcoreProtocol.DeviceInfo(p) else { throw SoundcoreProtocol.Failure.invalidHead }
            info = parsed
            if parsed.recording == true {
                devicePaused = false
                preparedCapture.invalidate()
                resumeFromDevice()
            } else if parsed.recording == false {
                devicePaused = true
                // The initial handshake may report idle before our start request.
                if headReady { pauseFromDevice() }
            }
            updateReady()
        case (1, 3):
            preparedCapture.invalidate()
            devicePaused = false
            refresh()
        case (0x2E, 1):
            guard packet.succeeded else { throw SoundcoreProtocol.Failure.handshake }
            try crypto.handshake(p)
            updateReady()
        case (0x1A, 6):
            guard !release.paused else { return }
            preparedCapture.invalidate()
            devicePaused = false
            guard capture != nil, !preparingAudio, p.count >= 4 else { return }
            requestAudio(SoundcoreProtocol.u32(p, 0))
        case (0x18, 0x82):
            preparedCapture.invalidate()
            devicePaused = packet.succeeded && (p.first == 0 || p.first == 2)
            if release.paused, packet.succeeded, p.first == 1 {
                resumeFromDevice()
                synchronizeRoute()
                return
            }
            if capture == nil { prepareIdleCapture() }
            if recoveringAudio, p.first == 0 || p.first == 2 {
                completeAudioRecovery()
                return
            }
            guard capture != nil, let state = p.first else { return }
            if state == 1, audioID == nil { send(0x1B, 0x0E, [0, 0]) }
            else if state == 0 || state == 2 { pauseFromDevice() }
            else if state == 255 { throw SoundcoreProtocol.Failure.invalidHead }
        case (0x1B, 0x0E), (0x1A, 0x0E):
            if var idle = idleBaseline {
                guard packet.succeeded else {
                    idleBaseline = nil
                    if preparingAudio { send(0x1B, 0x0E, [0, 0]) }
                    return
                }
                // A route may become available during idle preparation.
                // Consume that reply before issuing another indistinguishable query.
                if idleBaselineRevision != preparedCapture.revision {
                    idleBaseline = nil
                    if preparingAudio { send(0x1B, 0x0E, [0, 0]) }
                    return
                }
                do {
                    if let current = try idle.append(p, withEndTime: packet.type == 0x1B) {
                        idleBaseline = nil
                        preparedCapture.store(idle, current: current, revision: idleBaselineRevision)
                        if capture != nil, preparingAudio, let snapshot = preparedCapture.take() {
                            baseline = snapshot.baseline
                            startPreparedCapture(current: snapshot.current)
                        }
                    } else {
                        idleBaseline = idle
                        send(0x1B, 0x0E, [UInt8(truncatingIfNeeded: idle.page), UInt8(truncatingIfNeeded: idle.page >> 8)])
                    }
                } catch {
                    idleBaseline = nil
                    if preparingAudio { throw error }
                    preparedCapture.invalidate()
                }
                return
            }
            guard capture != nil, audioID == nil, p.count >= 2 else { return }
            let count = Int(p[0]) | Int(p[1]) << 8
            let end = 2 + count * (packet.type == 0x1B ? 12 : 8)
            guard packet.succeeded, p.count >= end + 8 else { throw SoundcoreProtocol.Failure.invalidHead }
            if preparingAudio {
                // A pause/resume can reuse a file ID. Snapshot its existing frame count
                // before enabling the mic so old speech is never submitted again.
                guard let current = try baseline.append(p, withEndTime: packet.type == 0x1B) else {
                    let page = baseline.page
                    send(0x1B, 0x0E, [UInt8(truncatingIfNeeded: page), UInt8(truncatingIfNeeded: page >> 8)])
                    return
                }
                startPreparedCapture(current: current)
            } else {
                // Only the current live ID, never a historical entry.
                requestAudio(SoundcoreProtocol.u32(p, end))
            }
        case (0x1A, 7), (0x1B, 7):
            guard let expectedID = transport.fileID else { return }
            guard packet.succeeded else { throw SoundcoreProtocol.Failure.invalidHead }
            try crypto.openHead(p, expectedID: expectedID)
            transport.confirm(expectedID)
            if audioID == expectedID, capture != nil { headReady = true }
        case (0x1A, 8), (0x1A, 0x12), (0x1B, 8), (0x1B, 0x12):
            if capture == nil || preparingAudio {
                // Even a late tail packet makes an idle snapshot suspect. A stream
                // waiting for metadata must not adopt a reply from before that tail.
                preparedCapture.invalidate()
                if capture == nil { return }
            }
            guard let capture, headReady,
                  release.acceptsAudio(at: ProcessInfo.processInfo.systemUptime) else { return }
            for slice in try SoundcoreProtocol.Slice.parse(p) {
                guard try liveWindow.accepts(slice.sequence) else { continue }
                lastAudio = Date()
                _ = try capture.append(crypto.decrypt(slice))
                // Publish diagnostic duration at most once a second after startup.
                if capture.frames == 1 || capture.frames.isMultiple(of: 50) { frameCount = capture.frames }
                if systemInput?.failed == true {
                    stopStream()
                    reportSystemInputFailure()
                    return
                }
                if capture.frames == 1 { status = "Streaming" }
            }
        case (0x1A, 0x0A), (0x1B, 0x0A):
            preparedCapture.invalidate()
            transport.finish()
            headReady = false
        default: break
        }
    }

    private func updateReady() {
        guard info != nil, crypto.sessionKey != nil, !recoveringAudio else { return }
        if let device = connectionDevice {
            reconnect.verified(peripheralID: device.peripheral.identifier, address: device.address)
            if let data = try? JSONEncoder().encode(reconnect.identity) {
                UserDefaults.standard.set(data, forKey: Self.rememberedDeviceKey)
            }
        }
        reconnectTask?.cancel()
        ready = true
        connecting = false
        connectionTimeout?.cancel()
        if capture == nil { status = "Connected" }
        synchronizeRoute()
        prepareIdleCapture()
    }

    func updateGain(_ gain: VoiceInputGain) {
        capture?.updateGain(gain)
    }

    func synchronizeRoute() {
        let available = ready && !recoveringAudio && !shuttingDown
        let preferred = available ? AudioRoute.current() : nil
        // During a release keep only the existing route, never open another input.
        if releaseTask != nil, preferred != nil, preferred == systemInput?.device { return }
        switch SoundcoreRouting.action(ready: available, paused: release.paused,
                                       preferred: preferred, active: systemInput?.device) {
        case .idle: return
        case .stop: stopStream()
        case .route(let device):
            do {
                let output = try VirtualMicrophone(device: device)
                systemInput?.stop()
                systemInput = output
                if capture == nil { try startStream() }
            } catch {
                if capture == nil {
                    systemInput?.stop()
                    systemInput = nil
                } else {
                    stopStream()
                }
                reportSystemInputFailure()
            }
        }
    }

    private func reportSystemInputFailure() {
        audioError = "Virtual microphone unavailable. VibeBridge will retry automatically."
    }

    private func startStream() throws {
        let source = try SoundcoreAudioSource(gain: VoiceInputGain.load(.soundcore)) { [weak self] samples in
            // BLE delivery is synchronous on main. A route change replaces only the queue.
            MainActor.assumeIsolated { self?.systemInput?.append(samples) }
        }
        capture = source
        audioError = nil
        session = UUID()
        audioID = nil
        liveWindow = SoundcoreProtocol.LiveWindow(discardBefore: 0)
        headReady = false
        frameCount = 0
        status = "Starting microphone…"
        lastAudio = Date()
        preparingAudio = true
        baseline = SoundcoreProtocol.CaptureBaseline()
        if devicePaused, idleBaseline == nil, let snapshot = preparedCapture.take(resuming: transport) {
            baseline = snapshot.baseline
            startPreparedCapture(current: snapshot.current)
        } else if idleBaseline == nil {
            preparedCapture.invalidate()
            send(0x1B, 0x0E, [0, 0])
        }
        let token = session
        audioTimeout = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, self.session == token, self.capture != nil else { return }
                if !self.release.paused, Date().timeIntervalSince(self.lastAudio) > 8 {
                    self.failAudio("Soundcore stopped sending audio. Reconnecting; please repeat your last phrase.")
                    return
                }
            }
        }
    }

    /// Prepare metadata while the microphone is confirmed off, never by starting capture.
    private func prepareIdleCapture() {
        guard ready, devicePaused, transport.confirmed, capture == nil,
              idleBaseline == nil, !recoveringAudio else { return }
        idleBaseline = SoundcoreProtocol.CaptureBaseline()
        idleBaselineRevision = preparedCapture.revision
        send(0x1B, 0x0E, [0, 0])
    }

    private func startPreparedCapture(current: UInt32) {
        guard capture != nil, preparingAudio else { return }
        // Reattach before resume; reopening an active transfer can lose its first packets.
        if current != 0, transport.canResume(current) {
            audioID = current
            liveWindow = SoundcoreProtocol.LiveWindow(discardBefore: baseline.frames[current] ?? 0)
            headReady = true
        }
        preparedCapture.invalidate()
        devicePaused = false
        preparingAudio = false
        send(0x18, 0x82, [1])
    }

    private func requestAudio(_ id: UInt32) {
        guard id != 0, audioID != id else { return }
        headReady = false
        audioID = id
        liveWindow = SoundcoreProtocol.LiveWindow(discardBefore: baseline.frames[id] ?? 0)
        if transport.canResume(id) {
            headReady = true
            return
        }
        transport.request(id)
        // A new transfer starts at the beginning of the CURRENT recording.
        // Buffered mode delivers packets captured before the request, then keeps
        // streaming while the mic is on. The live window rejects older
        // speech; no archive selection or fallback to another recording is used.
        send(0x1A, 7, SoundcoreProtocol.littleEndian(0) + SoundcoreProtocol.littleEndian(id) + [0])
    }

    private func pauseFromDevice() {
        guard capture != nil, !release.paused else { return }
        let delay = VoiceReleaseBuffer.load(.soundcore)
        release.pause(at: ProcessInfo.processInfo.systemUptime, delay: delay)
        guard delay.enabled, headReady else { clearAudio(); return }
        systemInput?.reserveTail(seconds: delay.effectiveDuration)
        let token = session
        status = "Finishing audio…"
        releaseTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay.effectiveDuration))
            guard !Task.isCancelled, self?.session == token else { return }
            // Stop accepting packets at the deadline, then let Core Audio play
            // the accepted samples before disposing of the queue.
            let queued = self?.systemInput?.queuedSeconds ?? 0
            try? await Task.sleep(for: .seconds(queued))
            guard !Task.isCancelled, self?.session == token else { return }
            self?.clearAudio()
        }
    }

    private func resumeFromDevice() {
        guard release.paused else { return }
        releaseTask?.cancel()
        releaseTask = nil
        release.resume()
        guard capture != nil else { return }
        guard headReady else { clearAudio(); return }
        systemInput?.reserveTail(seconds: 0)
        lastAudio = Date()
        status = "Streaming"
    }

    private func stopStream() {
        guard capture != nil else { return }
        if !preparingAudio, !release.paused { send(0x18, 0x82, [2]) }
        clearAudio()
    }

    private func clearAudio() {
        releaseTask?.cancel()
        releaseTask = nil
        preparingAudio = false
        audioTimeout?.cancel()
        systemInput?.stop()
        systemInput = nil
        capture = nil
        audioID = nil
        headReady = false
        session = UUID()
        status = ready ? "Connected" : "Not connected"
        prepareIdleCapture()
    }
    private func failAudio(_ message: String) {
        if !ready { failConnection(message); return }
        recoverAudio(message)
    }

    private func recoverAudio(_ message: String) {
        guard !recoveringAudio, !shuttingDown else { return }
        recoveringAudio = true
        // A verified reconnect starts a fresh live window, excluding earlier audio.
        ready = false
        let pauseNeeded = preparingAudio
        stopStream()
        if pauseNeeded { send(0x18, 0x82, [2]) }
        audioError = message
        connecting = true
        status = "Recovering microphone…"
        let generation = connectionGeneration
        audioRecoveryTask?.cancel()
        audioRecoveryTask = Task { [weak self] in
            // Normally the pause acknowledgement completes recovery. Bound the
            // wait so a failed control channel cannot strand the connection.
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self, self.connectionGeneration == generation else { return }
            self.completeAudioRecovery()
        }
    }

    private func completeAudioRecovery() {
        guard recoveringAudio else { return }
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        resetConnection()
        devices = []
        status = "Microphone unavailable"
        scheduleReconnect(after: reconnect.retryDelay())
    }
}
