import Foundation

/// Pure calculator for 7-day free Apple ID (SideStore / AltStore) sideload refresh reminders.
public enum SideloadExpiryPolicy {
    public struct Reminder: Equatable, Sendable {
        public let identifier: String
        public let dayIndex: Int
        public let fireAt: Date
        public let daysRemaining: Int
    }

    public static let sideloadWindowSeconds: TimeInterval = 7 * 86_400
    /// Certificates valid longer than 30 days are paid 1-year profiles; skip 7-day nags.
    public static let paidCertThresholdSeconds: TimeInterval = 30 * 86_400

    public static func effectiveExpiry(provisionExpiry: Date?, installDate: Date) -> (date: Date, isEstimated: Bool) {
        if let provisionExpiry { return (provisionExpiry, false) }
        return (installDate.addingTimeInterval(sideloadWindowSeconds), true)
    }

    public static func reminders(
        provisionExpiry: Date?,
        installDate: Date,
        now: Date = Date()
    ) -> [Reminder] {
        let (expiry, _) = effectiveExpiry(provisionExpiry: provisionExpiry, installDate: installDate)
        let remaining = expiry.timeIntervalSince(now)
        guard remaining > 0, remaining <= paidCertThresholdSeconds else { return [] }

        let offsets: [(id: String, day: Int, beforeExpiry: TimeInterval, daysLeft: Int)] = [
            ("sideload-expiry-day5", 5, 2 * 86_400, 2),
            ("sideload-expiry-day6", 6, 1 * 86_400, 1),
        ]
        return offsets.compactMap { entry in
            let fire = expiry.addingTimeInterval(-entry.beforeExpiry)
            guard fire > now else { return nil }
            return Reminder(identifier: entry.id, dayIndex: entry.day, fireAt: fire, daysRemaining: entry.daysLeft)
        }
    }
}
