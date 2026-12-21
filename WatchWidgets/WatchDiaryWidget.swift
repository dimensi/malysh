import Foundation
import SwiftUI
import WidgetKit

@main
struct WatchWidgetsBundle: WidgetBundle {
    var body: some Widget {
        WatchFeedingWidget()
        WatchSleepWidget()
        WatchAgeWidget()
    }
}

private enum WatchComplicationSurface: String {
    /// The installed feeding complication keeps its original kind.
    case feeding = "WatchDiaryWidget"
    case sleep = "WatchSleepWidget"
}

private struct WatchFeedingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WatchComplicationSurface.feeding.rawValue,
                            provider: WatchComplicationTimeline(surface: .feeding))
        { entry in
            WatchComplicationView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Кормление")
        .description("Последнее кормление, активный таймер и ориентир по настроенному интервалу.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

private struct WatchSleepWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WatchComplicationSurface.sleep.rawValue,
                            provider: WatchComplicationTimeline(surface: .sleep))
        { entry in
            WatchComplicationView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Сон")
        .description("Текущий сон или время бодрствования после последнего пробуждения.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

private enum WatchComplicationState {
    case stale
    case unavailable
    case empty
    case active(start: Date)
    case sleeping(start: Date)
    case remaining(since: Date, due: Date)
    case due(at: Date)
    case elapsed(since: Date)
    case awake(since: Date)
}

private struct WatchComplicationEntry: TimelineEntry {
    let date: Date
    let surface: WatchComplicationSurface
    let diaryID: UUID?
    let name: String?
    /// The one timer this timeline displays: breast for feeding, sleep for the
    /// sleep surface, or sleep as the feeding rectangular fallback.
    let active: CareEvent?
    let sleepFallback: Bool
    /// The latest feed, excluded from reminders or not.
    let lastFeeding: Date?
    /// The feed the interval counts from: it drives the ring, `lastFeeding` only the elapsed time.
    let feedingAnchor: Date?
    let nextFeedingAt: Date?
    let lastSleepEnd: Date?
    let isStale: Bool

    var state: WatchComplicationState {
        if isStale {
            return .stale
        }
        guard diaryID != nil else { return .unavailable }
        if sleepFallback, let active {
            return .sleeping(start: active.start)
        }
        switch surface {
        case .feeding:
            if let active {
                return .active(start: active.start)
            }
            if let nextFeedingAt {
                guard date < nextFeedingAt else { return .due(at: nextFeedingAt) }
                return .remaining(since: feedingAnchor ?? nextFeedingAt, due: nextFeedingAt)
            }
            if let lastFeeding {
                return .elapsed(since: lastFeeding)
            }
            return .empty
        case .sleep:
            if let active {
                return .active(start: active.start)
            }
            if let lastSleepEnd {
                return .awake(since: lastSleepEnd)
            }
            return .empty
        }
    }

    var url: URL {
        guard !isStale, let active, let diaryID else {
            return WidgetRoute(.today, babyID: diaryID).url
        }
        return WidgetRoute(.activity, babyID: diaryID, eventID: active.id).url
    }

    var progress: Double? {
        state.progress(at: date)
    }

    var symbol: String {
        state.symbol(for: surface)
    }

    var title: String {
        state.title(for: surface)
    }

    var value: String {
        state.value(at: date)
    }

    var detail: String {
        state.detail(name: name, surface: surface)
    }

    var inlineText: String {
        state.inlineText(at: date, surface: surface)
    }

    var accessibilityLabel: String {
        state.accessibilityLabel(at: date, name: name, surface: surface, hasDiary: diaryID != nil)
    }

    func at(_ date: Date, staleAt: Date?, localTimer: Bool) -> WatchComplicationEntry {
        WatchComplicationEntry(
            date: date,
            surface: surface,
            diaryID: diaryID,
            name: name,
            active: active,
            sleepFallback: sleepFallback,
            lastFeeding: lastFeeding,
            feedingAnchor: feedingAnchor,
            nextFeedingAt: nextFeedingAt,
            lastSleepEnd: lastSleepEnd,
            isStale: !localTimer && staleAt.map { $0 <= date } == true
        )
    }
}

private extension WatchComplicationState {
    func progress(at date: Date) -> Double? {
        switch self {
        case .due:
            return 1
        case let .remaining(since, due):
            guard due > since else { return 1 }
            return min(1, max(0, date.timeIntervalSince(since) / due.timeIntervalSince(since)))
        default:
            return nil
        }
    }

    func symbol(for surface: WatchComplicationSurface) -> String {
        switch self {
        case .stale: "clock.badge.exclamationmark"
        case .unavailable, .empty: surface == .feeding ? "drop.fill" : "moon.zzz.fill"
        case .active: surface == .feeding ? "timer" : "moon.zzz.fill"
        case .sleeping: "moon.zzz.fill"
        case .remaining: "drop.fill"
        case .due: "bell.fill"
        case .elapsed: "clock.arrow.circlepath"
        case .awake: "sun.max.fill"
        }
    }

    func title(for surface: WatchComplicationSurface) -> String {
        switch self {
        case .stale: String(localized: "Данные устарели")
        case .unavailable, .empty:
            if surface == .feeding {
                String(localized: "Кормление")
            } else {
                String(localized: "Сон")
            }
        case .active:
            if surface == .feeding {
                String(localized: "Кормление")
            } else {
                String(localized: "Спит")
            }
        case .sleeping: String(localized: "Спит")
        case .remaining, .due, .elapsed: String(localized: "Кормление")
        case .awake: String(localized: "Бодрствует")
        }
    }

    func value(at date: Date) -> String {
        switch self {
        case .stale, .unavailable, .empty: "—"
        case .due: "0:00"
        case let .active(start), let .sleeping(start):
            Self.clock(minutes: Self.elapsedMinutes(since: start, at: date))
        case let .remaining(_, due):
            Self.clock(minutes: Self.remainingMinutes(until: due, at: date))
        case let .elapsed(since), let .awake(since):
            Self.clock(minutes: Self.elapsedMinutes(since: since, at: date))
        }
    }

    func detail(name: String?, surface: WatchComplicationSurface) -> String {
        switch self {
        case .stale:
            name.map { String(localized: "\($0) · обновите данные на iPhone") }
                ?? String(localized: "Обновите данные на iPhone")
        case .unavailable:
            String(localized: "Откройте дневник")
        case .empty:
            switch surface {
            case .feeding:
                name.map { String(localized: "\($0) · нет кормлений") }
                    ?? String(localized: "Нет кормлений")
            case .sleep:
                name.map { String(localized: "\($0) · нет данных о сне") }
                    ?? String(localized: "Нет данных о сне")
            }
        case let .active(start), let .sleeping(start):
            Self.named(name, String(localized: "с \(Self.shortTime(start))"))
        case let .remaining(_, due):
            Self.named(name, String(localized: "ориентир в \(Self.shortTime(due))"))
        case let .due(at):
            Self.named(name, String(localized: "ориентир в \(Self.shortTime(at))"))
        case let .elapsed(since):
            Self.named(name, String(localized: "было в \(Self.shortTime(since))"))
        case let .awake(since):
            Self.named(name, String(localized: "после сна в \(Self.shortTime(since))"))
        }
    }

    func inlineText(at date: Date, surface: WatchComplicationSurface) -> String {
        switch self {
        case .stale: String(localized: "Данные устарели")
        case .unavailable: String(localized: "Откройте дневник")
        case .empty: emptyInlineText(surface)
        case .active: activeInlineText(at: date, surface: surface)
        case .sleeping: String(localized: "Спит \(value(at: date))")
        case .remaining: String(localized: "До ориентира \(value(at: date))")
        case .due: String(localized: "Кормление · ориентир")
        case .elapsed: String(localized: "Кормление \(value(at: date)) назад")
        case .awake: String(localized: "Бодрствует \(value(at: date))")
        }
    }

    private func emptyInlineText(_ surface: WatchComplicationSurface) -> String {
        if surface == .feeding {
            return String(localized: "Нет кормлений")
        }
        return String(localized: "Нет данных о сне")
    }

    private func activeInlineText(at date: Date, surface: WatchComplicationSurface) -> String {
        if surface == .feeding {
            return String(localized: "Кормление \(value(at: date))")
        }
        return String(localized: "Спит \(value(at: date))")
    }

    func accessibilityLabel(at date: Date, name: String?, surface: WatchComplicationSurface,
                            hasDiary: Bool) -> String
    {
        switch self {
        case .stale:
            return accessibilityPhrase(
                String(localized: "данные виджета устарели. Обновите данные на iPhone."),
                name: name, hasDiary: hasDiary
            )
        case .unavailable:
            return String(localized: "Откройте дневник на iPhone.")
        case .empty:
            let phrase = surface == .feeding
                ? String(localized: "нет данных о кормлении.")
                : String(localized: "нет данных о сне.")
            return accessibilityPhrase(phrase, name: name, hasDiary: hasDiary)
        case let .due(at):
            return accessibilityPhrase(
                String(localized: "ориентир в \(Self.shortTime(at))."),
                name: name, hasDiary: hasDiary
            )
        case let .remaining(_, due):
            let remaining = Self.spoken(minutes: Self.remainingMinutes(until: due, at: date))
            return accessibilityPhrase(
                String(localized: "до ориентира \(remaining)."),
                name: name, hasDiary: hasDiary
            )
        case let .active(start):
            let elapsed = Self.spoken(minutes: Self.elapsedMinutes(since: start, at: date))
            let phrase = surface == .feeding
                ? String(localized: "идёт кормление, прошло \(elapsed).")
                : String(localized: "спит, прошло \(elapsed).")
            return accessibilityPhrase(phrase, name: name, hasDiary: hasDiary)
        case let .sleeping(start):
            let elapsed = Self.spoken(minutes: Self.elapsedMinutes(since: start, at: date))
            return accessibilityPhrase(
                String(localized: "спит, прошло \(elapsed)."),
                name: name, hasDiary: hasDiary
            )
        case let .elapsed(since):
            let elapsed = Self.spoken(minutes: Self.elapsedMinutes(since: since, at: date))
            return accessibilityPhrase(
                String(localized: "с последнего кормления прошло \(elapsed)."),
                name: name, hasDiary: hasDiary
            )
        case let .awake(since):
            let elapsed = Self.spoken(minutes: Self.elapsedMinutes(since: since, at: date))
            return accessibilityPhrase(
                String(localized: "бодрствует \(elapsed)."),
                name: name, hasDiary: hasDiary
            )
        }
    }

    private func accessibilityPhrase(_ phrase: String, name: String?, hasDiary: Bool) -> String {
        guard hasDiary, let name else { return phrase }
        return String(localized: "\(name): \(phrase)")
    }

    private static func named(_ name: String?, _ text: String) -> String {
        name.map { String(localized: "\($0) · \(text)") } ?? text
    }

    private static func elapsedMinutes(since start: Date, at date: Date) -> Int {
        max(0, Int(date.timeIntervalSince(start) / 60))
    }

    private static func remainingMinutes(until due: Date, at date: Date) -> Int {
        max(0, Int(ceil(due.timeIntervalSince(date) / 60)))
    }

    private static func clock(minutes: Int) -> String {
        String(format: "%d:%02d", minutes / 60, minutes % 60)
    }

    private static func shortTime(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    private static func spoken(minutes: Int) -> String {
        guard minutes > 0 else { return String(localized: "меньше минуты") }
        let hours = minutes / 60
        let remainder = minutes % 60
        var parts: [String] = []
        if hours > 0 {
            parts.append(String(localized: "\(hours) часов"))
        }
        if remainder > 0 {
            parts.append(String(localized: "\(remainder) минут"))
        }
        return parts.joined(separator: " ")
    }
}

private extension WatchComplicationEntry {
    static func preview(surface: WatchComplicationSurface, date: Date) -> WatchComplicationEntry {
        let id = UUID()
        switch surface {
        case .feeding:
            return WatchComplicationEntry(
                date: date,
                surface: .feeding,
                diaryID: id,
                name: String(localized: "app.name"),
                active: nil,
                sleepFallback: false,
                lastFeeding: date.addingTimeInterval(-35 * 60),
                feedingAnchor: date.addingTimeInterval(-35 * 60),
                nextFeedingAt: date.addingTimeInterval(85 * 60),
                lastSleepEnd: nil,
                isStale: false
            )
        case .sleep:
            return WatchComplicationEntry(
                date: date,
                surface: .sleep,
                diaryID: id,
                name: String(localized: "app.name"),
                active: CareEvent(babyID: id, kind: .sleep, start: date.addingTimeInterval(-45 * 60)),
                sleepFallback: false,
                lastFeeding: nil,
                feedingAnchor: nil,
                nextFeedingAt: nil,
                lastSleepEnd: nil,
                isStale: false
            )
        }
    }
}

private struct WatchComplicationTimeline: TimelineProvider {
    let surface: WatchComplicationSurface

    private static let minuteHorizon: TimeInterval = 4 * 60 * 60
    private static let maximumMinuteEntries = 240
    private static let idleRefresh: TimeInterval = 30 * 60

    func placeholder(in _: Context) -> WatchComplicationEntry {
        .preview(surface: surface, date: .now)
    }

    func getSnapshot(in context: Context, completion: @escaping (WatchComplicationEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : timeline(family: context.family).entries[0])
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<WatchComplicationEntry>) -> Void) {
        completion(timeline(family: context.family))
    }

    private func timeline(family: WidgetFamily) -> Timeline<WatchComplicationEntry> {
        let now = Date()
        let state = WatchLocalState.fileURL.flatMap { try? WatchLocalState.read(from: $0) }
        let diary = state?.selectedDiary
        let active = effectiveActive(diary, family: family)
        let localTimer = isLocalTimer(state, active: active)
        let staleAt = state?.snapshot?.staleAt
        let base = entry(date: now, diary: diary, active: active, staleAt: staleAt, localTimer: localTimer)

        guard !base.isStale else {
            return Timeline(entries: [base], policy: .after(now.addingTimeInterval(Self.idleRefresh)))
        }

        let horizon = now.addingTimeInterval(Self.minuteHorizon)
        let freshUntil = localTimer ? horizon : min(horizon, staleAt ?? horizon)
        let minutes = minuteDates(after: now, until: freshUntil, entry: base)
        var entries = [base]
        entries.append(contentsOf: minutes.map { base.at($0, staleAt: staleAt, localTimer: localTimer) })

        // Keep the due transition even when it falls past the minute horizon, so a
        // delayed WidgetKit reload cannot leave a stale countdown across the due date.
        if case let .remaining(_, due) = base.state,
           due > (entries.last?.date ?? now),
           staleAt.map({ due <= $0 }) ?? true
        {
            entries.append(base.at(due, staleAt: staleAt, localTimer: localTimer))
        }
        if let staleAt, !localTimer, staleAt > now, entries.last?.date != staleAt {
            entries.append(base.at(staleAt, staleAt: staleAt, localTimer: localTimer))
        }

        let policy: TimelineReloadPolicy = minutes.last.map {
            .after($0)
        } ?? .after(now.addingTimeInterval(Self.idleRefresh))
        return Timeline(entries: entries, policy: policy)
    }

    private func effectiveActive(_ diary: WatchDiary?, family: WidgetFamily) -> CareEvent? {
        switch surface {
        case .feeding:
            if let breast = diary?.active(.breast) {
                return breast
            }
            return family == .accessoryRectangular ? diary?.active(.sleep) : nil
        case .sleep:
            return diary?.active(.sleep)
        }
    }

    private func isLocalTimer(_ state: WatchLocalState?, active: CareEvent?) -> Bool {
        guard let active else { return false }
        return state?.pending.contains { $0.action.createsEvent && $0.eventID == active.id } == true
    }

    private func minuteDates(after now: Date, until limit: Date, entry: WatchComplicationEntry) -> [Date] {
        let dates: [Date] = switch entry.state {
        case let .active(start), let .sleeping(start): strideDates(base: start, after: now, until: limit)
        case let .elapsed(since): strideDates(base: since, after: now, until: limit)
        case let .awake(since): strideDates(base: since, after: now, until: limit)
        case let .remaining(_, due): countdownDates(due: due, after: now, until: limit)
        case .stale, .unavailable, .empty, .due: []
        }
        return Array(dates.prefix(Self.maximumMinuteEntries))
    }

    private func strideDates(base: Date, after now: Date, until limit: Date) -> [Date] {
        // The first tick is the next whole minute strictly after now.
        var index = max(1, Int(floor(now.timeIntervalSince(base) / 60)) + 1)
        var result: [Date] = []
        while result.count < Self.maximumMinuteEntries {
            let date = base.addingTimeInterval(Double(index) * 60)
            guard date <= limit else { break }
            result.append(date)
            index += 1
        }
        return result
    }

    private func countdownDates(due: Date, after now: Date, until limit: Date) -> [Date] {
        guard due > now, now < limit else { return [] }
        let remainingMinutes = Int(ceil(due.timeIntervalSince(now) / 60))
        var result: [Date] = []
        for minutes in stride(from: remainingMinutes - 1, through: 0, by: -1) {
            guard result.count < Self.maximumMinuteEntries else { break }
            let date = due.addingTimeInterval(-Double(minutes) * 60)
            guard date <= limit else { break }
            guard date > now else { continue }
            result.append(date)
        }
        return result
    }

    private func entry(date: Date, diary: WatchDiary?, active: CareEvent?,
                       staleAt: Date?, localTimer: Bool) -> WatchComplicationEntry
    {
        WatchComplicationEntry(
            date: date,
            surface: surface,
            diaryID: diary?.id,
            name: diary?.name,
            active: active,
            sleepFallback: surface == .feeding && active?.kind == .sleep,
            lastFeeding: diary?.lastFeeding(at: date)?.feedingReferenceDate,
            feedingAnchor: diary?.latestCompletedFeeding?.feedingReferenceDate,
            nextFeedingAt: diary?.nextFeedingAt,
            lastSleepEnd: diary?.latestCompletedSleep.map { $0.end ?? $0.start },
            isStale: !localTimer && staleAt.map { $0 <= date } == true
        )
    }
}

private struct WatchComplicationView: View {
    let entry: WatchComplicationEntry

    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular:
                circular
            case .accessoryInline:
                inline
            default:
                rectangular
            }
        }
        .widgetURL(entry.url)
    }

    private var circular: some View {
        ZStack {
            AccessoryWidgetBackground()
            if let progress = entry.progress {
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(1)
                    .widgetAccentable()
            }
            VStack(spacing: 0) {
                Image(systemName: entry.symbol)
                    .font(.caption2.weight(.semibold))
                    .widgetAccentable()
                Text(entry.value)
                    .font(.caption2.bold())
                    .fontDesign(.rounded)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
                    .widgetAccentable()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entry.accessibilityLabel)
        .privacySensitive()
    }

    private var rectangular: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: entry.symbol)
                .font(.subheadline.weight(.semibold))
                .widgetAccentable()
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(entry.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    Text(entry.value)
                        .font(.subheadline.weight(.semibold))
                        .fontDesign(.rounded)
                        .monospacedDigit()
                        .lineLimit(1)
                        .layoutPriority(1)
                        .widgetAccentable()
                }
                Text(entry.detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entry.accessibilityLabel)
        .privacySensitive()
    }

    private var inline: some View {
        Label(entry.inlineText, systemImage: entry.symbol)
            .accessibilityLabel(entry.accessibilityLabel)
            .privacySensitive()
    }
}
