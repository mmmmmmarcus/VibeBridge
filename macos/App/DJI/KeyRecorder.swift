import SwiftUI
import DJIProtocol

/// Only active in the key settings window while the user is recording.
struct DJIKeyRecorder: NSViewRepresentable {
    let hub: DJIMic
    let recording: TapAction?

    func makeCoordinator() -> Recorder { Recorder(hub: hub) }
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.update(recording, in: view)
    }
    static func dismantleNSView(_ view: NSView, coordinator: Recorder) { coordinator.stop() }

    @MainActor final class Recorder {
        private let hub: DJIMic
        private var local: Any?
        private var candidate: UInt16?
        private var target: TapAction?
        init(hub: DJIMic) { self.hub = hub }

        func stop() {
            if let local { NSEvent.removeMonitor(local) }
            local = nil
            candidate = nil
            target = nil
        }

        func update(_ gesture: TapAction?, in view: NSView) {
            guard gesture != target else { return }
            stop()
            guard let gesture else { return }
            target = gesture
            local = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) {
                [weak self, weak view] event in
                guard let self, let window = view?.window, window.isKeyWindow, event.window == window,
                    self.hub.editing == gesture
                else { return event }
                let flags = CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))
                if event.type == .keyDown {
                    self.candidate = nil
                    guard !event.isARepeat else { return nil }
                    if event.keyCode == 53, flags.intersection(Shortcut.mask).isEmpty {
                        self.hub.editing = nil
                        self.hub.shortcutIssue = nil
                    } else {
                        self.hub.save(Shortcut(event.keyCode, flags), for: gesture)
                    }
                } else if let key = Shortcut(event.keyCode).standalone {
                    if flags.contains(key) {
                        self.candidate =
                            flags.intersection(Shortcut.mask.union(.maskSecondaryFn)) == key ? event.keyCode : nil
                    } else if self.candidate == event.keyCode {
                        self.candidate = nil
                        self.hub.save(Shortcut(event.keyCode), for: gesture)
                    }
                }
                return nil
            }
        }
    }
}
