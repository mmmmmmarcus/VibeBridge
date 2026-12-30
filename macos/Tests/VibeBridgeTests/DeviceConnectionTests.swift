import RemoteAudioProtocol
import XCTest
@testable import VibeBridge

final class DeviceConnectionTests: XCTestCase {
    private let glass = PairedBluetoothDevice(address: "01:23:45:67:89:ab", name: "Siri Remote", connected: true)
    private let aluminum = PairedBluetoothDevice(address: "00:11:22:33:44:55", name: "Siri Remote", connected: true)
    private let keys: [String: RemoteGeneration] = [
        "01-23-45-67-89-AB": .glassTouchSurface,
        "001122334455": .aluminumClickpad
    ]

    func testMatchingCardsUsePhysicalDisconnectKeysEvenWithIdenticalNames() {
        let cards = ConnectedRemote.resolve(paired: [glass, aluminum], generations: keys,
                                            connected: ["0123456789ab", "001122334455"])
        XCTAssertEqual(cards.count, 2)
        XCTAssertEqual(cards.first { $0.generation == .glassTouchSurface }?.deviceKey, "01-23-45-67-89-AB")
        XCTAssertEqual(cards.first { $0.generation == .aluminumClickpad }?.deviceKey, "001122334455")
        XCTAssertEqual(Set(cards.map(\.displayName)).count, 2)
        XCTAssertFalse(cards.contains(where: \.uniqueName))
    }

    func testOnlyLiveRecognizedDevicesGetDisconnectActions() {
        let devices = [glass, aluminum]
        let links = SiriRemoteConnection(paired: devices, hidKeys: Set(keys.keys), disconnecting: [glass.address])
        let cards = ConnectedRemote.resolve(paired: devices, generations: keys, connected: links.addresses)
        XCTAssertEqual(cards.map(\.deviceKey), ["001122334455"])
        XCTAssertTrue(ConnectedRemote.resolve(paired: devices, generations: ["001122334455": .unknown],
                                             connected: links.addresses).isEmpty)
        XCTAssertTrue(ConnectedRemote.resolve(paired: devices, generations: keys, connected: []).isEmpty)
    }

    func testBatteryLookupUsesConnectedAddressInsteadOfFirstRemoteName() {
        let data = Data("""
        {"SPBluetoothDataType":[{
          "device_not_connected":[{"Siri Remote":{"device_address":"01:23:45:67:89:AB","device_batteryLevel":"1%"}}],
          "device_connected":[
            {"Siri Remote":{"device_address":"00:11:22:33:44:55","device_batteryLevel":"80%"}},
            {"Studio":{"device_address":"01-23-45-67-89-AB","device_batteryLevel":45}}
          ]
        }]}
        """.utf8)
        XCTAssertEqual(RemoteBatteryReader.batteryPercent(fromSystemProfilerJSON: data, address: "0123456789ab"), 45)
        XCTAssertEqual(RemoteBatteryReader.batteryPercent(fromSystemProfilerJSON: data, address: "001122334455"), 80)
        XCTAssertNil(RemoteBatteryReader.batteryPercent(fromSystemProfilerJSON: data, address: "112233445566"))
    }
}
