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
        String(localized: "\(months) месяцев")
    }

    /// Pluralized unit for the watch widget's separate number/unit layout.
    var yearUnit: String {
        let phrase = yearText
        let prefix = years.formatted()
        guard phrase.hasPrefix(prefix) else { return phrase }
        return String(phrase.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
    }

    var yearText: String {
        String(localized: "\(years) лет")
    }

    var weekText: String {
        String(localized: "\(days / 7 + 1)-я неделя жизни")
    }

    static func dayText(_ days: Int) -> String {
        String(localized: "\(days) дней")
    }
}
