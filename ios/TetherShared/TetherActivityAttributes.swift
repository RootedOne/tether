import ActivityKit
import Foundation

@available(iOS 16.1, *)
public struct TetherActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable, Sendable {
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

    public var deviceName: String

    public init(deviceName: String) {
        self.deviceName = deviceName
    }
}
