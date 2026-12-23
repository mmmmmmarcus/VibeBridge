import AppKit
import CoreAudio
import Foundation

struct AudioRoute: Equatable {
    let name: String
    let uid: String

    // Select only known loopback devices. Never use the system output as a fallback.
    static func preferred(_ available: [Self]) -> Self? {
        let routes = [
            Self(name: "VibeBridge", uid: "VibeBridge_UID"),
            Self(name: "BlackHole 2ch", uid: "BlackHole2ch_UID")
        ]
        for route in routes where available.contains(route) { return route }
        return nil
    }

    static func current() -> Self? {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var property = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var bytes: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &property, 0, nil, &bytes) == noErr, bytes > 0 else { return nil }
        var devices = [AudioDeviceID](repeating: 0, count: Int(bytes) / MemoryLayout<AudioDeviceID>.stride)
        guard AudioObjectGetPropertyData(system, &property, 0, nil, &bytes, &devices) == noErr else { return nil }
        return preferred(devices.compactMap { id in
            func read(_ selector: AudioObjectPropertySelector) -> String? {
                property.mSelector = selector
                var result = "" as CFString
                var size = UInt32(MemoryLayout<CFString>.size)
                let status = withUnsafeMutablePointer(to: &result) {
                    AudioObjectGetPropertyData(id, &property, 0, nil, &size, $0)
                }
                return status == noErr ? result as String : nil
            }
            guard let name = read(kAudioObjectPropertyName), let uid = read(kAudioDevicePropertyDeviceUID)
            else { return nil }
            return Self(name: name, uid: uid)
        })
    }
}

extension AudioRoute {
    static var driverOnDisk: Bool {
        FileManager.default.fileExists(atPath: "/Library/Audio/Plug-Ins/HAL/VibeBridgeAudio.driver")
    }

    @MainActor static func openInstaller() {
        guard current() == nil else { return }
        let alert = NSAlert()
        if driverOnDisk {
            alert.messageText = "VibeBridge is installed but not available"
            alert.informativeText = "If you just installed the virtual microphone, restart your Mac to load it. If it still doesn’t appear, reinstall the driver."
            alert.addButton(withTitle: "Close")
            alert.addButton(withTitle: "Reinstall…")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        guard let url = Bundle.main.url(forResource: "VibeBridgeAudio", withExtension: "pkg"),
              NSWorkspace.shared.open(url) else {
            let failure = NSAlert()
            failure.messageText = "Couldn’t open the audio driver installer"
            failure.informativeText = "Reinstall the complete VibeBridge app in Applications or use BlackHole 2ch."
            failure.runModal()
            return
        }
    }
}
