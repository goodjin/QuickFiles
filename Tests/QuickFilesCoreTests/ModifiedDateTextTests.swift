import XCTest
@testable import QuickFilesCore

final class ModifiedDateTextTests: XCTestCase {
    func testDatesGetShorterTheCloserTheyAre() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
            calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
        }
        let text = ModifiedDateText(calendar: calendar, now: { date(2027, 1, 1, 9, 0) })

        XCTAssertEqual(text.string(from: date(2027, 1, 1, 0, 5)), "今天 00:05")
        XCTAssertEqual(text.string(from: date(2026, 12, 31, 23, 59)), "昨天 23:59")
        XCTAssertEqual(text.string(from: date(2026, 12, 30, 8, 0)), "2026年12月30日")
        XCTAssertEqual(text.string(from: date(2027, 1, 3, 8, 0)), "1月3日 08:00")
    }
}
