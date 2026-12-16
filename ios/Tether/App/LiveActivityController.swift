import ActivityKit
import Foundation
import TetherCore

/// Coordinates ActivityKit Live Activity & Dynamic Island updates from connection, status, and telemetry state.
@MainActor
final class LiveActivityController {
    private var policy = LiveActivityPolicy()
    private(set) var callKitActivating = false
    private var userEnabled = true
    private var lastIsForeground = true
    private var deferredArgs: (connected: Bool, deviceName: String, status: StatusBody?, telemetry: TelemetryState?, net: NetState?, isForeground: Bool)?
    var hasDeferredUpdate: Bool { deferredArgs != nil }
    #if DEBUG
    var testSystemState: LiveActivityPolicy.SystemActivityState = .active
    var testSink: ((LiveActivityPolicy.Decision, LiveActivityPolicy.Snapshot) -> Void)?
    #endif
    private var staleTask: Task<Void, Never>?
    private var endTask: Task<Void, Never>?

    static var isEnabledInBuild: Bool {
        let raw = Bundle.main.object(forInfoDictionaryKey: "TetherLiveActivitiesEnabled")
        if let b = raw as? Bool { return b }
        if let s = raw as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            return trimmed != "NO" && trimmed != "FALSE" && trimmed != "0" && !trimmed.isEmpty
        }
        return true
    }

    var isAvailableOnDevice: Bool {
        guard Self.isEnabledInBuild, !AppModel.runningTests else { return false }
        if #available(iOS 16.1, *) {
            return ActivityAuthorizationInfo().areActivitiesEnabled
        }
        return false
    }

    func setCallKitActivating(_ active: Bool) {
        guard callKitActivating != active else { return }
        callKitActivating = active
        LinkJournal.shared.add("live-activity: callKitActivating=\(active)")
        if !active, let args = deferredArgs {
            deferredArgs = nil
            LinkJournal.shared.add("live-activity: flushing deferred update")
            update(
                connected: args.connected,
                deviceName: args.deviceName,
                status: args.status,
                telemetry: args.telemetry,
                net: args.net,
                userEnabled: userEnabled,
                isForeground: args.isForeground
            )
        }
    }

    func update(
        connected: Bool,
        deviceName: String,
        status: StatusBody?,
        telemetry: TelemetryState?,
        net: NetState?,
        userEnabled: Bool,
        isForeground: Bool = true,
        now: TimeInterval = Date().timeIntervalSinceReferenceDate
    ) {
        self.userEnabled = userEnabled
        self.lastIsForeground = isForeground
        #if DEBUG
        if AppModel.runningTests {
            guard let sink = testSink else { return }
            let snapshot = Self.makeSnapshot(connected: connected, stale: false, status: status, telemetry: telemetry, net: net)
            let decision = policy.evaluate(
                next: snapshot,
                now: now,
                callKitActivating: callKitActivating,
                enabled: userEnabled,
                activityState: testSystemState,
                isForeground: isForeground
            )
            if case .deferForCallKit = decision {
                deferredArgs = (connected, deviceName, status, telemetry, net, isForeground)
            }
            sink(decision, snapshot)
            return
        }
        #endif
        guard Self.isEnabledInBuild, !AppModel.runningTests else { return }
        guard #available(iOS 16.1, *) else { return }

        let systemState = currentSystemState()
        if connected {
            cancelDisconnectTimers()
        } else if policy.lastPublished != nil || systemState != .none {
            scheduleDisconnectTimers(deviceName: deviceName, status: status, telemetry: telemetry, net: net)
        } else {
            // Do not start a brand-new Live Activity while already disconnected.
            return
        }

        let snapshot = Self.makeSnapshot(connected: connected, stale: false, status: status, telemetry: telemetry, net: net)
        let allowed = userEnabled && ActivityAuthorizationInfo().areActivitiesEnabled
        switch policy.evaluate(
            next: snapshot,
            now: now,
            callKitActivating: callKitActivating,
            enabled: allowed,
            activityState: systemState,
            isForeground: isForeground
        ) {
        case .skip:
            break
        case .deferForCallKit:
            deferredArgs = (connected, deviceName, status, telemetry, net, isForeground)
            LinkJournal.shared.add("live-activity: deferred (callKitActivating)")
        case .update(let urgent):
            let name = deviceName.isEmpty ? "Android" : deviceName
            LinkJournal.shared.add("live-activity: update (urgent=\(urgent))")
            Task { [weak self] in
                await self?.publish(deviceName: name, snapshot: snapshot)
            }
        case .restart:
            let name = deviceName.isEmpty ? "Android" : deviceName
            LinkJournal.shared.add("live-activity: restart")
            Task { [weak self] in
                await self?.restart(deviceName: name, snapshot: snapshot)
            }
        case .end:
            cancelDisconnectTimers()
            LinkJournal.shared.add("live-activity: end")
            Task { [weak self] in
                await self?.endAllAsync()
            }
        }
    }

    func endAll() {
        cancelDisconnectTimers()
        deferredArgs = nil
        callKitActivating = false
        #if DEBUG
        testSink = nil
        testSystemState = .active
        #endif
        policy.reset()
        guard Self.isEnabledInBuild, !AppModel.runningTests else { return }
        guard #available(iOS 16.1, *) else { return }
        Task { [weak self] in
            await self?.endAllAsync()
        }
    }

    // MARK: - Helpers

    static func makeSnapshot(
        connected: Bool,
        stale: Bool,
        status: StatusBody?,
        telemetry: TelemetryState?,
        net: NetState?
    ) -> LiveActivityPolicy.Snapshot {
        let sim1Carrier: String
        let sim1Signal: Int
        let sim2Carrier: String?
        let sim2Signal: Int?

        if let tSims = telemetry?.sims, !tSims.isEmpty {
            let sorted = tSims.sorted { $0.sl < $1.sl }
            let s1 = sorted[0]
            let fallback1 = status?.sims.first(where: { $0.slot == s1.sl })?.name ?? "SIM \(s1.sl + 1)"
            sim1Carrier = s1.cr.isEmpty ? fallback1 : s1.cr
            sim1Signal = (s1.sv == nil || s1.sv == "in") ? max(0, min(4, s1.sg)) : 0
            if sorted.count > 1 {
                let s2 = sorted[1]
                let fallback2 = status?.sims.first(where: { $0.slot == s2.sl })?.name ?? "SIM \(s2.sl + 1)"
                sim2Carrier = s2.cr.isEmpty ? fallback2 : s2.cr
                sim2Signal = (s2.sv == nil || s2.sv == "in") ? max(0, min(4, s2.sg)) : 0
            } else {
                sim2Carrier = nil
                sim2Signal = nil
            }
        } else if let sSims = status?.sims, !sSims.isEmpty {
            let sorted = sSims.sorted { $0.slot < $1.slot }
            let s1 = sorted[0]
            sim1Carrier = s1.carrier.isEmpty ? s1.name : s1.carrier
            sim1Signal = s1.hasService ? max(0, min(4, s1.signal)) : 0
            if sorted.count > 1 {
                let s2 = sorted[1]
                sim2Carrier = s2.carrier.isEmpty ? s2.name : s2.carrier
                sim2Signal = s2.hasService ? max(0, min(4, s2.signal)) : 0
            } else {
                sim2Carrier = nil
                sim2Signal = nil
            }
        } else {
            sim1Carrier = "SIM"
            sim1Signal = 0
            sim2Carrier = nil
            sim2Signal = nil
        }

        let helperOffline: Bool
        if let hlp = telemetry?.hlp {
            helperOffline = (hlp != .alive)
        } else if let state = status?.helper.state {
            helperOffline = (state != "running")
        } else {
            helperOffline = false
        }

        return LiveActivityPolicy.Snapshot(
            connected: connected,
            stale: stale,
            sim1Carrier: sim1Carrier,
            sim1Signal: sim1Signal,
            sim2Carrier: sim2Carrier,
            sim2Signal: sim2Signal,
            batteryPct: telemetry?.bat ?? status?.battery,
            charging: telemetry?.chg ?? status?.charging ?? false,
            hotspotOn: telemetry?.hs ?? net?.hotspot ?? false,
            vpnOn: telemetry?.vpn ?? net?.vpn ?? net?.share ?? false,
            helperOffline: helperOffline,
            ecoActive: telemetry?.eco ?? false
        )
    }

    private func cancelDisconnectTimers() {
        staleTask?.cancel()
        staleTask = nil
        endTask?.cancel()
        endTask = nil
    }

    @available(iOS 16.1, *)
    private func scheduleDisconnectTimers(
        deviceName: String,
        status: StatusBody?,
        telemetry: TelemetryState?,
        net: NetState?
    ) {
        guard staleTask == nil, endTask == nil else { return }
        let staleDelay = UInt64(policy.staleAfterDisconnect * 1_000_000_000)
        let endDelay = UInt64(policy.endAfterDisconnect * 1_000_000_000)
        let name = deviceName.isEmpty ? "Android" : deviceName

        staleTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: staleDelay)
            guard !Task.isCancelled, let self else { return }
            let staleSnapshot = Self.makeSnapshot(connected: false, stale: true, status: status, telemetry: telemetry, net: net)
            let allowed = self.userEnabled && ActivityAuthorizationInfo().areActivitiesEnabled
            switch self.policy.evaluate(
                next: staleSnapshot,
                now: Date().timeIntervalSinceReferenceDate,
                callKitActivating: self.callKitActivating,
                enabled: allowed,
                activityState: self.currentSystemState(),
                isForeground: false
            ) {
            case .update:
                await self.publish(deviceName: name, snapshot: staleSnapshot)
            case .end:
                await self.endAllAsync()
            default:
                break
            }
        }

        endTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: endDelay)
            guard !Task.isCancelled, let self else { return }
            self.policy.reset()
            await self.endAllAsync()
        }
    }

    @available(iOS 16.1, *)
    private func currentSystemState() -> LiveActivityPolicy.SystemActivityState {
        let activities = Activity<TetherActivityAttributes>.activities
        guard !activities.isEmpty else { return .none }
        var hasStale = false
        var hasEnded = false
        var hasDismissed = false
        for activity in activities {
            switch activity.activityState {
            case .active:
                return .active
            case .ended:
                hasEnded = true
            case .dismissed:
                hasDismissed = true
            default:
                if #available(iOS 16.2, *), activity.activityState == .stale {
                    hasStale = true
                } else {
                    hasEnded = true
                }
            }
        }
        if hasStale { return .stale }
        if hasEnded { return .ended }
        if hasDismissed { return .dismissed }
        return .none
    }

    @available(iOS 16.1, *)
    private func contentState(from snapshot: LiveActivityPolicy.Snapshot) -> TetherActivityAttributes.ContentState {
        TetherActivityAttributes.ContentState(
            connected: snapshot.connected,
            stale: snapshot.stale,
            sim1Carrier: snapshot.sim1Carrier,
            sim1Signal: snapshot.sim1Signal,
            sim2Carrier: snapshot.sim2Carrier,
            sim2Signal: snapshot.sim2Signal,
            batteryPct: snapshot.batteryPct,
            charging: snapshot.charging,
            hotspotOn: snapshot.hotspotOn,
            vpnOn: snapshot.vpnOn,
            helperOffline: snapshot.helperOffline,
            ecoActive: snapshot.ecoActive
        )
    }

    @available(iOS 16.1, *)
    private func publish(deviceName: String, snapshot: LiveActivityPolicy.Snapshot) async {
        let state = contentState(from: snapshot)
        if let existing = Activity<TetherActivityAttributes>.activities.first(where: { $0.activityState == .active }) {
            if #available(iOS 16.2, *) {
                let staleAt = snapshot.stale ? Date() : Date().addingTimeInterval(policy.endAfterDisconnect)
                await existing.update(ActivityContent(state: state, staleDate: staleAt))
            } else {
                await existing.update(using: state)
            }
            return
        }
        await requestActivity(deviceName: deviceName, snapshot: snapshot)
    }

    @available(iOS 16.1, *)
    private func restart(deviceName: String, snapshot: LiveActivityPolicy.Snapshot) async {
        await endAllAsync()
        await requestActivity(deviceName: deviceName, snapshot: snapshot)
    }

    @available(iOS 16.1, *)
    private func requestActivity(deviceName: String, snapshot: LiveActivityPolicy.Snapshot) async {
        guard !snapshot.stale, snapshot.connected, lastIsForeground else { return }
        let state = contentState(from: snapshot)
        let attrs = TetherActivityAttributes(deviceName: deviceName)
        do {
            if #available(iOS 16.2, *) {
                let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(policy.endAfterDisconnect))
                _ = try Activity.request(attributes: attrs, content: content, pushType: nil)
            } else {
                _ = try Activity.request(attributes: attrs, contentState: state, pushType: nil)
            }
        } catch {
            policy.reset()
            NSLog("[live-activity] start failed: %@", "\(error)")
        }
    }

    @available(iOS 16.1, *)
    private func endAllAsync() async {
        for activity in Activity<TetherActivityAttributes>.activities {
            if #available(iOS 16.2, *) {
                await activity.end(nil, dismissalPolicy: .immediate)
            } else {
                await activity.end(dismissalPolicy: .immediate)
            }
        }
    }
}
