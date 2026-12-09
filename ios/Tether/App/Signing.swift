import Foundation
import TetherCore

/// When this build's free 7-day signature runs out, read from the provisioning profile inside the app
/// (or estimated from first install timestamp on unsigned local dev builds; suppressed on TrollStore and paid certs).
@MainActor
enum Signing {
    private static let installDateKey = "signing_install_date"

    static let isTrollStore: Bool = {
        let appURL = Bundle.main.bundleURL
        let containerMarker = appURL.deletingLastPathComponent().appendingPathComponent("_TrollStore")
        let bundleMarker = appURL.appendingPathComponent("_TrollStore")
        return FileManager.default.fileExists(atPath: containerMarker.path)
            || FileManager.default.fileExists(atPath: bundleMarker.path)
            || Bundle.main.bundlePath.hasPrefix("/Applications/")
    }()

    static let allowInstallFallback: Bool = {
        #if DEBUG || targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }()

    static let expiry: Date? = {
        guard !isTrollStore else { return nil }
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
        if !AppModel.runningTests && !AppModel.demoMode && !isTrollStore {
            UserDefaults.standard.set(now, forKey: installDateKey)
        }
        return now
    }()

    static var signingKind: SideloadExpiryPolicy.SigningKind? {
        if AppModel.runningTests {
            return expiry.map { SideloadExpiryPolicy.classify(provisionExpiry: $0, installDate: installDate, isTrollStore: isTrollStore, allowInstallFallback: false) } ?? nil
        }
        return SideloadExpiryPolicy.classify(
            provisionExpiry: expiry,
            installDate: installDate,
            isTrollStore: isTrollStore,
            allowInstallFallback: allowInstallFallback
        )
    }

    static var needsSevenDayRenewal: Bool {
        switch signingKind {
        case .freeSideload, .unsignedDev: return true
        case .paidCertificate, .trollStore, nil: return false
        }
    }

    static var effectiveExpiry: (date: Date, isEstimated: Bool)? {
        if AppModel.runningTests { return expiry.map { ($0, false) } }
        return SideloadExpiryPolicy.effectiveExpiry(
            provisionExpiry: expiry,
            installDate: installDate,
            isTrollStore: isTrollStore,
            allowInstallFallback: allowInstallFallback
        )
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
        let items = SideloadExpiryPolicy.reminders(
            provisionExpiry: expiry,
            installDate: installDate,
            isTrollStore: isTrollStore,
            allowInstallFallback: allowInstallFallback
        )
        if items.isEmpty {
            Notifications.shared.cancelSideloadReminders()
        } else {
            Notifications.shared.scheduleSideloadReminders(items)
        }
    }
}
