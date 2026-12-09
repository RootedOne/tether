import Foundation
import TetherCore

/// When this build's free 7-day signature runs out, read from the provisioning profile inside the app
/// (or estimated from first install timestamp for unsigned / dev builds).
@MainActor
enum Signing {
    private static let installDateKey = "signing_install_date"

    static let expiry: Date? = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(from: data[start.lowerBound..<end.upperBound], format: nil) as? [String: Any]
        else { return nil }
        return plist["ExpirationDate"] as? Date
    }()

    static let installDate: Date = {
        if let saved = UserDefaults.standard.object(forKey: installDateKey) as? Date {
            return saved
        }
        let now = Date()
        if !AppModel.runningTests && !AppModel.demoMode {
            UserDefaults.standard.set(now, forKey: installDateKey)
        }
        return now
    }()

    static var effectiveExpiry: (date: Date, isEstimated: Bool)? {
        if AppModel.runningTests { return expiry.map { ($0, false) } }
        return SideloadExpiryPolicy.effectiveExpiry(provisionExpiry: expiry, installDate: installDate)
    }

    static var daysLeft: Int? {
        guard let info = effectiveExpiry else { return nil }
        return max(0, Int(ceil(info.date.timeIntervalSinceNow / 86_400)))
    }

    static func scheduleExpiryReminders(enabled: Bool) {
        if AppModel.runningTests || ProcessInfo.processInfo.arguments.contains("-TetherDemoQuiet") { return }
        guard enabled else {
            Notifications.shared.cancelSideloadReminders()
            return
        }
        let items = SideloadExpiryPolicy.reminders(provisionExpiry: expiry, installDate: installDate)
        Notifications.shared.scheduleSideloadReminders(items)
    }
}
