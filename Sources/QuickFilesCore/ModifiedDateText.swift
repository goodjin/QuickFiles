import Foundation

/// Modification dates that get shorter the closer they are: “今天 14:20”, “12月10日 14:20”, “2025年12月10日”.
public final class ModifiedDateText {
    private let calendar: Calendar
    private let now: () -> Date
    private let time: DateFormatter
    private let day: DateFormatter
    private let year: DateFormatter

    public init(calendar: Calendar = .current, now: @escaping () -> Date = Date.init) {
        self.calendar = calendar
        self.now = now
        func formatter(_ format: String) -> DateFormatter {
            let formatter = DateFormatter()
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.locale = Locale(identifier: "zh_Hans_CN")
            formatter.dateFormat = format
            return formatter
        }
        time = formatter("HH:mm")
        day = formatter("M月d日 HH:mm")
        year = formatter("yyyy年M月d日")
    }

    public func string(from date: Date) -> String {
        let today = calendar.startOfDay(for: now())
        let days = calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for: date)).day
        switch days {
        case 0: return "今天 " + time.string(from: date)
        case -1: return "昨天 " + time.string(from: date)
        default:
            let isThisYear = calendar.isDate(date, equalTo: today, toGranularity: .year)
            return (isThisYear ? day : year).string(from: date)
        }
    }
}
