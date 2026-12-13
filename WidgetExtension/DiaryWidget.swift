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
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.widgetContentMargins) private var margins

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
            if [.accessoryCircular, .accessoryRectangular, .accessoryInline].contains(family) {
                lockContent
                    .padding(margins)
                    .foregroundStyle(AppDesign.Palette.primaryText)
                    .containerBackground(for: .widget) { AppDesign.Palette.cardBackground }
            } else {
                HomeDiaryWidget(entry: entry, surface: surface, age: confirmedBirthDate == nil ? nil : ageText)
            }
        }
        .privacySensitive()
        .widgetURL(WidgetRoute(surface == .diaper ? .history : .today, babyID: babyID).url)
    }

    @ViewBuilder private var lockContent: some View {
        if family == .accessoryInline {
            if typeSize >= .accessibility2 {
                Image(systemName: surface.symbol).resizable().scaledToFit().frame(width: 20, height: 20)
                    .accessibilityLabel(lockAccessibility)
            } else {
                HStack(spacing: 4) {
                    if typeSize <= .large {
                        Image(systemName: surface.symbol)
                    }
                    lockValue
                }.font(.caption2).accessibilityElement(children: .ignore).accessibilityLabel(lockAccessibility)
            }
        } else if family == .accessoryCircular {
            VStack(spacing: 2) {
                if typeSize <= .large {
                    Image(systemName: surface.symbol).font(.caption).widgetAccentable()
                }
                Text(lockNumericValue).font(typeSize > .large ? .caption2 : .title2).bold().monospacedDigit()
                if typeSize <= .large {
                    Text(surface == .age ? "дней" : "сегодня").font(.caption2)
                }
            }.accessibilityElement(children: .ignore).accessibilityLabel(lockAccessibility)
        } else {
            VStack(alignment: .leading, spacing: 2) {
                if typeSize <= .large {
                    Label(surface.title, systemImage: surface.symbol).font(.caption.weight(.semibold))
                }
                if typeSize >= .accessibility2 {
                    Text(lockCompactValue).font(.caption2).monospacedDigit()
                } else {
                    lockValue.font(.caption)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .accessibilityElement(children: .ignore).accessibilityLabel(lockAccessibility)
        }
    }

    @ViewBuilder private var lockValue: some View {
        switch surface {
        case .wetDiapers: Text(ready ? "\(summary?.wetDiapers ?? 0) мокрых сегодня" : "—")
        case .age: Text(ageText)
        case .sleepStatus:
            Text(ready ? "Сон: \(duration(summary?.sleepSeconds ?? 0))" : "—")
        default: lastFeedingTime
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

    private var lockNumericValue: String {
        surface == .age ? ageDays.map(String.init) ?? "—" : ready ? "\(summary?.wetDiapers ?? 0)" : "—"
    }

    private var lockCompactValue: String {
        switch surface {
        case .age: ageDays.map(String.init) ?? "—"
        case .wetDiapers: lockNumericValue
        case .sleepStatus: ready ? duration(summary?.sleepSeconds ?? 0) : "—"
        default: summary?.lastFeeding?.start.formatted(date: .omitted, time: .shortened) ?? "—"
        }
    }

    private var lockAccessibility: String {
        switch surface {
        case .age: "Возраст малыша: " + ageText
        case .wetDiapers: "Мокрых подгузников сегодня: " + lockNumericValue
        case .sleepStatus: ready ? "Завершённый сон сегодня: \(duration(summary?.sleepSeconds ?? 0))" : "Откройте дневник"
        default: summary?.lastFeeding
            .map { "Последнее кормление: \($0.kind.label), \($0.start.formatted(date: .omitted, time: .shortened))" }
            ?? (ready ? "Кормлений ещё нет" : "Откройте дневник")
        }
    }

    @ViewBuilder private var lastFeedingTime: some View {
        if let feed = summary?.lastFeeding {
            let time = Calendar.current.isDate(feed.start, inSameDayAs: entry.date)
                ? feed.start.formatted(date: .omitted, time: .shortened)
                : feed.start.formatted(.dateTime.day().month().hour().minute())
            Text(time).font(.caption).monospacedDigit().accessibilityLabel("Последнее кормление: " + time)
        } else {
            Text(ready ? "Кормлений ещё нет" : "—").font(.caption)
        }
    }

    private func duration(_ seconds: TimeInterval) -> String {
        let minutes = max(0, Int(seconds / 60))
        return minutes >= 60 ? "\(minutes / 60) ч \(minutes % 60) м" : "\(minutes) м"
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
