import Foundation
import RadioFixtures
import Testing
import DJIProtocol
@testable import VibeBridge

@MainActor func awaitDelivery(_ ready: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation)
    async throws
{
    let deadline = ContinuousClock.now + .seconds(2)
    while !ready(), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(3))
    }
    try #require(ready(), sourceLocation: sourceLocation)
}

@MainActor @Test func buttonWorkerNeedsNoAudioClient() async throws {
    var events = [Radio.Signal]()
    let worker = StreamWorker { event in
        if case .signal(let signal, _) = event { events.append(signal) }
        else { Issue.record("Unexpected stream interruption") }
    }
    let stream = packets(report(false) + report(true) + report(false), group: 8)
    worker.receive(stream, at: uptimeMS())
    try await awaitDelivery { events.count == 3 }
    #expect(events == [.button(pressed: false, milliseconds: 110),
                       .button(pressed: true, milliseconds: 220),
                       .button(pressed: false, milliseconds: 330)])
}

@MainActor @Test func buttonWorkerRejectsStaleAndOversizedPackets() async throws {
    var stalls = 0
    let worker = StreamWorker { event in
        if case .stalled = event { stalls += 1 }
        else { Issue.record("Unexpected button report") }
    }
    worker.receive(packets(report(true)), at: uptimeMS() - 500)
    try await awaitDelivery { stalls == 1 }
    worker.receive(Data(repeating: 0, count: StreamWorker.maxPacket + 1), at: uptimeMS())
    try await awaitDelivery { stalls == 2 }
}
