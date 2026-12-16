import Foundation

/// Presets and validation for scheduled SMS messages (`sms.schedule` / `sms.unschedule` / `sms.scheduled`).
/// Mirrors `android/app`'s `Scheduled.invalid` bounds so iOS prevents invalid requests before sending.
public enum ScheduleValidator {
    public static let minLeadSeconds: TimeInterval = 60
    public static let maxLeadSeconds: TimeInterval = 400 * 24 * 3600
    public static let maxBodyLength: Int = 5_000
    public static let maxPending: Int = 50

    public enum Problem: Equatable, Sendable {
        case emptyRecipient
        case emptyBody
        case bodyTooLong
        case inPast
        case tooFar
        case queueFull
    }

    public static func validate(
        to: String,
        body: String,
        at: Date,
        now: Date = Date(),
        pendingCount: Int = 0
    ) -> Problem? {
        if to.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .emptyRecipient }
        if body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .emptyBody }
        if body.utf16.count > maxBodyLength { return .bodyTooLong }
        if pendingCount >= maxPending { return .queueFull }
        let lead = at.timeIntervalSince(now)
        if lead < minLeadSeconds { return .inPast }
        if lead > maxLeadSeconds { return .tooFar }
        return nil
    }
}

public enum ScheduleTimes {
    public struct Preset: Identifiable, Equatable, Sendable {
        public let id: String
        public let titleKey: String
        public let date: Date
    }

    /// Standard quick presets matching Android client: in 1 hour, tonight 20:00 (when future), tomorrow 09:00.
    public static func presets(from now: Date = Date(), calendar: Calendar = .current) -> [Preset] {
        var out: [Preset] = []
        let inOneHour = now.addingTimeInterval(3600)
        out.append(Preset(id: "1h", titleKey: "In 1 hour", date: roundedMinute(inOneHour, calendar: calendar)))

        if let tonight = calendar.date(bySettingHour: 20, minute: 0, second: 0, of: now),
           tonight.timeIntervalSince(now) >= ScheduleValidator.minLeadSeconds {
            out.append(Preset(id: "tonight", titleKey: "Tonight 20:00", date: tonight))
        }
        if let tomorrowBase = calendar.date(byAdding: .day, value: 1, to: now),
           let tomorrowMorning = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrowBase) {
            out.append(Preset(id: "tomorrow", titleKey: "Tomorrow 09:00", date: tomorrowMorning))
        }
        return out
    }

    private static func roundedMinute(_ date: Date, calendar: Calendar) -> Date {
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return calendar.date(from: comps) ?? date
    }
}
