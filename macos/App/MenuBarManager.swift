import RemoteAudioProtocol
//
//  MenuBarManager.swift
//  VibeBridge
//
//  Manages the menu bar icon and button mapping menu.
//

import AppKit
import HelperProtocol
import Combine
import ServiceManagement

enum RemoteStatusBadge: Equatable, Sendable {
    case none, starting, disconnected

    init(remoteConnected: Bool, bridgeRunning: Bool) {
        self = !remoteConnected ? .disconnected : (bridgeRunning ? .none : .starting)
    }
}

/// Compact battery visualization used by the menu's device summary. Drawing the percentage
/// and progress in one view keeps their alignment stable at every menu width and appearance.
@MainActor
final class RemoteBatteryRingView: NSView {
    private let percent: Int?

    init(percent: Int?) {
        self.percent = percent.map { min(100, max(0, $0)) }
        super.init(frame: NSRect(x: 0, y: 0, width: 34, height: 34))
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        setAccessibilityLabel("Remote battery")
        setAccessibilityValue(self.percent.map { "\($0)%" } ?? "Unknown")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize { NSSize(width: 34, height: 34) }

    /// The charge arc, in this unflipped view's y-up user space, where angles grow
    /// counterclockwise from the positive x-axis. Empty reads as the top of the ring and
    /// the arc grows clockwise from there, which is why the end angle *decreases* and the
    /// stroke passes `clockwise: true`.
    nonisolated static func progressArc(percent: Int) -> (start: CGFloat, end: CGFloat) {
        let fraction = CGFloat(min(100, max(0, percent))) / 100
        let top = CGFloat.pi / 2
        return (top, top - .pi * 2 * fraction)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let context = NSGraphicsContext.current?.cgContext else { return }

        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let radius: CGFloat = 13
        let lineWidth: CGFloat = 3
        context.setLineWidth(lineWidth)
        context.setLineCap(.round)
        context.setStrokeColor(NSColor.quaternaryLabelColor.cgColor)
        context.addArc(
            center: center,
            radius: radius,
            startAngle: 0,
            endAngle: .pi * 2,
            clockwise: false
        )
        context.strokePath()

        if let percent, percent > 0 {
            let sweep = RemoteBatteryRingView.progressArc(percent: percent)
            context.setStrokeColor(NSColor.systemGreen.cgColor)
            context.addArc(
                center: center,
                radius: radius,
                startAngle: sweep.start,
                endAngle: sweep.end,
                clockwise: true
            )
            context.strokePath()
        }

        let text = percent.map(String.init) ?? "—"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold),
            .foregroundColor: NSColor.labelColor,
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(
            at: CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2),
            withAttributes: attributes
        )
    }
}

enum ButtonAction: String, CaseIterable, Sendable {
    case enterKey = "Enter: Submit prompt"
    case shiftEnter = "Shift + Enter: Newline"
    case backspace = "Backspace: Delete Word"
    case upKey = "Up: Navigate Up"
    case downKey = "Down: Navigate Down"
    case leftKey = "Left: Navigate Left"
    case rightKey = "Right: Navigate Right"
    case escKey = "Esc: Navigate Back"
    case ctrlC = "Control + C: Cancel Prompt"
    case spaceKey = "Space: Voice Input"
    case rightCmd = "Right Command: 3rd-party Voice Input"
    case rightOpt = "Right Option: 3rd-party Voice Input"
    case launchAgentClient = "Toggle Codex / Claude Desktop"
    case bulletIndent = "Bullet: New / Indent"
    case bulletOutdent = "Bullet: Outdent / Remove"
    // Keep the persisted raw value stable for existing Siri-button assignments.
    case slashOrModifier = "Slash: Skill Picker / Hold: Modifier"
    case none = "None"
    case advancedMenu = "Advanced Menu"
    case positionCaret = "Position text cursor"
    case skillPicker = "Skill Picker"
    // Offered in Settings' per-button pills (2026-11-08); raw values are persisted.
    case commandEnter = "Command + Enter: Send"
    case undo = "Undo"
    case redo = "Redo"
    case computerUse = "Computer Use"
    case audioOnly = "Audio only"
    /// Per-app profiles (2026-11-10): the Skill trigger pinned to one host's character instead
    /// of `skillPicker`'s detection of the frontmost app. Claude's seed uses `/`, ChatGPT's `$`.
    case slashSkill = "Skill Picker: /"
    case dollarSkill = "Skill Picker: $"

    var requiresHold: Bool {
        switch self {
        case .spaceKey, .rightCmd, .rightOpt:
            return true
        default:
            return false
        }
    }

    var isAssignableToSiriButton: Bool { requiresHold || self == .audioOnly }

    var actionDescription: String {
        switch self {
        case .slashOrModifier:
            return "Skill Picker: $ in ChatGPT / Codex, / in Claude; Hold: Modifier"
        case .bulletIndent:
            return "Create a bullet list, or indent the current item"
        case .bulletOutdent:
            return "Outdent, or remove the current list item"
        case .skillPicker:
            return "Types the frontmost app's skill trigger: $ in ChatGPT / Codex, / elsewhere"
        case .slashSkill:
            return "Types / (Claude's skill and command menu)"
        case .dollarSkill:
            return "Types $ (Codex's skill menu)"
        default: return rawValue
        }
    }
}

struct RemoteButtonDescriptor: Equatable, Sendable {
    let key: String
    let label: String
    let defaultAction: ButtonAction
    let supportsHold: Bool
}

let remoteButtonDescriptors: [RemoteButtonDescriptor] = [
    RemoteButtonDescriptor(key: "menu", label: "Menu Button", defaultAction: .backspace, supportsHold: false),
    RemoteButtonDescriptor(key: "back", label: "Back Button", defaultAction: .backspace, supportsHold: false),
    RemoteButtonDescriptor(key: "tv", label: "TV Button", defaultAction: .shiftEnter, supportsHold: false),
    RemoteButtonDescriptor(key: "siri", label: "Siri Button", defaultAction: .spaceKey, supportsHold: true),
    RemoteButtonDescriptor(key: "playPause", label: "Play/Pause Button", defaultAction: .launchAgentClient, supportsHold: false),
    RemoteButtonDescriptor(key: "select", label: "Clickpad Center", defaultAction: .positionCaret, supportsHold: false),
    RemoteButtonDescriptor(key: "navUp", label: "Clickpad Up", defaultAction: .upKey, supportsHold: false),
    RemoteButtonDescriptor(key: "navDown", label: "Clickpad Down", defaultAction: .downKey, supportsHold: false),
    RemoteButtonDescriptor(key: "navLeft", label: "Clickpad Left", defaultAction: .leftKey, supportsHold: false),
    RemoteButtonDescriptor(key: "navRight", label: "Clickpad Right", defaultAction: .rightKey, supportsHold: false),
    RemoteButtonDescriptor(key: "volumeUp", label: "Volume Up", defaultAction: .bulletIndent, supportsHold: false),
    RemoteButtonDescriptor(key: "volumeDown", label: "Volume Down", defaultAction: .bulletOutdent, supportsHold: false),
    RemoteButtonDescriptor(key: "mute", label: "Mute Button", defaultAction: .slashOrModifier, supportsHold: false),
    RemoteButtonDescriptor(key: "power", label: "Power Button", defaultAction: .enterKey, supportsHold: false),
    RemoteButtonDescriptor(key: "nextTrack", label: "Next Track", defaultAction: .rightKey, supportsHold: false),
    RemoteButtonDescriptor(key: "prevTrack", label: "Previous Track", defaultAction: .leftKey, supportsHold: false),
]

enum RemoteInputState: Equatable, Sendable {
    case permissionRequired
    case starting
    case waitingForRemote
    case ready
    case unavailable

    var menuTitle: String {
        switch self {
        case .permissionRequired: return "Input: Permission Required..."
        case .starting: return "Input: Starting..."
        case .waitingForRemote: return "Input: Waiting for Remote"
        case .ready: return "Input: Ready"
        case .unavailable: return "Input: Unavailable"
        }
    }
}

enum RemoteControlState: Equatable, Sendable {
    case permissionRequired
    case starting
    case ready

    var menuTitle: String {
        switch self {
        case .permissionRequired: return "Control: Permission Required..."
        case .starting: return "Control: Checking Permission..."
        case .ready: return "Control: Ready"
        }
    }
}

@MainActor
final class MenuBarManager: NSObject, NSMenuDelegate {
    private let statusItem: NSStatusItem
    private let menu: NSMenu
    private var settingsWindowController: SettingsWindowController?
    private var onboardingWindowController: OnboardingWindowController?
    private let microphoneBridgeManager: SiriBridge
    private let remoteBatteryReader = RemoteBatteryReader()
    /// General plus the per-app profiles; see `ButtonProfileSet`. Siri and the pills' choices
    /// live here, per remote family because the two layouts differ.
    private var profiles = ButtonProfileStore.load()
    /// The profile Settings is showing and editing. Not saved: Settings opens on General.
    private var editingProfileID = ButtonProfile.generalID
    private var profileLatch = ButtonProfileLatch()
    var touchStatus = "Waiting for a remote touch surface"
    private var remoteConnected = false
    private var remoteGeneration: RemoteGeneration = .unknown
    private var editingGeneration: RemoteGeneration = .aluminumClickpad
    private var connectedFamilies: [RemoteGeneration: String] = [:]
    private var soundcoreObserver: AnyCancellable?
    /// The remote's own Bluetooth name, shown under the connection state. nil falls back to
    /// the hardware family, which is all we know before any interface opens.
    private var remoteName: String?
    private var bluetoothAccessState: BluetoothAccessState = .notDetermined
    private var remoteInputState: RemoteInputState = .permissionRequired
    private var remoteControlState: RemoteControlState = .permissionRequired
    private var requestBluetoothAccessHandler: (() -> Void)?
    private var requestInputAccessHandler: (() -> Void)?
    private var requestControlAccessHandler: (() -> Void)?
    private var statusRefreshHandler: (() -> Void)?
    private var remoteIdleTimeoutHandler: ((RemoteIdleTimeout) -> Void)?
    private var remoteIdleTimeout = RemoteIdleTimeout.load()
    private var remoteBatteryPercent: Int?
    private var batteryRefreshInFlight = false
    private var lastBatteryRefreshAt: Date?
    private let batteryRefreshInterval: TimeInterval = 300
    private var agentPanelHandler: (() -> Void)?
    private var bridgeObserver: AnyCancellable?

    init(statusItem: NSStatusItem, microphoneBridgeManager: SiriBridge) {
        self.statusItem = statusItem
        self.microphoneBridgeManager = microphoneBridgeManager
        self.menu = NSMenu()
        super.init()

        menu.delegate = self
        setupMenuBar()
        soundcoreObserver = SoundcoreManager.shared.$status.removeDuplicates().receive(on: RunLoop.main).sink { [weak self] _ in
            self?.rebuildMenu()
        }
        bridgeObserver = microphoneBridgeManager.$status.removeDuplicates().receive(on: RunLoop.main).sink { [weak self] _ in
            self?.rebuildMenu()
        }
    }

    /// Static template drawn from Figma 1408:781 and the app icon's voice bars.
    /// Badge is retained only for source compatibility; device state never changes the glyph.
    static func makeRemoteIcon(badge: RemoteStatusBadge = .none) -> NSImage {
        let image = NSImage(size: NSSize(width: 22, height: 20), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            // Center the 18 pt glyph (90% size) in the existing menu-bar slot.
            context.translateBy(x: 2, y: 1)
            context.scaleBy(x: 18 / 224, y: 18 / 224)
            let balloon = NSBezierPath()
            balloon.move(to: NSPoint(x: 144.5, y: 0))
            balloon.curve(to: NSPoint(x: 224, y: 79.5), controlPoint1: NSPoint(x: 188.407, y: 0), controlPoint2: NSPoint(x: 224, y: 35.5934))
            balloon.curve(to: NSPoint(x: 144.5, y: 159), controlPoint1: NSPoint(x: 224, y: 123.407), controlPoint2: NSPoint(x: 188.407, y: 159))
            balloon.line(to: NSPoint(x: 138, y: 159))
            balloon.curve(to: NSPoint(x: 122, y: 175), controlPoint1: NSPoint(x: 129.163, y: 159), controlPoint2: NSPoint(x: 122, y: 166.163))
            balloon.line(to: NSPoint(x: 122, y: 224))
            balloon.line(to: NSPoint(x: 102, y: 224))
            balloon.line(to: NSPoint(x: 102, y: 175))
            balloon.curve(to: NSPoint(x: 86, y: 159), controlPoint1: NSPoint(x: 102, y: 166.163), controlPoint2: NSPoint(x: 94.8366, y: 159))
            balloon.line(to: NSPoint(x: 79.5, y: 159))
            balloon.curve(to: NSPoint(x: 0, y: 79.5), controlPoint1: NSPoint(x: 35.5934, y: 159), controlPoint2: NSPoint(x: 0, y: 123.407))
            balloon.curve(to: NSPoint(x: 79.5, y: 0), controlPoint1: NSPoint(x: 0, y: 35.5934), controlPoint2: NSPoint(x: 35.5934, y: 0))
            balloon.line(to: NSPoint(x: 144.5, y: 0))
            balloon.close()
            NSColor.black.setFill()
            balloon.fill()
            context.setBlendMode(.clear)
            for rect in [NSRect(x: 64, y: 57, width: 20, height: 44), NSRect(x: 102, y: 37, width: 20, height: 84), NSRect(x: 140, y: 57, width: 20, height: 44)] {
                NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "VibeBridge"
        return image
    }

    /// Hand-drawn remote used only when the SF Symbol is unavailable.
    private static func makeFallbackRemoteIcon(badge: RemoteStatusBadge = .none) -> NSImage {
        let pt: CGFloat = 18
        let image = NSImage(size: NSSize(width: pt, height: pt), flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let s = rect.width
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))

            let body = CGRect(x: 0.34 * s, y: 0.12 * s, width: 0.32 * s, height: 0.76 * s)
            let ring = CGRect(x: 0.39 * s, y: 0.18 * s, width: 0.22 * s, height: 0.22 * s)
            let siri = CGRect(x: 0.69 * s, y: 0.36 * s, width: 0.08 * s, height: 0.18 * s)

            let path = CGMutablePath()
            path.addPath(CGPath(roundedRect: body, cornerWidth: 0.12 * s, cornerHeight: 0.12 * s, transform: nil))
            path.addEllipse(in: ring)
            path.addPath(CGPath(roundedRect: siri, cornerWidth: 0.04 * s, cornerHeight: 0.04 * s, transform: nil))
            ctx.addPath(path)
            ctx.fillPath()

            if badge != .none {
                let cx = 0.72 * s
                let cy = 0.74 * s
                let badgeR = 0.23 * s
                let moatR = badgeR + 0.05 * s

                // Notch a transparent moat so the badge reads as a separate element even
                // where it overlaps the remote body.
                ctx.setBlendMode(.clear)
                ctx.fillEllipse(in: CGRect(x: cx - moatR, y: cy - moatR, width: 2 * moatR, height: 2 * moatR))

                ctx.setBlendMode(.normal)
                drawStatusBadge(
                    badge,
                    in: CGRect(x: cx - badgeR, y: cy - badgeR, width: 2 * badgeR, height: 2 * badgeR)
                )
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    static let disconnectedBadgeImage: NSImage? = {
        // alignmentRect describes typographic alignment, not visible artwork: for this
        // symbol it is 18 x 10.5 inside an 18 x 17 canvas. Drawing that rect into a square
        // stretches the badge at menu-bar size. Rasterize once at 4x, trim only transparent
        // pixels, and retain the artwork's aspect ratio at every destination scale.
        let config = NSImage.SymbolConfiguration(pointSize: 60, weight: .regular)
        guard let slash = NSImage(systemSymbolName: "slash.circle.fill", accessibilityDescription: "Remote disconnected")?
            .withSymbolConfiguration(config),
              let cgImage = slash.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let bitmap = NSBitmapImageRep(cgImage: cgImage)
        var minX = bitmap.pixelsWide, minY = bitmap.pixelsHigh
        var maxX = -1, maxY = -1
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0 {
                minX = min(minX, x)
                minY = min(minY, y)
                maxX = max(maxX, x)
                maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY,
              let trimmed = cgImage.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)) else { return nil }
        return NSImage(cgImage: trimmed, size: NSSize(width: trimmed.width, height: trimmed.height))
    }()

    static let startingBadgeImage: NSImage? = {
        let config = NSImage.SymbolConfiguration(pointSize: 60, weight: .regular)
        return NSImage(systemSymbolName: "arrow.clockwise.circle.fill", accessibilityDescription: "Bridge starting")?
            .withSymbolConfiguration(config)
    }()

    static func drawStatusBadge(_ badge: RemoteStatusBadge, in rect: CGRect) {
        let image: NSImage?
        switch badge {
        case .none: return
        case .starting: image = startingBadgeImage
        case .disconnected: image = disconnectedBadgeImage
        }
        guard let image else { return }
        let scale = min(rect.width / image.size.width, rect.height / image.size.height)
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        let destination = NSRect(
            x: rect.midX - size.width / 2,
            y: rect.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
        image.draw(
            in: destination,
            from: .zero,
            operation: .sourceOver,
            fraction: 1,
            respectFlipped: true,
            hints: [.interpolation: NSImageInterpolation.high.rawValue]
        )
    }

    static func drawDisconnectedBadge(in rect: CGRect) {
        guard let slash = disconnectedBadgeImage else { return }
        let scale = min(rect.width / slash.size.width, rect.height / slash.size.height)
        let size = NSSize(width: slash.size.width * scale, height: slash.size.height * scale)
        let destination = NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height)
        slash.draw(in: destination, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
    }

    private func setupMenuBar() {
        guard let button = statusItem.button else { return }
        button.image = Self.makeRemoteIcon()
        button.title = ""

        rebuildMenu()
        statusItem.menu = menu
        setupApplicationMenu()
    }

    /// An accessory app still needs the standard keyboard menu while its settings
    /// window is key (Cmd-comma, Cmd-W, Hide and Quit).
    private func setupApplicationMenu() {
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "VibeBridge")
        let settings = NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        settings.target = self
        appMenu.addItem(settings)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide VibeBridge", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit VibeBridge", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        appMenu.addItem(quit)
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        for (title, selector, key) in [("Undo", "undo:", "z"), ("Cut", "cut:", "x"),
                                       ("Copy", "copy:", "c"), ("Paste", "paste:", "v"),
                                       ("Select All", "selectAll:", "a")] {
            editMenu.addItem(withTitle: title, action: Selector(selector), keyEquivalent: key)
        }
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)
        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu
        mainMenu.addItem(windowItem)
        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }

    private var settingsSnapshot: RemoteSettingsSnapshot { snapshot(profile: editingProfileID, generation: editingGeneration) }

    /// Onboarding only ever sets General's Siri, so it reads General whatever Settings shows.
    private func snapshot(profile id: String, generation: RemoteGeneration? = nil) -> RemoteSettingsSnapshot {
        let generation = generation ?? remoteGeneration
        return RemoteSettingsSnapshot(
            connected: connectedFamilies[generation] != nil || (remoteConnected && generation == remoteGeneration),
            batteryPercent: generation == remoteGeneration ? remoteBatteryPercent : nil,
            siriAction: profiles.siriAction(profile: id, generation: generation),
            generation: generation,
            idleTimeout: remoteIdleTimeout,
            remoteName: connectedFamilies[generation] ?? (generation == remoteGeneration ? remoteName : nil),
            buttonOverrides: profiles.overrides(profile: id, generation: generation),
            profiles: profiles,
            editingProfileID: id
        )
    }

    private var onboardingAccess: OnboardingAccess {
        let helperState = microphoneBridgeManager.helperState
        return OnboardingAccess(bluetooth: bluetoothAccessState == .allowed,
                                input: inputAccessIsReady, accessibility: remoteControlState == .ready,
                                helper: helperState == .ready,
                                helperNeedsApproval: helperState == .awaitingApproval,
                                audio: microphoneBridgeManager.menuStatus().outputDeviceName != nil)
    }

    func showOnboardingIfNeeded() {
        if OnboardingState.needsPresentation() { showOnboarding() }
    }

    func showOnboarding() {
        statusRefreshHandler?()
        // A new guide starts from the current choice without changing it until Finish.
        if onboardingWindowController?.window?.isVisible != true && onboardingWindowController?.window?.isMiniaturized != true {
            onboardingWindowController = OnboardingWindowController(
                snapshot: snapshot(profile: ButtonProfile.generalID), access: onboardingAccess,
                actions: OnboardingActions(
                    requestBluetooth: { [weak self] in self?.requestBluetoothAccessHandler?() },
                    requestInput: { [weak self] in self?.requestInputAccessHandler?() },
                    requestAccessibility: { [weak self] in self?.requestControlAccessHandler?() },
                    setUpHelper: { [weak self] in self?.setUpPrivilegedHelper() }),
                finish: { [weak self] action in self?.setSiriButtonAction(action, profile: ButtonProfile.generalID) })
        }
        onboardingWindowController?.show()
    }

    @objc func restartOnboarding() {
        rmDebug("🧭 Onboarding restart requested")
        showOnboarding()
        onboardingWindowController?.update(snapshot: snapshot(profile: ButtonProfile.generalID), access: onboardingAccess)
        onboardingWindowController?.restart()
    }

    @objc func showSettings() {
        rmDebug("⚙️ Settings window requested")
        statusRefreshHandler?()
        refreshRemoteBattery()
        if settingsWindowController == nil {
            settingsWindowController = SettingsWindowController(
                snapshot: settingsSnapshot,
                setSiriAction: { [weak self] action in
                    guard let self else { return }
                    self.profiles.setSiri(action, profile: self.editingProfileID, generation: self.editingGeneration)
                    self.saveProfiles()
                },
                resetSiriAction: { [weak self] in self?.restoreEditingProfile() },
                setIdleTimeout: { [weak self] timeout in self?.setRemoteIdleTimeout(timeout) },
                actions: SettingsActions(
                    requestInputAccess: { [weak self] in self?.requestInputAccessHandler?() },
                    requestControlAccess: { [weak self] in self?.requestControlAccessHandler?() },
                    requestBluetoothAccess: { [weak self] in self?.requestBluetoothAccessHandler?() },
                    setUpHelper: { [weak self] in self?.setUpPrivilegedHelper() },
                    setButtonAction: { [weak self] button, action in self?.setButtonAction(action, for: button) },
                    followGeneral: { [weak self] button in self?.followGeneral(button) },
                    selectProfile: { [weak self] id in self?.selectProfile(id) },
                    selectGeneration: { [weak self] generation in self?.editingGeneration = generation; self?.rebuildMenu() },
                    addProfile: { [weak self] bundleID, name in self?.addProfile(bundleID: bundleID, name: name) },
                    removeProfile: { [weak self] id in self?.removeProfile(id) },
                    toggleBridge: { [weak self] in self?.toggleBridge() },
                    copyDiagnostics: { [weak self] in self?.copyDiagnostics() },
                    openAppLog: { [weak self] in self?.openAppLog() },
                    refreshDiagnostics: { [weak self] in self?.refresh() },
                    showOnboarding: { [weak self] in self?.showOnboarding() },
                    openAgentPanel: { [weak self] in self?.agentPanelHandler?() }
                )
            )
        }
        settingsWindowController?.update(settingsSnapshot)
        publishDiagnostics()
        onboardingWindowController?.update(snapshot: snapshot(profile: ButtonProfile.generalID), access: onboardingAccess)
        settingsWindowController?.show()
    }

    /// A double-height banner row: an SF Symbol glyph, a bold label, and an optional
    /// trailing action button. Used for both the stopped-bridge and disconnected-remote
    /// notices so they share one look.
    private func makeBanner(
        symbolName: String,
        text: String,
        buttonTitle: String? = nil,
        buttonAction: Selector? = nil
    ) -> NSMenuItem {
        let item = NSMenuItem()
        let rowHeight: CGFloat = 44
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: rowHeight))
        container.autoresizingMask = [.width]

        let icon = NSImageView()
        icon.translatesAutoresizingMaskIntoConstraints = false
        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        icon.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: text)?
            .withSymbolConfiguration(symbolConfig)
        icon.contentTintColor = .systemOrange

        let label = NSTextField(labelWithString: text)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = .labelColor

        container.addSubview(icon)
        container.addSubview(label)

        var constraints = [
            icon.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            icon.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 18),
            icon.heightAnchor.constraint(equalToConstant: 18),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            label.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        ]

        if let buttonTitle, let buttonAction {
            let button = NSButton(title: buttonTitle, target: self, action: buttonAction)
            button.translatesAutoresizingMaskIntoConstraints = false
            button.bezelStyle = .rounded
            button.controlSize = .regular
            container.addSubview(button)
            constraints += [
                button.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
                button.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                button.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 12),
            ]
        } else {
            constraints.append(
                label.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -14)
            )
        }

        NSLayoutConstraint.activate(constraints)
        item.view = container
        return item
    }

    /// The first menu row is the complete remote summary. It replaces the former three text
    /// rows for Bluetooth, model and battery so the same state is never repeated below it.
    /// Half the padding this row used to carry, at the user's request (2026-11-06). The row
    /// height is measured from the labels rather than hardcoded, so the space above and below
    /// stays equal to this whatever the text metrics do.
    private static let statusRowPadding: CGFloat = 6.5

    private func makeDeviceStatusItem(microphoneStatus: MicrophoneBridgeStatus, soundcore: Bool = false) -> NSMenuItem {
        let connected = soundcore || remoteConnected

        let statusTitle: String
        if !connected {
            statusTitle = "Disconnected"
        } else {
            statusTitle = soundcore ? SoundcoreManager.shared.status : (microphoneStatus.running ? "Connected" : "Microphone off")
        }
        let deviceName: String
        if soundcore {
            deviceName = "Soundcore Work"
        } else {
            switch remoteGeneration {
            case .glassTouchSurface: deviceName = remoteName ?? "Siri Remote Black Glass"
            case .aluminumClickpad: deviceName = remoteName ?? "Siri Remote Aluminum"
            case .unknown: deviceName = remoteName ?? "Siri Remote"
            }
        }
        let info = soundcore ? SoundcoreManager.shared.info : nil
        return Self.deviceStatusItem(deviceName: deviceName, statusTitle: statusTitle, connected: connected,
                                     percent: soundcore ? info?.battery : remoteBatteryPercent,
                                     soundcore: soundcore, casePercent: info?.caseBattery)
    }

    private static func soundcoreGauges(mic: Int?, casePercent: Int?) -> NSStackView {
        func column(_ name: String, _ value: Int?, _ description: String) -> NSStackView {
            let ring = RemoteBatteryRingView(percent: value)
            ring.setAccessibilityLabel(description)
            let caption = NSTextField(labelWithString: name)
            caption.font = .systemFont(ofSize: 10, weight: .medium)
            caption.textColor = .secondaryLabelColor
            let stack = NSStackView(views: [ring, caption])
            stack.orientation = .vertical
            stack.alignment = .centerX
            stack.spacing = 0
            return stack
        }
        let gauges = NSStackView(views: [
            column("Mic", mic, "Microphone battery"),
            column("Case", casePercent, "Charging case battery")
        ])
        gauges.orientation = .horizontal
        gauges.alignment = .centerY
        gauges.spacing = 8
        return gauges
    }

    static func deviceStatusItem(deviceName: String, statusTitle: String, connected: Bool,
                                 percent: Int?, soundcore: Bool, casePercent: Int?) -> NSMenuItem {
        let item = NSMenuItem()
        let padding = statusRowPadding
        let title = NSTextField(labelWithString: deviceName)
        title.translatesAutoresizingMaskIntoConstraints = false
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        title.textColor = .labelColor

        var supportingLabel: NSTextField?
        var battery: NSView?
        let rowHeight: CGFloat
        if connected {
            let subtitle = NSTextField(labelWithString: statusTitle)
            subtitle.translatesAutoresizingMaskIntoConstraints = false
            subtitle.font = .systemFont(ofSize: 11.5)
            subtitle.textColor = .secondaryLabelColor

            let gauge: NSView = soundcore
                ? soundcoreGauges(mic: percent, casePercent: casePercent)
                : RemoteBatteryRingView(percent: percent)
            subtitle.lineBreakMode = .byTruncatingTail
            subtitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            gauge.translatesAutoresizingMaskIntoConstraints = false
            supportingLabel = subtitle
            battery = gauge
            // The gauge is centered, so it needs the same breathing room as the text stack.
            rowHeight = max(
                padding * 2 + ceil(title.fittingSize.height) + 2 + ceil(subtitle.fittingSize.height),
                padding * 2 + ceil(gauge.fittingSize.height)
            )
        } else {
            rowHeight = padding * 2 + ceil(title.fittingSize.height)
        }

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: rowHeight))
        container.autoresizingMask = [.width]
        container.addSubview(title)

        if let supportingLabel, let battery {
            container.addSubview(supportingLabel)
            container.addSubview(battery)

            NSLayoutConstraint.activate([
                title.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
                title.topAnchor.constraint(equalTo: container.topAnchor, constant: (rowHeight - ceil(title.fittingSize.height) - 2 - ceil(supportingLabel.fittingSize.height)) / 2),
                title.trailingAnchor.constraint(lessThanOrEqualTo: battery.leadingAnchor, constant: -12),
                supportingLabel.leadingAnchor.constraint(equalTo: title.leadingAnchor),
                supportingLabel.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 2),
                supportingLabel.trailingAnchor.constraint(lessThanOrEqualTo: battery.leadingAnchor, constant: -12),
                battery.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
                battery.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                battery.widthAnchor.constraint(equalToConstant: battery.fittingSize.width),
                battery.heightAnchor.constraint(equalToConstant: battery.fittingSize.height),
            ])
        } else {
            NSLayoutConstraint.activate([
                title.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
                title.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                title.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -14),
            ])
        }

        item.view = container
        return item
    }

    private func rebuildMenu() {
        menu.removeAllItems()
        settingsWindowController?.update(settingsSnapshot)
        publishDiagnostics()
        onboardingWindowController?.update(snapshot: snapshot(profile: ButtonProfile.generalID), access: onboardingAccess)

        let microphoneStatus = microphoneBridgeManager.menuStatus()
        if remoteConnected { menu.addItem(makeDeviceStatusItem(microphoneStatus: microphoneStatus)) }
        if SoundcoreManager.shared.ready || SoundcoreManager.shared.connecting {
            menu.addItem(makeDeviceStatusItem(microphoneStatus: microphoneStatus, soundcore: true))
        }
        if remoteConnected || SoundcoreManager.shared.ready || SoundcoreManager.shared.connecting {
            menu.addItem(.separator())
        }

        let route = microphoneStatus.outputDeviceName
        let input = NSMenuItem(title: route ?? "Virtual microphone missing", action: nil, keyEquivalent: "")
        menu.addItem(input)
        if microphoneStatus.running || (route != nil && !SoundcoreManager.shared.microphoneActive) {
            addActionItem(microphoneStatus.running ? "Stop Siri Remote Microphone" : "Enable Siri Remote Microphone…",
                          action: #selector(toggleBridge), to: menu)
        }
        let sound = SoundcoreManager.shared
        if sound.bridging || (sound.ready && !sound.microphoneActive && !microphoneStatus.running && route != nil) {
            addActionItem(SoundcoreManager.shared.bridging ? "Stop Soundcore Microphone" : "Start Soundcore Microphone",
                          action: #selector(toggleSoundcore), to: menu)
        }
        menu.addItem(.separator())

        // Settings must remain reachable before pairing and while the remote sleeps.
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)
        let agentItem = NSMenuItem(title: "Computer Use", action: #selector(toggleAgentPanel), keyEquivalent: "")
        agentItem.target = self
        menu.addItem(agentItem)

        menu.addItem(.separator())

        // Permissions appear only while something still needs granting, pinned to the top.
        // A missing permission is the real reason the remote won't connect, so it takes
        // precedence over the disconnected notice below.
        let bluetoothNeeded = bluetoothAccessState != .allowed
        // .unavailable means the HID manager failed to open for a non-permission reason;
        // there is nothing to grant, so it gets its own retry banner instead of being
        // counted here.
        let inputPermissionNeeded = !inputAccessIsReady && remoteInputState != .unavailable
        let missingPermissionCount = (inputPermissionNeeded ? 1 : 0)
            + (remoteControlState == .ready ? 0 : 1)
            + (bluetoothNeeded ? 1 : 0)
        if missingPermissionCount > 0 {
            let permissionsItem = NSMenuItem(
                title: "Permissions Required (\(missingPermissionCount))...",
                action: nil,
                keyEquivalent: ""
            )
            permissionsItem.submenu = buildPermissionsMenu(
                includeBluetooth: bluetoothNeeded,
                onlyRequired: true
            )
            menu.addItem(permissionsItem)
            menu.addItem(NSMenuItem.separator())
        }

        // The HID-failure banner also stays above the disconnected guard: detection is
        // independent of the remote's connection, and retrying it must remain reachable
        // while the remote is offline.
        if remoteInputState == .unavailable {
            menu.addItem(makeBanner(
                symbolName: "exclamationmark.triangle.fill",
                text: "Button input unavailable",
                buttonTitle: "Retry",
                buttonAction: #selector(retryInputDetection)
            ))
            menu.addItem(NSMenuItem.separator())
        }

        // Keep the disconnected menu short. The settings window remains available above.
        guard remoteConnected else {
            let quitItem = NSMenuItem(title: "Quit", action: #selector(quitApp), keyEquivalent: "q")
            quitItem.target = self
            menu.addItem(quitItem)
            return
        }

        let quitItem = NSMenuItem(title: "Quit", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    private var inputAccessIsReady: Bool {
        remoteInputState == .ready || remoteInputState == .waitingForRemote
    }

    private func buildPermissionsMenu(includeBluetooth: Bool, onlyRequired: Bool) -> NSMenu {
        let submenu = NSMenu()

        if includeBluetooth {
            switch bluetoothAccessState {
            case .allowed:
                if !onlyRequired {
                    addInfoItem("Bluetooth Audio: Ready", to: submenu)
                }
            case .notDetermined:
                addActionItem("Allow Bluetooth Audio...", action: #selector(requestBluetoothAccess), to: submenu)
            case .denied:
                addActionItem("Bluetooth Audio: Open Settings...", action: #selector(requestBluetoothAccess), to: submenu)
            case .restricted:
                addInfoItem("Bluetooth Audio: Restricted", to: submenu)
            }
        }

        if inputAccessIsReady {
            if !onlyRequired {
                addInfoItem("Button Input: Ready", to: submenu)
            }
        } else {
            switch remoteInputState {
            case .starting:
                addInfoItem("Button Input: Checking...", to: submenu)
            case .unavailable:
                // Not a grantable permission; the top-level retry banner owns this state.
                if !onlyRequired {
                    addInfoItem("Button Input: Unavailable", to: submenu)
                }
            case .permissionRequired:
                addActionItem("Allow Button Input...", action: #selector(requestInputAccess), to: submenu)
            case .waitingForRemote, .ready:
                break
            }
        }

        if remoteControlState == .ready {
            if !onlyRequired {
                addInfoItem("Keyboard Control: Ready", to: submenu)
            }
        } else if remoteControlState == .starting {
            addInfoItem("Keyboard Control: Checking...", to: submenu)
        } else {
            addActionItem("Allow Keyboard Control...", action: #selector(requestControlAccess), to: submenu)
        }

        return submenu
    }

    /// Settings' Device and About panes. The at-a-glance status (Bluetooth /
    /// Battery / Bridge) lives in the top-level menu; detail fields fill in once the async
    /// diagnostics snapshot arrives, and Copy Diagnostics exports the full report.
    private func publishDiagnostics() {
        guard let settingsWindowController else { return }
        let state = microphoneBridgeManager.diagnostics(remote: remoteName)
        settingsWindowController.update(diagnostics: state)
    }

    @objc private func toggleBridge() { microphoneBridgeManager.toggle() }
    @objc private func toggleSoundcore() { SoundcoreManager.shared.setSystemInput(!SoundcoreManager.shared.bridging) }
    private func setUpPrivilegedHelper() { microphoneBridgeManager.setUpHelper(); rebuildMenu() }
    private func copyDiagnostics() {
        let state = microphoneBridgeManager.diagnostics(remote: remoteName)
        let text = ["VibeBridge", "Helper: " + state.helper, "Bridge: " + microphoneBridgeManager.status,
                    "Virtual input: " + (state.report?.outputDevice ?? "Missing"),
                    "Soundcore Work: " + SoundcoreManager.shared.status].joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    private func openAppLog() { NSWorkspace.shared.open(URL(fileURLWithPath: VibeBridgeLogPath)) }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === self.menu else { return }
        rebuildMenu()
    }

    private func addInfoItem(_ title: String, to menu: NSMenu) {
        let item = NSMenuItem(title: title, action: #selector(noop), keyEquivalent: "")
        item.target = self
        menu.addItem(item)
    }

    @objc private func noop() {}

    func setAgentPanelHandler(_ handler: @escaping () -> Void) {
        agentPanelHandler = handler
    }

    @objc func toggleAgentPanel() {
        rmDebug("🤖 Agent panel requested from the menu")
        agentPanelHandler?()
    }

    private func addActionItem(_ title: String, action: Selector, to menu: NSMenu) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
    }


    func refresh() {
        refreshRemoteBattery()
        rebuildMenu()
    }

    func setBluetoothAccessRequestHandler(_ handler: @escaping () -> Void) {
        requestBluetoothAccessHandler = handler
    }

    func setInputAccessRequestHandler(_ handler: @escaping () -> Void) {
        requestInputAccessHandler = handler
    }

    func setControlAccessRequestHandler(_ handler: @escaping () -> Void) {
        requestControlAccessHandler = handler
    }

    func setStatusRefreshHandler(_ handler: @escaping () -> Void) {
        statusRefreshHandler = handler
    }

    func setRemoteIdleTimeoutHandler(
        _ handler: @escaping (RemoteIdleTimeout) -> Void
    ) {
        remoteIdleTimeoutHandler = handler
        handler(remoteIdleTimeout)
    }

    func updateBluetoothConnectionStatus(connected: Bool) {
        let wasConnected = remoteConnected
        remoteConnected = connected
        if !connected {
            remoteBatteryReader.cancel()
            remoteBatteryPercent = nil
            lastBatteryRefreshAt = nil
            batteryRefreshInFlight = false
        }
        rebuildMenu()
        if connected {
            refreshRemoteBattery(force: !wasConnected || remoteBatteryPercent == nil)
        }
    }

    func updateRemoteInputState(_ state: RemoteInputState) {
        guard remoteInputState != state else { return }
        remoteInputState = state
        rebuildMenu()
    }

    func updateRemoteControlState(_ state: RemoteControlState) {
        guard remoteControlState != state else { return }
        remoteControlState = state
        rebuildMenu()
    }

    func updateBluetoothAccessState(_ state: BluetoothAccessState) {
        guard bluetoothAccessState != state else { return }
        bluetoothAccessState = state
        if !state.allowsBatteryLookup {
            remoteBatteryReader.cancel()
            remoteBatteryPercent = nil
            lastBatteryRefreshAt = nil
            batteryRefreshInFlight = false
        }
        rebuildMenu()
        if state.allowsBatteryLookup, remoteConnected {
            refreshRemoteBattery(force: true)
        }
    }

    private func refreshRemoteBattery(force: Bool = false) {
        guard remoteConnected,
              bluetoothAccessState.allowsBatteryLookup,
              !batteryRefreshInFlight else { return }
        if !force,
           let lastBatteryRefreshAt,
           Date().timeIntervalSince(lastBatteryRefreshAt) < batteryRefreshInterval {
            return
        }

        batteryRefreshInFlight = true
        remoteBatteryReader.readBatteryPercent { [weak self] percent in
            guard let self = self else { return }
            self.batteryRefreshInFlight = false
            guard self.remoteConnected else {
                self.rebuildMenu()
                return
            }
            self.lastBatteryRefreshAt = Date()
            if let percent {
                self.remoteBatteryPercent = percent
            }
            self.rebuildMenu()
        }
    }

    /// `generation` is the remote that produced the press, not necessarily the one the menu
    /// shows: a 1st-gen and a 2nd/3rd-gen remote can be paired at the same time and each must
    /// keep its own profile. `pressed` latches the frontmost app's profile at the press so the
    /// release (and anything between) maps under the same one; nil just reads the current app.
    func getMapping(for button: String, generation: RemoteGeneration? = nil, pressed: Bool? = nil) -> ButtonAction {
        let generation = generation ?? remoteGeneration
        let profiles = self.profiles
        let id = profileLatch.profile(button: button, generation: generation, pressed: pressed) {
            profiles.profileID(forFrontmost: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        }
        if pressed == true, id != ButtonProfile.generalID {
            rmDebug("🗂 Profile \(profiles.profile(id: id)?.name ?? id) for \(button)")
        }
        return profiles.action(button: button, generation: generation, profile: id)
    }

    /// Applies to the profile and remote family Settings is showing.
    private func setButtonAction(_ action: ButtonAction, for button: String) {
        profiles.set(action, for: button, generation: editingGeneration, profile: editingProfileID)
        saveProfiles()
    }

    /// An app profile's "Same as General" choice for one pill.
    private func followGeneral(_ button: String) {
        if button == "siri" {
            profiles.setSiri(nil, profile: editingProfileID, generation: editingGeneration)
        } else {
            profiles.set(nil, for: button, generation: editingGeneration, profile: editingProfileID)
        }
        saveProfiles()
    }

    private func selectProfile(_ id: String) {
        guard profiles.profile(id: id) != nil, id != editingProfileID else { return }
        editingProfileID = id
        rebuildMenu()
    }

    private func addProfile(bundleID: String, name: String) {
        profiles.add(bundleID: bundleID, name: name)
        editingProfileID = bundleID
        rmDebug("🗂 Profile added: \(bundleID)")
        saveProfiles()
    }

    private func removeProfile(_ id: String) {
        guard id != ButtonProfile.generalID else { return }
        profiles.remove(id)
        if editingProfileID == id { editingProfileID = ButtonProfile.generalID }
        rmDebug("🗂 Profile removed: \(id)")
        saveProfiles()
    }

    /// Restore Defaults covers the button choices of the profile Settings shows. Auto Disconnect
    /// moved to the Device pane (2026-11-11) and is not part of it.
    private func restoreEditingProfile() {
        profiles.restore(editingProfileID, generation: editingGeneration)
        saveProfiles()
    }

    private func saveProfiles() {
        ButtonProfileStore.save(profiles)
        rebuildMenu()
    }

    func updateConnectedFamilies(_ families: [RemoteGeneration: String]) {
        guard connectedFamilies != families else { return }
        connectedFamilies = families
        rebuildMenu()
    }

    func updateRemoteGeneration(_ generation: RemoteGeneration) {
        guard remoteGeneration != generation else { return }
        remoteGeneration = generation
        rebuildMenu()
    }

    func updateRemoteName(_ name: String?) {
        guard remoteName != name else { return }
        remoteName = name
        rebuildMenu()
    }

    /// `nil` in an app profile follows General's Siri.
    private func setSiriButtonAction(_ action: ButtonAction?, profile id: String) {
        profiles.setSiri(action, profile: id)
        saveProfiles()
    }

    private func setRemoteIdleTimeout(_ timeout: RemoteIdleTimeout) {
        remoteIdleTimeout = timeout
        UserDefaults.standard.set(timeout.rawValue, forKey: RemoteIdleTimeout.defaultsKey)
        remoteIdleTimeoutHandler?(timeout)
        rebuildMenu()
    }

    @objc private func requestInputAccess() {
        requestInputAccessHandler?()
    }

    /// Retry after a HID open failure (.unavailable). Routes through the status refresh:
    /// the delegate re-checks Input Monitoring and re-arms detection (the failed start
    /// already cleared its started flag), so this never raises a permission prompt.
    @objc private func retryInputDetection() {
        remoteInputState = .starting
        statusRefreshHandler?()
        rebuildMenu()
    }

    @objc private func requestBluetoothAccess() {
        requestBluetoothAccessHandler?()
    }

    @objc private func requestControlAccess() {
        requestControlAccessHandler?()
    }

    @objc private func quitApp() {
        NSStatusBar.system.removeStatusItem(statusItem)
        NSApp.terminate(nil)
    }
}
