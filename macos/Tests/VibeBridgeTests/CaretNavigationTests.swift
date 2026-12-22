import XCTest
import AppKit
@testable import RemoteAudioProtocol
@testable import VibeBridge

final class CaretNavigationTests: XCTestCase {
    func testCodexTextEndIsReachableRegardlessOfInitialSelection() throws {
        struct Marker { let offset: Int; let isTextLeaf: Bool }
        let text = "放假卡死地方还是了解开会发神经地方回家"
        let ns = text as NSString
        let stops = CaretNavigation.boundaries(text)
        // Reproduce the reported asymmetry: container endpoints give no caret
        // geometry; only the real selection initially supplies a working leaf.
        for selection in [0, 5, ns.length - 2, ns.length] {
            var navigator = CaretMarkerNavigator(text: text, markers: [
                0: Marker(offset: 0, isTextLeaf: false),
                ns.length: Marker(offset: ns.length, isTextLeaf: false)])
            navigator.markers[selection] = Marker(offset: selection, isTextLeaf: true)
            XCTAssertEqual(navigator.seedLeaf(prefix: "", content: text, suffix: "",
                start: Marker(offset: 0, isTextLeaf: true), end: Marker(offset: ns.length, isTextLeaf: true),
                usable: { $0.isTextLeaf }), 2)
            var positions: [Int: CGRect] = [:]
            for offset in CaretNavigation.samplingOrder(text, near: selection) {
                let marker = try XCTUnwrap(navigator.marker(at: offset) { current, forward in
                    guard current.isTextLeaf, let index = stops.firstIndex(of: current.offset) else { return nil }
                    let next = index + (forward ? 1 : -1)
                    guard stops.indices.contains(next) else { return nil }
                    let target = stops[next]
                    return (Marker(offset: target, isTextLeaf: true), ns.substring(with: NSRange(
                        location: min(current.offset, target), length: abs(current.offset - target))))
                })
                XCTAssertTrue(marker.isTextLeaf)
                positions[offset] = CGRect(x: 10 + offset * 14, y: 10, width: 0, height: 18)
            }
            XCTAssertEqual(CaretNavigation.lineSnappedTarget(to: CGPoint(x: 1000, y: 19), positions: positions, current: selection), ns.length,
                           "Reach after 回家 even when entry was before 回家")
            XCTAssertEqual(CaretNavigation.lineSnappedTarget(to: CGPoint(x: 0, y: 19), positions: positions, current: selection), 0)
            XCTAssertEqual(Set(positions.keys), Set(stops))
        }
    }

    func testTextLeafAnchorsRequireExactEditorSpanAndValidGeometry() {
        let text = "a👨‍👩‍👧‍👦中\n回家"
        var navigator = CaretMarkerNavigator(text: text, markers: [0: "real-selection"])
        XCTAssertEqual(navigator.seedLeaf(prefix: "a", content: "👨‍👩‍👧‍👦中", suffix: "\n回家",
            start: "leaf-start", end: "leaf-end", usable: { _ in true }), 2)
        XCTAssertEqual(navigator.markers[1], "leaf-start")
        XCTAssertEqual(navigator.markers[13], "leaf-end")
        let before = navigator.markers
        for (prefix, content, suffix) in [("", "回家", ""), ("a", "wrong", "\n回家"), (text, "", "")] {
            XCTAssertEqual(navigator.seedLeaf(prefix: prefix, content: content, suffix: suffix,
                start: "wrong", end: "wrong", usable: { _ in true }), 0)
        }
        XCTAssertEqual(navigator.seedLeaf(prefix: "", content: text, suffix: "",
            start: "container", end: "container", usable: { _ in false }), 0)
        XCTAssertEqual(navigator.markers, before, "Bad leaves cannot replace a real selection anchor")
    }

    func testEditorSizedCollapsedBoundsAreNotCaretGeometry() {
        // Actual Codex diagnostic: a collapsed marker returned the editor's box
        // instead of the neighboring 0 x 18 insertion rectangles.
        XCTAssertFalse(CaretRangeGeometry.isInsertionRect(CGRect(x: 916, y: 1111, width: 713, height: 44)))
        XCTAssertTrue(CaretRangeGeometry.isInsertionRect(CGRect(x: 945, y: 1112, width: 0, height: 18)))
        XCTAssertTrue(CaretRangeGeometry.isInsertionRect(CGRect(x: 945, y: 1112, width: 2, height: 18)))
        XCTAssertFalse(CaretRangeGeometry.isInsertionRect(.zero))
        XCTAssertFalse(CaretRangeGeometry.isInsertionRect(.null))
    }

    func testContainerMarkersAreReanchoredWithoutChangingTextOffset() {
        struct Marker: Equatable { let offset: Int; let container: Bool }
        for text in ["a", "中", "abc", "你好世界", "👨‍👩‍👧‍👦e\u{301}", "אבג", "a\n"] {
            let stops = CaretNavigation.boundaries(text)
            let value = text as NSString
            let navigator = CaretMarkerNavigator(text: text, markers: [
                0: Marker(offset: 0, container: true),
                value.length: Marker(offset: value.length, container: true)])
            for target in [0, value.length] {
                var visits: [Bool] = []
                let result = navigator.reanchoredMarker(at: target) { marker, forward in
                    visits.append(forward)
                    guard let i = stops.firstIndex(of: marker.offset) else { return nil }
                    let next = i + (forward ? 1 : -1)
                    guard stops.indices.contains(next) else { return nil }
                    let offset = stops[next]
                    return (Marker(offset: offset, container: false), value.substring(with: NSRange(
                        location: min(marker.offset, offset), length: abs(marker.offset - offset))))
                }
                XCTAssertEqual(result, Marker(offset: target, container: false))
                XCTAssertEqual(visits, target == 0 ? [true, false] : [false, true])
                XCTAssertEqual(navigator.markers[target]?.container, true, "Only cache after validating the new insertion rectangle")
            }
        }
    }

    func testReanchoringRejectsWrongTextEmptyTransitionsAndUnbalancedRoundTrips() {
        let navigator = CaretMarkerNavigator(text: "abc", markers: [0: 0, 3: 3])
        XCTAssertNil(navigator.reanchoredMarker(at: 0) { _, _ in (1, "wrong") })
        XCTAssertNil(navigator.reanchoredMarker(at: 0) { _, _ in (1, "") })
        XCTAssertNil(navigator.reanchoredMarker(at: 0) { _, forward in (forward ? 1 : 0, forward ? "a" : "b") })
        XCTAssertNil(navigator.reanchoredMarker(at: 3) { _, _ in (2, "abcd") })
        XCTAssertNil(navigator.reanchoredMarker(at: -1) { _, _ in XCTFail("Invalid offset"); return nil })
    }

    func testSamplingAlwaysIncludesBothEndpointsFirstWithoutSplittingGraphemes() {
        for text in ["", "abc", "你好👨‍👩‍👧‍👦e\u{301}", String(repeating: "x", count: 400)] {
            let order = CaretNavigation.samplingOrder(text, near: text.utf16.count / 2)
            XCTAssertEqual(order.first, 0)
            if !text.isEmpty { XCTAssertEqual(order[1], text.utf16.count) }
            XCTAssertEqual(Set(order), Set(CaretNavigation.boundaries(text)))
            XCTAssertEqual(order.count, Set(order).count)
        }
    }

    private func navigationFrame(_ time: Double, count: Int = 1, sender: UInt64 = 7,
                                 generation: RemoteGeneration = .aluminumClickpad) -> RemoteTextTouchFrame {
        .init(sender: sender, time: Date(timeIntervalSince1970: time), generation: generation, count: count, x: 100, y: 100)
    }

    func testDirectionClickOwnsContactThroughButtonReleaseUntilLift() {
        var gate = CaretNavigationTouchGate()
        XCTAssertFalse(gate.suppress(navigationFrame(10)))
        XCTAssertTrue(gate.button("navDown", down: true, device: "a", generation: .aluminumClickpad, now: Date(timeIntervalSince1970: 10.01)))
        XCTAssertTrue(gate.suppress(navigationFrame(10.02)))
        _ = gate.button("navDown", down: false, device: "a", generation: .aluminumClickpad, now: Date(timeIntervalSince1970: 10.1))
        XCTAssertTrue(gate.suppress(navigationFrame(11)), "Resting after release must not prepare or accumulate travel")
        XCTAssertTrue(gate.suppress(navigationFrame(11.1, count: 0)))
        XCTAssertTrue(gate.suppress(navigationFrame(11.05)), "A delayed old contact cannot reopen preparation after lift")
        XCTAssertFalse(gate.suppress(navigationFrame(11.12)), "A fresh touch immediately restores preparation")
    }

    func testQuickDirectionClickBeforePassiveTouchArrives() {
        var gate = CaretNavigationTouchGate()
        _ = gate.button("navUp", down: true, device: "a", generation: .aluminumClickpad, now: Date(timeIntervalSince1970: 10))
        _ = gate.button("navUp", down: false, device: "a", generation: .aluminumClickpad, now: Date(timeIntervalSince1970: 10.02))
        XCTAssertTrue(gate.suppress(navigationFrame(10.03)))
        XCTAssertTrue(gate.suppress(navigationFrame(10.04, count: 0)))
        XCTAssertFalse(gate.suppress(navigationFrame(10.05)))
        var noTouch = CaretNavigationTouchGate()
        _ = noTouch.button("navUp", down: true, device: "a", generation: .aluminumClickpad, now: Date(timeIntervalSince1970: 10))
        _ = noTouch.button("navUp", down: false, device: "a", generation: .aluminumClickpad, now: Date(timeIntervalSince1970: 10.02))
        XCTAssertFalse(noTouch.suppress(navigationFrame(11)), "Missing reports must not reserve some unrelated future contact")
    }

    func testLiftBeforeDirectionReleaseAndMultipleHeldDirections() {
        var gate = CaretNavigationTouchGate()
        _ = gate.suppress(navigationFrame(10))
        for button in ["navLeft", "navUp"] {
            _ = gate.button(button, down: true, device: "a", generation: .aluminumClickpad, now: Date(timeIntervalSince1970: 10.01))
        }
        XCTAssertTrue(gate.suppress(navigationFrame(10.02, count: 0)))
        _ = gate.button("navLeft", down: false, device: "a", generation: .aluminumClickpad, now: Date(timeIntervalSince1970: 10.03))
        XCTAssertTrue(gate.suppress(navigationFrame(10.04)), "The second direction is still held")
        XCTAssertTrue(gate.suppress(navigationFrame(10.05, count: 0)))
        _ = gate.button("navUp", down: false, device: "a", generation: .aluminumClickpad, now: Date(timeIntervalSince1970: 10.06))
        XCTAssertFalse(gate.suppress(navigationFrame(10.07)))
    }

    func testNavigationContactDoesNotBlockAnotherSourceOrOldRemote() {
        var gate = CaretNavigationTouchGate()
        _ = gate.suppress(navigationFrame(10))
        _ = gate.button("navRight", down: true, device: "a", generation: .aluminumClickpad, now: Date(timeIntervalSince1970: 10.01))
        XCTAssertFalse(gate.suppress(navigationFrame(10.02, sender: 8)))
        XCTAssertFalse(gate.suppress(navigationFrame(10.03, generation: .glassTouchSurface)))
        _ = gate.button("navRight", down: false, device: "b", generation: .aluminumClickpad, now: Date(timeIntervalSince1970: 10.04))
        XCTAssertTrue(gate.suppress(navigationFrame(10.05)))
        for button in ["select", "siri", "power", "volumeUp"] {
            XCTAssertFalse(gate.button(button, down: true, device: "a", generation: .aluminumClickpad, now: Date(timeIntervalSince1970: 11)))
        }
        XCTAssertFalse(gate.button("navUp", down: true, device: "old", generation: .glassTouchSurface, now: Date(timeIntervalSince1970: 11)))
        gate = .init()
        XCTAssertFalse(gate.suppress(navigationFrame(12)), "Source reset removes a lost button/lift lock")
    }

    func testCapturedGlassTouchPassesByteRoutingAndParsing() throws {
        let line = "Sep 25 01:37:55.303  Siri Remote        0x004B  RECV  4B 20 14 00 10 00 04 00 1B 23 00 01 00 32 2A 4F 01 E4 3C D5 74 81 20 83  "
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        let now = try XCTUnwrap(formatter.date(from: "2026-09-25 01:37:55.330"))
        let data = Data(line.utf8)
        XCTAssertEqual(PacketLoggerLineRoute.classify(data[...]), .touch)
        let frame = try XCTUnwrap(PacketLoggerButtonParser().touch(line: line, allowedLabels: ["Siri Remote"], now: now))
        XCTAssertEqual(frame.generation, .glassTouchSurface)
        XCTAssertEqual(frame.count, 1)
        let ahead = now.addingTimeInterval(-0.12)
        XCTAssertNotNil(PacketLoggerButtonParser().touch(line: line, allowedLabels: ["Siri Remote"], now: ahead))
        XCTAssertNil(PacketLoggerButtonParser().touch(line: line, allowedLabels: ["Siri Remote"], now: now.addingTimeInterval(-1)))
        XCTAssertNil(PacketLoggerButtonParser().touch(line: line, allowedLabels: ["Siri Remote"], now: now.addingTimeInterval(0.2)))
    }

    func testTouchClockTolerancePreservesBothGenerationsAndFrameTiming() throws {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        let now = try XCTUnwrap(formatter.date(from: "2026-09-25 01:37:55.210"))
        let reports: [(String, RemoteGeneration)] = [
            ("14 00 10 00 04 00 1B 23 00 01 00 32 2A 4F 01 E4 3C D5 74 81 20 83", .glassTouchSurface),
            ("12 00 0E 00 04 00 1B 3D 00 32 00 00 00 F5 01 C8 04 03 28 00", .aluminumClickpad)
        ]
        let parser = PacketLoggerButtonParser()
        for (report, generation) in reports {
            let line = "Sep 25 01:37:55.303  Siri Remote  0x004B  RECV  4B 20 \(report)"
            let next = line.replacingOccurrences(of: "55.303", with: "55.314")
            let first = try XCTUnwrap(parser.touch(line: line, allowedLabels: ["Siri Remote"], now: now))
            let second = try XCTUnwrap(parser.touch(line: next, allowedLabels: ["Siri Remote"], now: now))
            XCTAssertEqual(first.generation, generation)
            XCTAssertEqual(first.count, 1)
            XCTAssertEqual(second.time.timeIntervalSince(first.time), 0.011, accuracy: 0.0001)
            XCTAssertEqual(parser.touch(line: line, allowedLabels: ["Siri Remote"], now: now.addingTimeInterval(0.12)), first)
            XCTAssertNil(parser.touch(line: line, allowedLabels: ["Keyboard"], now: now))
            XCTAssertNil(parser.touch(line: line, allowedLabels: ["Siri Remote"], now: now.addingTimeInterval(-0.2)))
            XCTAssertNil(parser.touch(line: line, allowedLabels: ["Siri Remote"], now: now.addingTimeInterval(0.4)))
        }
    }

    func testTextMarkersUseVerifiedLocalUTF16SegmentsInBothDirections() {
        let text = "a中👨‍👩‍👧‍👦e\u{301}"
        let stops = CaretNavigation.boundaries(text)
        let ns = text as NSString
        var navigator = CaretMarkerNavigator(text: text, markers: [2: 2])
        func step(_ offset: Int, _ forward: Bool) -> (Int, String)? {
            guard let i = stops.firstIndex(of: offset) else { return nil }
            let nextIndex = i + (forward ? 1 : -1)
            guard stops.indices.contains(nextIndex) else { return nil }
            let next = stops[nextIndex]
            return (next, ns.substring(with: NSRange(location: min(offset, next), length: abs(offset - next))))
        }
        XCTAssertEqual(navigator.marker(at: ns.length, step: step), ns.length)
        XCTAssertEqual(navigator.marker(at: 0, step: step), 0)
        XCTAssertNil(navigator.marker(at: 3, step: step), "Never land inside an emoji")
        XCTAssertNil(navigator.marker(at: ns.length + 1, step: step))
    }
    func testTextMarkersRejectDifferentEditorContentAndBoundTraversal() {
        var wrong = CaretMarkerNavigator(text: "abc", markers: [0: 0])
        XCTAssertNil(wrong.marker(at: 1) { _, _ in (1, "z") })
        XCTAssertNil(wrong.marker(at: 1) { _, _ in (1, "") })
        var long = CaretMarkerNavigator(text: String(repeating: "a", count: 100), markers: [0: 0])
        var calls = 0
        XCTAssertNil(long.marker(at: 100) { old, _ in calls += 1; return (old + 1, "a") })
        XCTAssertEqual(calls, 64)
        XCTAssertEqual(long.marker(at: 100) { old, _ in (old + 1, "a") }, 100)
    }
}
