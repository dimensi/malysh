import Foundation

struct WidgetCalendarAge {
    let days: Int
    let years: Int
    let months: Int
    let remainingDays: Int

    static var localCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    init?(birth: Date, at date: Date, calendar: Calendar) {
        let start = calendar.startOfDay(for: birth)
        let today = calendar.startOfDay(for: date)
        guard start <= today else { return nil }

        days = calendar.dateComponents([.day], from: start, to: today).day ?? 0
        let parts = calendar.dateComponents([.year, .month, .day], from: start, to: today)
        years = parts.year ?? 0
        months = parts.month ?? 0
        remainingDays = parts.day ?? 0
    }

    var dayText: String {
        Self.dayText(days)
    }

    var monthText: String {
        "\(months) \(Self.plural(months, "месяц", "месяца", "месяцев"))"
    }

    var yearUnit: String {
        Self.plural(years, "год", "года", "лет")
    }

    var yearText: String {
        "\(years) \(yearUnit)"
    }

    var weekText: String {
        "\(days / 7 + 1)-я неделя жизни"
    }

    static func dayText(_ days: Int) -> String {
        "\(days) \(plural(days, "день", "дня", "дней"))"
    }

    private static func plural(_ count: Int, _ one: String, _ few: String, _ many: String) -> String {
        if (11 ... 14).contains(count % 100) {
            return many
        }
        switch count % 10 {
        case 1: return one
        case 2 ... 4: return few
        default: return many
        }
    }
}
