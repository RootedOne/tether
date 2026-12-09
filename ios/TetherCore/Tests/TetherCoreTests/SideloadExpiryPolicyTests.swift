import Foundation
import Testing
@testable import TetherCore

@Suite struct SideloadExpiryPolicyTests {
    @Test func computesDay5AndDay6FromProvisionOrInstallFallback() {
        let base = Date(timeIntervalSince1970: 1_765_000_000)

        // Day 0 with embedded 7-day profile -> both Day 5 (-48h) and Day 6 (-24h) scheduled
        let expiry = base.addingTimeInterval(7 * 86_400)
        let r1 = SideloadExpiryPolicy.reminders(provisionExpiry: expiry, installDate: base, now: base)
        #expect(r1.count == 2)
        #expect(r1[0].identifier == "sideload-expiry-day5")
        #expect(r1[0].fireAt == base.addingTimeInterval(5 * 86_400))
        #expect(r1[1].identifier == "sideload-expiry-day6")
        #expect(r1[1].fireAt == base.addingTimeInterval(6 * 86_400))

        // Unsigned local dev build falls back to installDate + 7 days
        let fallback = SideloadExpiryPolicy.effectiveExpiry(provisionExpiry: nil, installDate: base, allowInstallFallback: true, now: base)
        #expect(fallback?.isEstimated == true)
        #expect(fallback?.date == expiry)

        // On Day 5.5 -> only Day 6 remains in the future
        let r2 = SideloadExpiryPolicy.reminders(provisionExpiry: nil, installDate: base, allowInstallFallback: true, now: base.addingTimeInterval(5.5 * 86_400))
        #expect(r2.map(\.identifier) == ["sideload-expiry-day6"])
    }

    @Test func suppressesExpiryAndRemindersForTrollStorePaidCertsAndReleaseWithoutProfile() {
        let base = Date(timeIntervalSince1970: 1_765_000_000)

        // TrollStore: no expiring profile -> both effectiveExpiry and reminders suppressed even if an old fallback exists
        #expect(SideloadExpiryPolicy.classify(provisionExpiry: nil, installDate: base, isTrollStore: true, allowInstallFallback: true, now: base) == .trollStore)
        #expect(SideloadExpiryPolicy.effectiveExpiry(provisionExpiry: nil, installDate: base, isTrollStore: true, allowInstallFallback: true, now: base) == nil)
        #expect(SideloadExpiryPolicy.reminders(provisionExpiry: base.addingTimeInterval(5 * 86_400), installDate: base, isTrollStore: true, allowInstallFallback: true, now: base).isEmpty)

        // Paid developer certificate (> 30 days away): keeps expiry display, suppresses 7-day nags
        let paid31d = base.addingTimeInterval(31 * 86_400)
        let paid365d = base.addingTimeInterval(365 * 86_400)
        #expect(SideloadExpiryPolicy.classify(provisionExpiry: paid31d, installDate: base, now: base) == .paidCertificate(expiry: paid31d))
        #expect(SideloadExpiryPolicy.reminders(provisionExpiry: paid31d, installDate: base, now: base).isEmpty)
        #expect(SideloadExpiryPolicy.reminders(provisionExpiry: paid365d, installDate: base, now: base).isEmpty)
        #expect(SideloadExpiryPolicy.effectiveExpiry(provisionExpiry: paid365d, installDate: base, now: base)?.date == paid365d)

        // Release / App Store without mobileprovision and allowInstallFallback == false -> suppressed cleanly
        #expect(SideloadExpiryPolicy.classify(provisionExpiry: nil, installDate: base, isTrollStore: false, allowInstallFallback: false, now: base) == nil)
        #expect(SideloadExpiryPolicy.effectiveExpiry(provisionExpiry: nil, installDate: base, isTrollStore: false, allowInstallFallback: false, now: base) == nil)
        #expect(SideloadExpiryPolicy.reminders(provisionExpiry: nil, installDate: base, isTrollStore: false, allowInstallFallback: false, now: base).isEmpty)
    }
}
