import Foundation

public enum Identity {
    public static let helper = "com.vibebridge.helper"
    public static let app = "com.vibebridge.app"
    public static func requirement(_ id: String) -> String {
        "identifier \"\(id)\" and anchor apple generic and certificate leaf[subject.OU] = \"Q9MD524YL5\""
    }
}

@objc public protocol CaptureService {
    func start(remoteLabels: [String], glassTail: Double, aluminumTail: Double, reply: @escaping @Sendable (Bool) -> Void)
}

/// The helper parses locally. Only parsed remote events cross the XPC boundary.
@objc public protocol VoiceSink: Sendable {
    func began(device: String)
    func audio(_ packet: Data)
    func ended()
    func control(_ event: Data)
    func disconnected()
}
