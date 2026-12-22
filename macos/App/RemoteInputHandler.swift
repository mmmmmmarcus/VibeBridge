//
//  RemoteInputHandler.swift
//  VibeBridge
//
//  Processes HID input events from Siri Remote
//

import IOKit
import IOKit.hid
import Foundation
import RemoteAudioProtocol
import Carbon.HIToolbox
import AppKit

/// HID callbacks are delivered on the main run loop. Keeping device, button, and synthetic-key
/// state on the main actor prevents teardown from racing an in-flight press or release.
@MainActor
final class RemoteInputHandler {
    fileprivate final class FeatureEnableRequest {
        weak var handler: RemoteInputHandler?
        let usagePage: Int
        let usage: Int
        let variant: String
        let buffer: UnsafeMutablePointer<UInt8>
        let length: Int

        /// `payload` is the exact byte sequence handed to IOHID. Whether IOHID strips a
        /// leading report-ID byte before the GATT write is transport-dependent, so callers
        /// try both framings.
        init(handler: RemoteInputHandler, usagePage: Int, usage: Int, variant: String, payload: [UInt8]) {
            self.handler = handler
            self.usagePage = usagePage
            self.usage = usage
            self.variant = variant
            self.length = payload.count
            self.buffer = .allocate(capacity: payload.count)
            for (index, byte) in payload.enumerated() {
                self.buffer[index] = byte
            }
        }

        deinit {
            buffer.deallocate()
        }
    }

    private weak var menuBarManager: MenuBarManager?
    private var devices: [ObjectIdentifier: IOHIDDevice] = [:]
    /// IOKit registry entry IDs of the interfaces we hold open, captured at open time.
    /// Registry IDs are never reused, so "our ID no longer resolves" is definitive proof the
    /// service was re-enumerated behind our back (see `hasStaleInterfaces`).
    private var deviceRegistryIDs: [ObjectIdentifier: UInt64] = [:]
    private var isAcceptingInput = true

    /// Descriptors for every interface we hold open, used to tell the 1st-gen remote from the
    /// 2nd/3rd-gen one. Both families report the same product name and have shipped under the
    /// same product ID, so the decision needs the whole interface set (see `RemoteGeneration`).
    private var interfaceDescriptors: [ObjectIdentifier: RemoteInterfaceDescriptor] = [:]
    private var lastReportedGeneration: RemoteGeneration = .unknown
    /// Generation per physical remote, keyed by `RemoteInterfaceDescriptor.deviceKey`.
    private var deviceGenerations: [String: RemoteGeneration] = [:]

    /// Which remote family is currently attached. Drives the button profile and the
    /// microphone path; `.unknown` until at least one interface is open.
    private var siriTaps: [String: ComputerUseDoubleTap] = [:]
    var onSiriDoublePress: (() -> Void)?
    var onAgentRequested: (() -> Void)?
    var onAdvancedButton: ((String, Bool, String, RemoteGeneration) -> Bool)?
    /// Observe the native HID edge before menu/AX/bridge work can re-enter the event loop.
    var onHIDMediaButton: ((String, Bool, UInt64, UInt64) -> Void)?
    var usesPassiveButtonCapture: ((RemoteGeneration, String?) -> Bool)?
    private(set) var generation: RemoteGeneration = .unknown

    var onGenerationChanged: ((RemoteGeneration) -> Void)?
    var onConnectedFamiliesChanged: (([RemoteGeneration: String]) -> Void)?
    /// The Bluetooth name of the remote the menu describes, or nil when it cannot be read.
    var onRemoteNameChanged: ((String?) -> Void)?
    private var lastReportedName: String?

    // Prevent double-processing with MediaKeyInterceptor. Both producers run on the main loop.
    static var lastProcessedButton: String?
    static var lastProcessedTime: UInt64 = 0

    /// Virtual keys currently held down, keyed by the HID button that initiated the hold.
    /// The key specification is captured at press time so release remains correct even if the
    /// user changes that button's mapping before letting go.
    private var pendingTapKeyUps: [UUID: (keyCode: Int, flags: CGEventFlags, text: String?)] = [:]
    private let listEditingController = ListEditingController()
    private var connectionInputGate = RemoteConnectionInputGate()
    private var remoteKeepAliveTimer: Timer?
    private var remoteIdleTimer: Timer?
    private var remoteIdleTimeout = RemoteIdleTimeout.load()
    private var remoteIdleTracker = RemoteIdleTracker()

    /// Called after the selected idle window. The app owns IOBluetooth and closes the matching
    /// baseband connection; stopping HID keepalive first still lets firmware sleep naturally if
    /// the explicit disconnect is unavailable.
    var onRemoteIdleDisconnectRequested: ((String) -> Void)?

    /// Last observed pressed/released state per logical button. A Siri Remote may mirror a
    /// button over multiple HID interfaces, so this collapses duplicates into one transition.
    private var buttonState: [String: Bool] = [:]

    var isConnected: Bool {
        !devices.isEmpty
    }

    var openedInterfaceIDs: Set<ObjectIdentifier> { Set(devices.keys) }

    init(menuBarManager: MenuBarManager) {
        self.menuBarManager = menuBarManager
    }

    /// Opens one exact HID interface and reports whether at least one interface is usable.
    @discardableResult
    func addRemoteDevice(_ device: IOHIDDevice) -> Bool {
        guard isAcceptingInput else { return isConnected }

        let interfaceID = ObjectIdentifier(device)
        guard devices[interfaceID] == nil else { return isConnected }

        let preferredOptions: IOOptionBits = shouldSeize(device)
            ? IOOptionBits(kIOHIDOptionsTypeSeizeDevice)
            : IOOptionBits(kIOHIDOptionsTypeNone)

        var openResult = IOHIDDeviceOpen(device, preferredOptions)
        var openedOptions = preferredOptions
        if openResult != kIOReturnSuccess,
           preferredOptions == IOOptionBits(kIOHIDOptionsTypeSeizeDevice) {
            rmDebug(String(
                format: "⚠️ FAILED to seize HID device (IOReturn=0x%X) — opening unseized",
                openResult
            ))
            openedOptions = IOOptionBits(kIOHIDOptionsTypeNone)
            openResult = IOHIDDeviceOpen(device, openedOptions)
        }

        guard openResult == kIOReturnSuccess else {
            rmDebug(String(format: "⚠️ FAILED to open Siri HID interface (IOReturn=0x%X)", openResult))
            return isConnected
        }

        let mode = openedOptions == IOOptionBits(kIOHIDOptionsTypeSeizeDevice)
            ? "SEIZED"
            : "LISTENING"
        rmDebug(String(
            format: "🔒 %@ HID device (vendor=0x%X product=0x%X usagePage=0x%X usage=0x%X)",
            mode,
            property(kIOHIDVendorIDKey, of: device),
            property(kIOHIDProductIDKey, of: device),
            property(kIOHIDPrimaryUsagePageKey, of: device),
            property(kIOHIDPrimaryUsageKey, of: device)
        ))

        // Only button-sized values are handled here. The helper owns audio.
        IOHIDDeviceRegisterInputValueCallback(
            device,
            inputValueCallback,
            Unmanaged.passUnretained(self).toOpaque()
        )
        IOHIDDeviceScheduleWithRunLoop(
            device,
            CFRunLoopGetMain(),
            CFRunLoopMode.commonModes.rawValue
        )
        devices[interfaceID] = device
        let openedDescriptor = descriptor(for: device)
        interfaceDescriptors[interfaceID] = openedDescriptor
        connectionInputGate.arm(
            deviceKey: openedDescriptor.deviceKey,
            now: ProcessInfo.processInfo.systemUptime
        )
        VolumeRevertGuard.shared.beginRemoteConnectionQuarantine()
        let service = IOHIDDeviceGetService(device)
        if service != IO_OBJECT_NULL {
            var registryID: UInt64 = 0
            if IORegistryEntryGetRegistryEntryID(service, &registryID) == KERN_SUCCESS {
                deviceRegistryIDs[interfaceID] = registryID
            }
        }
        // Interfaces arrive one at a time, so the generation is only knowable after each open.
        refreshGeneration()
        enableRemoteInputStreaming(on: device)
        updateRemoteConnectionManagement()
        return true
    }

    private func descriptor(for device: IOHIDDevice) -> RemoteInterfaceDescriptor {
        let serial = IOHIDDeviceGetProperty(device, kIOHIDSerialNumberKey as CFString) as? String
        let productID = property(kIOHIDProductIDKey, of: device)
        return RemoteInterfaceDescriptor(
            deviceKey: serial ?? "product-\(productID)",
            productName: IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String,
            productID: productID,
            transport: IOHIDDeviceGetProperty(device, kIOHIDTransportKey as CFString) as? String,
            usagePage: property(kIOHIDPrimaryUsagePageKey, of: device),
            usage: property(kIOHIDPrimaryUsageKey, of: device),
            maxInputReportSize: property(kIOHIDMaxInputReportSizeKey, of: device),
            maxFeatureReportSize: property(kIOHIDMaxFeatureReportSizeKey, of: device),
            hardwareRevision: IOHIDDeviceGetProperty(device, "kBTHardwareRevisionKey" as CFString) as? String
        )
    }

    private func refreshGeneration() {
        let descriptors = Array(interfaceDescriptors.values)
        // Both remotes can be paired at once — a 1st-gen next to a 2nd/3rd-gen is the normal
        // state while testing — so every decision that belongs to a specific button press or
        // audio report uses that interface's own remote. `generation` is only the one the menu
        // reports.
        deviceGenerations = RemoteGeneration.classifyAll(interfaces: descriptors)
        generation = RemoteGeneration.primary(interfaces: descriptors)
        var families: [RemoteGeneration: String] = [:]
        for (key, family) in deviceGenerations where family != .unknown {
            let interfaces = descriptors.filter { $0.deviceKey == key }
            families[family] = RemoteGeneration.primaryName(interfaces: interfaces) ?? family.displayName
        }
        onConnectedFamiliesChanged?(families)
        // The name belongs to the same physical remote as `generation`, but it can change
        // without it: interfaces arrive one at a time, and swapping between two remotes of
        // the same family never moves the generation. Report it before the guard below.
        let name = RemoteGeneration.primaryName(interfaces: descriptors)
        if name != lastReportedName {
            lastReportedName = name
            rmDebug("🎛 Remote name: \(name ?? "unavailable")")
            onRemoteNameChanged?(name)
        }
        guard generation != lastReportedGeneration else { return }
        lastReportedGeneration = generation
        if descriptors.isEmpty {
            rmDebug("🎛 Remote generation: no remote attached")
        } else {
            rmDebug("🎛 Remote generation: \(generation.displayName) — microphone path: \(generation.microphoneTransport.rawValue)")
        }
        onGenerationChanged?(generation)
    }

    /// The remote family behind one HID interface, which is what button mappings and audio
    /// registrations must key off when more than one remote is attached.
    private func generation(ofInterface interfaceID: ObjectIdentifier) -> RemoteGeneration {
        guard let descriptor = interfaceDescriptors[interfaceID] else { return generation }
        return deviceGenerations[descriptor.deviceKey] ?? generation
    }

    // MARK: - Stale-interface watchdog

    /// True when at least one interface we hold open no longer exists in the IOKit registry.
    ///
    /// macOS can silently re-enumerate the remote's HID services — observed when starting
    /// screen mirroring reconfigures the Bluetooth stack. The old device objects never fire
    /// another callback and never report removal, so buttons die and the firmware's voice
    /// enable resets with no error anywhere. Registry-ID resolution is the reliable probe:
    /// a terminated service's ID stops resolving and IDs are never reused.
    func hasStaleInterfaces() -> Bool {
        guard !deviceRegistryIDs.isEmpty else { return false }
        for registryID in deviceRegistryIDs.values {
            // Port 0 is the documented default lookup port (kIOMasterPortDefault /
            // kIOMainPortDefault across SDK renames).
            let service = IOServiceGetMatchingService(0, IORegistryEntryIDMatching(registryID))
            guard service != IO_OBJECT_NULL else { return true }
            IOObjectRelease(service)
        }
        return false
    }

    /// Closes every held interface but keeps accepting input, so a fresh detection pass can
    /// re-open the re-enumerated services (unlike `stop()`, which is terminal).
    func resetForRediscovery() {
        disconnectAll()
    }

    /// Third-generation Siri Remotes keep all HID input reports, including microphone audio,
    /// silent until the host writes 0xAF to their writable HID Feature reports (the
    /// siri-remote reverse-engineering project confirms Gen-3 exposes the enable control as
    /// Feature reports; Gen-1/2 used Output reports, which macOS does not surface at all).
    /// macOS presents each HID-over-GATT Report characteristic as a separate IOHIDDevice and
    /// remaps its report ID to 0xFF, so try the write on every interface; the remote ignores
    /// the reports that are not the input-enable control characteristic.
    ///
    /// The over-the-air characteristic value must be exactly one byte, 0xAF. Whether IOHID
    /// strips a leading report-ID byte from the caller's buffer before the GATT write is not
    /// documented for the Bluetooth transport, so send both framings; the wrong one is
    /// ignored by the remote.
    private func enableRemoteInputStreaming(on device: IOHIDDevice) {
        // The 1st-gen remote can advertise no writable Feature report at all yet still accept
        // the Output-report enable below, so only the newer remote's Feature path is gated on
        // a non-zero Feature report size.
        guard property(kIOHIDVendorIDKey, of: device) == 0x004C,
              property(kIOHIDMaxFeatureReportSizeKey, of: device) >= 1
                  || generation(ofInterface: ObjectIdentifier(device)).microphoneTransport
                      == .hidReportSniffing else {
            return
        }

        let usagePage = property(kIOHIDPrimaryUsagePageKey, of: device)
        let usage = property(kIOHIDPrimaryUsageKey, of: device)
        var variants: [(String, IOHIDReportType, [UInt8])] = [
            ("feature id+value", kIOHIDReportTypeFeature, [0xFF, 0xAF]),
            ("feature value-only", kIOHIDReportTypeFeature, [0xAF]),
        ]
        // The 1st-gen remote predates the writable Feature control the newer remote uses; its
        // input-enable is an Output report. macOS surfaces Output reports on HID-over-GATT
        // devices, so the write is worth making — the remote ignores the reports that are not
        // its control characteristic, exactly as it does for the Feature variants above.
        if generation(ofInterface: ObjectIdentifier(device)).microphoneTransport == .hidReportSniffing {
            variants.append(("output id+value", kIOHIDReportTypeOutput, [0xFF, 0xAF]))
            variants.append(("output value-only", kIOHIDReportTypeOutput, [0xAF]))
        }
        for (variant, reportType, payload) in variants {
            let request = FeatureEnableRequest(
                handler: self,
                usagePage: usagePage,
                usage: usage,
                variant: variant,
                payload: payload
            )
            let context = Unmanaged.passRetained(request).toOpaque()
            let result = IOHIDDeviceSetReportWithCallback(
                device,
                reportType,
                0xFF,
                request.buffer,
                request.length,
                1_000,
                featureEnableCallback,
                context
            )
            if result != kIOReturnSuccess {
                Unmanaged<FeatureEnableRequest>.fromOpaque(context).release()
                handleFeatureEnableResult(result, usagePage: usagePage, usage: usage, variant: variant)
            }
        }
    }

    /// Reuse the FF AF Feature write both families accept at connection time. It was physically
    /// verified to prevent sleep on black-glass hardware; sustained wakefulness on aluminum
    /// hardware still needs a real idle test. Battery polling is not a substitute for this write.
    private func updateRemoteConnectionManagement() {
        let deviceKeys = Set(deviceGenerations.compactMap { key, generation in
            generation.supportsIdleConnectionManagement ? key : nil
        })
        remoteIdleTracker.synchronize(
            deviceKeys: deviceKeys,
            now: ProcessInfo.processInfo.systemUptime
        )

        if deviceKeys.isEmpty {
            remoteKeepAliveTimer?.invalidate()
            remoteKeepAliveTimer = nil
            remoteIdleTimer?.invalidate()
            remoteIdleTimer = nil
            return
        }

        startRemoteKeepAliveIfNeeded()
        scheduleRemoteIdleTimer()
    }

    private func startRemoteKeepAliveIfNeeded() {
        guard remoteKeepAliveTimer == nil,
              !remoteIdleTracker.isEmpty else { return }

        let timer = Timer(timeInterval: 45, repeats: true) { [weak self] timer in
            let callbackTimer = MainRunLoopTimer(timer: timer)
            MainActor.assumeIsolated {
                guard let self else {
                    callbackTimer.timer.invalidate()
                    return
                }
                let targets = self.devices.filter { interfaceID, _ in
                    guard self.generation(ofInterface: interfaceID).supportsIdleConnectionManagement,
                          let key = self.interfaceDescriptors[interfaceID]?.deviceKey else { return false }
                    return self.remoteIdleTracker.shouldKeepAlive(deviceKey: key)
                }
                guard !targets.isEmpty else {
                    callbackTimer.timer.invalidate()
                    self.remoteKeepAliveTimer = nil
                    return
                }
                for (_, device) in targets {
                    self.sendRemoteKeepAlive(on: device)
                }
                rmDebug("📡 Remote HID keepalive sent to \(targets.count) interface(s)")
            }
        }
        remoteKeepAliveTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        rmDebug("📡 Remote HID keepalive enabled: FF AF every 45 seconds")
    }

    private func scheduleRemoteIdleTimer() {
        remoteIdleTimer?.invalidate()
        remoteIdleTimer = nil
        guard let timeout = remoteIdleTimeout.interval,
              !remoteIdleTracker.isEmpty else { return }

        // Check often enough that a five-minute choice behaves like five minutes, while the
        // per-device tracker guarantees only one close request until real activity resumes.
        let timer = Timer(timeInterval: min(5, timeout), repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let due = self.remoteIdleTracker.takeDueDisconnects(
                    now: ProcessInfo.processInfo.systemUptime,
                    timeout: self.remoteIdleTimeout.interval
                )
                for deviceKey in due {
                    rmDebug("📡 Remote idle timeout reached; requesting disconnect for \(deviceKey)")
                    self.releaseInterfacesForIdleDisconnect(deviceKey: deviceKey)
                    self.onRemoteIdleDisconnectRequested?(deviceKey)
                }
            }
        }
        remoteIdleTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func updateRemoteIdleTimeout(_ timeout: RemoteIdleTimeout) {
        remoteIdleTimeout = timeout
        remoteIdleTracker.reset(now: ProcessInfo.processInfo.systemUptime)
        startRemoteKeepAliveIfNeeded()
        scheduleRemoteIdleTimer()
        rmDebug("📡 Remote auto-disconnect changed to \(timeout.title)")
    }

    /// Release every IOHID claim before closing the Bluetooth baseband link. Leaving even one
    /// interface open makes macOS reconnect immediately to satisfy that outstanding client.
    private func releaseInterfacesForIdleDisconnect(deviceKey: String) {
        let interfaceIDs = interfaceDescriptors.compactMap { interfaceID, descriptor in
            descriptor.deviceKey == deviceKey ? interfaceID : nil
        }
        for interfaceID in interfaceIDs {
            guard let device = devices.removeValue(forKey: interfaceID) else { continue }
            closeDevice(device)
        }
        resetButtonState()
        releaseAllPendingTapKeys()
        refreshGeneration()
        updateRemoteConnectionManagement()
        rmDebug("📡 Released \(interfaceIDs.count) remote HID interface(s) for idle disconnect")
    }

    private func sendRemoteKeepAlive(on device: IOHIDDevice) {
        guard property(kIOHIDMaxFeatureReportSizeKey, of: device) >= 1 else { return }
        let request = FeatureEnableRequest(
            handler: self,
            usagePage: property(kIOHIDPrimaryUsagePageKey, of: device),
            usage: property(kIOHIDPrimaryUsageKey, of: device),
            variant: "keepalive feature id+value",
            payload: [0xFF, 0xAF]
        )
        let context = Unmanaged.passRetained(request).toOpaque()
        let result = IOHIDDeviceSetReportWithCallback(
            device,
            kIOHIDReportTypeFeature,
            0xFF,
            request.buffer,
            request.length,
            1_000,
            featureEnableCallback,
            context
        )
        if result != kIOReturnSuccess {
            Unmanaged<FeatureEnableRequest>.fromOpaque(context).release()
            handleFeatureEnableResult(
                result,
                usagePage: request.usagePage,
                usage: request.usage,
                variant: request.variant
            )
        }
    }

    fileprivate func handleFeatureEnableResult(
        _ result: IOReturn,
        usagePage: Int,
        usage: Int,
        variant: String
    ) {
        if result == kIOReturnSuccess {
            rmDebug(String(
                format: "📡 Siri Remote input enabled (%@ <- 0xAF, usagePage=0x%X usage=0x%X)",
                variant,
                usagePage,
                usage
            ))
        } else {
            rmDebug(String(
                format: "ℹ️ Siri Remote input-enable %@ ignored (IOReturn=0x%X usagePage=0x%X usage=0x%X)",
                variant,
                result,
                usagePage,
                usage
            ))
        }
    }

    /// Closes only the interface that disappeared. Remaining interfaces continue handling input.
    @discardableResult
    func removeRemoteDevice(_ device: IOHIDDevice) -> Bool {
        let interfaceID = ObjectIdentifier(device)
        guard let openedDevice = devices.removeValue(forKey: interfaceID) else {
            return isConnected
        }

        closeDevice(openedDevice)

        // A disappearing interface can take the matching key-up event with it. Releasing active
        // synthetic keys is safer than leaving Space/Command/Option stuck while other interfaces run.
        resetButtonState()
        releaseAllPendingTapKeys()
        refreshGeneration()
        updateRemoteConnectionManagement()
        return isConnected
    }

    /// Compatibility entry point for callers that provide an optional device.
    @discardableResult
    func setRemoteDevice(_ device: IOHIDDevice?) -> Bool {
        guard let device else {
            disconnectAll()
            return false
        }
        return addRemoteDevice(device)
    }

    /// Synchronous, terminal, and idempotent teardown used during application shutdown.
    /// Callbacks are unregistered before devices close, then every actually-held key is released.
    func stop() {
        guard isAcceptingInput || !devices.isEmpty || !pendingTapKeyUps.isEmpty else {
            return
        }

        isAcceptingInput = false
        disconnectAll()
        Self.lastProcessedButton = nil
        Self.lastProcessedTime = 0
    }

    private func disconnectAll() {
        remoteKeepAliveTimer?.invalidate()
        remoteKeepAliveTimer = nil
        remoteIdleTimer?.invalidate()
        remoteIdleTimer = nil
        let openedDevices = Array(devices.values)
        devices.removeAll()
        for device in openedDevices {
            closeDevice(device)
        }
        resetButtonState()
        releaseAllPendingTapKeys()
        connectionInputGate.removeAll()
        refreshGeneration()
    }

    private func closeDevice(_ device: IOHIDDevice) {
        let interfaceID = ObjectIdentifier(device)
        IOHIDDeviceRegisterInputValueCallback(device, nil, nil)
        interfaceDescriptors.removeValue(forKey: interfaceID)
        deviceRegistryIDs.removeValue(forKey: interfaceID)
        IOHIDDeviceUnscheduleFromRunLoop(
            device,
            CFRunLoopGetMain(),
            CFRunLoopMode.commonModes.rawValue
        )
        IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    private func shouldSeize(_ device: IOHIDDevice) -> Bool {
        let usagePage = property(kIOHIDPrimaryUsagePageKey, of: device)
        let usage = property(kIOHIDPrimaryUsageKey, of: device)

        // Apple's button driver must observe the Siri transition before its audio driver can
        // negotiate a microphone session with the remote. The side button is an element inside
        // Consumer/0x01, not the top-level Consumer/0x04 audio collection. Keep both collections
        // shared while continuing to seize unrelated touch/sensor interfaces.
        return !Self.requiresSharedSystemAccess(usagePage: usagePage, usage: usage)
    }

    nonisolated static func isAudioInterface(usagePage: Int, usage: Int) -> Bool {
        usagePage == 0x0C && usage == 0x04
    }

    /// Widest HID value that can still be a button. Siri Remote button elements report a
    /// 1-byte pressed/released state and the widest observed button mask is 3 bytes.
    static let maximumButtonValueLength = 8

    nonisolated static func requiresSharedSystemAccess(usagePage: Int, usage: Int) -> Bool {
        isAudioInterface(usagePage: usagePage, usage: usage)
            || (usagePage == 0x0C && usage == 0x01)
    }

    fileprivate func handleInputValue(_ value: IOHIDValue, from interfaceID: ObjectIdentifier?) {
        guard isAcceptingInput else { return }
        if let interfaceID, devices[interfaceID] == nil {
            // The callback was queued just before this exact interface was removed or closed.
            return
        }

        let element = IOHIDValueGetElement(value)
        // Audio belongs exclusively to the explicitly enabled helper session.
        guard IOHIDValueGetLength(value) <= Self.maximumButtonValueLength else { return }
        if let interfaceID, let descriptor = interfaceDescriptors[interfaceID],
           Self.isAudioInterface(usagePage: descriptor.usagePage, usage: descriptor.usage) { return }
        let usagePage = IOHIDElementGetUsagePage(element)
        let usage = IOHIDElementGetUsage(element)
        let intValue = IOHIDValueGetIntegerValue(value)

        let identified = Self.identifyButton(page: usagePage, usage: usage)
        guard let buttonName = identified else { return }

        let sourceGeneration = interfaceID.map(generation(ofInterface:)) ?? generation
        if sourceGeneration == .aluminumClickpad,
           AdvancedMenuInputState.auxiliaryButtons.contains(buttonName),
           usesPassiveButtonCapture?(sourceGeneration, interfaceID.flatMap { interfaceDescriptors[$0]?.productName }) == true { return }
        if ["playPause", "mute", "volumeUp", "volumeDown"].contains(buttonName),
           buttonState[buttonName] != (intValue != 0),
           let interfaceID, let sender = deviceRegistryIDs[interfaceID] {
            onHIDMediaButton?(buttonName, intValue != 0, sender, IOHIDValueGetTimeStamp(value))
        }
        processButton(buttonName, isPressed: intValue != 0, interfaceID: interfaceID,
                      sourceGeneration: sourceGeneration)
    }

    func recordCapturedActivity(_ edge: PacketLoggerButtonParser.Edge) {
        guard edge.pressed, let descriptor = interfaceDescriptors.values.first(where: {
            String(($0.productName ?? "").prefix(17)) == edge.deviceLabel
        }) else { return }
        remoteIdleTracker.recordActivity(deviceKey: descriptor.deviceKey, now: ProcessInfo.processInfo.systemUptime)
        startRemoteKeepAliveIfNeeded(); scheduleRemoteIdleTimer()
    }

    /// The aluminum opener is passive, but Siri arrives over HID. Both must use
    /// the physical device identity so the menu recognizes its owner's Siri key.
    func deviceKeyForCapturedButton(_ edge: PacketLoggerButtonParser.Edge) -> String? {
        Self.deviceKeyForCapturedLabel(edge.deviceLabel, descriptors: interfaceDescriptors.compactMap {
            generation(ofInterface: $0.key) == .aluminumClickpad ? $0.value : nil
        })
    }

    nonisolated static func deviceKeyForCapturedLabel(_ label: String, descriptors: [RemoteInterfaceDescriptor]) -> String? {
        let keys = Set(descriptors.filter {
            $0.isBluetooth && String(($0.productName ?? "").prefix(17)) == label
        }.map(\.deviceKey))
        return keys.count == 1 ? keys.first : nil
    }

    func resetCapturedButtons() {
        for button in AdvancedMenuInputState.auxiliaryButtons {
            stopRepeat(for: button)
            buttonState.removeValue(forKey: button)
        }
    }

    /// The same default dispatch and connection gate serve HID and captured button reports.
    func handleCapturedButton(_ edge: PacketLoggerButtonParser.Edge) {
        guard let interface = interfaceDescriptors.first(where: {
            String(($0.value.productName ?? "").prefix(17)) == edge.deviceLabel && generation(ofInterface: $0.key) == .aluminumClickpad
        }) else { return }
        processButton(edge.button, isPressed: edge.pressed, interfaceID: interface.key,
                      sourceGeneration: .aluminumClickpad)
    }

    private func processButton(_ buttonName: String, isPressed: Bool, interfaceID: ObjectIdentifier?, sourceGeneration: RemoteGeneration) {
        if isPressed,
           sourceGeneration.supportsIdleConnectionManagement,
           let interfaceID,
           let deviceKey = interfaceDescriptors[interfaceID]?.deviceKey {
            remoteIdleTracker.recordActivity(
                deviceKey: deviceKey,
                now: ProcessInfo.processInfo.systemUptime
            )
            startRemoteKeepAliveIfNeeded()
            scheduleRemoteIdleTimer()
        }

        // Collapse mirrored-interface duplicates: only proceed on a real state transition.
        if let interfaceID,
           let deviceKey = interfaceDescriptors[interfaceID]?.deviceKey,
           connectionInputGate.isBlocked(
               deviceKey: deviceKey,
               now: ProcessInfo.processInfo.systemUptime
           ) {
            // Remember the observed state so a held stale press cannot become a fresh action
            // when its release lands just after the quarantine expires.
            buttonState[buttonName] = isPressed
            rmDebug("🛡 Connection quarantine suppressed \(buttonName) \(isPressed ? "down" : "up")")
            return
        }
        if buttonState[buttonName] == isPressed {
            return
        }
        buttonState[buttonName] = isPressed

        if isPressed {
            Self.lastProcessedButton = buttonName
            Self.lastProcessedTime = mach_absolute_time()
        }
        if onAdvancedButton?(buttonName, isPressed, interfaceID.flatMap { interfaceDescriptors[$0]?.deviceKey } ?? "hid", sourceGeneration) == true {
            if ["mute", "volumeUp", "volumeDown"].contains(buttonName) { VolumeRevertGuard.shared.handleRemoteButton(buttonName, pressed: isPressed) }
            return
        }

        // The audio session owns the Siri shortcut through the final buffered sample.
        let deviceKey = interfaceID.flatMap { interfaceDescriptors[$0]?.deviceKey } ?? "hid"
        if buttonName == "siri" {
            if siriTaps[deviceKey, default: ComputerUseDoubleTap()].update(
                down: isPressed, now: ProcessInfo.processInfo.systemUptime
            ) { onSiriDoublePress?() }
            return
        }
        if isPressed { siriTaps[deviceKey]?.reset() }

        // Volume keys on the Siri Remote also travel over BT AVRCP absolute-volume, which
        // coreaudiod honors below cghidEventTap. Track both press and release so the
        // CoreAudio listener snaps the level back to the pre-press value.
        if buttonName == "volumeUp" || buttonName == "volumeDown" {
            VolumeRevertGuard.shared.handleRemoteButton(buttonName, pressed: isPressed)
        }

        // The press latches the frontmost app's profile; its release maps under the same one.
        let action = menuBarManager?.getMapping(for: buttonName, generation: sourceGeneration, pressed: isPressed)
            ?? ButtonAction.none

        executeAction(
            action,
            button: buttonName,
            pressed: isPressed,
            generation: sourceGeneration
        )
    }

    // MARK: - Button Identification

    /// Pure internal mapping so tests can verify that unknown vendor-defined usages are ignored.
    nonisolated static func identifyButton(page: UInt32, usage: UInt32) -> String? {
        switch (page, usage) {
        // Generic Desktop Page (0x01)
        case (0x01, 0x86): return "menu"          // System Menu Main
        case (0x01, 0x40): return "menu"          // Menu (alternative)

        // Consumer Page (0x0C)
        case (0x0C, 0x04): return "siri"          // Siri button (actual)
        case (0x0C, 0x60): return "tv"            // TV button (actual)
        case (0x0C, 0x80): return "select"        // Selection
        case (0x0C, 0x41): return "select"        // Menu Pick (clickpad center press)
        case (0x0C, 0x42): return "navUp"         // Menu Up (clickpad)
        case (0x0C, 0x43): return "navDown"       // Menu Down (clickpad)
        case (0x0C, 0x44): return "navLeft"       // Menu Left (clickpad)
        case (0x0C, 0x45): return "navRight"      // Menu Right (clickpad)
        case (0x0C, 0xCD): return "playPause"     // Play/Pause
        case (0x0C, 0xE9): return "volumeUp"      // Volume Increment
        case (0x0C, 0xEA): return "volumeDown"    // Volume Decrement
        case (0x0C, 0xB5): return "nextTrack"     // Scan Next Track
        case (0x0C, 0xB6): return "prevTrack"     // Scan Previous Track
        case (0x0C, 0x223): return "tv"           // AC Home (TV button alternative)
        case (0x0C, 0x224): return "back"         // AC Back
        case (0x0C, 0x40): return "menu"          // Menu

        // Standard Consumer usages the 1st-gen remote can emit instead of the ones above. It
        // predates the 2nd-gen HID descriptor, so its six buttons are reported with the
        // generic media usages rather than the Apple-specific ones. Anything still unmapped is
        // logged as "<unmapped>" with its page/usage, which is how new usages get identified.
        case (0x0C, 0x46): return "menu"          // Menu Escape
        case (0x0C, 0x88): return "tv"            // Media Select Home
        case (0x0C, 0x89): return "tv"            // Media Select TV
        case (0x0C, 0xB0): return "playPause"     // Play
        case (0x0C, 0xB1): return "playPause"     // Pause
        case (0x0C, 0xCF): return "siri"          // Voice Command (1st-gen microphone button)
        case (0x0C, 0x221): return "siri"         // AC Search
        case (0x0C, 0x30): return "power"         // Power
        case (0x0C, 0xE2): return "mute"          // Mute (standard Consumer usage; verified on 2nd-gen Siri Remote)
        case (0x0C, 0x20): return "mute"          // Mute (some remotes report this instead)

        // Button Page (0x09)
        case (0x09, 0x01): return "select"        // Button 1

        // Apple Vendor Page (0xFF00). Only usages observed for Siri are accepted; never map
        // the whole vendor page because it can contain unrelated sensors and controls.
        case (0xFF00, 0x01): return "siri"
        case (0xFF00, 0x02): return "siri"
        case (0xFF00, 0x03): return "siri"

        // Telephony Page (0x0B) - sometimes used for Siri
        case (0x0B, 0x21): return "siri"          // Flash
        case (0x0B, 0x2F): return "siri"          // Phone Mute

        default: return nil
        }
    }

    // MARK: - Action Execution

    private func executeAction(
        _ action: ButtonAction,
        button: String,
        pressed: Bool,
        generation: RemoteGeneration
    ) {
        guard pressed else {
            // Release: stop any auto-repeat, resolve a pending modifier, and release any
            // physically held key captured for this button.
            stopRepeat(for: button)
            resolveModifierRelease(for: button)
            return
        }

        // A held modifier (mute) reroutes chorded buttons to their advanced action and
        // suppresses their normal one entirely — including hold behaviors like auto-repeat.
        if !heldModifierButtons.isEmpty, let chord = Self.modifierChord(for: button) {
            modifierChordFired.formUnion(heldModifierButtons)
            performChord(chord)
            return
        }
        switch action {
        case .none, .advancedMenu, .positionCaret:
            break
        case .enterKey:
            sendKey(kVK_Return)
        case .shiftEnter:
            sendKey(kVK_Return, flags: .maskShift)
        case .backspace:
            // Option+Delete = the system's deleteWordBackward:. Apple's text system segments
            // Chinese with its dictionary tokenizer (我爱北京天安门 deletes 天安门, then 北京…),
            // so word-wise deletion works for English, Chinese, and mixed text alike. Repeat
            // is slowed to word cadence — 50ms per word would erase half a sentence per second.
            beginRepeating(button: button, interval: wordRepeatInterval) { [weak self] in
                self?.sendKey(kVK_Delete, flags: .maskAlternate)
            }
        case .upKey:
            beginRepeating(button: button) { [weak self] in self?.sendKey(kVK_UpArrow) }
        case .downKey:
            beginRepeating(button: button) { [weak self] in self?.sendKey(kVK_DownArrow) }
        case .leftKey:
            beginRepeating(button: button) { [weak self] in self?.sendKey(kVK_LeftArrow) }
        case .rightKey:
            beginRepeating(button: button) { [weak self] in self?.sendKey(kVK_RightArrow) }
        case .escKey:
            sendKey(kVK_Escape)
        case .commandEnter:
            sendKey(kVK_Return, flags: .maskCommand)
        case .undo:
            sendKey(kVK_ANSI_Z, flags: .maskCommand)
        case .redo:
            sendKey(kVK_ANSI_Z, flags: [.maskCommand, .maskShift])
        case .ctrlC:
            sendKey(kVK_ANSI_C, flags: .maskControl)
        case .launchAgentClient:
            toggleAgentClient()
        case .skillPicker:
            sendSkillPickerTrigger()
        case .slashSkill:
            send(.slash)
        case .dollarSkill:
            send(.dollar)
        case .bulletIndent:
            // Dispatch just after the physical down event. Codex drops Cmd+Shift+8 when
            // it is posted synchronously from the volume-button release callback; this
            // short delay runs while an ordinary tap is still settling and fires once for
            // both a tap and a hold.
            scheduleListAction(.increase)
        case .bulletOutdent:
            scheduleListAction(.decrease)
        case .slashOrModifier:
            // Quick tap types the focused app's skill-picker trigger; holding
            // arms the button as a modifier for the chords in `modifierChord(for:)`.
            beginModifierHold(button: button) { [weak self] in self?.sendSkillPickerTrigger() }
        case .computerUse: onAgentRequested?()
        case .audioOnly, .spaceKey, .rightCmd, .rightOpt:
            break // handled above
        }
    }

    // MARK: - Hold behavior (auto-repeat)

    // The remote reports one press and one release with no repeats in between, so we
    // synthesize key repeat ourselves. (Tap-or-long-press actions were removed on 2026-11-13:
    // no button but Siri does something different when held.)
    private var repeatTimers: [String: Timer] = [:]

    private let repeatInitialDelay: TimeInterval = 0.4
    private let repeatInterval: TimeInterval = 0.05
    /// Word-wise deletion erases far more per tick than a character, so it repeats slower.
    private let wordRepeatInterval: TimeInterval = 0.09
    private let repeatMaxTicks = 400   // ~20s safety cap in case a release is ever dropped

    /// These timers are created and fired on the main run loop. Common modes keep a held
    /// button responsive while an AppKit menu is tracking; callbacks remain synchronous so
    /// a queued action cannot run after release.
    private func scheduleInputTimer(
        interval: TimeInterval,
        repeats: Bool,
        action: @escaping @MainActor @Sendable (Timer) -> Void
    ) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: repeats) { timer in
            let callbackTimer = MainRunLoopTimer(timer: timer)
            MainActor.assumeIsolated { action(callbackTimer.timer) }
        }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    /// Fire immediately, then auto-repeat while the button stays held (Backspace, arrows).
    private func beginRepeating(button: String, interval: TimeInterval? = nil, fire: @escaping @MainActor @Sendable () -> Void) {
        stopRepeat(for: button)
        fire()
        let starter = scheduleInputTimer(interval: repeatInitialDelay, repeats: false) { [weak self] _ in
            guard let self else { return }
            var ticks = 0
            let repeater = self.scheduleInputTimer(interval: interval ?? self.repeatInterval, repeats: true) { [weak self] timer in
                guard let self else { timer.invalidate(); return }
                ticks += 1
                if ticks > self.repeatMaxTicks {
                    timer.invalidate()
                    self.repeatTimers[button] = nil
                    return
                }
                fire()
            }
            self.repeatTimers[button] = repeater
        }
        repeatTimers[button] = starter
    }

    private func stopRepeat(for button: String) {
        repeatTimers[button]?.invalidate()
        repeatTimers[button] = nil
    }

    // MARK: Tap-or-modifier (mute button)

    /// Chord actions available while the mute modifier is held. The firmware reports
    /// concurrent presses as independent HID events (verified: mute held + playPause both
    /// delivered), so a chord is just "a mapped button arriving while the modifier is down".
    enum ModifierChord: Equatable {
        /// Select everything and delete it (Cmd+A, Backspace).
        case clearInput
        /// Esc — the "stop the current task" convention in agent apps.
        case escape
    }

    /// Pure mapping so tests can pin the chord table. Both "back" and "menu" are listed
    /// because the physical Back button reports as either depending on the remote.
    nonisolated static func modifierChord(for button: String) -> ModifierChord? {
        switch button {
        case "back", "menu": return .clearInput
        case "playPause": return .escape
        default: return nil
        }
    }

    private var heldModifierButtons: Set<String> = []
    private var modifierChordFired: Set<String> = []
    private var modifierPressStart: [String: Date] = [:]
    /// The tap half of each armed modifier button, captured at press time. It differs per
    /// remote: the 2nd/3rd-gen mute button types "/", while the 1st-gen TV button — which
    /// inherits the modifier role from the mute button it does not have — sends Shift+Enter.
    private var modifierTapActions: [String: () -> Void] = [:]

    /// A release quicker than this is a tap; anything longer was a modifier hold — used or
    /// abandoned — and produces nothing on its own.
    private let modifierTapMaxDuration: TimeInterval = 0.4

    private func beginModifierHold(button: String, tap: @escaping () -> Void) {
        heldModifierButtons.insert(button)
        modifierChordFired.remove(button)
        modifierPressStart[button] = Date()
        modifierTapActions[button] = tap
    }

    private func resolveModifierRelease(for button: String) {
        guard heldModifierButtons.remove(button) != nil else { return }
        let pressedAt = modifierPressStart.removeValue(forKey: button)
        let tap = modifierTapActions.removeValue(forKey: button)
        let chorded = modifierChordFired.remove(button) != nil
        guard !chorded,
              let pressedAt,
              Date().timeIntervalSince(pressedAt) < modifierTapMaxDuration else {
            return
        }
        tap?()
    }

    func performAdvancedAction(_ action: AdvancedMenuAction, targetPID: pid_t) {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier == targetPID else { return }
        switch action {
        case .skill:
            sendSkillPickerTrigger()
        case .deleteAll:
            let target = AXUIElementCreateApplication(targetPID)
            var focused: CFTypeRef?
            guard AXUIElementCopyAttributeValue(target, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
                  let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return }
            let editor = unsafeBitCast(focused, to: AXUIElement.self)
            var role: CFTypeRef?
            guard AXUIElementCopyAttributeValue(editor, kAXRoleAttribute as CFString, &role) == .success,
                  let name = role as? String, ["AXTextArea", "AXTextField", "AXComboBox"].contains(name) else {
                rmDebug("Advanced Menu: focused control is not an editor; skipped \(action.rawValue)"); return
            }
            performChord(.clearInput)
        case .redo, .undo, .paste, .commandEnter, .stopTask:
            // Let the focused app own undo history and clipboard interpretation.
            // The nonactivating menu preserves focus; do not read/rewrite its text.
            guard let shortcut = Self.advancedEditingShortcut(action) else { return }
            sendKey(shortcut.keyCode, flags: shortcut.flags)
        }
    }

    /// One lifted swipe on the 1st-generation glass surface is one arrow tap. It deliberately
    /// bypasses key repeat: direction remains discrete even if the finger rests at the end.
    func performTouchSwipe(_ direction: RemoteTouchSwipeDirection) {
        let keyCode: Int
        switch direction {
        case .up: keyCode = kVK_UpArrow
        case .down: keyCode = kVK_DownArrow
        case .left: keyCode = kVK_LeftArrow
        case .right: keyCode = kVK_RightArrow
        }
        sendKey(keyCode)
    }

    nonisolated static func advancedEditingShortcut(_ action: AdvancedMenuAction) -> (keyCode: Int, flags: CGEventFlags)? {
        switch action {
        case .redo: return (kVK_ANSI_Z, [.maskCommand, .maskShift])
        case .undo: return (kVK_ANSI_Z, .maskCommand)
        case .paste: return (kVK_ANSI_V, .maskCommand)
        case .commandEnter: return (kVK_Return, .maskCommand)
        case .stopTask: return (kVK_Escape, [])
        case .deleteAll, .skill: return nil
        }
    }

    private func sendSkillPickerTrigger() {
        // Resolve the recipient when the character is actually emitted.
        // Never reuse the last client we summoned: the user may have changed focus.
        let bundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let trigger = Self.skillPickerTrigger(for: bundleID)
        rmDebug("⌨️ Skill trigger \(trigger.text) for \(bundleID ?? "unknown app")")
        sendKey(trigger.keyCode, flags: trigger.flags, text: trigger.text)
    }

    /// Keep the physical key and Unicode text together. The text guarantees an ASCII
    /// trigger across keyboard layouts; key/flags also serve editors handling keydown.
    struct SkillPickerTrigger {
        let keyCode: Int
        let flags: CGEventFlags
        let text: String

        static let dollar = SkillPickerTrigger(keyCode: kVK_ANSI_4, flags: .maskShift, text: "$")
        static let slash = SkillPickerTrigger(keyCode: kVK_ANSI_Slash, flags: [], text: "/")
    }

    nonisolated static func skillPickerTrigger(for bundleIdentifier: String?) -> SkillPickerTrigger {
        if bundleIdentifier == codexBundleID { return .dollar }
        // Claude and other apps retain the existing slash behavior. Browser/terminal
        // processes do not reliably identify their page/session, so do not guess.
        return .slash
    }

    /// A profile's pinned Skill trigger: no app detection, the profile already chose the host.
    private func send(_ trigger: SkillPickerTrigger) {
        rmDebug("⌨️ Skill trigger \(trigger.text) (profile)")
        sendKey(trigger.keyCode, flags: trigger.flags, text: trigger.text)
    }

    private func performChord(_ chord: ModifierChord) {
        switch chord {
        case .clearInput:
            sendKey(kVK_ANSI_A, flags: .maskCommand)
            sendKey(kVK_Delete)
        case .escape:
            sendKey(kVK_Escape)
        }
    }

    private func stopAllHoldTimers() {
        VolumeRevertGuard.shared.releaseRemoteButtons()
        repeatTimers.values.forEach { $0.invalidate() }
        repeatTimers.removeAll()
        heldModifierButtons.removeAll()
        modifierChordFired.removeAll()
        modifierPressStart.removeAll()
        modifierTapActions.removeAll()
    }

    private func performListAction(_ direction: ListEditingDirection) {
        guard let command = listEditingController.command(direction) else { return }
        sendKey(command.key.code, flags: command.key.flags)
    }

    private func scheduleListAction(_ direction: ListEditingDirection) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            self?.performListAction(direction)
        }
    }

    /// Bundle identifiers of the agent desktop clients this remote can summon.
    nonisolated private static let codexBundleID = "com.openai.codex" // Also shipped locally as ChatGPT.app
    nonisolated private static let claudeBundleID = "com.anthropic.claudefordesktop"

    /// Brings a coding-agent client to the front. If neither is frontmost, Codex comes up;
    /// otherwise it toggles to the other one. Falls back to whichever is installed.
    private func toggleAgentClient() {
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let preferred: String
        let fallback: String
        switch front {
        case Self.codexBundleID:
            preferred = Self.claudeBundleID
            fallback = Self.codexBundleID
        case Self.claudeBundleID:
            preferred = Self.codexBundleID
            fallback = Self.claudeBundleID
        default:
            preferred = Self.codexBundleID
            fallback = Self.claudeBundleID
        }
        if !activateApp(bundleID: preferred) {
            _ = activateApp(bundleID: fallback)
        }
    }

    @discardableResult
    private func activateApp(bundleID: String) -> Bool {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return false
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        rmDebug("🚀 Activating agent client \(bundleID)")
        return true
    }

    private func resetButtonState() {
        stopAllHoldTimers()
        buttonState.removeAll()
        siriTaps.removeAll()
    }

    private func releaseAllPendingTapKeys() {
        for pending in pendingTapKeyUps.values {
            postKey(keyCode: pending.keyCode, flags: pending.flags, keyDown: false, text: pending.text)
        }
        pendingTapKeyUps.removeAll()
    }

    private func property(_ key: String, of device: IOHIDDevice) -> Int {
        IOHIDDeviceGetProperty(device, key as CFString) as? Int ?? 0
    }

    nonisolated static func makeKeyEvent(keyCode: Int, flags: CGEventFlags, keyDown: Bool, text: String? = nil) -> CGEvent? {
        let source = CGEventSource(stateID: .hidSystemState)
        let event = CGEvent(
            keyboardEventSource: source,
            virtualKey: CGKeyCode(keyCode),
            keyDown: keyDown
        )
        event?.flags = flags
        if let text {
            let characters = Array(text.utf16)
            event?.keyboardSetUnicodeString(stringLength: characters.count, unicodeString: characters)
        }
        return event
    }

    private func postKey(keyCode: Int, flags: CGEventFlags, keyDown: Bool, text: String? = nil) {
        Self.makeKeyEvent(keyCode: keyCode, flags: flags, keyDown: keyDown, text: text)?.post(tap: .cghidEventTap)
    }

    private func sendKey(_ keyCode: Int, flags: CGEventFlags = [], text: String? = nil) {
        postKey(keyCode: keyCode, flags: flags, keyDown: true, text: text)
        let eventID = UUID()
        pendingTapKeyUps[eventID] = (keyCode, flags, text)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { [weak self] in
            guard let self,
                  let pending = self.pendingTapKeyUps.removeValue(forKey: eventID) else {
                return
            }
            self.postKey(keyCode: pending.keyCode, flags: pending.flags, keyDown: false, text: pending.text)
        }
    }
}

// MARK: - C callback

// Timer is only accessed synchronously on the main run loop, including invalidation.
private struct MainRunLoopTimer: @unchecked Sendable {
    let timer: Timer
}

private struct CallbackValue: @unchecked Sendable {
    let value: IOHIDValue
}

// IOHID invokes report callbacks on the main run loop. This borrowed pointer is
// used only by the synchronous assumeIsolated call, never retained or dispatched.
private func inputValueCallback(
    context: UnsafeMutableRawPointer?,
    result: IOReturn,
    sender: UnsafeMutableRawPointer?,
    value: IOHIDValue
) {
    guard let context else { return }
    let handler = Unmanaged<RemoteInputHandler>.fromOpaque(context).takeUnretainedValue()
    let interfaceID: ObjectIdentifier?
    if let sender {
        let device = Unmanaged<IOHIDDevice>.fromOpaque(sender).takeUnretainedValue()
        interfaceID = ObjectIdentifier(device)
    } else {
        interfaceID = nil
    }
    let callbackValue = CallbackValue(value: value)
    // HID devices are scheduled on the main run loop in addRemoteDevice().
    MainActor.assumeIsolated {
        handler.handleInputValue(callbackValue.value, from: interfaceID)
    }
}

private func featureEnableCallback(
    context: UnsafeMutableRawPointer?,
    result: IOReturn,
    sender: UnsafeMutableRawPointer?,
    type: IOHIDReportType,
    reportID: UInt32,
    report: UnsafeMutablePointer<UInt8>,
    reportLength: CFIndex
) {
    guard let context else { return }
    let request = Unmanaged<RemoteInputHandler.FeatureEnableRequest>
        .fromOpaque(context)
        .takeRetainedValue()
    let handler = request.handler
    let usagePage = request.usagePage, usage = request.usage, variant = request.variant
    MainActor.assumeIsolated {
        handler?.handleFeatureEnableResult(
            result,
            usagePage: usagePage,
            usage: usage,
            variant: variant
        )
    }
}

struct ComputerUseDoubleTap {
    private var downAt: TimeInterval?
    private var firstRelease: TimeInterval?
    private(set) var shortRelease = false
    mutating func reset() { downAt = nil; firstRelease = nil; shortRelease = false }
    mutating func update(down: Bool, now: TimeInterval) -> Bool {
        shortRelease = false
        if down { if downAt == nil { downAt = now }; return false }
        guard let start = downAt else { return false }
        downAt = nil
        guard now >= start, now - start <= 0.22 else { firstRelease = nil; return false }
        shortRelease = true
        if let previous = firstRelease, start >= previous, now - previous <= 0.45 {
            firstRelease = nil
            return true
        }
        firstRelease = now
        return false
    }
}
