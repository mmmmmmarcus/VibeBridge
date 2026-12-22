import AppKit
import HelperProtocol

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
                    alert.informativeText = "Quit the other app using these devices, then open VibeBridge again."
                    alert.runModal()
                }
                return
            }
            let application = NSApplication.shared
            let delegate = AppDelegate()
            application.delegate = delegate
            withExtendedLifetime((owner, delegate)) { application.run() }
        } catch { exit(1) }
    }
}
