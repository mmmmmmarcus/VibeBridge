import AppKit
import SwiftUI

/// Only Get Started marks a new installation complete. Device mappings live in Settings.
enum OnboardingState {
    static let completionKey = "onboardingCompletedVersion"
    static func needsPresentation(defaults: UserDefaults = .standard) -> Bool {
        if defaults.integer(forKey: completionKey) >= 1 { return false }
        // Existing installations already have a chosen mapping or bridge configuration.
        // Migrate them quietly; the guide remains available from Settings.
        if defaults.object(forKey: "siriButtonAction") != nil || defaults.object(forKey: "microphoneBridgeEngine") != nil {
            defaults.set(1, forKey: completionKey)
            return false
        }
        return true
    }
    static func complete(defaults: UserDefaults = .standard) {
        defaults.set(1, forKey: completionKey)
    }
}

enum OnboardingPage: Int, CaseIterable {
    case welcome, permissions
}

struct OnboardingAccess: Equatable {
    var bluetooth = false
    var input = false
    var accessibility = false
}

/// Setup callbacks owned by the menu-bar manager, so the guide never creates its own
/// HID, Bluetooth, helper or audio managers.
struct OnboardingActions {
    var requestBluetooth: () -> Void = {}
    var requestInput: () -> Void = {}
    var requestAccessibility: () -> Void = {}
}

@MainActor
final class OnboardingModel: ObservableObject {
    @Published var page = OnboardingPage.welcome
    @Published var access: OnboardingAccess

    init(access: OnboardingAccess) { self.access = access }
}

@MainActor
final class OnboardingWindowController: NSWindowController, NSWindowDelegate {
    static let size = NSSize(width: 300, height: 350)
    private let model: OnboardingModel

    init(access: OnboardingAccess, actions: OnboardingActions) {
        model = OnboardingModel(access: access)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.size),
                              styleMask: [.titled, .closable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        super.init(window: window)
        // The title stays for the Window menu and accessibility but is never drawn.
        window.title = "VibeBridge"
        window.titleVisibility = .hidden
        window.identifier = .init("VibeBridge.Onboarding")
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentViewController = NSHostingController(rootView: OnboardingView(
            model: model, actions: actions, finish: { [weak self] in
                OnboardingState.complete()
                self?.close()
            }))
        window.setContentSize(Self.size)
        window.center()
    }
    required init?(coder: NSCoder) { nil }
    func show() {
        NSApp.setActivationPolicy(.regular)
        showWindow(nil); window?.deminiaturize(nil)
        NSApp.activate(ignoringOtherApps: true); window?.makeKeyAndOrderFront(nil)
    }
    func update(access: OnboardingAccess) {
        if model.access != access { model.access = access }
    }
    func windowWillClose(_ notification: Notification) {
        restoreAccessoryPolicy(closing: window)
    }
}

@MainActor
func restoreAccessoryPolicy(closing window: NSWindow?) {
    let setupIDs = ["VibeBridge.Settings", "VibeBridge.Onboarding", "VibeBridge.Diagnostics"]
    let otherWindow = NSApp.windows.contains {
        $0 !== window && ($0.isVisible || $0.isMiniaturized) && setupIDs.contains($0.identifier?.rawValue ?? "")
    }
    if !otherWindow { NSApp.setActivationPolicy(.accessory) }
}

@MainActor
private struct OnboardingView: View {
    @ObservedObject var model: OnboardingModel
    let actions: OnboardingActions
    let finish: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch model.page {
                case .welcome: welcome
                case .permissions: permissions
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 22)
            .padding(.top, 24)
            footer
        }
        .frame(width: OnboardingWindowController.size.width, height: OnboardingWindowController.size.height)
        .ignoresSafeArea(edges: .top)
    }

    private var welcome: some View {
        VStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().interpolation(.high)
                .frame(width: 100, height: 100)
                .accessibilityHidden(true)
            Text("Welcome to VibeBridge")
                .font(.system(size: 19, weight: .semibold)).foregroundStyle(.primary)
            Text("Hold Siri to speak. Soundcore Work streams whenever connected and may save recordings on the device.")
            Text("Open Settings from the menu bar to set up your devices, including DJI Mic Mini.")
        }
        .font(.callout)
        .multilineTextAlignment(.center)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var permissions: some View {
        VStack(spacing: 10) {
            Text("Permissions").font(.system(size: 19, weight: .semibold))
            Text("Allow only what you need. You can change these later in Settings.")
                .font(.callout).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 6)
            permission("Bluetooth", "Connect to your devices.", granted: model.access.bluetooth,
                       action: actions.requestBluetooth)
            Divider()
            permission("Input Monitoring", "Siri Remote and DJI USB buttons.", granted: model.access.input,
                       action: actions.requestInput)
            Divider()
            permission("Accessibility", "Send shortcuts and move the cursor.", granted: model.access.accessibility,
                       action: actions.requestAccessibility)
        }
    }

    private func permission(_ title: String, _ detail: String, granted: Bool,
                            action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if granted {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    .accessibilityLabel("\(title) granted")
            } else {
                Button("Allow", action: action)
                    .buttonStyle(.glass).controlSize(.small)
                    .accessibilityLabel("Allow \(title)")
            }
        }
    }

    private var footer: some View {
        HStack {
            if model.page == .permissions {
                Button("Back") { model.page = .welcome }
                    .buttonStyle(.glass)
                    .accessibilityIdentifier("onboarding.back")
            }
            Spacer()
            Button(model.page == .welcome ? "Continue" : "Get Started") {
                switch model.page {
                case .welcome: model.page = .permissions
                case .permissions: finish()
                }
            }
            .buttonStyle(.glassProminent)
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("onboarding.continue")
        }
        .overlay {
            HStack(spacing: 5) {
                ForEach(OnboardingPage.allCases, id: \.self) { page in
                    Circle().fill(page == model.page ? Color.accentColor : Color.secondary.opacity(0.3))
                        .frame(width: 5, height: 5)
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Page \(model.page.rawValue + 1) of \(OnboardingPage.allCases.count)")
        }
        .padding(.horizontal, 14).padding(.top, 8).padding(.bottom, 14)
    }
}
