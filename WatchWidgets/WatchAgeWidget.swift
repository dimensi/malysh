import Foundation
import SwiftUI
import WidgetKit

struct WatchAgeWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "WatchAgeWidget", provider: WatchAgeTimeline()) { entry in
            WatchAgeView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Возраст малыша")
        .description("Календарный возраст малыша и сколько дней прошло с рождения.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryInline, .accessoryRectangular])
    }
}

private struct WatchAgeEntry: TimelineEntry {
    let date: Date
    let diaryID: UUID?
    let name: String?
    let age: WidgetCalendarAge?
    let unavailableMessage: String?

    init(date: Date, diaryID: UUID?, name: String?, birth: Date?, calendar: Calendar) {
        self.date = date
        self.diaryID = diaryID
        self.name = name
        age = birth.flatMap { WidgetCalendarAge(birth: $0, at: date, calendar: calendar) }
        unavailableMessage = if age != nil {
            nil
        } else if diaryID == nil {
            String(localized: "Откройте дневник")
        } else if birth == nil {
            String(localized: "Нет даты рождения")
        } else {
            String(localized: "Дата рождения в будущем")
        }
    }

    static var preview: WatchAgeEntry {
        let date = Date()
        let calendar = WidgetCalendarAge.localCalendar
        return WatchAgeEntry(date: date, diaryID: UUID(), name: String(localized: "app.name"),
                             birth: calendar.date(byAdding: DateComponents(month: -4, day: -12), to: date),
                             calendar: calendar)
    }
}

private struct WatchAgeTimeline: TimelineProvider {
    func placeholder(in _: Context) -> WatchAgeEntry {
        .preview
    }

    func getSnapshot(in context: Context, completion: @escaping (WatchAgeEntry) -> Void) {
        guard !context.isPreview else {
            completion(.preview)
            return
        }

        let calendar = WidgetCalendarAge.localCalendar
        completion(entry(at: .now, diary: localState()?.selectedDiary, calendar: calendar))
    }

    func getTimeline(in _: Context, completion: @escaping (Timeline<WatchAgeEntry>) -> Void) {
        let now = Date()
        let calendar = WidgetCalendarAge.localCalendar
        guard let state = localState() else {
            let retry = now.addingTimeInterval(30 * 60)
            completion(Timeline(entries: [entry(at: now, diary: nil, calendar: calendar)], policy: .after(retry)))
            return
        }

        let diary = state.selectedDiary
        var dates = [now]
        if diary?.birthDay != nil {
            var date = now
            for _ in 0 ..< 3 {
                guard let midnight = calendar.dateInterval(of: .day, for: date)?.end else { break }
                dates.append(midnight)
                date = midnight
            }
        }

        // Birth day comes from the cached profile, not the freshness of the care timers.
        completion(Timeline(entries: dates.map { entry(at: $0, diary: diary, calendar: calendar) },
                            policy: dates.count > 1 ? .atEnd : .never))
    }

    private func localState() -> WatchLocalState? {
        WatchLocalState.fileURL.flatMap { try? WatchLocalState.read(from: $0) }
    }

    private func entry(at date: Date, diary: WatchDiary?, calendar: Calendar) -> WatchAgeEntry {
        WatchAgeEntry(date: date, diaryID: diary?.id, name: diary?.name,
                      birth: diary?.birthDay?.date(calendar: calendar), calendar: calendar)
    }
}

private struct WatchAgeView: View {
    private struct PrimaryAge {
        let phrase: AttributedString
        let compactText: String

        var parts: (number: String, unit: String) {
            WidgetLocalizedPhrase.components(phrase)
        }
    }

    let entry: WatchAgeEntry

    @Environment(\.widgetFamily) private var family
    @Environment(\.redactionReasons) private var redactionReasons
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private let title = String(localized: "Возраст малыша")
    private let symbol = "calendar"

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular:
                ZStack {
                    AccessoryWidgetBackground()
                    circularPrimary
                        .monospacedDigit()
                        .widgetAccentable()
                }
            case .accessoryCorner:
                ViewThatFits {
                    cornerPrimary
                        .font(.caption2.bold())
                        .fixedSize()
                    compactPrimary
                }
                .monospacedDigit()
                .widgetAccentable()
                .widgetLabel(title)
            case .accessoryInline:
                if dynamicTypeSize.isAccessibilitySize {
                    Text(shortAgeText)
                } else {
                    Label(ageText, systemImage: symbol)
                }
            default:
                rectangular
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(redactionReasons.contains(.privacy) ? title : accessibilityText))
        .privacySensitive()
        .widgetURL(WidgetRoute(.today, babyID: entry.diaryID).url)
    }

    @ViewBuilder private var rectangular: some View {
        if dynamicTypeSize.isAccessibilitySize {
            shortRectangularAge
        } else {
            ViewThatFits(in: .vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(entry.name ?? title)
                        .font(.caption.weight(.semibold))
                    Text(ageText)
                        .font(.headline)
                        .monospacedDigit()
                        .widgetAccentable()
                    if let age = entry.age {
                        Text(detail(for: age))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                if let age = entry.age {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(ageText)
                            .font(.headline)
                            .monospacedDigit()
                            .widgetAccentable()
                        HStack(spacing: 0) {
                            if let name = entry.name {
                                Text(name)
                                    .truncationMode(.tail)
                                Text(" · ")
                            }
                            Text(totalDaysText(age.days))
                                .layoutPriority(1)
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                shortRectangularAge
            }
        }
    }

    private var shortRectangularAge: some View {
        Text(shortAgeText)
            .font(.headline)
            .monospacedDigit()
            .widgetAccentable()
    }

    private var circularPrimary: some View {
        let age = primary
        let parts = age.parts
        return ViewThatFits {
            VStack(spacing: 0) {
                Text(parts.number).font(.title2.bold())
                Text(parts.unit).font(.caption2.weight(.semibold))
            }
            .fixedSize()
            Text(WidgetLocalizedPhrase.styled(
                age.phrase,
                numberFont: .title2.bold(),
                unitFont: .caption2.weight(.semibold)
            ))
            .fixedSize()
            compactPrimary
        }
    }

    private var cornerPrimary: some View {
        Text(primary.phrase).font(.caption2.bold()).fixedSize()
    }

    private var compactPrimary: some View {
        Text(primary.compactText)
            .font(.caption2.bold())
    }

    private var primary: PrimaryAge {
        guard let age = entry.age else { return PrimaryAge(phrase: AttributedString("—"), compactText: "") }
        if age.years > 0 {
            return PrimaryAge(
                phrase: AttributedString(
                    localized: "\(age.years) лет", options: .applyReplacementIndexAttribute
                ),
                compactText: String(localized: "\(age.years)г")
            )
        }
        if age.months > 0 {
            return PrimaryAge(
                phrase: AttributedString(
                    localized: "\(age.months) месяцев", options: .applyReplacementIndexAttribute
                ),
                compactText: String(localized: "\(age.months) мес")
            )
        }
        return PrimaryAge(
            phrase: AttributedString(
                localized: "\(age.days) дней", options: .applyReplacementIndexAttribute
            ),
            compactText: String(localized: "\(age.days)д")
        )
    }

    private var ageText: String {
        guard let age = entry.age else { return entry.unavailableMessage ?? title }
        return ageParts(age, compact: true)
    }

    private var shortAgeText: String {
        guard let age = entry.age, age.years > 0 else { return ageText }
        return age.months > 0
            ? String(localized: "\(age.years) г \(age.months) мес")
            : String(localized: "\(age.years) г")
    }

    private func detail(for age: WidgetCalendarAge) -> String {
        age.years > 0 || age.months > 0 ? totalDaysText(age.days) : weekText(days: age.days)
    }

    private var accessibilityText: String {
        let heading = entry.name.map { String(localized: "\(title), \($0)") } ?? title
        guard let age = entry.age else {
            return entry.unavailableMessage.map { String(localized: "\(heading). \($0)") } ?? heading
        }
        return String(localized: "\(heading): \(ageParts(age, compact: false)). \(detail(for: age))")
    }

    private func ageParts(_ age: WidgetCalendarAge, compact: Bool) -> String {
        guard age.years > 0 || age.months > 0 else {
            return compact ? String(localized: "\(age.days) дн") : daysText(age.days)
        }

        var parts: [String] = []
        if age.years > 0 {
            parts.append(compact ? String(localized: "\(age.years) г") : yearsText(age.years))
        }
        if age.months > 0 {
            parts.append(compact ? String(localized: "\(age.months) мес") : monthsText(age.months))
        }
        if age.remainingDays > 0 {
            parts.append(compact ? String(localized: "\(age.remainingDays) дн") : daysText(age.remainingDays))
        }
        return parts.joined(separator: " ")
    }

    private func weekText(days: Int) -> String {
        String(localized: "\(days / 7 + 1)-я неделя жизни")
    }

    private func totalDaysText(_ days: Int) -> String {
        String(localized: "Всего \(days) дней")
    }

    private func daysText(_ days: Int) -> String {
        String(localized: "\(days) дней")
    }

    private func monthsText(_ months: Int) -> String {
        String(localized: "\(months) месяцев")
    }

    private func yearsText(_ years: Int) -> String {
        String(localized: "\(years) лет")
    }
}

#Preview("Возраст · круг", as: .accessoryCircular) { WatchAgeWidget() } timeline: { WatchAgeEntry.preview }
#Preview("Возраст · угол", as: .accessoryCorner) { WatchAgeWidget() } timeline: { WatchAgeEntry.preview }
#Preview("Возраст · строка", as: .accessoryInline) { WatchAgeWidget() } timeline: { WatchAgeEntry.preview }
#Preview("Возраст · карточка", as: .accessoryRectangular) { WatchAgeWidget() } timeline: { WatchAgeEntry.preview }
