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

        // Unsigned / no mobileprovision falls back to installDate + 7 days
        let fallback = SideloadExpiryPolicy.effectiveExpiry(provisionExpiry: nil, installDate: base)
        #expect(fallback.isEstimated == true)
        #expect(fallback.date == expiry)

        // On Day 5.5 -> only Day 6 remains in the future
        let r2 = SideloadExpiryPolicy.reminders(provisionExpiry: nil, installDate: base, now: base.addingTimeInterval(5.5 * 86_400))
        #expect(r2.map(\.identifier) == ["sideload-expiry-day6"])

        // Paid 1-year certificate -> skips 7-day reminders completely
        let paid = base.addingTimeInterval(365 * 86_400)
        #expect(SideloadExpiryPolicy.reminders(provisionExpiry: paid, installDate: base, now: base).isEmpty)
    }
}
