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
}
