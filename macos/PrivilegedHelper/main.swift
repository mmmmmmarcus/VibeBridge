import Foundation
import Security
import HelperProtocol
import RemoteAudioProtocol

// Only the signed companion app may request a live stream. No client-supplied
// command, path, file descriptor, or persistent capture location is accepted.
final class Capture: NSObject, CaptureService, @unchecked Sendable {
    private weak var connection: NSXPCConnection?
    private let queue = DispatchQueue(label: "com.vibebridge.capture")
    private var process: Process?
    private var keepAlive: Pipe?
    private var closed = false

    init(connection: NSXPCConnection) { self.connection = connection }

    func start(remoteLabels: [String], glassTail: Double, aluminumTail: Double, reply: @escaping @Sendable (Bool) -> Void) {
        queue.async { [self] in
            guard !closed, process == nil, let executable = Self.packetLogger(),
                  let sink = connection?.remoteObjectProxy as? VoiceSink else {
                reply(false)
                return
            }
            let input = Pipe(), output = Pipe(), task = Process()
            task.executableURL = executable
            task.arguments = ["convert", "-s", "-f", "nhdr"]
            // EOF on stdin makes PacketLogger immediately disconnect.
            task.standardInput = input
            task.standardOutput = output
            task.standardError = FileHandle.nullDevice
            let start = Date()
            do { try task.run() } catch { reply(false); return }
            keepAlive = input
            process = task
            DispatchQueue.global(qos: .userInitiated).async {
                var records = LiveRecords(start: start)
                var parser = SiriRemotePacketParser { $0 == .siriGlass ? glassTail : aluminumTail }
                let labels = Set(remoteLabels)
                var controls = PacketLoggerButtonParser()
                let encoder = JSONEncoder()
                var ready = false
                let reader = output.fileHandleForReading
                while let bytes = try? reader.read(upToCount: 16384), !bytes.isEmpty {
                    records.consume(bytes) { line in
                        if !ready { ready = true; reply(true) }
                        for event in controls.controls(line: line, labels: labels, now: Date()) {
                            if let payload = try? encoder.encode(event) { sink.control(payload) }
                        }
                        for event in parser.events(from: line) {
                            switch event {
                            case .started: sink.began(device: parser.currentDevice.rawValue)
                            case .packet(let data): sink.audio(data)
                            case .ended: sink.ended()
                            }
                        }
                    }
                }
                if !ready { reply(false) }
                sink.disconnected()
            }
        }
    }

    func stop() {
        queue.async { [self] in
            closed = true
            try? keepAlive?.fileHandleForWriting.close()
            keepAlive = nil
            if let process, process.isRunning { process.terminate() }
            process = nil
        }
    }

    private static func packetLogger() -> URL? {
        for directory in ["/Applications/Additional Tools for Xcode/Hardware", "/Applications"] {
            let app = URL(fileURLWithPath: directory).appendingPathComponent("PacketLogger.app")
            let tool = app.appendingPathComponent("Contents/Resources/packetlogger")
            if verified(app, "com.apple.PacketLogger"), verified(tool, "com.apple.packetlogger") { return tool }
        }
        return nil
    }

    private static func verified(_ url: URL, _ identifier: String) -> Bool {
        var code: SecStaticCode?, rule: SecRequirement?
        let expression = "identifier \"\(identifier)\" and anchor apple"
        guard url.resolvingSymlinksInPath().path == url.standardizedFileURL.path,
              SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(expression as CFString, [], &rule) == errSecSuccess, let rule
        else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), rule) == errSecSuccess
    }
}

final class Service: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection client: NSXPCConnection) -> Bool {
        let capture = Capture(connection: client)
        client.exportedInterface = NSXPCInterface(with: CaptureService.self)
        client.remoteObjectInterface = NSXPCInterface(with: VoiceSink.self)
        client.exportedObject = capture
        client.invalidationHandler = { capture.stop() }
        client.interruptionHandler = { capture.stop() }
        client.resume()
        return true
    }
}

let service = Service()
let listener = NSXPCListener(machServiceName: Identity.helper)
listener.setConnectionCodeSigningRequirement(Identity.requirement(Identity.app))
listener.delegate = service
listener.resume()
RunLoop.main.run()
