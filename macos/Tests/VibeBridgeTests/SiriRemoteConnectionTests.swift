import XCTest
@testable import VibeBridge

final class SiriRemoteConnectionTests: XCTestCase {
    private let first = "01:23:45:67:89:AB"
    private let second = "00:11:22:33:44:55"

    private func remote(_ name: String = "Siri Remote", connected: Bool = true) -> PairedBluetoothDevice {
        .init(address: first, name: name, connected: connected)
    }

    private func snapshot(_ devices: [PairedBluetoothDevice], hid: Set<String> = [],
                          disconnecting: Set<String> = []) -> SiriRemoteConnection {
        SiriRemoteConnection(paired: devices, hidKeys: hid, disconnecting: disconnecting)
    }

    private func action(_ connection: SiriRemoteConnection, armed: Bool = false, speaking: Bool = false,
                        ready: Bool = true, recover: Bool = false) -> SiriRemoteConnection.Action {
        connection.action(armed: armed, speaking: speaking,
                          ready: ready, needsRecovery: recover)
    }

    func testNoRemoteNoCaptureEvenWithStaleInterfaces() {
        for connection in [snapshot([]), snapshot([], hid: [first]),
                           snapshot([remote(connected: false)], hid: [first]),
                           snapshot([remote("Camera Remote")]), snapshot([remote("Siri Headphones")]),
                           snapshot([remote()], disconnecting: ["01-23-45-67-89-ab"])] {
            XCTAssertEqual(action(connection), .idle)
            XCTAssertEqual(action(connection, armed: true), .stop)
        }
    }

    func testLaunchAndReconnectWithoutWaitingForHID() {
        for name in ["Siri Remote", "Living Room Siri Remote", "Apple TV Remote (2)"] {
            let connection = snapshot([remote(name)])
            XCTAssertEqual(action(connection, ready: false), .idle)
            XCTAssertEqual(action(connection), .start)
            XCTAssertEqual(action(connection, armed: true), .idle)
            XCTAssertEqual(action(connection, armed: true, ready: false), .stop)
            XCTAssertEqual(action(connection, armed: true, recover: true), .restart)
            XCTAssertEqual(action(connection, armed: true, speaking: true, recover: true), .idle)
        }
    }

    func testMatchingWirelessInterfaceRecognizesCustomName() {
        let device = remote("Studio Remote")
        XCTAssertEqual(action(snapshot([device], hid: [second])), .idle)
        let connection = snapshot([device], hid: ["01-23-45-67-89-ab"])
        XCTAssertEqual(action(connection), .start)
        XCTAssertEqual(connection.labels, ["Studio Remote"])
    }

    func testMultipleRemotesAndAmbiguousLabels() {
        let devices = [remote(), PairedBluetoothDevice(address: second, name: "Siri Remote", connected: true)]
        let both = snapshot(devices)
        XCTAssertEqual(both.addresses.count, 2)
        XCTAssertTrue(both.labels.isEmpty)
        XCTAssertEqual(action(snapshot(devices, disconnecting: [first]), armed: true), .idle)
        XCTAssertEqual(action(snapshot(devices, disconnecting: [first, second]), armed: true), .stop)
    }

    func testBothSourcesCanJoinTheSameRouteIndependently() {
        let connected = snapshot([remote()])
        let bridge = AudioRoute(name: "VibeBridge", uid: "VibeBridge_UID")
        XCTAssertEqual(action(connected), .start)
        XCTAssertEqual(SoundcoreRouting.action(ready: true, paused: false, preferred: bridge, active: nil), .route(bridge))
        XCTAssertEqual(action(connected, armed: true), .idle)
        XCTAssertEqual(SoundcoreRouting.action(ready: true, paused: false, preferred: bridge, active: bridge), .idle)
        XCTAssertEqual(action(snapshot([]), armed: true), .stop)
    }

    func testSoundcoreRequiresVerifiedConnectionAndReconcilesRouteChanges() {
        let bridge = AudioRoute(name: "VibeBridge", uid: "VibeBridge_UID")
        let fallback = AudioRoute(name: "BlackHole 2ch", uid: "BlackHole2ch_UID")
        func route(_ preferred: AudioRoute?, active: AudioRoute? = nil, ready: Bool = true,
                   paused: Bool = false) -> SoundcoreRouting.Action {
            SoundcoreRouting.action(ready: ready, paused: paused, preferred: preferred, active: active)
        }
        XCTAssertEqual(route(bridge, ready: false), .idle)
        XCTAssertEqual(route(nil), .idle)
        XCTAssertEqual(route(fallback), .route(fallback))
        XCTAssertEqual(route(bridge, active: fallback), .route(bridge))
        XCTAssertEqual(route(nil, active: bridge), .stop)
        XCTAssertEqual(route(bridge, active: bridge, ready: false), .stop)
        XCTAssertEqual(route(bridge, paused: true), .idle)
        XCTAssertEqual(route(bridge), .route(bridge))
    }
}
