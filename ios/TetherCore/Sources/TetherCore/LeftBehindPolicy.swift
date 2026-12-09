import Foundation

/// Pure debounce and suppression state machine for the Left-Behind pocket alert.
/// Fires once per unexpected BLE disconnect lasting past `graceSeconds`, and cancels/suppresses
/// alerts on reconnect, manual disconnect, Airplane Mode, Bluetooth powered off, or unpairing.
public struct LeftBehindPolicy: Equatable, Sendable {
    public static let graceChoices: [TimeInterval] = [15, 25, 45, 60]

    public var enabled: Bool
    public var graceSeconds: TimeInterval

    public private(set) var hasBeenConnected: Bool = false
    public private(set) var isConnected: Bool = false
    public private(set) var pendingScheduledAt: TimeInterval?
    public private(set) var firedThisEpisode: Bool = false

    public enum DisconnectReason: Equatable, Sendable {
        case unexpected
        case manualDisconnect
        case bluetoothPoweredOff
        case bluetoothUnauthorized
        case airplaneMode
        case unpaired
    }

    public enum Action: Equatable, Sendable {
        case none
        case schedule(after: TimeInterval)
        case cancel
    }

    public init(enabled: Bool = true, graceSeconds: TimeInterval = 25) {
        self.enabled = enabled
        self.graceSeconds = max(5, graceSeconds)
    }

    public mutating func onConnected() -> Action {
        hasBeenConnected = true
        isConnected = true
        firedThisEpisode = false
        if pendingScheduledAt != nil {
            pendingScheduledAt = nil
            return .cancel
        }
        return .cancel
    }

    public mutating func onDisconnected(reason: DisconnectReason, now: TimeInterval = 0) -> Action {
        isConnected = false
        guard enabled, hasBeenConnected else {
            pendingScheduledAt = nil
            return .cancel
        }
        guard reason == .unexpected else {
            pendingScheduledAt = nil
            return .cancel
        }
        guard !firedThisEpisode else { return .none }
        guard pendingScheduledAt == nil else { return .none }
        pendingScheduledAt = now + graceSeconds
        return .schedule(after: graceSeconds)
    }

    public mutating func onSuppressedStateChanged(suppressed: Bool) -> Action {
        guard suppressed else { return .none }
        pendingScheduledAt = nil
        return .cancel
    }

    public mutating func onAlertFired() {
        pendingScheduledAt = nil
        firedThisEpisode = true
    }

    public mutating func resetPairing() {
        hasBeenConnected = false
        isConnected = false
        pendingScheduledAt = nil
        firedThisEpisode = false
    }
}
