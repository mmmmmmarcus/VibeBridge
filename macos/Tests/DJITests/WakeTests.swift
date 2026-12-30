import Testing
@testable import VibeBridge

@Test func aPauseCancelsEveryWakeup() {
    for searching in [true, false] {
        for observed in [true, false] {
            #expect(
                WakePlan.next(
                    enabled: false, lastInventory: 0, searchingUSB: searching, observing: observed,
                    heartbeat: 860, radioRetry: 600, usbRetry: 3_000) == nil)
        }
    }
}

@Test func idleMonitoringUsesNotificationsAndSlowReconciliation() {
    let plan = WakePlan.next(enabled: true, lastInventory: 7_000, searchingUSB: false, observing: true)
    #expect(plan == WakePlan(work: .inventory, deadline: 37_000))
    let missed = WakePlan.next(enabled: true, lastInventory: 7_000, searchingUSB: false, observing: false)
    #expect(missed == WakePlan(work: .inventory, deadline: 8_000))
    let search = WakePlan.next(enabled: true, lastInventory: 7_000, searchingUSB: true, observing: true)
    #expect(search == WakePlan(work: .inventory, deadline: 9_000))
}

@Test func heartbeatDoesNotPostponeHandoverOrBackoff() {
    let active = WakePlan.next(
        enabled: true, lastInventory: 2_000, searchingUSB: true, observing: true,
        heartbeat: 2_860)
    #expect(active == WakePlan(work: .heartbeat, deadline: 2_860))
    let retry = WakePlan.next(
        enabled: true, lastInventory: 2_000, searchingUSB: true, observing: true,
        heartbeat: 3_910, usbRetry: 3_900)
    #expect(retry == WakePlan(work: .inventory, deadline: 3_900))
    let radio = WakePlan.next(
        enabled: true, lastInventory: 0, searchingUSB: false, observing: true,
        radioRetry: 600, usbRetry: 3_000)
    #expect(radio == WakePlan(work: .inventory, deadline: 600))
}
