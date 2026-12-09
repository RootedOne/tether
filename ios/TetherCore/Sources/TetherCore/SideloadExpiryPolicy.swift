import Foundation

/// Pure calculator for 7-day free Apple ID (SideStore / AltStore) sideload refresh reminders.
/// Suppresses alerts on TrollStore installs, App Store / release builds without an expiring profile,
/// and paid developer certificates valid longer than 30 days.
public enum SideloadExpiryPolicy {
    public enum SigningKind: Equatable, Sendable {
        case freeSideload(expiry: Date)
        case paidCertificate(expiry: Date)
        case trollStore
        case unsignedDev(installDate: Date)
    }

    public struct Reminder: Equatable, Sendable {
        public let identifier: String
        public let dayIndex: Int
        public let fireAt: Date
        public let daysRemaining: Int
    }

    public static let sideloadWindowSeconds: TimeInterval = 7 * 86_400
    /// Certificates valid longer than 30 days are paid 1-year profiles; skip 7-day nags.
    public static let paidCertThresholdSeconds: TimeInterval = 30 * 86_400

    public static func classify(
        provisionExpiry: Date?,
        installDate: Date,
        isTrollStore: Bool = false,
        allowInstallFallback: Bool = true,
        now: Date = Date()
    ) -> SigningKind? {
        if isTrollStore { return .trollStore }
        if let provisionExpiry {
            if provisionExpiry.timeIntervalSince(now) > paidCertThresholdSeconds {
                return .paidCertificate(expiry: provisionExpiry)
            }
            return .freeSideload(expiry: provisionExpiry)
        }
        return allowInstallFallback ? .unsignedDev(installDate: installDate) : nil
    }

    public static func effectiveExpiry(
        provisionExpiry: Date?,
        installDate: Date,
        isTrollStore: Bool = false,
        allowInstallFallback: Bool = true,
        now: Date = Date()
    ) -> (date: Date, isEstimated: Bool)? {
        switch classify(
            provisionExpiry: provisionExpiry,
            installDate: installDate,
            isTrollStore: isTrollStore,
            allowInstallFallback: allowInstallFallback,
            now: now
        ) {
        case .freeSideload(let expiry), .paidCertificate(let expiry):
            return (expiry, false)
        case .unsignedDev(let install):
            return (install.addingTimeInterval(sideloadWindowSeconds), true)
        case .trollStore, nil:
            return nil
        }
    }

    public static func reminders(
        provisionExpiry: Date?,
        installDate: Date,
        isTrollStore: Bool = false,
        allowInstallFallback: Bool = true,
        now: Date = Date()
    ) -> [Reminder] {
        guard let kind = classify(
            provisionExpiry: provisionExpiry,
            installDate: installDate,
            isTrollStore: isTrollStore,
            allowInstallFallback: allowInstallFallback,
            now: now
        ) else {
            return []
        }

        let expiry: Date
        switch kind {
        case .freeSideload(let date):
            expiry = date
        case .unsignedDev(let install):
            expiry = install.addingTimeInterval(sideloadWindowSeconds)
        case .paidCertificate, .trollStore:
            return []
        }

        let remaining = expiry.timeIntervalSince(now)
        guard remaining > 0 else { return [] }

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
