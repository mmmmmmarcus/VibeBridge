import Foundation
import ImageIO
import MetalKit
import Testing
import XCTest
@testable import VibeBridge

private let practiceFolder = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("App/Resources/DJIPractice", isDirectory: true)

@Test func practiceRotationIsContinuousAndBounded() {
    var last: Float = 0
    for tick in 0...120 {
        let pose = PracticePose(turn: Double(tick) / 120, pressure: 0)
        #expect(pose.camera.x >= last)
        #expect(pose.camera.y <= pose.camera.x && pose.camera.x <= pose.camera.z)
        #expect((0...1).contains(pose.blend))
        #expect(pose.first >= 0 && pose.first + 1 < PracticePose.textures.count)
        last = pose.camera.x
    }
    #expect(PracticePose(turn: -1, pressure: 0).camera.x == 0)
    let rest = PracticePose(turn: 1, pressure: -1)
    let down = PracticePose(turn: 1.2, pressure: 2)
    #expect(rest.camera.x == 1 && rest.camera.w == 0)
    #expect(rest.first == down.first)
    #expect(down.camera.x == 1 && down.camera.w == 1)
    #expect(PracticePose.textures[rest.first] == "Rest")
    #expect(PracticePose.textures[down.first + 1] == "Down")
}

@Test func practiceMeshAndLightingMapsAreComplete() throws {
    let data = try Data(contentsOf: practiceFolder.appendingPathComponent("Transmitter.mesh"))
    try #require(!data.isEmpty && data.count <= 512 * 1024 && data.count.isMultiple(of: 24))
    let groups = data.withUnsafeBytes { raw -> Set<Int16> in
        var parts = Set<Int16>()
        for triangle in stride(from: 0, to: raw.count, by: 24) {
            let cap = raw.loadUnaligned(fromByteOffset: triangle + 6, as: Int16.self)
            for i in 1...2 {
                if raw.loadUnaligned(fromByteOffset: triangle + 6 + 8 * i, as: Int16.self) != cap { return [] }
            }
            parts.insert(cap)
        }
        return parts
    }
    #expect(groups == [0, 1])
    for name in PracticePose.textures {
        let url = practiceFolder.appendingPathComponent(name + ".png")
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == (name.hasPrefix("Turn") ? 480 : 800))
        #expect(image.height * 5 == image.width * 4)
    }
}

// Compile shaders in the XCTest phase, separate from timed input tests.
final class PracticeRendererTests: XCTestCase {
    @MainActor func testPracticeCompilesTheMetalProgramAndDoesNotPoll() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal unavailable") }
        let view = try MicView(resources: practiceFolder)
        XCTAssertTrue(view.isPaused && view.enableSetNeedsDisplay)
        view.pose = PracticePose(turn: 1, pressure: 1)
        XCTAssertTrue(view.isPaused && view.enableSetNeedsDisplay)
    }
}
