import AppKit
import Testing
@testable import VibeBridge

// Synthetic status records only. No captured device data or USB access.
private func statusFrame(_ slots: [(id: UInt8, flags: UInt8)], mask: UInt8? = nil) -> Data {
    let size = 54 + slots.count * 32
    var frame = [UInt8](repeating: 0, count: size - 2)
    frame[0...2] = [0x55, UInt8(size), 4]
    frame[9...12] = [0x5b, 3, 3, UInt8(size - 16)]
    for (index, slot) in slots.enumerated() {
        let start = 52 + index * 32
        frame[44] |= 1 << (slot.id - 1)
        frame[start...start+7] = [2, slot.id, 0, 0, 0, 26, 0, slot.flags]
    }
    if let mask { frame[44] = mask }
    var crc: UInt16 = 0x3692
    for byte in frame {
        for bit in 0..<8 {
            let feedback = (crc ^ UInt16(byte >> bit)) & 1
            crc = (crc >> 1) ^ (feedback * 0x8408)
        }
    }
    return Data(frame + [UInt8(truncatingIfNeeded: crc), UInt8(crc >> 8)])
}

@Test func usbBatteryDecodesEveryLevelAndChargeFlag() {
    var parser = TransmitterBatteryParser()
    for level in 1...7 {
        for charging in [true, false] {
            let flags = UInt8(level * 4) | (charging ? 2 : 0) | 0x21
            let reading = parser.ingest(statusFrame([(2, flags)]))
            #expect(reading == [TransmitterBattery(id: 2, bars: 8 - level, charging: charging)])
        }
    }
    #expect(parser.ingest(statusFrame([(1, 0x22)])) == [])
}

@Test func usbBatteryHandlesSplitFramesAndPhysicalSlotOrder() {
    let frame = statusFrame([(2, 0x3c), (1, 0x26)])
    for split in 1..<frame.count {
        var parser = TransmitterBatteryParser()
        #expect(parser.ingest(frame.prefix(split)) == nil)
        #expect(parser.ingest(frame.dropFirst(split)) == [
            TransmitterBattery(id: 1, bars: 7, charging: true),
            TransmitterBattery(id: 2, bars: 1, charging: false)
        ])
    }
}

@Test func usbBatteryRejectsInvalidReportsAndClearsStaleSlots() {
    let frame = statusFrame([(1, 0x24)])
    var damaged = frame
    damaged[59] ^= 2
    var parser = TransmitterBatteryParser()
    #expect(parser.ingest(damaged) == nil)
    #expect(parser.ingest(statusFrame([(2, 0x24)], mask: 1)) == nil)
    #expect(parser.ingest(statusFrame([(1, 0x24), (1, 0x24)])) == nil)
    #expect(parser.ingest(statusFrame([], mask: 1)) == nil)
    #expect(parser.ingest(Data([0, 0x55, 23, 4, 0]) + frame + statusFrame([])) == [])
}

@MainActor @Test func menuBatteryUpdatesInPlaceAndResetsToUSBStatus() throws {
    let menu = NSMenu()
    let item = try #require(MenuBarManager.finishDeviceSection(in: menu, djiLink: .usb, target: nil))
    let controls = item.submenu
    let tx = TransmitterBattery(id: 1, bars: 2, charging: true)
    MenuBarManager.updateBattery(item, readings: [tx])
    #expect(item.title == "DJI Mic Mini · 2/7 · Charging")
    #expect(item.image != nil)
    MenuBarManager.updateBattery(item, readings: [tx, .init(id: 2, bars: 5, charging: false)])
    #expect(item.title.contains("TX1 2/7") && item.title.contains("TX2 5/7"))
    MenuBarManager.updateBattery(item, readings: [])
    #expect(item.title == "DJI Mic Mini · USB connected")
    #expect(item.image == nil && item.submenu === controls)
}
