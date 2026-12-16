import AVFoundation
import CallKit
import XCTest
@_spi(TetherApp) import TetherCore
@testable import Tether

/// CallKit's provider callbacks (#15): they arrive on the main queue in CallKit's order and must take effect right
/// there. Wrapped in a Task each, a didDeactivate could run before the didActivate that came first.
@MainActor
final class CallControllerTests: XCTestCase {
    var m: AppModel { AppModel.shared }
    private var session: AVAudioSession { AVAudioSession.sharedInstance() }

    override func setUp() async throws {
        await MainActor.run {
            AppModel.shared.resetForTests()
            let c = AppModel.shared.calls
            c.providerDidReset(c.provider)
        }
    }

    func testSessionCallbacksTakeEffectAtOnceAndInOrder() {
        let c = m.calls
        let p = c.provider
        XCTAssertFalse(c.audioSessionActive)
        c.provider(p, didActivate: session)
        XCTAssertTrue(c.audioSessionActive, "applied before the callback returns, not in a later Task")
        c.provider(p, didDeactivate: session)
        XCTAssertFalse(c.audioSessionActive)
        // A quick deactivate / activate pair (a second call taking over the session) ends active.
        c.provider(p, didDeactivate: session)
        c.provider(p, didActivate: session)
        XCTAssertTrue(c.audioSessionActive)
        c.providerDidReset(p)
        XCTAssertFalse(c.audioSessionActive, "a reset forgets the session")
        XCTAssertNil(m.callScreen)
    }

    func testLostProviderMatchesUnknownCallProviderOnly() {
        let unknown = NSError(domain: CXErrorDomainRequestTransaction,
                              code: CXErrorCodeRequestTransactionError.Code.unknownCallProvider.rawValue)
        let empty = NSError(domain: CXErrorDomainRequestTransaction,
                            code: CXErrorCodeRequestTransactionError.Code.emptyTransaction.rawValue)
        let other = NSError(domain: NSCocoaErrorDomain,
                            code: CXErrorCodeRequestTransactionError.Code.unknownCallProvider.rawValue)
        XCTAssertTrue(CallController.lostProvider(unknown))
        XCTAssertFalse(CallController.lostProvider(empty))
        XCTAssertFalse(CallController.lostProvider(other))
    }

    func testRebuildCallKitReplacesProviderAndIgnoresStaleCallbacks() {
        let c = m.calls
        let old = c.provider
        c.rebuildCallKit("test")
        XCTAssertTrue(c.provider !== old, "idle rebuild replaces the provider")

        // A retried outgoing call already has its call screen and active session on the new provider:
        // a late providerDidReset or didDeactivate from the invalidated old provider must not wipe it out.
        let newProvider = c.provider
        m.callScreen = CallScreen(uuid: UUID(), number: "+10000000001", name: nil, state: "dialing", incoming: false, sub: nil)
        c.provider(newProvider, didActivate: session)
        XCTAssertTrue(c.audioSessionActive)

        c.provider(old, didDeactivate: session)
        c.providerDidReset(old)
        XCTAssertTrue(c.audioSessionActive, "stale provider callbacks are ignored")
        XCTAssertNotNil(m.callScreen, "stale providerDidReset does not clear the new call screen")
    }

    func testRebuildCallKitDefersWhileCallIsActiveAndRunsAfterLinkLost() {
        let c = m.calls
        let before = c.provider
        c.handle(CallInfo(cid: "c1", num: "+10000000001", name: nil, state: "active", dir: "out", sub: nil, since: nil, cause: nil, hold: true, elsewhere: nil, at: nil))
        c.rebuildCallKit("during call")
        XCTAssertTrue(c.provider === before, "rebuild waits while a call is up")

        c.linkLost()
        XCTAssertTrue(c.provider !== before, "pending rebuild runs once linkLost clears all calls")
    }

    private func call(_ state: String, tone: String? = nil, dir: String = "out", cid: String = "c1") -> CallInfo {
        CallInfo(cid: cid, num: "+10000000001", state: state, dir: dir, cause: tone == "busy" ? "BUSY" : nil, hold: true, tone: tone)
    }

    /// A dialed call that ends busy: the call screen says "Busy" and the tone plays for CallEndTone.seconds, then the
    /// call ends (CallKit is told after the tone).
    func testBusyToneKeepsTheCallForThreeSecondsThenEnds() async throws {
        let c = m.calls
        c.handle(call("dialing"))
        c.handle(call("ended", tone: "busy"))
        XCTAssertEqual(m.callScreen?.state, "ended")
        XCTAssertEqual(m.callScreen?.endTone, .busy)
        XCTAssertEqual(m.audio.endTone, .busy)
        XCTAssertFalse(m.audio.ringback, "the ringback gives way to the tone")
        try await Task.sleep(nanoseconds: UInt64((CallEndTone.seconds + 0.5) * 1e9))
        XCTAssertNil(m.callScreen, "the call ended after the tone")
        XCTAssertNil(m.audio.endTone)
    }

    func testEndingDuringTheToneStopsItAtOnce() {
        let c = m.calls
        c.handle(call("active"))
        c.handle(call("ended", tone: "congestion"))
        guard let uuid = m.callScreen?.uuid else { return XCTFail("no call screen") }
        XCTAssertEqual(m.callScreen?.endTone, .congestion)
        c.end(uuid)
        XCTAssertNil(m.callScreen)
        XCTAssertNil(m.audio.endTone)
    }

    /// Calls are in the Phone app's Recents unless the owner switched that off (as a SIM's calls are; 2026-12-01).
    func testCallsInPhoneRecentsByDefault() {
        let d = UserDefaults.standard, key = CallController.phoneRecentsKey
        let saved = d.object(forKey: key)
        defer { if let saved { d.set(saved, forKey: key) } else { d.removeObject(forKey: key) } }
        d.removeObject(forKey: key)
        XCTAssertTrue(CallController.callsInPhoneRecents, "on when never set")
        d.set(false, forKey: key)
        XCTAssertFalse(CallController.callsInPhoneRecents, "an owner's off is kept")
        m.calls.applyRecentsSetting()
        XCTAssertFalse(m.calls.provider.configuration.includesCallsInRecents)
        d.set(true, forKey: key)
        m.calls.applyRecentsSetting()
        XCTAssertTrue(m.calls.provider.configuration.includesCallsInRecents)
    }

    func testANewCallStopsTheTone() {
        let c = m.calls
        c.handle(call("active"))
        c.handle(call("ended", tone: "busy"))
        c.handle(call("ringing", dir: "in", cid: "c2"))
        XCTAssertNil(m.audio.endTone)
        XCTAssertNotEqual(m.callScreen?.state, "ended")
    }

    func testNoToneEndsAtOnce() {
        let c = m.calls
        c.handle(call("active"))
        c.handle(call("ended", tone: "ended"))
        XCTAssertNil(m.callScreen)
        XCTAssertNil(m.audio.endTone)
    }

    func testMissedAndRemotelyEndedIncomingCallClearsLiveActivityDeferral() {
        let c = m.calls
        let la = m.liveActivity
        var seen: [(LiveActivityPolicy.Decision, Int?)] = []
        la.testSink = { decision, snapshot in seen.append((decision, snapshot.batteryPct)) }
        defer { la.endAll() }

        // Incoming ring begins deferral; a telemetry update during CallKit reporting is deferred.
        c.handle(call("ringing", dir: "in", cid: "c-miss"))
        XCTAssertTrue(la.callKitActivating)
        la.update(connected: true, deviceName: "Android", status: nil, telemetry: TelemetryState(bat: 61), net: nil, userEnabled: true)
        XCTAssertEqual(seen.last?.0, .deferForCallKit)
        XCTAssertTrue(la.hasDeferredUpdate)

        // Remote hangup (missed call) clears deferral and immediately flushes the queued update.
        c.handle(call("ended", dir: "in", cid: "c-miss"))
        XCTAssertFalse(la.callKitActivating)
        XCTAssertFalse(la.hasDeferredUpdate)
        XCTAssertEqual(seen.last?.0, .update(urgent: true))
        XCTAssertEqual(seen.last?.1, 61)
    }

    func testAnsweredBeforeActivateElsewhereAndLinkLostClearLiveActivityDeferral() {
        let c = m.calls
        let la = m.liveActivity
        var seen: [(LiveActivityPolicy.Decision, Int?)] = []
        la.testSink = { decision, snapshot in seen.append((decision, snapshot.batteryPct)) }
        defer { la.endAll() }

        // 1. Answered before CallKit activates audio, then remotely ended.
        la.setCallKitActivating(true)
        c.handle(call("ringing", dir: "in", cid: "c-ans"))
        let uuid = try! XCTUnwrap(m.callScreen?.uuid)
        c.performAnswer(uuid)
        XCTAssertTrue(la.callKitActivating)
        la.update(connected: true, deviceName: "Android", status: nil, telemetry: TelemetryState(bat: 52), net: nil, userEnabled: true)
        XCTAssertTrue(la.hasDeferredUpdate)
        c.handle(call("ended", dir: "in", cid: "c-ans"))
        XCTAssertFalse(la.callKitActivating)
        XCTAssertFalse(la.hasDeferredUpdate)
        XCTAssertEqual(seen.last?.1, 52)

        // 2. Answered elsewhere while ringing clears deferral.
        c.handle(call("ringing", dir: "in", cid: "c-else"))
        la.setCallKitActivating(true)
        la.update(connected: true, deviceName: "Android", status: nil, telemetry: TelemetryState(bat: 43, eco: true), net: nil, userEnabled: true)
        c.handle(CallInfo(cid: "c-else", num: "+10000000001", name: nil, state: "active", dir: "in", sub: nil, since: nil, cause: nil, hold: true, elsewhere: true, at: "iPad"))
        XCTAssertFalse(la.callKitActivating)
        XCTAssertFalse(la.hasDeferredUpdate)

        // 3. Link lost during active deferral clears deferral.
        la.setCallKitActivating(true)
        la.update(connected: false, deviceName: "Android", status: nil, telemetry: TelemetryState(bat: 42), net: nil, userEnabled: true)
        c.linkLost()
        XCTAssertFalse(la.callKitActivating)
        XCTAssertFalse(la.hasDeferredUpdate)
    }

    func testLiveActivitySnapshotZeroesSignalForOutOfServiceParity() {
        let helper = HelperInfo(state: "running", up: true, down: true)
        for state in ["none", "out", "emergency", "off"] {
            let status = StatusBody(
                device: "Android", battery: 80, charging: false,
                sims: [SimInfo(slot: 0, sub: 1, name: "SIM 1", carrier: "MCI", signal: 4, service: state)],
                defaultSub: 1, dialer: true, helper: helper, wifi: true, adbWifi: true
            )
            let fromStatus = LiveActivityController.makeSnapshot(connected: true, stale: false, status: status, telemetry: nil, net: nil)
            XCTAssertEqual(fromStatus.sim1Signal, 0, "status service=\(state) must show 0 bars")

            let telemetry = TelemetryState(sims: [SimTelemetry(sl: 0, sg: 4, cr: "MCI", sv: state == "none" ? "out" : state)])
            let fromTelemetry = LiveActivityController.makeSnapshot(connected: true, stale: false, status: status, telemetry: telemetry, net: nil)
            XCTAssertEqual(fromTelemetry.sim1Signal, 0, "telemetry sv=\(state) must show 0 bars")
        }

        let inStatus = StatusBody(
            device: "Android", battery: 80, charging: false,
            sims: [SimInfo(slot: 0, sub: 1, name: "SIM 1", carrier: "MCI", signal: 3, service: "in")],
            defaultSub: 1, dialer: true, helper: helper, wifi: true, adbWifi: true
        )
        let inTelemetry = TelemetryState(sims: [SimTelemetry(sl: 0, sg: 3, cr: "MCI", sv: "in")])
        XCTAssertEqual(LiveActivityController.makeSnapshot(connected: true, stale: false, status: inStatus, telemetry: nil, net: nil).sim1Signal, 3)
        XCTAssertEqual(LiveActivityController.makeSnapshot(connected: true, stale: false, status: inStatus, telemetry: inTelemetry, net: nil).sim1Signal, 3)
    }
}
