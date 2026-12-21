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
        case .feeding: String(localized: "Кормление")
        case .feedingScene: String(localized: "Кормление с бутылочкой")
        case .diaper: String(localized: "Подгузник")
        case .sleep: String(localized: "Сон")
        case .sleepScene: String(localized: "Сон на облаках")
        case .quickActions: String(localized: "Быстрые действия")
        case .summary: String(localized: "Сегодня")
        case .dashboard: String(localized: "Дневник и действия")
        case .now: String(localized: "Сейчас")
        case .lastFeeding: String(localized: "Последнее кормление")
        case .wetDiapers: String(localized: "Мокрые подгузники")
        case .sleepStatus: String(localized: "Сон малыша")
        case .age: String(localized: "Возраст малыша")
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
        case .feeding:
            String(
                localized: "Начните кормление с нужной стороны, смените грудь или завершите таймер."
            )
        case .feedingScene:
            String(
                localized: "Время с последнего кормления, кольцо напоминания и текущий таймер."
            )
        case .diaper:
            String(localized: "Запишите мокрый подгузник или стул одним нажатием.")
        case .sleep:
            String(localized: "Начните или завершите сон, не открывая дневник.")
        case .sleepScene:
            String(localized: "Текущий сон или время с последнего пробуждения.")
        case .quickActions:
            String(localized: "Кормление, подгузник и сон одним нажатием.")
        case .summary:
            String(
                localized: "Кормления, мокрые подгузники и длительность сна за сегодня, включая текущий сон."
            )
        case .dashboard:
            String(
                localized: "Дневные итоги, таймеры, быстрые действия и последние события."
            )
        case .now:
            String(
                localized: "Активные таймеры, время до кормления и последние записи об уходе."
            )
        case .lastFeeding:
            String(localized: "Время последнего завершённого кормления.")
        case .wetDiapers:
            String(localized: "Мокрые и смешанные подгузники за сегодня.")
        case .sleepStatus:
            String(localized: "Длительность завершённого сна за сегодня.")
        case .age:
            String(localized: "Календарный возраст по подтверждённой дате рождения.")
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
            LockMetricView(metric: metric, symbol: surface.symbol, circular: true)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(spoken))
        default:
            LockMetricView(metric: metric, symbol: surface.symbol, circular: false)
                .padding(margins)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(spoken))
        }
    }

    private var lockMetric: LockMetric {
        guard entry.snapshot != nil, let summary else {
            return LockMetric("—", String(localized: "Откройте дневник"),
                              spoken: String(localized: "\(surface.title). Откройте дневник"))
        }
        guard ready else {
            return LockMetric("—", String(localized: "Выберите дневник"),
                              spoken: String(localized: "\(surface.title). Выберите дневник"))
        }
        switch surface {
        case .age:
            return lockAgeMetric
        case .wetDiapers:
            let count = summary.wetDiapers
            let last = summary.lastWetDiaper?.start
            let detail = if count > 0, let last, Calendar.current.isDate(last, inSameDayAs: entry.date) {
                String(localized: "Последний в \(last.formatted(date: .omitted, time: .shortened))")
            } else {
                String(localized: "За сегодня")
            }
            let value = String(localized: "\(count) мокрых")
            return LockMetric(value, detail, compact: count.formatted(), number: count.formatted(),
                              spoken: String(localized: "Мокрых подгузников сегодня: \(count). \(detail)"))
        case .sleepStatus:
            let value = lockDuration(summary.sleepSeconds)
            let spokenDuration = lockDuration(summary.sleepSeconds, style: .spoken)
            return LockMetric(value, String(localized: "Сон за сегодня"),
                              compact: lockDuration(summary.sleepSeconds, style: .compact),
                              spoken: String(localized: "Завершённый сон сегодня: \(spokenDuration)"))
        default:
            return feedingMetric(summary.lastFeeding)
        }
    }

    private var lockAgeMetric: LockMetric {
        let calendar = WidgetCalendarAge.localCalendar
        guard let birth = entry.snapshot?.birthDay?.date(calendar: calendar) ?? summary?.birthDate else {
            return LockMetric("—", String(localized: "Нет даты рождения"),
                              spoken: String(localized: "Возраст малыша. Укажите дату рождения"))
        }
        guard let age = WidgetCalendarAge(birth: birth, at: entry.date, calendar: calendar) else {
            return LockMetric("—", String(localized: "Дата рождения в будущем"),
                              spoken: String(localized: "Возраст малыша. Дата рождения в будущем"))
        }
        let (days, years, months, remainingDays) = (age.days, age.years, age.months, age.remainingDays)
        let dayText = age.dayText
        let week = age.weekText
        guard years > 0 || months > 0 else {
            return LockMetric(dayText, week, compact: String(localized: "\(days) дн"),
                              number: days.formatted(),
                              spoken: String(localized: "Возраст малыша: \(dayText). \(week)"))
        }

        let monthText = age.monthText
        let value = years > 0 ? age.yearText : monthText
        let compact = years > 0 ? String(localized: "\(years) г") : String(localized: "\(months) мес")
        let remainder = years > 0
            ? (months > 0 ? monthText : nil)
            : (remainingDays > 0 ? WidgetCalendarAge.dayText(remainingDays) : nil)
        let full: String = if years > 0 {
            months > 0 ? String(localized: "\(years) г \(months) мес") : compact
        } else {
            remainingDays > 0 ? String(localized: "\(months) мес \(remainingDays) дн") : compact
        }
        let spoken: String = if years > 0, months > 0 {
            "\(String(localized: "\(years) лет")) \(String(localized: "\(months) месяцев"))"
        } else if years == 0, months > 0, remainingDays > 0 {
            "\(String(localized: "\(months) месяцев")) \(String(localized: "\(remainingDays) дней"))"
        } else {
            value
        }

        return LockMetric(remainder == nil ? value : full, String(localized: "Всего \(dayText)"),
                          compact: compact, number: days.formatted(), inline: full,
                          spoken: String(localized: "Возраст малыша: \(spoken). Всего \(dayText)"))
    }

    private func feedingMetric(_ feed: WidgetSnapshotEvent?) -> LockMetric {
        guard let feed else {
            return LockMetric("—", String(localized: "Нет кормлений"),
                              spoken: String(localized: "Кормлений ещё нет"))
        }
        let time = feed.start.formatted(date: .omitted, time: .shortened)
            .replacingOccurrences(of: " ", with: "\u{00A0}")
        let kind = switch feed.kind {
        case .breast: String(localized: "Грудь")
        case .bottle: String(localized: "Бутылочка")
        case .diaper: String(localized: "Подгузник")
        case .sleep: String(localized: "Сон")
        }
        let amount: String?
        let spokenAmount: String?
        if feed.kind == .bottle {
            let volume = feed.volumeML
            amount = volume > 0 ? String(localized: "\(volume) мл") : nil
            spokenAmount = volume > 0 ? String(localized: "\(volume) миллилитров") : nil
        } else {
            let duration = feed.end.timeIntervalSince(feed.start)
            amount = duration > 0 ? lockDuration(duration) : nil
            spokenAmount = duration > 0 ? lockDuration(duration, style: .spoken) : nil
        }
        let detail = amount.map { String(localized: "\(kind) · \($0)") } ?? kind
        let spokenDetail = spokenAmount.map { String(localized: "\(kind), \($0)") } ?? kind
        let calendar = Calendar.current
        if calendar.isDate(feed.start, inSameDayAs: entry.date) {
            return LockMetric(time, detail,
                              spoken: String(localized: "Последнее кормление сегодня в \(time). \(spokenDetail)"))
        }
        let previousYear = !calendar.isDate(feed.start, equalTo: entry.date, toGranularity: .year)
        let dateStyle = Date.FormatStyle.dateTime.day().month(.wide)
        let compactStyle = Date.FormatStyle.dateTime.day().month(.twoDigits)
        let date = feed.start.formatted(previousYear ? dateStyle.year() : dateStyle)
        let compactDate = feed.start.formatted(previousYear ? compactStyle.year(.twoDigits) : compactStyle)
        return LockMetric(time, detail, context: compactDate,
                          spoken: String(localized: "Последнее кормление \(date) в \(time). \(spokenDetail)"))
    }

    private enum LockDurationStyle {
        case standard, compact, spoken
    }

    private func lockDuration(_ seconds: TimeInterval, style: LockDurationStyle = .standard) -> String {
        if seconds > 0, seconds < 60 {
            return lockSubminuteDuration(style)
        }
        let minutes = Int(seconds / 60)
        let hours = minutes / 60
        let remainder = minutes % 60
        return switch style {
        case .standard: lockStandardDuration(hours: hours, remainder: remainder)
        case .compact: lockCompactDuration(hours: hours, remainder: remainder)
        case .spoken: lockSpokenDuration(hours: hours, remainder: remainder)
        }
    }

    private func lockSubminuteDuration(_ style: LockDurationStyle) -> String {
        switch style {
        case .standard: String(localized: "<1 мин")
        case .compact: String(localized: "<1м")
        case .spoken: String(localized: "меньше минуты")
        }
    }

    private func lockStandardDuration(hours: Int, remainder: Int) -> String {
        if hours == 0 {
            return String(localized: "\(remainder) мин")
        }
        if remainder == 0 {
            return String(localized: "\(hours) ч")
        }
        return String(localized: "\(hours) ч \(remainder) мин")
    }

    private func lockCompactDuration(hours: Int, remainder: Int) -> String {
        if hours == 0 {
            return String(localized: "\(remainder)м")
        }
        if remainder == 0 {
            return String(localized: "\(hours)ч")
        }
        return String(localized: "\(hours)ч \(remainder)м")
    }

    private func lockSpokenDuration(hours: Int, remainder: Int) -> String {
        if hours == 0 {
            return String(localized: "\(remainder) минут")
        }
        if remainder == 0 {
            return String(localized: "\(hours) часов")
        }
        return "\(String(localized: "\(hours) часов")) \(String(localized: "\(remainder) минут"))"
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
        guard let birth = confirmedBirthDate else {
            return ready ? String(localized: "Укажите дату рождения") : "—"
        }
        let parts = Calendar.current.dateComponents(
            [.year, .month, .day],
            from: Calendar.current.startOfDay(for: birth),
            to: Calendar.current.startOfDay(for: entry.date)
        )
        let years = parts.year ?? 0
        let months = parts.month ?? 0
        let days = parts.day ?? 0
        if years > 0 {
            return String(localized: "\(years) г \(months) мес")
        }
        if months > 0 {
            return String(localized: "\(months) мес \(days) дн")
        }
        return String(localized: "\(ageDays ?? 0) дн")
    }
}

private struct LockMetric {
    let value: String
    let detail: String
    let compact: String
    let number: String
    private let inlineValue: String?
    let context: String?
    let spoken: String

    var inline: String {
        if let context {
            return String(localized: "\(context) \(value)")
        }
        return inlineValue ?? (value == "—" ? detail : value)
    }

    init(_ value: String, _ detail: String, compact: String? = nil, number: String? = nil,
         inline: String? = nil, context: String? = nil, spoken: String)
    {
        self.value = value
        self.detail = detail
        self.compact = compact ?? value
        self.number = number ?? value
        inlineValue = inline
        self.context = context
        self.spoken = spoken
    }
}

private struct LockMetricView: View {
    let metric: LockMetric
    let symbol: String
    let circular: Bool
    @ScaledMetric(relativeTo: .title2) private var valueSize = 22.0
    @ScaledMetric(relativeTo: .body) private var symbolSize = 17.0
    @ScaledMetric(relativeTo: .caption) private var detailSize = 13.0
    @ScaledMetric(relativeTo: .largeTitle) private var compactValueSize = 12.0
    @ScaledMetric(relativeTo: .largeTitle) private var compactNumberSize = 14.0

    var body: some View {
        if circular {
            circle
        } else {
            rectangle
        }
    }

    private var rectangle: some View {
        let (value, compact, context) = (metric.value, metric.compact, metric.context)

        return ViewThatFits {
            reading(metric.detail, date: context)
            if let context {
                reading(context)
                headline(metric.inline, compact: true)
                VStack(alignment: .leading, spacing: 1) {
                    compactText(value)
                    compactText(context)
                }
                .fixedSize()
            } else {
                headline(value)
                if compact != value {
                    headline(compact)
                }
                headline(compact, compact: true)
                headline(value, showsSymbol: false)
                if compact != value {
                    headline(compact, showsSymbol: false)
                }
                compactText(compact).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func reading(_ subtitle: String, date: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: AppDesign.Spacing.related) {
                headline(metric.value)
                if let date {
                    detailText(date)
                }
            }
            detailText(subtitle)
        }.fixedSize()
    }

    private func headline(_ text: String, compact: Bool = false, showsSymbol: Bool = true) -> some View {
        HStack(spacing: AppDesign.Spacing.related) {
            if showsSymbol {
                icon(size: compact ? compactValueSize : symbolSize)
            }
            if compact {
                compactText(text)
            } else {
                metricText(text, size: valueSize)
            }
        }.fixedSize()
    }

    private func metricText(_ text: String, size: CGFloat) -> some View {
        Text(text).font(.system(size: size, weight: .bold, design: .rounded)).monospacedDigit()
    }

    private func compactText(_ text: String) -> some View {
        metricText(text, size: compactValueSize).fontWidth(.condensed)
    }

    private func detailText(_ text: String) -> some View {
        Text(text).font(.system(size: detailSize, weight: .medium)).foregroundStyle(.primary).monospacedDigit()
    }

    private func icon(size: CGFloat) -> some View {
        Image(systemName: symbol).font(.system(size: size, weight: .semibold)).widgetAccentable()
    }

    private var circle: some View {
        let number = metricText(metric.number, size: valueSize).fixedSize()

        return ZStack {
            AccessoryWidgetBackground()
            ViewThatFits {
                VStack(spacing: 1) {
                    icon(size: detailSize)
                    number
                }
                .fixedSize()
                // The lower row has less width than a number centered on the diameter.
                .padding(.horizontal, 8)
                number.padding(.horizontal, 3)
                metricText(metric.number, size: compactNumberSize).fontWidth(.condensed).fixedSize()
                    .padding(.horizontal, 3)
                compactText(metric.number).fixedSize()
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
