import Testing
@testable import TetherCore

@Suite struct LeftBehindPolicyTests {
    @Test func schedulesAfterGraceWindowOncePerEpisodeAndCancelsOnReconnect() {
        var policy = LeftBehindPolicy(enabled: true, graceSeconds: 25)
        // Before ever connecting, unexpected disconnect never alerts
        #expect(policy.onDisconnected(reason: .unexpected, now: 10) == .cancel)

        #expect(policy.onConnected() == .cancel)
        #expect(policy.onDisconnected(reason: .unexpected, now: 100) == .schedule(after: 25))
        #expect(policy.pendingScheduledAt == 125)

        // Duplicate disconnect while pending is ignored
        #expect(policy.onDisconnected(reason: .unexpected, now: 102) == .none)

        // Reconnect before grace window cancels alert
        #expect(policy.onConnected() == .cancel)
        #expect(policy.pendingScheduledAt == nil)

        // Next episode fires and prevents second fire until reconnected
        #expect(policy.onDisconnected(reason: .unexpected, now: 200) == .schedule(after: 25))
        policy.onAlertFired()
        #expect(policy.onDisconnected(reason: .unexpected, now: 250) == .none)
    }

    @Test func suppressesIntentionalAirplaneBtOffAndUnpair() {
        for reason in [
            LeftBehindPolicy.DisconnectReason.manualDisconnect,
            .bluetoothPoweredOff,
            .bluetoothUnauthorized,
            .airplaneMode,
            .unpaired,
        ] {
            var policy = LeftBehindPolicy(enabled: true, graceSeconds: 25)
            _ = policy.onConnected()
            #expect(policy.onDisconnected(reason: reason, now: 50) == .cancel)
            #expect(policy.pendingScheduledAt == nil)
        }

        // Entering airplane mode or turning BT off cancels an already-armed grace countdown
        var active = LeftBehindPolicy(enabled: true, graceSeconds: 25)
        _ = active.onConnected()
        #expect(active.onDisconnected(reason: .unexpected, now: 10) == .schedule(after: 25))
        #expect(active.onSuppressedStateChanged(suppressed: true) == .cancel)
        #expect(active.pendingScheduledAt == nil)
    }
}
