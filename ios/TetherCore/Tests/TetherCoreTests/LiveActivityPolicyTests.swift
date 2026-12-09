import Foundation
import Testing
@testable import TetherCore

@Suite struct LiveActivityPolicyTests {
    @Test func throttlesRoutineTicksAllowsUrgentAndDefersDuringCallKit() {
        var policy = LiveActivityPolicy(minUpdateInterval: 15, lowBatteryThreshold: 15)
        let s1 = LiveActivityPolicy.Snapshot(
            connected: true, sim1Carrier: "IR-MCI", sim1Signal: 4,
            batteryPct: 80, charging: false, hotspotOn: true, vpnOn: false, helperOffline: false, ecoActive: false
        )

        // First publish succeeds
        #expect(policy.evaluate(next: s1, now: 0, callKitActivating: false, enabled: true) == .update(urgent: true))
        // Identical state is skipped
        #expect(policy.evaluate(next: s1, now: 20, callKitActivating: false, enabled: true) == .skip)

        // Routine battery tick inside 15s throttle is skipped
        let s2 = LiveActivityPolicy.Snapshot(
            connected: true, sim1Carrier: "IR-MCI", sim1Signal: 4,
            batteryPct: 79, charging: false, hotspotOn: true, vpnOn: false, helperOffline: false, ecoActive: false
        )
        #expect(policy.evaluate(next: s2, now: 5, callKitActivating: false, enabled: true) == .skip)

        // Routine tick after 15s updates
        #expect(policy.evaluate(next: s2, now: 16, callKitActivating: false, enabled: true) == .update(urgent: false))

        // Helper dies 2s later -> bypasses throttle, UNLESS CallKit is mid-activation
        let s3 = LiveActivityPolicy.Snapshot(
            connected: true, sim1Carrier: "IR-MCI", sim1Signal: 4,
            batteryPct: 79, charging: false, hotspotOn: true, vpnOn: false, helperOffline: true, ecoActive: false
        )
        #expect(policy.evaluate(next: s3, now: 18, callKitActivating: true, enabled: true) == .deferForCallKit)
        #expect(policy.evaluate(next: s3, now: 18, callKitActivating: false, enabled: true) == .update(urgent: true))

        // Disabled -> ends cleanly
        #expect(policy.evaluate(next: s3, now: 20, callKitActivating: false, enabled: false) == .end)
    }

    @Test func restartsAfterEightHourCeilingAndSystemExpiryWithoutStaleBanners() {
        var policy = LiveActivityPolicy(minUpdateInterval: 15, maxActiveDuration: 8 * 3600)
        let s = LiveActivityPolicy.Snapshot(
            connected: true, sim1Carrier: "Irancell", sim1Signal: 3,
            batteryPct: 75, charging: false, hotspotOn: false, vpnOn: true, helperOffline: false, ecoActive: false
        )

        // Fresh launch in foreground starts activity cleanly via .restart
        #expect(policy.evaluate(next: s, now: 100, callKitActivating: false, enabled: true, activityState: .none, isForeground: true) == .restart)
        #expect(policy.activityStartedAt == 100)

        // Within 8h window with identical state -> skipped
        #expect(policy.evaluate(next: s, now: 100 + 7 * 3600, callKitActivating: false, enabled: true, activityState: .active, isForeground: false) == .skip)

        // Past 8h ceiling while in background -> ends expired banner instead of throwing background Activity.request
        let bgCeiling = policy.evaluate(next: s, now: 100 + 8 * 3600, callKitActivating: false, enabled: true, activityState: .active, isForeground: false)
        #expect(bgCeiling == .end)
        #expect(policy.activityStartedAt == nil)

        // Next foreground entry -> restarts fresh even when snapshot is unchanged
        let restartTime: TimeInterval = 100 + 8 * 3600 + 120
        let fgRestart = policy.evaluate(next: s, now: restartTime, callKitActivating: false, enabled: true, activityState: .ended, isForeground: true)
        #expect(fgRestart == .restart)
        #expect(policy.activityStartedAt == restartTime)

        // If iOS ended/dismissed early (e.g., user swiped off Dynamic Island or 8h OS kill), foreground resumes cleanly unless CallKit is activating
        #expect(policy.evaluate(next: s, now: 100 + 9 * 3600, callKitActivating: true, enabled: true, activityState: .dismissed, isForeground: true) == .deferForCallKit)
        #expect(policy.evaluate(next: s, now: 100 + 9 * 3600 + 2, callKitActivating: false, enabled: true, activityState: .dismissed, isForeground: true) == .restart)
    }
}
