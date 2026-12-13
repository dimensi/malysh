import SwiftUI
import WidgetKit

struct DiaryWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
    let summary: WidgetSummary?

    init(date: Date, snapshot: WidgetSnapshot?) {
        self.date = date
        self.snapshot = snapshot
        summary = snapshot?.summary(at: date)
    }
}

struct DiaryWidgetProvider: TimelineProvider {
    let surface: DiaryWidgetSurface

    func placeholder(in _: Context) -> DiaryWidgetEntry {
        DiaryWidgetPreview.entry
    }

    func getSnapshot(in context: Context, completion: @escaping (DiaryWidgetEntry) -> Void) {
        completion(context.isPreview ? DiaryWidgetPreview.entry : DiaryWidgetEntry(
            date: .now,
            snapshot: try? WidgetSnapshotStore().read()
        ))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<DiaryWidgetEntry>) -> Void) {
        let now = Date()
        let snapshot = try? WidgetSnapshotStore().read()
        let calendar = Calendar.current
        let refresh = now.addingTimeInterval(1800)
        let first = DiaryWidgetEntry(date: now, snapshot: snapshot)
        var dates: [Date] = []
        // Entries survive a missed midnight refresh: every day gets its own local-day totals.
        for offset in 1 ... 7 {
            if let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)) {
                dates.append(day)
            }
        }
        let extraLarge = [.systemExtraLarge, .systemExtraLargePortrait].contains(context.family)
        let showsRing = [.feeding, .feedingScene, .now].contains(surface) || (surface == .dashboard && extraLarge)
        let ringDeadline = showsRing && first.summary?.feedingProgress != nil ? snapshot?.nextFeedingAt : nil
        if let ringDeadline, ringDeadline > now {
            dates.append(ringDeadline)
        }
        // System timers tick independently; only the drawn sleep spans and reminder ring need frames.
        let showsGraph = surface == .summary || surface == .dashboard
        let activeSleep = showsGraph && first.summary?.activeEvents.contains { $0.kind == .sleep } == true
        for minutes in stride(from: 5, to: 30, by: 5) {
            let date = now.addingTimeInterval(Double(minutes * 60))
            if activeSleep || ringDeadline.map({ date < $0 }) == true {
                dates.append(date)
            }
        }
        let updates = Set(dates).sorted().map { DiaryWidgetEntry(date: $0, snapshot: snapshot) }
        completion(Timeline(entries: [first] + updates, policy: .after(refresh)))
    }
}

enum DiaryWidgetSurface: String, CaseIterable {
    case feeding, feedingScene, diaper, sleep, sleepScene, quickActions, summary, dashboard, now
    case lastFeeding, wetDiapers, sleepStatus, age

    var isReadOnlyScene: Bool {
        self == .feedingScene || self == .sleepScene
    }

    var title: String {
        switch self {
        case .feeding: "Кормление"
        case .feedingScene: "Кормление с бутылочкой"
        case .diaper: "Подгузник"
        case .sleep: "Сон"
        case .sleepScene: "Сон на облаках"
        case .quickActions: "Быстрые действия"
        case .summary: "Сегодня"
        case .dashboard: "Дневник и действия"
        case .now: "Сейчас"
        case .lastFeeding: "Последнее кормление"
        case .wetDiapers: "Мокрые подгузники"
        case .sleepStatus: "Сон малыша"
        case .age: "Возраст малыша"
        }
    }

    var families: [WidgetFamily] {
        switch self {
        case .feeding, .feedingScene, .diaper, .sleep, .sleepScene: [.systemSmall]
        case .quickActions, .summary, .now: [.systemMedium]
        case .dashboard: [.systemLarge, .systemExtraLarge, .systemExtraLargePortrait]
        case .lastFeeding, .sleepStatus: [.accessoryRectangular, .accessoryInline]
        case .wetDiapers, .age: [.accessoryCircular, .accessoryRectangular, .accessoryInline]
        }
    }

    var symbol: String {
        switch self {
        case .feeding, .feedingScene, .lastFeeding: "heart.fill"
        case .diaper, .wetDiapers: "drop.fill"
        case .sleep, .sleepScene, .sleepStatus: "moon.zzz.fill"
        case .age: "birthday.cake.fill"
        default: "book.closed.fill"
        }
    }
}

struct CareDiaryWidget: Widget {
    let surface: DiaryWidgetSurface

    init() {
        self.init(surface: .feeding)
    }

    init(surface: DiaryWidgetSurface) {
        self.surface = surface
    }

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "Malysh." + surface.rawValue,
                            provider: DiaryWidgetProvider(surface: surface))
        { entry in
            DiaryWidgetView(entry: entry, surface: surface)
        }
        .configurationDisplayName(surface.title)
        .description(description)
        .supportedFamilies(surface.families)
        .contentMarginsDisabled()
    }

    private var description: String {
        switch surface {
        case .feeding: "Начните кормление с нужной стороны, смените грудь или завершите таймер."
        case .feedingScene: "Время с последнего кормления, кольцо напоминания и текущий таймер."
        case .diaper: "Запишите мокрый подгузник или стул одним нажатием."
        case .sleep: "Начните или завершите сон, не открывая дневник."
        case .sleepScene: "Текущий сон или время с последнего пробуждения."
        case .quickActions: "Кормление, подгузник и сон одним нажатием."
        case .summary: "Кормления, мокрые подгузники и длительность сна за сегодня, включая текущий сон."
        case .dashboard: "Дневные итоги, таймеры, быстрые действия и последние события."
        case .now: "Активные таймеры, время до кормления и последние записи об уходе."
        case .lastFeeding: "Время последнего завершённого кормления."
        case .wetDiapers: "Мокрые и смешанные подгузники за сегодня."
        case .sleepStatus: "Длительность завершённого сна за сегодня."
        case .age: "Календарный возраст по подтверждённой дате рождения."
        }
    }
}

struct DiaryWidgetView: View {
    let entry: DiaryWidgetEntry
    let surface: DiaryWidgetSurface
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetContentMargins) private var margins
    @Environment(\.redactionReasons) private var redactionReasons

    private var summary: WidgetSummary? {
        entry.summary
    }

    private var babyID: UUID? {
        summary?.babyID
    }

    private var ready: Bool {
        babyID != nil
    }

    var body: some View {
        Group {
            switch family {
            case .accessoryInline, .accessoryCircular, .accessoryRectangular:
                lockContent.containerBackground(for: .widget) { Color.clear }
            default:
                HomeDiaryWidget(entry: entry, surface: surface, age: confirmedBirthDate == nil ? nil : ageText)
            }
        }
        .privacySensitive()
        .widgetURL(WidgetRoute(surface == .diaper ? .history : .today, babyID: babyID).url)
    }

    @ViewBuilder private var lockContent: some View {
        let metric = lockMetric
        let spoken = redactionReasons.contains(.privacy) ? surface.title : metric.spoken

        switch family {
        case .accessoryInline:
            Label(metric.inline, systemImage: surface.symbol)
                .accessibilityLabel(Text(spoken))
        case .accessoryCircular:
            metric.circle(symbol: surface.symbol)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(spoken))
        default:
            metric.rectangle(symbol: surface.symbol)
                .padding(margins)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(spoken))
        }
    }

    private var lockMetric: LockMetric {
        guard entry.snapshot != nil, let summary else {
            return LockMetric("—", "Откройте дневник", spoken: "\(surface.title). Откройте дневник")
        }
        guard ready else {
            return LockMetric("—", "Выберите дневник", spoken: "\(surface.title). Выберите дневник")
        }
        switch surface {
        case .age:
            return lockAgeMetric
        case .wetDiapers:
            let count = summary.wetDiapers
            let unit = plural(count, "мокрый", "мокрых", "мокрых")
            let last = summary.lastWetDiaper?.start
            let detail = if count > 0, let last, Calendar.current.isDate(last, inSameDayAs: entry.date) {
                "Последний в \(last.formatted(date: .omitted, time: .shortened))"
            } else {
                "За сегодня"
            }
            let value = "\(count) \(unit)"
            return LockMetric(value, detail, compact: "\(count)", number: "\(count)", inline: value,
                              spoken: "Мокрых подгузников сегодня: \(count). \(detail)")
        case .sleepStatus:
            let value = lockDuration(summary.sleepSeconds)
            let compact = value.replacingOccurrences(of: " ч ", with: "ч ").replacingOccurrences(of: " мин", with: "м")
            return LockMetric(value, "Сон за сегодня", compact: compact, inline: value,
                              spoken: "Завершённый сон сегодня: \(lockDuration(summary.sleepSeconds, spoken: true))")
        default:
            return feedingMetric(summary.lastFeeding)
        }
    }

    private var lockAgeMetric: LockMetric {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        guard let birth = entry.snapshot?.birthDay?.date(calendar: calendar) ?? summary?.birthDate else {
            return LockMetric("—", "Нет даты рождения", spoken: "Возраст малыша. Укажите дату рождения")
        }
        let today = calendar.startOfDay(for: entry.date)
        let start = min(calendar.startOfDay(for: birth), today)
        let days = calendar.dateComponents([.day], from: start, to: today).day ?? 0
        let parts = calendar.dateComponents([.year, .month, .day], from: start, to: today)
        let years = parts.year ?? 0
        let months = parts.month ?? 0
        let remainingDays = parts.day ?? 0
        let dayText = "\(days) \(plural(days, "день", "дня", "дней"))"
        let week = "\(days / 7 + 1)-я неделя жизни"
        guard years > 0 || months > 0 else {
            return LockMetric(dayText, week, compact: "\(days) дн", number: "\(days)", inline: dayText,
                              spoken: "Возраст малыша: \(dayText). \(week)")
        }

        let monthText = "\(months) \(plural(months, "месяц", "месяца", "месяцев"))"
        let value = years > 0 ? "\(years) \(plural(years, "год", "года", "лет"))" : monthText
        let compact = years > 0 ? "\(years) г" : "\(months) мес"
        let remainder = years > 0
            ? (months > 0 ? monthText : nil)
            : (remainingDays > 0 ? "\(remainingDays) \(plural(remainingDays, "день", "дня", "дней"))" : nil)
        let detail = remainder.map { "+ \($0)" } ?? "Д. р. \(birth.formatted(.dateTime.day().month(.abbreviated)))"
        let inline = years > 0 && months > 0 ? "\(compact) \(months) мес" : compact
        let spoken = remainder.map { "\(value) \($0)" } ?? value

        return LockMetric(value, detail, compact: compact, number: "\(days)", inline: inline,
                          spoken: "Возраст малыша: \(spoken). Всего \(dayText)")
    }

    private func feedingMetric(_ feed: WidgetSnapshotEvent?) -> LockMetric {
        guard let feed else {
            return LockMetric("—", "Нет кормлений", spoken: "Кормлений ещё нет")
        }
        let time = feed.start.formatted(date: .omitted, time: .shortened)
        let kind = feed.kind.label
        let amount: String?
        let spokenAmount: String?
        if feed.kind == .bottle {
            let volume = feed.volumeML
            amount = volume > 0 ? "\(volume) мл" : nil
            spokenAmount = volume > 0 ? "\(volume) \(plural(volume, "миллилитр", "миллилитра", "миллилитров"))" : nil
        } else {
            let duration = feed.end.timeIntervalSince(feed.start)
            amount = duration > 0 ? lockDuration(duration) : nil
            spokenAmount = duration > 0 ? lockDuration(duration, spoken: true) : nil
        }
        let detail = amount.map { "\(kind) · \($0)" } ?? kind
        let spokenDetail = spokenAmount.map { "\(kind), \($0)" } ?? kind
        let calendar = Calendar.current
        if calendar.isDate(feed.start, inSameDayAs: entry.date) {
            return LockMetric(time, detail, spoken: "Последнее кормление сегодня в \(time). \(spokenDetail)")
        }
        let previousYear = !calendar.isDate(feed.start, equalTo: entry.date, toGranularity: .year)
        let dateStyle = Date.FormatStyle.dateTime.day().month(.wide)
        let compactStyle = Date.FormatStyle.dateTime.day().month(.twoDigits)
        let date = feed.start.formatted(previousYear ? dateStyle.year() : dateStyle)
        let compactDate = feed.start.formatted(previousYear ? compactStyle.year(.twoDigits) : compactStyle)
        return LockMetric(time, detail, compact: "\(compactDate) \(time)", inline: "\(compactDate) \(time)",
                          context: compactDate, spoken: "Последнее кормление \(date) в \(time). \(spokenDetail)")
    }

    private func lockDuration(_ seconds: TimeInterval, spoken: Bool = false) -> String {
        if seconds > 0, seconds < 60 {
            return spoken ? "меньше минуты" : "<1 мин"
        }
        let minutes = Int(seconds / 60)
        let hours = minutes / 60
        let remainder = minutes % 60
        let minuteText = spoken ? plural(remainder, "минута", "минуты", "минут") : "мин"
        let hourText = spoken ? plural(hours, "час", "часа", "часов") : "ч"
        if hours == 0 {
            return "\(remainder) \(minuteText)"
        }
        if remainder == 0 {
            return "\(hours) \(hourText)"
        }

        return "\(hours) \(hourText) \(remainder) \(minuteText)"
    }

    private func plural(_ count: Int, _ one: String, _ few: String, _ many: String) -> String {
        if (11 ... 14).contains(count % 100) {
            return many
        }
        switch count % 10 {
        case 1: return one
        case 2 ... 4: return few
        default: return many
        }
    }

    private var confirmedBirthDate: Date? {
        entry.snapshot?.birthDay?.date(calendar: .current) ?? summary?.birthDate
    }

    private var ageDays: Int? {
        guard let birth = confirmedBirthDate else { return nil }
        return max(0, Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: birth),
                                                      to: Calendar.current.startOfDay(for: entry.date)).day ?? 0)
    }

    private var ageText: String {
        guard let birth = confirmedBirthDate else { return ready ? "Укажите дату рождения" : "—" }
        let parts = Calendar.current.dateComponents(
            [.year, .month, .day],
            from: Calendar.current.startOfDay(for: birth),
            to: Calendar.current.startOfDay(for: entry.date)
        )
        if (parts.year ?? 0) > 0 {
            return "\(parts.year ?? 0) г \(parts.month ?? 0) мес"
        }
        if (parts.month ?? 0) > 0 {
            return "\(parts.month ?? 0) мес \(parts.day ?? 0) дн"
        }
        return "\(ageDays ?? 0) дн"
    }
}

@MainActor
private struct LockMetric {
    let value: String
    let detail: String
    let compact: String
    let number: String
    let inline: String
    let context: String?
    let spoken: String

    init(_ value: String, _ detail: String, compact: String? = nil, number: String? = nil,
         inline: String? = nil, context: String? = nil, spoken: String)
    {
        self.value = value
        self.detail = detail
        self.compact = compact ?? value
        self.number = number ?? value
        self.inline = inline ?? value
        self.context = context
        self.spoken = spoken
    }

    func rectangle(symbol: String) -> some View {
        ViewThatFits {
            reading(symbol, detail, date: context)
            if let context {
                reading(symbol, context)
            } else {
                headline(symbol, value)
                headline(nil, value)
            }
            if compact != value {
                headline(symbol, compact)
                headline(nil, compact)
            }
            if let context {
                Text(context).font(.caption.weight(.medium)).fixedSize()
            }
            icon(symbol)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func reading(_ symbol: String, _ subtitle: String, date: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: AppDesign.Spacing.related) {
                headline(symbol, value)
                if let date {
                    Text(date).font(.caption.weight(.medium)).monospacedDigit()
                }
            }
            Text(subtitle).font(AppDesign.Typography.note.weight(.medium)).foregroundStyle(.secondary)
                .monospacedDigit()
        }.fixedSize()
    }

    private func headline(_ symbol: String?, _ text: String) -> some View {
        HStack(spacing: AppDesign.Spacing.related) {
            if let symbol {
                icon(symbol)
            }
            Text(text).font(.system(.title2, design: .rounded, weight: .bold)).monospacedDigit()
        }.fixedSize()
    }

    private func icon(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.body.weight(.semibold)).widgetAccentable()
    }

    func circle(symbol: String) -> some View {
        AccessoryWidgetBackground().overlay {
            GeometryReader { geometry in
                let diameter = min(geometry.size.width, geometry.size.height)
                let value = Text(number).font(.system(.title3, design: .rounded, weight: .bold))
                    .monospacedDigit().fixedSize()
                let mark = Image(systemName: symbol).font(.caption.weight(.semibold)).widgetAccentable()
                // Both fit boxes are inscribed in the circle. A single centered row can be wider.
                ViewThatFits {
                    VStack(spacing: 0) {
                        mark
                        value
                    }
                    .fixedSize()
                    .padding(diameter * 0.15)
                    value
                        .padding(.horizontal, diameter * 0.05)
                        .padding(.vertical, diameter * 0.28)
                    mark
                }
                .frame(width: diameter, height: diameter)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

private struct HomeDiaryWidget: View {
    let entry: DiaryWidgetEntry
    let surface: DiaryWidgetSurface
    let age: String?
    @Environment(\.widgetRenderingMode) private var renderingMode

    private var scene: WidgetScene? {
        guard let snapshot = entry.snapshot, let babyID = snapshot.babyID, let summary = entry.summary else {
            return nil
        }
        return WidgetScene(entry: entry, surface: surface, snapshot: snapshot, summary: summary, babyID: babyID,
                           age: age)
    }

    var body: some View {
        let scene = scene
        Group {
            if let scene {
                switch surface {
                case .feeding, .feedingScene, .diaper, .sleep, .sleepScene: SmallCareWidget(scene: scene)
                case .summary: DailyCareWidget(scene: scene)
                case .dashboard: DashboardCareWidget(scene: scene)
                case .now: CurrentCareWidget(scene: scene)
                case .quickActions: QuickCareWidget(scene: scene)
                case .lastFeeding, .wetDiapers, .sleepStatus, .age: EmptyView()
                }
            } else if surface.isReadOnlyScene {
                Label("Открыть дневник", systemImage: "book.closed").font(.headline)
                    .padding(16)
            } else {
                Link(destination: WidgetRoute(.today).url) {
                    Label("Открыть дневник", systemImage: "book.closed").font(.headline)
                        .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch)
                }
                .padding(16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(renderingMode == .fullColor ? SceneColor.text : Color.primary)
        .buttonStyle(.plain)
        .containerBackground(for: .widget) {
            if renderingMode == .fullColor {
                SceneBackground(surface: surface, activeFeed: scene?.breast != nil)
            } else {
                AppDesign.Palette.cardBackground
            }
        }
    }
}

private enum DiaryWidgetPreview {
    static var entry: DiaryWidgetEntry {
        sample(activeFeed: false)
    }

    static func sample(activeFeed: Bool, activeSleep: Bool = true) -> DiaryWidgetEntry {
        let now = Date()
        let baby = Baby(name: "Андрей", birthDate: now.addingTimeInterval(-8 * 86400), birthDateConfirmed: true)
        let midnight = Calendar.current.startOfDay(for: now)
        let elapsed = now.timeIntervalSince(midnight)
        let feeding = now.addingTimeInterval(-63 * 60)
        let bottles = [0.18, 0.39, 0.63, 0.76].map { fraction in
            CareEvent(
                babyID: baby.id,
                kind: .bottle,
                start: midnight.addingTimeInterval(elapsed * fraction),
                volumeML: 80
            )
        }
        let diapers = [0.22, 0.52, 0.73, 0.91].map { fraction in
            CareEvent(babyID: baby.id, kind: .diaper, start: midnight.addingTimeInterval(elapsed * fraction))
        }
        var events = bottles + diapers + [
            CareEvent(babyID: baby.id, kind: .bottle, start: feeding, volumeML: 90),
            CareEvent(babyID: baby.id, kind: .diaper, start: midnight.addingTimeInterval(elapsed * 0.82),
                      diaperType: .dirty),
        ]
        if activeSleep {
            events.append(CareEvent(babyID: baby.id, kind: .sleep, start: midnight,
                                    end: midnight.addingTimeInterval(elapsed * 0.25)))
            events.append(CareEvent(babyID: baby.id, kind: .sleep, start: now.addingTimeInterval(-3590)))
        } else {
            events.append(CareEvent(babyID: baby.id, kind: .sleep, start: now.addingTimeInterval(-9300),
                                    end: now.addingTimeInterval(-5040)))
        }
        if activeFeed {
            events.append(CareEvent(babyID: baby.id, kind: .breast, start: now.addingTimeInterval(-754)))
        }
        return DiaryWidgetEntry(date: now, snapshot: WidgetSnapshot(baby: baby, events: events, generatedAt: now,
                                                                    nextFeedingAt: feeding.addingTimeInterval(10800)))
    }
}

#Preview("Кормление", as: .systemSmall) { CareDiaryWidget(surface: .feeding) } timeline: { DiaryWidgetPreview.entry }
#Preview("Кормление с бутылочкой", as: .systemSmall) { CareDiaryWidget(surface: .feedingScene) } timeline: {
    DiaryWidgetPreview.entry
    DiaryWidgetPreview.sample(activeFeed: true)
}

#Preview("Подгузник", as: .systemSmall) { CareDiaryWidget(surface: .diaper) } timeline: { DiaryWidgetPreview.entry }
#Preview("Сон", as: .systemSmall) { CareDiaryWidget(surface: .sleep) } timeline: { DiaryWidgetPreview.entry }
#Preview("Сон · бодрствует", as: .systemSmall) { CareDiaryWidget(surface: .sleep) } timeline: {
    DiaryWidgetPreview.sample(activeFeed: false, activeSleep: false)
}

#Preview("Сон на облаках", as: .systemSmall) { CareDiaryWidget(surface: .sleepScene) } timeline: {
    DiaryWidgetPreview.entry
    DiaryWidgetPreview.sample(activeFeed: false, activeSleep: false)
}

#Preview("Быстрые действия", as: .systemMedium) { CareDiaryWidget(surface: .quickActions) } timeline: {
    DiaryWidgetPreview.entry
}

#Preview("Сегодня", as: .systemMedium) { CareDiaryWidget(surface: .summary) } timeline: { DiaryWidgetPreview.entry }
#Preview("Сейчас", as: .systemMedium) { CareDiaryWidget(surface: .now) } timeline: { DiaryWidgetPreview.entry }
#Preview("Дневник и действия", as: .systemLarge) { CareDiaryWidget(surface: .dashboard) } timeline: {
    DiaryWidgetPreview.entry
}

#Preview("Два таймера", as: .systemLarge) { CareDiaryWidget(surface: .dashboard) } timeline: {
    DiaryWidgetPreview.sample(activeFeed: true)
}

#Preview("Дневник и действия · XL", as: .systemExtraLarge) { CareDiaryWidget(surface: .dashboard) } timeline: {
    DiaryWidgetPreview.entry
}

#Preview("Дневник и действия · XL · таймеры", as: .systemExtraLarge) {
    CareDiaryWidget(surface: .dashboard)
} timeline: {
    DiaryWidgetPreview.sample(activeFeed: true)
}

#Preview("Дневник и действия · XL портрет", as: .systemExtraLargePortrait) {
    CareDiaryWidget(surface: .dashboard)
} timeline: {
    DiaryWidgetPreview.sample(activeFeed: true)
}

#Preview("Кормление · блокировка", as: .accessoryRectangular) { CareDiaryWidget(surface: .lastFeeding) } timeline: {
    DiaryWidgetPreview.entry
}

#Preview("Подгузники · блокировка", as: .accessoryCircular) { CareDiaryWidget(surface: .wetDiapers) } timeline: {
    DiaryWidgetPreview.entry
}

#Preview("Сон · блокировка", as: .accessoryRectangular) { CareDiaryWidget(surface: .sleepStatus) } timeline: {
    DiaryWidgetPreview.entry
}

#Preview("Возраст · строка", as: .accessoryInline) { CareDiaryWidget(surface: .age) } timeline: {
    DiaryWidgetPreview.entry
}
