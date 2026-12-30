import AppKit
import SwiftUI
import RemoteAudioProtocol
import ServiceManagement

/// Settings metrics and colors, matching Spotter's Settings window so both apps read as one
/// family: a sidebar of icon-tile rows and native grouped-Form panes.
enum SettingsMetrics {
    static let sidebarWidth: CGFloat = 230
    static let rowIcon: CGFloat = 20
    static let xs: CGFloat = 4
    static let sm: CGFloat = 6
    static let md: CGFloat = 8
    static let lg: CGFloat = 10
    static let xl: CGFloat = 12
    static let xxl: CGFloat = 20
    static let rowRadius: CGFloat = 10
    static let tileRadius: CGFloat = 6

    static let selection = adaptive(dark: .white.opacity(0.10), light: .black.opacity(0.08))
    static let rowHover = adaptive(dark: .white.opacity(0.05), light: .black.opacity(0.04))
    static let controlSurface = adaptive(dark: .white.opacity(0.10), light: .black.opacity(0.08))

    private static func adaptive(dark: Color, light: Color) -> Color {
        let dark = NSColor(dark), light = NSColor(light)
        return Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }
}

struct SettingsVisualEffect: NSViewRepresentable {
    let material: NSVisualEffectView.Material

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) { view.material = material }
}

// MARK: - Root

struct SettingsRootView: View {
    @ObservedObject var model: RemoteSettingsModel
    let setSiriAction: (ButtonAction) -> Void
    let restoreDefaults: () -> Void
    let setIdleTimeout: @MainActor @Sendable (RemoteIdleTimeout) -> Void
    let actions: SettingsActions

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Group {
                switch model.tab {
                case .remote, .remoteGlass, .device:
                    RemotePane(model: model, setSiriAction: setSiriAction,
                               restoreDefaults: restoreDefaults, actions: actions,
                               setIdleTimeout: { timeout in setIdleTimeout(timeout) })
                case .soundcore: SoundcorePane()
                case .dji: DJIPane(mic: .shared)
                case .about: AboutPane(actions: actions)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Align the profile picker with the title in the transparent title bar.
            .ignoresSafeArea(edges: .top)
            .overlay(alignment: .topTrailing) {
                if model.tab.remoteGeneration != nil {
                    ProfilePicker(snapshot: model.snapshot, actions: actions)
                        .padding(.top, SettingsMetrics.xxl - 2)
                        .padding(.trailing, SettingsMetrics.xxl)
                        .ignoresSafeArea(edges: .top)
                }
            }
            .background(SettingsVisualEffect(material: .contentBackground).ignoresSafeArea())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: SettingsMetrics.xs / 2) {
                    header("Device")
                    rows(SettingsTab.deviceTabs)
                }
            }
            .scrollIndicators(.never)
            VStack(alignment: .leading, spacing: SettingsMetrics.xs / 2) {
                rows(SettingsTab.appTabs)
            }
            .padding(.bottom, SettingsMetrics.md)
        }
        .padding(.top, SettingsMetrics.md)
        .padding(.horizontal, SettingsMetrics.md)
        .frame(width: SettingsMetrics.sidebarWidth)
        .frame(maxHeight: .infinity)
        .background(
            ZStack(alignment: .trailing) {
                SettingsVisualEffect(material: .sidebar)
                Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1)
            }
            .ignoresSafeArea()
        )
    }

    private func header(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.tertiary)
            .padding(.horizontal, SettingsMetrics.md)
            .padding(.vertical, SettingsMetrics.xs)
    }

    private func rows(_ tabs: [SettingsTab]) -> some View {
        ForEach(tabs) { tab in
            SettingsSidebarRow(tab: tab, isSelected: model.tab == tab) {
                if let generation = tab.remoteGeneration { actions.selectGeneration(generation) }
                model.tab = tab
            }
        }
    }
}

private struct SettingsSidebarRow: View {
    let tab: SettingsTab
    let isSelected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: SettingsMetrics.lg) {
                RoundedRectangle(cornerRadius: SettingsMetrics.tileRadius, style: .continuous)
                    .fill(SettingsMetrics.controlSurface)
                    .overlay {
                        Image(systemName: tab.systemImage)
                            .font(.system(size: 12))
                            .symbolRenderingMode(.monochrome)
                            .foregroundStyle(.secondary)
                    }
                    .frame(width: SettingsMetrics.rowIcon, height: SettingsMetrics.rowIcon)
                Text(tab.title).font(.body).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, SettingsMetrics.md)
            .padding(.vertical, SettingsMetrics.sm)
            .background(
                RoundedRectangle(cornerRadius: SettingsMetrics.rowRadius, style: .continuous)
                    .fill(isSelected ? SettingsMetrics.selection : hovering ? SettingsMetrics.rowHover : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
        .accessibilityIdentifier("settings.sidebar.\(tab.rawValue)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Setup guide

private struct SetupIssuePill: View {
    let diagnostics: SettingsDiagnostics
    let actions: SettingsActions
    @State private var showsGuide = false

    var body: some View {
        if let title = diagnostics.setupPillTitle {
            Button { showsGuide.toggle() } label: {
                HStack(spacing: SettingsMetrics.sm) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    Text(title)
                }
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .accessibilityIdentifier("settings.setupPill")
            .popover(isPresented: $showsGuide, arrowEdge: .bottom) {
                SetupGuideView(issues: diagnostics.setupIssues, actions: actions)
            }
        }
    }
}

/// Show helper approval and virtual audio setup independently.
private struct SetupGuideView: View {
    let issues: [SettingsDiagnostics.SetupIssue]
    let actions: SettingsActions

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsMetrics.xl) {
            ForEach(Array(issues.enumerated()), id: \.element.id) { index, issue in
                if index > 0 { Divider() }
                VStack(alignment: .leading, spacing: SettingsMetrics.md) {
                    Label(SetupGuide.title(issue), systemImage: SetupGuide.symbol(issue))
                        .font(.headline)
                    Text(SetupGuide.explanation(issue))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    VStack(alignment: .leading, spacing: SettingsMetrics.xs) {
                        ForEach(Array(SetupGuide.steps(issue).enumerated()), id: \.offset) { number, step in
                            HStack(alignment: .firstTextBaseline, spacing: SettingsMetrics.sm) {
                                Text("\(number + 1).").monospacedDigit().foregroundStyle(.secondary)
                                Text(step).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    if let action = SetupGuide.guideActionTitle(issue) {
                        Button(action) { SetupGuide.perform(issue, actions: actions) }
                            .buttonStyle(.borderedProminent)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
            }
        }
        .padding(SettingsMetrics.xxl - 4)
        .frame(width: 320)
    }
}

/// Copy and actions for each setup issue, shared by the Status rows and the guide.
enum SetupGuide {
    typealias Issue = SettingsDiagnostics.SetupIssue

    static func statusText(_ issue: Issue) -> String {
        switch issue {
        case .helperNotSetUp: return "Not set up"
        case .helperAwaitingApproval: return "Waiting for approval"
        case .audioDriverMissing: return "Not installed"
        }
    }

    /// The short button on the Status row.
    static func actionTitle(_ issue: Issue) -> String? {
        switch issue {
        case .helperNotSetUp: return "Set Up…"
        case .helperAwaitingApproval: return "Open Settings…"
        case .audioDriverMissing: return "Install…"
        }
    }

    static func guideActionTitle(_ issue: Issue) -> String? {
        switch issue {
        case .helperNotSetUp: return "Set Up Helper"
        case .helperAwaitingApproval: return "Open Login Items"
        case .audioDriverMissing: return "Install Driver…"
        }
    }

    static func title(_ issue: Issue) -> String {
        switch issue {
        case .helperNotSetUp: return "Set Up the Helper"
        case .helperAwaitingApproval: return "Approve the Helper"
        case .audioDriverMissing: return "Install the Audio Driver"
        }
    }

    static func symbol(_ issue: Issue) -> String {
        issue.isHelper ? "lock.shield" : "speaker.badge.exclamationmark"
    }

    static func explanation(_ issue: Issue) -> String {
        switch issue {
        case .helperNotSetUp:
            return "When a Siri Remote connects, the helper uses Apple PacketLogger to read system-wide Bluetooth traffic in memory. Hold Siri to send audio."
        case .helperAwaitingApproval:
            return "The helper is registered, but macOS is still waiting for you to allow it."
        case .audioDriverMissing:
            return "VibeBridge needs a virtual microphone to route audio to other apps. The installer is included in the app."
        }
    }

    static func steps(_ issue: Issue) -> [String] {
        switch issue {
        case .helperNotSetUp:
            return ["Make sure VibeBridge is running from the Applications folder.",
                    "Click Set Up Helper.",
                    "In Login Items & Extensions, turn on VibeBridge under Allow in the Background.",
                    "Return to Diagnostics to check the helper."]
        case .helperAwaitingApproval:
            return ["Click Open Login Items.",
                    "Under Allow in the Background, turn on VibeBridge.",
                    "Enter your password if macOS asks, then return to Diagnostics."]
        case .audioDriverMissing:
            return ["Click Install Driver and finish the macOS installer.",
                    "If VibeBridge doesn’t appear after installation, restart your Mac.",
                    "Select VibeBridge in your voice app."]
        }
    }

    @MainActor
    static func perform(_ issue: Issue, actions: SettingsActions) {
        switch issue {
        case .helperNotSetUp, .helperAwaitingApproval: actions.setUpHelper()
        case .audioDriverMissing: actions.installDriver()
        }
    }
}

// MARK: - Pane scaffold

/// A pane: its title, then the grouped `Form` holding its sections. macOS owns row metrics,
/// separators, group backgrounds and the label/control accessibility pairing.
struct SettingsPane<Content: View>: View {
    let title: String
    /// Extra scroll room below the last section, for a pane with a control pinned over its corner.
    var bottomInset: CGFloat = 0
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.title2.weight(.bold))
                // Lines the title up with the leading edge of the Form's section boxes.
                .padding(.horizontal, SettingsMetrics.xxl)
                .padding(.top, SettingsMetrics.xxl)
            Form { leadingHeaderStripped }
                .formStyle(.grouped)
                .contentMargins(.bottom, bottomInset, for: .scrollContent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // The transparent title-bar band is taller than the pane rhythm; nothing sits in it here.
        .ignoresSafeArea(edges: .top)
    }

    /// The first group carries no header: the pane title already names it. Panes still write
    /// `Section("Header") { … }`; only the first one's header is left unbuilt.
    private var leadingHeaderStripped: some View {
        Group(sections: content) { sections in
            ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                if index == 0 {
                    Section { section.content } footer: { section.footer }
                } else {
                    Section { section.content } header: { section.header } footer: { section.footer }
                }
            }
        }
    }
}

/// One settings line: the title paired with its control, and a caption only where the copy
/// reports something (a state, a count, an error) rather than describing the row.
struct SettingsRow<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    var statusDot: Color? = nil
    @ViewBuilder var trailing: Trailing

    var body: some View {
        if let subtitle {
            VStack(alignment: .leading, spacing: SettingsMetrics.xs / 2) {
                labeled
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            labeled
        }
    }

    private var labeled: some View {
        LabeledContent {
            trailing
        } label: {
            HStack(spacing: SettingsMetrics.md) {
                Text(title)
                if let statusDot {
                    Circle().fill(statusDot).frame(width: 6, height: 6)
                }
            }
        }
    }
}

extension SettingsRow where Trailing == Text {
    /// A read-only row whose value is plain secondary text.
    init(title: String, value: String, subtitle: String? = nil) {
        self.init(title: title, subtitle: subtitle) { Text(value).foregroundStyle(.secondary) }
    }
}

/// Trailing buttons in a section footer, e.g. Restore Defaults.
struct SettingsListActions<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: SettingsMetrics.lg) {
            Spacer(minLength: 0)
            content
        }
        .font(.body)
        .foregroundStyle(.primary)
        .buttonStyle(.bordered)
    }
}

// MARK: - Remote

struct DeviceConnectionSection<Actions: View>: View {
    let connected: Bool
    var status: String = "Disconnected"
    var battery: Int? = nil
    var caseBattery: Int? = nil
    var name: String? = nil
    @ViewBuilder var actions: Actions

    var body: some View {
        Section {
            if let name { LabeledContent("Device", value: name) }
            SettingsRow(title: "Connection", statusDot: connected ? .green : .gray) {
                Text(connected ? "Connected" : status)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
                    .accessibilityIdentifier("settings.connection")
            }
            if connected {
                LabeledContent("Battery", value: battery.map { "\($0)%" } ?? "Unknown")
                if let caseBattery { LabeledContent("Case Battery", value: "\(caseBattery)%") }
            }
            actions
        }
    }
}

private struct RemotePane: View {
    @ObservedObject var model: RemoteSettingsModel
    let setSiriAction: (ButtonAction) -> Void
    let restoreDefaults: () -> Void
    let actions: SettingsActions
    let setIdleTimeout: @MainActor @Sendable (RemoteIdleTimeout) -> Void
    @State private var mode: ControlsMode = .normal
    /// The Advanced Menu choices (global, per remote family), refreshed after every edit.
    @State private var advanced = AdvancedMenuMapping.load()

    private var generation: RemoteGeneration { model.snapshot.generation }
    private var advancedAtDefaults: Bool { (advanced[generation] ?? [:]).isEmpty }

    var body: some View {
        SettingsPane(title: generation == .glassTouchSurface ? "Glass" : "Aluminum") {
            if model.snapshot.remotes.isEmpty {
                DeviceConnectionSection(connected: false) {
                    Button("Pair…") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            } else {
                ForEach(model.snapshot.remotes) { remote in
                    DeviceConnectionSection(
                        connected: true, battery: model.snapshot.batteries[remote.id],
                        name: model.snapshot.remotes.count > 1 ? remote.displayName : nil
                    ) {
                        Button("Disconnect") { actions.disconnectRemote(remote) }
                    }
                }
            }
            Section {
                RemoteHero(snapshot: model.snapshot, mode: mode, advanced: advanced[generation] ?? [:],
                           setSiriAction: setSiriAction, setButtonAction: actions.setButtonAction,
                           followGeneral: actions.followGeneral, setAdvanced: setAdvanced)
                    // Normal = what the buttons do; Advanced = what they do while the Advanced Menu
                    // is open (user's request, 2026-11-11). The opener always shows Advanced Menu.
                    .overlay(alignment: .top) {
                        Picker("", selection: $mode) {
                            ForEach(ControlsMode.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                        .accessibilityIdentifier("settings.controlsMode")
                    }
                    // Inside the remote's card, in its empty bottom-right corner; the explanation
                    // under the card was removed (user's request, 2026-11-11).
                    .overlay(alignment: .bottomTrailing) {
                        Button("Restore Defaults") {
                            switch mode {
                            case .normal: restoreDefaults()
                            case .advanced:
                                advanced[generation] = nil
                                AdvancedMenuMapping.save(advanced)
                            }
                        }
                        .disabled(mode == .normal ? model.snapshot.isAtDefaults : advancedAtDefaults)
                        .accessibilityIdentifier("settings.restoreDefaults")
                    }
            }
            VoiceInputSection(device: generation == .glassTouchSurface ? .siriGlass : .siriAluminum)
                .id(generation)
            Section("Text Cursor") {
                CursorDemo(generation: generation)
                    .frame(height: 96)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, SettingsMetrics.md)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(generation == .glassTouchSurface
                        ? "Slide on the touch surface to move the cursor. Click to confirm or press Siri to cancel."
                        : "Slide on the clickpad to move the cursor. Click the center to confirm or press Siri to cancel.")
            }
            Section {
                SettingsRow(title: "Auto Disconnect") {
                    Picker("", selection: Binding(get: { model.snapshot.idleTimeout }, set: setIdleTimeout)) {
                        ForEach(RemoteIdleTimeout.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityIdentifier("settings.idleTimeout")
                }
            }
        }
        .onAppear { advanced = AdvancedMenuMapping.load() }
    }

    private func setAdvanced(_ button: String, _ action: AdvancedMenuAction?) {
        AdvancedMenuMapping.set(action, isNone: action == nil, button: button, generation: generation)
        advanced = AdvancedMenuMapping.load()
    }
}

/// The Controls card's two views of the same remote: what each button does normally, and what it
/// does while the Advanced Menu is open (Advanced Menu choices are global, not per profile).
enum ControlsMode: String, CaseIterable {
    case normal, advanced
    var title: String { self == .normal ? "Normal" : "Advanced" }
}

/// The CAD remote with a glass pill beside each control: left-column controls get a pill on
/// the left, right-column ones on the right, each with an arrow toward its button. Hovering
/// a pill lights its CAD button and the reverse; clicking an editable pill opens a menu of
/// that button's choices. Pills fade while the remote is dragged, since they point at the
/// resting pose.
private struct RemoteHero: View {
    let snapshot: RemoteSettingsSnapshot
    var mode: ControlsMode = .normal
    /// This remote family's Advanced Menu choices (`AdvancedMenuMapping`).
    var advanced: [String: String] = [:]
    let setSiriAction: (ButtonAction) -> Void
    let setButtonAction: (String, ButtonAction) -> Void
    let followGeneral: (String) -> Void
    var setAdvanced: (String, AdvancedMenuAction?) -> Void = { _, _ in }
    @State private var modelHover: String?
    @State private var pillHover: String?
    @State private var dragging = false
    private var layout: RemoteSettingsLayout { RemoteSettingsLayout(generation: snapshot.generation) }

    static let pillHeight: CGFloat = 26
    static let pillPitch: CGFloat = 30

    var body: some View {
        ZStack(alignment: .topLeading) {
            RemoteModelView(generation: snapshot.generation, highlighted: pillHover,
                            onHover: { modelHover = $0 }, onDragging: { dragging = $0 })
                .frame(width: RemoteModelScene.previewWidth, height: RemoteModelScene.previewHeight)
                .accessibilityLabel(snapshot.generation.displayName)
            column(layout.left, side: .left)
            column(layout.right, side: .right)
                .offset(x: RemoteModelScene.calloutColumnWidth + RemoteModelScene.previewBodyGutter)
        }
        .frame(width: RemoteModelScene.previewWidth, height: RemoteModelScene.previewHeight)
        .frame(maxWidth: .infinity)
        .padding(.vertical, SettingsMetrics.md)
    }

    private func column(_ items: [RemoteSettingsLayout.Callout], side: PillSide) -> some View {
        let targets = items.map { RemoteModelScene.guideY($0.centerY) }
        let centers = RemotePillLayout.centers(targets, pitch: Self.pillPitch, height: RemoteModelScene.previewHeight)
        return ZStack(alignment: .topLeading) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                pill(item.key, side: side, tipY: targets[index] - centers[index] + Self.pillHeight / 2)
                    .frame(width: RemoteModelScene.calloutColumnWidth,
                           alignment: side == .left ? .trailing : .leading)
                    .offset(y: centers[index] - Self.pillHeight / 2)
            }
        }
        .frame(width: RemoteModelScene.calloutColumnWidth, height: RemoteModelScene.previewHeight,
               alignment: .topLeading)
        .opacity(dragging ? 0 : 1)
        .animation(.easeOut(duration: 0.15), value: dragging)
        .allowsHitTesting(!dragging)
    }

    private var generation: RemoteGeneration { snapshot.generation }

    /// In Advanced mode a menu button shows its Advanced Menu action; the opener always reads
    /// Advanced Menu; controls the menu does not use (the clickpad) keep their normal fixed text.
    private func advancedMenuButton(_ key: String) -> Bool {
        AdvancedMenuMapping.buttons(for: generation).contains(key)
    }

    private func guideTitle(_ key: String) -> String {
        guard mode == .advanced, advancedMenuButton(key) else { return RemoteSettingsGuide.title(for: key, snapshot: snapshot) }
        return AdvancedMenuMapping.action(button: key, generation: generation, overrides: advanced)?.title ?? "None"
    }

    private func pill(_ key: String, side: PillSide, tipY: CGFloat) -> some View {
        let guide = guideTitle(key)
        // One line per pill; a second guide line (the glass surface's swipe) stays in the label.
        let title = String(guide.split(separator: "\n").first ?? Substring(guide))
        let editable = mode == .advanced ? advancedMenuButton(key)
            : RemoteSettingsGuide.pillOptions(for: key, snapshot: snapshot) != nil
        return ButtonPill(title: title, side: side, tipY: tipY, editable: editable,
                          highlighted: pillHover == key || modelHover == key,
                          onHover: { inside in
                              if inside { pillHover = key } else if pillHover == key { pillHover = nil }
                          },
                          onTap: { mode == .advanced ? presentAdvancedMenu(for: key) : presentMenu(for: key) })
            .accessibilityLabel("\(RemoteSettingsGuide.buttonName(for: key, generation: snapshot.generation)): \(guide.replacingOccurrences(of: "\n", with: ", "))")
            .accessibilityIdentifier("settings.pill.\(key)")
    }

    private func presentAdvancedMenu(for key: String) {
        guard advancedMenuButton(key) else { return }
        AdvancedActionMenu.present(current: AdvancedMenuMapping.action(button: key, generation: generation, overrides: advanced),
                                   defaultChoice: AdvancedMenuMapping.defaultAction(button: key, generation: generation)) { action in
            setAdvanced(key, action)
        }
    }

    private func presentMenu(for key: String) {
        guard let options = RemoteSettingsGuide.pillOptions(for: key, snapshot: snapshot) else { return }
        let defaultChoice = key == "siri"
            ? remoteButtonDescriptors.first { $0.key == "siri" }?.defaultAction
            : options.choices.first
        // An app profile offers "Same as General" first; General has nothing to follow.
        let general = snapshot.editingProfile.isGeneral ? nil
            : ButtonActionMenu.General(action: snapshot.generalAction(for: key), following: snapshot.followsGeneral(key))
        ButtonActionMenu.present(choices: options.choices, current: options.current, defaultChoice: defaultChoice,
                                 general: general) { action in
            guard let action else { followGeneral(key); return }
            if key == "siri" {
                setSiriAction(action)
            } else {
                setButtonAction(key, action)
            }
        }
    }
}

enum PillSide { case left, right }

/// A one-line glass capsule with an arrow on the side facing the remote. `tipY` is where the
/// arrow points, in the pill's own coordinates; it differs from the middle when the pill had
/// to move off its button's row to clear a neighbour.
private struct ButtonPill: View {
    let title: String
    let side: PillSide
    let tipY: CGFloat
    let editable: Bool
    let highlighted: Bool
    let onHover: (Bool) -> Void
    let onTap: () -> Void

    nonisolated static let arrowLength: CGFloat = 9

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(editable ? Color.primary : Color.secondary)
                if editable {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 11)
            .frame(height: RemoteHero.pillHeight)
            .padding(side == .left ? .trailing : .leading, Self.arrowLength)
            .fixedSize(horizontal: true, vertical: false)
            .contentShape(PillShape(side: side, tipY: tipY))
            .glassEffect(highlighted ? .regular.tint(Color.accentColor.opacity(0.35)).interactive(editable)
                                     : .regular.interactive(editable),
                         in: PillShape(side: side, tipY: tipY))
        }
        .buttonStyle(.plain)
        // Fixed-role pills stay enabled so hover still lights their button; tapping does nothing.
        .onHover(perform: onHover)
        .help(editable ? "Choose what this button does" : "This button's role is fixed")
    }
}

/// A capsule plus a triangular arrow on its inner side whose tip sits at `tipY`, clamped to
/// the pill's height; the arrow's base stays on the straight part of the capsule.
private struct PillShape: Shape {
    let side: PillSide
    let tipY: CGFloat

    func path(in rect: CGRect) -> Path {
        let length = ButtonPill.arrowLength
        let body = side == .left
            ? CGRect(x: rect.minX, y: rect.minY, width: rect.width - length, height: rect.height)
            : CGRect(x: rect.minX + length, y: rect.minY, width: rect.width - length, height: rect.height)
        let tip = min(max(tipY, rect.minY + 2), rect.maxY - 2)
        let base = min(max(tip, rect.midY - 4), rect.midY + 4)
        var arrow = Path()
        if side == .left {
            arrow.move(to: CGPoint(x: body.maxX - body.height / 2, y: base - 6))
            arrow.addLine(to: CGPoint(x: rect.maxX, y: tip))
            arrow.addLine(to: CGPoint(x: body.maxX - body.height / 2, y: base + 6))
        } else {
            arrow.move(to: CGPoint(x: body.minX + body.height / 2, y: base - 6))
            arrow.addLine(to: CGPoint(x: rect.minX, y: tip))
            arrow.addLine(to: CGPoint(x: body.minX + body.height / 2, y: base + 6))
        }
        arrow.closeSubpath()
        return Path(roundedRect: body, cornerRadius: body.height / 2, style: .continuous).union(arrow)
    }
}

/// A native drop-down of a button's choices, popped up at the pointer with the current one
/// checked and under the pointer, like an NSPopUpButton. Each item explains itself in a tooltip.
@MainActor
enum ButtonActionMenu {
    /// An app profile's "Same as General (X)" item: what General does, and whether the button
    /// follows it now (then it is the checked item rather than the explicit choice).
    struct General {
        let action: ButtonAction
        let following: Bool
    }

    nonisolated private static let followGeneralTag = "__general__"

    private final class Target: NSObject {
        let onSelect: (ButtonAction?) -> Void
        init(onSelect: @escaping (ButtonAction?) -> Void) { self.onSelect = onSelect }
        @objc func choose(_ item: NSMenuItem) {
            guard let raw = item.representedObject as? String else { return }
            if raw == ButtonActionMenu.followGeneralTag { onSelect(nil); return }
            guard let action = ButtonAction(rawValue: raw) else { return }
            onSelect(action)
        }
    }

    static func makeMenu(choices: [ButtonAction], current: ButtonAction, defaultChoice: ButtonAction?,
                         general: General? = nil, target: AnyObject?) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if let general {
            let item = NSMenuItem(title: "Same as General (\(general.action.settingsTitle))",
                                  action: #selector(Target.choose(_:)), keyEquivalent: "")
            item.target = target
            item.representedObject = followGeneralTag
            item.state = general.following ? .on : .off
            item.toolTip = "Do whatever this button does in the General profile"
            menu.addItem(item)
            menu.addItem(.separator())
        }
        for action in choices {
            let title = action == defaultChoice ? "\(action.settingsTitle) (Default)" : action.settingsTitle
            let item = NSMenuItem(title: title, action: #selector(Target.choose(_:)), keyEquivalent: "")
            item.target = target
            item.representedObject = action.rawValue
            item.state = action == current && general?.following != true ? .on : .off
            item.toolTip = action.actionDescription
            menu.addItem(item)
        }
        return menu
    }

    /// `onSelect(nil)` means "Same as General".
    static func present(choices: [ButtonAction], current: ButtonAction, defaultChoice: ButtonAction?,
                        general: General? = nil, onSelect: @escaping (ButtonAction?) -> Void) {
        let target = Target(onSelect: onSelect)
        let menu = makeMenu(choices: choices, current: current, defaultChoice: defaultChoice,
                            general: general, target: target)
        // popUp tracks synchronously, so `target` outlives the selection.
        menu.popUp(positioning: menu.items.first { $0.state == .on }, at: NSEvent.mouseLocation, in: nil)
        withExtendedLifetime(target) {}
    }
}

/// The Advanced-mode pill menu: None, then every Advanced Menu action; the current one checked
/// and the button's own default marked.
enum AdvancedActionMenu {
    private final class Target: NSObject {
        let onSelect: (AdvancedMenuAction?) -> Void
        init(onSelect: @escaping (AdvancedMenuAction?) -> Void) { self.onSelect = onSelect }
        @objc func choose(_ item: NSMenuItem) {
            onSelect((item.representedObject as? String).flatMap(AdvancedMenuAction.init(rawValue:)))
        }
    }

    static func present(current: AdvancedMenuAction?, defaultChoice: AdvancedMenuAction?,
                        onSelect: @escaping (AdvancedMenuAction?) -> Void) {
        let target = Target(onSelect: onSelect)
        let menu = NSMenu()
        menu.autoenablesItems = false
        for action in [nil] + AdvancedMenuAction.allCases.map(Optional.some) {
            let title = action?.title ?? "None"
            let item = NSMenuItem(title: action == defaultChoice ? "\(title) (Default)" : title,
                                  action: #selector(Target.choose(_:)), keyEquivalent: "")
            item.target = target
            item.representedObject = action?.rawValue ?? AdvancedMenuMapping.noneValue
            item.state = action == current ? .on : .off
            menu.addItem(item)
        }
        // popUp tracks synchronously, so `target` outlives the selection.
        menu.popUp(positioning: menu.items.first { $0.state == .on }, at: NSEvent.mouseLocation, in: nil)
        withExtendedLifetime(target) {}
    }
}

/// The Controls pane's profile switcher, a Liquid Glass capsule in the window's top-right corner:
/// the edited profile's app icon and name (General has no icon). Its native menu lists every
/// profile (the edited one checked), then Add App, a submenu of every installed app that has no
/// profile yet, and Remove for an app profile.
private struct ProfilePicker: View {
    let snapshot: RemoteSettingsSnapshot
    let actions: SettingsActions

    var body: some View {
        let profile = snapshot.editingProfile
        Button(action: present) {
            HStack(spacing: SettingsMetrics.sm) {
                if profile.bundleID != nil {
                    Image(nsImage: InstalledApp.icon(bundleID: profile.bundleID))
                        .resizable()
                        .frame(width: 16, height: 16)
                }
                Text(profile.name)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
        .fixedSize()
        .accessibilityLabel("Profile: \(profile.name)")
        .accessibilityIdentifier("settings.profile")
    }

    private func present() {
        let target = ProfileMenuTarget(actions: actions)
        let menu = NSMenu()
        menu.autoenablesItems = false
        var checked: NSMenuItem?
        for profile in snapshot.profiles.all {
            let item = NSMenuItem(title: profile.name, action: #selector(ProfileMenuTarget.select(_:)), keyEquivalent: "")
            item.target = target
            item.representedObject = profile.id
            item.attributedTitle = Self.menuTitle(profile.name, bundleID: profile.bundleID)
            if profile.id == snapshot.editingProfileID { item.state = .on; checked = item }
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let add = NSMenuItem(title: "Add App", action: nil, keyEquivalent: "")
        let apps = NSMenu()
        apps.autoenablesItems = false
        let taken = Set(snapshot.profiles.apps.compactMap(\.bundleID))
        for app in InstalledApp.scan() where !taken.contains(app.bundleID) {
            let item = NSMenuItem(title: app.name, action: #selector(ProfileMenuTarget.add(_:)), keyEquivalent: "")
            item.target = target
            item.representedObject = [app.bundleID, app.name]
            item.attributedTitle = Self.menuTitle(app.name, bundleID: app.bundleID)
            apps.addItem(item)
        }
        add.submenu = apps
        menu.addItem(add)
        let profile = snapshot.editingProfile
        if !profile.isGeneral {
            let remove = NSMenuItem(title: "Remove \u{201C}\(profile.name)\u{201D} Profile",
                                    action: #selector(ProfileMenuTarget.remove(_:)), keyEquivalent: "")
            remove.target = target
            remove.representedObject = profile.id
            menu.addItem(remove)
        }
        // popUp tracks synchronously, so `target` outlives the selection.
        menu.popUp(positioning: checked, at: NSEvent.mouseLocation, in: nil)
        withExtendedLifetime(target) {}
    }
}

extension ProfilePicker {
    /// The app's icon, then its name. On macOS 27 this pop-up menu does not draw
    /// `NSMenuItem.image` at all (verified 2026-11-11 with enabled and disabled items), so the
    /// icon rides in the title as a text attachment. General has no icon; an invisible spacer
    /// of the same width keeps every name on one left edge.
    @MainActor
    static func menuTitle(_ name: String, bundleID: String?) -> NSAttributedString {
        let font = NSFont.menuFont(ofSize: 0)
        let attachment = NSTextAttachment()
        attachment.image = bundleID == nil ? NSImage(size: NSSize(width: 16, height: 16))
            : InstalledApp.icon(bundleID: bundleID)
        // Centre the 16 pt icon on the text's cap height rather than sitting it on the baseline.
        attachment.bounds = CGRect(x: 0, y: (font.capHeight - 16) / 2, width: 16, height: 16)
        let title = NSMutableAttributedString(attachment: attachment)
        title.append(NSAttributedString(string: "  " + name, attributes: [.font: font]))
        return title
    }
}

private final class ProfileMenuTarget: NSObject {
    let actions: SettingsActions
    init(actions: SettingsActions) { self.actions = actions }
    @objc func select(_ item: NSMenuItem) {
        if let id = item.representedObject as? String { actions.selectProfile(id) }
    }
    @objc func add(_ item: NSMenuItem) {
        guard let pair = item.representedObject as? [String], pair.count == 2 else { return }
        actions.addProfile(pair[0], pair[1])
    }
    @objc func remove(_ item: NSMenuItem) {
        if let id = item.representedObject as? String { actions.removeProfile(id) }
    }
}

// MARK: - About

private struct AboutPane: View {
    let actions: SettingsActions

    private static let repository = URL(string: "https://github.com/mmmmmmarcus/VibeBridge")!

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "Development"
        let build = info?["CFBundleVersion"] as? String
        return build.map { "Version \(short) (\($0))" } ?? "Version \(short)"
    }

    var body: some View {
        SettingsPane(title: "About") {
            Section {
                VStack(spacing: SettingsMetrics.xl) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 88, height: 88)
                        .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
                    VStack(spacing: SettingsMetrics.sm) {
                        Text("VibeBridge").font(.title.weight(.bold))
                        Text(version)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("settings.version")
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, SettingsMetrics.md)
            }
            AboutPermissions(actions: actions)
            Section {
                LaunchAtLoginRow()
                SettingsRow(title: "Getting Started") {
                    Button("Open Guide…", action: actions.showOnboarding)
                }
                SettingsRow(title: "Diagnostics") {
                    Button("Open Diagnostics…", action: actions.showDiagnostics)
                        .accessibilityIdentifier("settings.about.diagnostics")
                }
            }
            Section("Links") {
                SettingsRow(title: "GitHub") {
                    Link("Source Code", destination: Self.repository)
                }
                SettingsRow(title: "Release Notes") {
                    Link("Releases", destination: Self.repository.appendingPathComponent("releases"))
                }
            }
        }
    }
}

/// Launching at login is an app preference shared by all device panes.
/// Registration changes only on an explicit toggle, never on device discovery.
private struct LaunchAtLoginRow: View {
    @State private var status = SMAppService.mainApp.status
    @State private var failed = false

    private func setEnabled(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            failed = false
        } catch { failed = true }
        status = SMAppService.mainApp.status
        if status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    var body: some View {
        SettingsRow(title: "Open at Login", subtitle: failed ? "Check VibeBridge in Login Items & Extensions." : nil) {
            if status == .requiresApproval {
                Button("Review…") { SMAppService.openSystemSettingsLoginItems() }
            }
            Toggle("Open at Login", isOn: Binding(
                get: { status == .enabled || status == .requiresApproval },
                set: { setEnabled($0) }
            )).labelsHidden().toggleStyle(.switch)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            status = SMAppService.mainApp.status
        }
    }
}

/// Reads permission state only; prompts happen exclusively on a button press.
private struct AboutPermissions: View {
    let actions: SettingsActions
    @State private var input = false
    @State private var accessibility = false
    @State private var bluetooth = BluetoothAccessState.notDetermined

    private func refresh() {
        input = CGPreflightListenEventAccess()
        accessibility = AXIsProcessTrusted()
        bluetooth = BluetoothAccessManager.currentState
    }

    private func settings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + pane) {
            NSWorkspace.shared.open(url)
        }
    }

    private func row(_ title: String, status: String, granted: Bool,
                     pane: String, request: @escaping () -> Void) -> some View {
        SettingsRow(title: title) {
            Text(status).foregroundStyle(granted ? Color.green : Color.orange)
            Button(granted ? "Settings…" : "Review…") {
                if granted { settings(pane) } else { request() }
            }
            .accessibilityIdentifier("settings.permissions." + pane)
        }
    }

    var body: some View {
        Section("Permissions") {
            row("Input Monitoring", status: input ? "Granted" : "Not Granted", granted: input, pane: "ListenEvent",
                request: actions.requestInputAccess)
            row("Accessibility", status: accessibility ? "Granted" : "Not Granted", granted: accessibility,
                pane: "Accessibility", request: actions.requestControlAccess)
            row("Bluetooth",
                status: bluetooth == .allowed ? "Granted" : bluetooth == .restricted ? "Restricted" : bluetooth == .notDetermined ? "Not Requested" : "Denied",
                granted: bluetooth == .allowed, pane: "Bluetooth", request: actions.requestBluetoothAccess)
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in refresh() }
    }
}

struct HardwareDiagnosticsView: View {
    @ObservedObject var model: RemoteSettingsModel
    let actions: SettingsActions
    var body: some View {
        Form {
            if !model.diagnostics.setupIssues.isEmpty {
                SetupIssuePill(diagnostics: model.diagnostics, actions: actions)
            }
            Section("Siri Remote") {
                let diagnostics = model.diagnostics
                SettingsRow(title: "Microphone Bridge", subtitle: diagnostics.attention) {
                    Text(diagnostics.bridgeRunning ? "Running" : "Idle")
                        .foregroundStyle(diagnostics.bridgeRunning ? Color.green : Color.secondary)
                }
                ForEach(diagnostics.setupIssues) { issue in
                    SettingsRow(title: issue.isHelper ? "Helper" : "Audio Driver",
                                statusDot: .red) {
                        HStack(spacing: SettingsMetrics.md) {
                            Text(SetupGuide.statusText(issue)).foregroundStyle(.secondary)
                            if let title = SetupGuide.actionTitle(issue) {
                                Button(title) { SetupGuide.perform(issue, actions: actions) }
                                    .controlSize(.small)
                            }
                        }
                    }
                }
            }
            Section {
                if let report = model.diagnostics.report {
                    SettingsRow(title: "Remote", value: report.remoteAddress ?? "Not detected")
                    SettingsRow(title: "Output Device", value: report.outputDevice ?? "Missing")
                    SettingsRow(title: "Voice Sessions", value: report.voiceSessions)
                } else {
                    SettingsRow(title: "Loading diagnostics…", value: "")
                }
                SettingsRow(title: "Helper", value: model.diagnostics.helper)
                SettingsRow(title: "App Log") {
                    Button("Open", action: actions.openAppLog)
                        .controlSize(.small)
                        .disabled(model.diagnostics.report?.appLogAvailable == false)
                }
            } header: {
                Text("Audio and Logs")
            } footer: {
                SettingsListActions {
                    Button("Refresh", action: actions.refreshDiagnostics)
                    Button("Copy Diagnostics", action: actions.copyDiagnostics)
                }
            }

            SoundcoreDiagnosticsSection()
            DJIDiagnosticsSection(mic: .shared)
            if let issues = model.diagnostics.report?.blockingIssues, !issues.isEmpty {
                Section("Blocking Issues") {
                    ForEach(issues, id: \.self) { Text($0).textSelection(.enabled) }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: actions.refreshDiagnostics)
    }
}

/// Keep the two controls in one section so the grouped form has one identity per device.
struct VoiceInputSection: View {
    let device: VoiceInputDevice
    @AppStorage private var decibels: Double
    @AppStorage private var enabled: Bool
    @AppStorage private var duration: Double

    init(device: VoiceInputDevice) {
        self.device = device
        _decibels = AppStorage(wrappedValue: 0, VoiceInputGain.key(device))
        _enabled = AppStorage(wrappedValue: true, device.enabledKey)
        _duration = AppStorage(wrappedValue: 1, device.durationKey)
    }

    private var delay: Double {
        VoiceReleaseBuffer(enabled: enabled, duration: duration).effectiveDuration
    }

    // The leftmost step disables the delay without losing the saved duration.
    private var delayBinding: Binding<Double> {
        Binding(get: { delay }, set: { seconds in
            if seconds > 0 { duration = VoiceReleaseBuffer(duration: seconds).duration }
            enabled = seconds > 0
            if device != .soundcore { SiriBridge.shared.releaseDelayChanged() }
        })
    }

    var body: some View {
        Section {
            VoiceGainRow(deviceID: device.rawValue, decibels: $decibels)
            SettingsRow(title: "Release Delay") {
                HStack {
                    Slider(value: delayBinding, in: 0...VoiceReleaseBuffer.range.upperBound, step: 0.1)
                        .frame(minWidth: 120, maxWidth: 210)
                        .accessibilityLabel("Release Delay")
                        .accessibilityValue(delay == 0 ? "Off" : String(format: "%.1f seconds", delay))
                        .accessibilityIdentifier("settings.\(device.rawValue).releaseDelay")
                    Text(delay == 0 ? "Off" : String(format: "%.1f s", delay))
                        .monospacedDigit()
                        .frame(width: 56, alignment: .trailing)
                }
            }
        }
        .onAppear { decibels = VoiceInputGain(decibels: decibels).decibels }
        .onChange(of: decibels) { _, value in
            if device == .soundcore { SoundcoreManager.shared.updateGain(VoiceInputGain(decibels: value)) }
        }
    }
}

struct VoiceGainRow: View {
    let deviceID: String
    @Binding var decibels: Double

    var body: some View {
        SettingsRow(title: "Input Gain") {
            HStack {
                Slider(value: $decibels, in: VoiceInputGain.range, step: 1)
                    .frame(minWidth: 120, maxWidth: 210)
                    .accessibilityLabel("Input Gain")
                    .accessibilityValue(String(format: "%.0f decibels", decibels))
                    .accessibilityIdentifier("settings.\(deviceID).inputGain")
                Text(decibels == 0 ? "0 dB" : String(format: "+%.0f dB", decibels))
                    .monospacedDigit()
                    .frame(width: 56, alignment: .trailing)
            }
        }
    }
}
