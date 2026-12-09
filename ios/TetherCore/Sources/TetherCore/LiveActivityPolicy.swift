import Foundation

/// Pure throttling and lifecycle policy for the iOS Live Activity & Dynamic Island widget.
/// Keeps updates within ActivityKit budgets while letting urgent events (helper death, eco mode,
/// disconnect/reconnect, hotspot/VPN changes, low battery) through immediately unless CallKit is mid-activation.
public struct LiveActivityPolicy: Equatable, Sendable {
    public struct Snapshot: Equatable, Sendable {
        public var connected: Bool
        public var stale: Bool
        public var sim1Carrier: String
        public var sim1Signal: Int
        public var sim2Carrier: String?
        public var sim2Signal: Int?
        public var batteryPct: Int?
        public var charging: Bool
        public var hotspotOn: Bool
        public var vpnOn: Bool
        public var helperOffline: Bool
        public var ecoActive: Bool

        public init(
            connected: Bool,
            stale: Bool = false,
            sim1Carrier: String,
            sim1Signal: Int,
            sim2Carrier: String? = nil,
            sim2Signal: Int? = nil,
            batteryPct: Int? = nil,
            charging: Bool = false,
            hotspotOn: Bool = false,
            vpnOn: Bool = false,
            helperOffline: Bool = false,
            ecoActive: Bool = false
        ) {
            self.connected = connected
            self.stale = stale
            self.sim1Carrier = sim1Carrier
            self.sim1Signal = sim1Signal
            self.sim2Carrier = sim2Carrier
            self.sim2Signal = sim2Signal
            self.batteryPct = batteryPct
            self.charging = charging
            self.hotspotOn = hotspotOn
            self.vpnOn = vpnOn
            self.helperOffline = helperOffline
            self.ecoActive = ecoActive
        }
    }

    public enum SystemActivityState: Equatable, Sendable {
        case none
        case active
        case stale
        case ended
        case dismissed
    }

    public enum Decision: Equatable, Sendable {
        case skip
        case deferForCallKit
        case update(urgent: Bool)
        case restart
        case end
    }

    public static let defaultMaxActiveDuration: TimeInterval = 8 * 3600

    public let minUpdateInterval: TimeInterval
    public let staleAfterDisconnect: TimeInterval
    public let endAfterDisconnect: TimeInterval
    public let lowBatteryThreshold: Int
    public let maxActiveDuration: TimeInterval

    public private(set) var lastPublished: Snapshot?
    public private(set) var lastPublishedAt: TimeInterval?
    public private(set) var activityStartedAt: TimeInterval?

    public init(
        minUpdateInterval: TimeInterval = 15,
        staleAfterDisconnect: TimeInterval = 60,
        endAfterDisconnect: TimeInterval = 180,
        lowBatteryThreshold: Int = 15,
        maxActiveDuration: TimeInterval = defaultMaxActiveDuration
    ) {
        self.minUpdateInterval = minUpdateInterval
        self.staleAfterDisconnect = staleAfterDisconnect
        self.endAfterDisconnect = endAfterDisconnect
        self.lowBatteryThreshold = lowBatteryThreshold
        self.maxActiveDuration = maxActiveDuration
    }

    public mutating func evaluate(
        next: Snapshot,
        now: TimeInterval,
        callKitActivating: Bool,
        enabled: Bool,
        activityState: SystemActivityState = .active,
        isForeground: Bool = true
    ) -> Decision {
        guard enabled else {
            reset()
            return .end
        }
        let reachedCeiling = activityState == .active && (activityStartedAt.map { now - $0 >= maxActiveDuration } ?? false)
        let expired = activityState == .ended || activityState == .dismissed || activityState == .stale || reachedCeiling
        if expired || activityState == .none {
            let hadBanner = activityState != .none
            if !next.connected || next.stale {
                reset()
                return hadBanner ? .end : .skip
            }
            if callKitActivating { return .deferForCallKit }
            guard isForeground else {
                reset()
                return hadBanner ? .end : .skip
            }
            lastPublished = next
            lastPublishedAt = now
            activityStartedAt = now
            return .restart
        }

        guard let prev = lastPublished else {
            if callKitActivating { return .deferForCallKit }
            lastPublished = next
            lastPublishedAt = now
            activityStartedAt = activityStartedAt ?? now
            return .update(urgent: true)
        }
        guard next != prev else { return .skip }
        if callKitActivating { return .deferForCallKit }

        let urgent = next.connected != prev.connected ||
            next.stale != prev.stale ||
            next.helperOffline != prev.helperOffline ||
            next.ecoActive != prev.ecoActive ||
            next.hotspotOn != prev.hotspotOn ||
            next.vpnOn != prev.vpnOn ||
            next.charging != prev.charging ||
            ((next.batteryPct ?? 100) <= lowBatteryThreshold && (prev.batteryPct ?? 100) > lowBatteryThreshold)

        if !urgent, let lastAt = lastPublishedAt, now - lastAt < minUpdateInterval {
            return .skip
        }
        lastPublished = next
        lastPublishedAt = now
        activityStartedAt = activityStartedAt ?? now
        return .update(urgent: urgent)
    }

    public mutating func reset() {
        lastPublished = nil
        lastPublishedAt = nil
        activityStartedAt = nil
    }
}
