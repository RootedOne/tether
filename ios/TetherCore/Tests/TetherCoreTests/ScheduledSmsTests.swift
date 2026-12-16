import XCTest
@testable import TetherCore

final class ScheduledSmsTests: XCTestCase {
    func testValidationBoundsMatchAndroid() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        XCTAssertEqual(ScheduleValidator.validate(to: "  ", body: "hi", at: now.addingTimeInterval(3600), now: now), .emptyRecipient)
        XCTAssertEqual(ScheduleValidator.validate(to: "+10000000001", body: " \n ", at: now.addingTimeInterval(3600), now: now), .emptyBody)
        XCTAssertEqual(ScheduleValidator.validate(to: "+10000000001", body: "hi", at: now.addingTimeInterval(30), now: now), .inPast)
        XCTAssertNil(ScheduleValidator.validate(to: "+10000000001", body: "hi", at: now.addingTimeInterval(60), now: now))
        XCTAssertNil(ScheduleValidator.validate(to: "+10000000001", body: "hi", at: now.addingTimeInterval(400 * 86_400), now: now))
        XCTAssertEqual(ScheduleValidator.validate(to: "+10000000001", body: "hi", at: now.addingTimeInterval(400 * 86_400 + 1), now: now), .tooFar)
        XCTAssertNil(ScheduleValidator.validate(to: "+10000000001", body: String(repeating: "a", count: 5_000), at: now.addingTimeInterval(3600), now: now))
        XCTAssertEqual(ScheduleValidator.validate(to: "+10000000001", body: String(repeating: "a", count: 5_001), at: now.addingTimeInterval(3600), now: now), .bodyTooLong)
        XCTAssertNil(ScheduleValidator.validate(to: "+10000000001", body: "hi", at: now.addingTimeInterval(3600), now: now, pendingCount: 49))
        XCTAssertEqual(ScheduleValidator.validate(to: "+10000000001", body: "hi", at: now.addingTimeInterval(3600), now: now, pendingCount: 50), .queueFull)
        XCTAssertNil(ScheduleValidator.validate(to: "+10000000001", body: "سلام", at: now.addingTimeInterval(120), now: now))
    }

    func testPresetsRespectTonightCutoff() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let afternoon = cal.date(from: DateComponents(year: 2026, month: 6, day: 1, hour: 15, minute: 30))!
        let presetsAfternoon = ScheduleTimes.presets(from: afternoon, calendar: cal)
        XCTAssertEqual(presetsAfternoon.map(\.id), ["1h", "tonight", "tomorrow"])

        let lateNight = cal.date(from: DateComponents(year: 2026, month: 6, day: 1, hour: 21, minute: 0))!
        let presetsNight = ScheduleTimes.presets(from: lateNight, calendar: cal)
        XCTAssertEqual(presetsNight.map(\.id), ["1h", "tomorrow"])
    }
}
