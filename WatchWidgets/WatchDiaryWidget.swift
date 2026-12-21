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
    case sleepPaused(since: Date, slept: TimeInterval)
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
        if let active, sleepFallback || surface == .sleep {
            if let pause = active.sleepSession?.pauseStartedAt {
                return .sleepPaused(since: pause, slept: active.sleepElapsed(at: date))
            }
            return .sleeping(start: active.sleepTimerOrigin ?? active.start)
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
        case .sleepPaused: "pause.circle.fill"
        case .remaining: "drop.fill"
        case .due: "bell.fill"
        case .elapsed: "clock.arrow.circlepath"
        case .awake: "sun.max.fill"
        }
    }

    func title(for surface: WatchComplicationSurface) -> String {
        switch self {
        case .stale: "Данные устарели"
        case .unavailable, .empty: surface == .feeding ? "Кормление" : "Сон"
        case .active: surface == .feeding ? "Кормление" : "Спит"
        case .sleeping: "Спит"
        case .sleepPaused: "Пауза"
        case .remaining, .due, .elapsed: "Кормление"
        case .awake: "Бодрствует"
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
        case let .elapsed(since), let .awake(since), let .sleepPaused(since, _):
            Self.clock(minutes: Self.elapsedMinutes(since: since, at: date))
        }
    }

    func detail(name: String?, surface: WatchComplicationSurface) -> String {
        switch self {
        case .stale:
            return name.map { "\($0) · обновите данные на iPhone" } ?? "Обновите данные на iPhone"
        case .unavailable:
            return "Откройте дневник"
        case .empty:
            let text = surface == .feeding ? "нет кормлений" : "нет данных о сне"
            return name.map { "\($0) · \(text)" } ?? (surface == .feeding ? "Нет кормлений" : "Нет данных о сне")
        case let .active(start), let .sleeping(start):
            return Self.named(name, "с \(Self.shortTime(start))")
        case let .remaining(_, due):
            return Self.named(name, "ориентир в \(Self.shortTime(due))")
        case let .due(at):
            return Self.named(name, "ориентир в \(Self.shortTime(at))")
        case let .elapsed(since):
            return Self.named(name, "было в \(Self.shortTime(since))")
        case let .awake(since):
            return Self.named(name, "после сна в \(Self.shortTime(since))")
        case let .sleepPaused(_, slept):
            return Self.named(name, "сна: \(Self.clock(minutes: Int(slept / 60)))")
        }
    }

    func inlineText(at date: Date, surface: WatchComplicationSurface) -> String {
        switch self {
        case .stale: "Данные устарели"
        case .unavailable: "Откройте дневник"
        case .empty: surface == .feeding ? "Нет кормлений" : "Нет данных о сне"
        case .active: surface == .feeding ? "Кормление \(value(at: date))" : "Спит \(value(at: date))"
        case .sleeping: "Спит \(value(at: date))"
        case .sleepPaused: "Пауза \(value(at: date))"
        case .remaining: "До ориентира \(value(at: date))"
        case .due: "Кормление · ориентир"
        case .elapsed: "Кормление \(value(at: date)) назад"
        case .awake: "Бодрствует \(value(at: date))"
        }
    }

    func accessibilityLabel(at date: Date, name: String?, surface: WatchComplicationSurface,
                            hasDiary: Bool) -> String
    {
        let prefix = accessibilityPrefix(name: name, hasDiary: hasDiary)
        switch self {
        case .stale:
            return prefix + "данные виджета устарели. Обновите данные на iPhone."
        case .unavailable:
            return "Откройте дневник на iPhone."
        case .empty:
            return prefix + (surface == .feeding ? "нет данных о кормлении." : "нет данных о сне.")
        case let .due(at):
            return prefix + "ориентир в \(Self.shortTime(at))."
        case let .remaining(_, due):
            return prefix + "до ориентира \(Self.spoken(minutes: Self.remainingMinutes(until: due, at: date)))."
        case let .active(start):
            let elapsed = Self.spoken(minutes: Self.elapsedMinutes(since: start, at: date))
            return surface == .feeding
                ? prefix + "идёт кормление, прошло \(elapsed)."
                : prefix + "спит, прошло \(elapsed)."
        case let .sleeping(start):
            return prefix + "спит, прошло \(Self.spoken(minutes: Self.elapsedMinutes(since: start, at: date)))."
        case let .sleepPaused(since, slept):
            let pause = Self.spoken(minutes: Self.elapsedMinutes(since: since, at: date))
            let total = Self.spoken(minutes: Int(slept / 60))
            return prefix + "пауза \(pause). Время сна \(total)."
        case let .elapsed(since):
            let elapsed = Self.spoken(minutes: Self.elapsedMinutes(since: since, at: date))
            return prefix + "с последнего кормления прошло \(elapsed)."
        case let .awake(since):
            return prefix + "бодрствует \(Self.spoken(minutes: Self.elapsedMinutes(since: since, at: date)))."
        }
    }

    private func accessibilityPrefix(name: String?, hasDiary: Bool) -> String {
        switch self {
        case .unavailable:
            return ""
        default:
            guard hasDiary else { return "" }
            return name.map { "\($0): " } ?? ""
        }
    }

    private static func named(_ name: String?, _ text: String) -> String {
        name.map { "\($0) · \(text)" } ?? text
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
        guard minutes > 0 else { return "меньше минуты" }
        let hours = minutes / 60
        let remainder = minutes % 60
        var parts: [String] = []
        if hours > 0 {
            parts.append("\(hours) \(plural(hours, one: "час", few: "часа", many: "часов"))")
        }
        if remainder > 0 {
            parts.append("\(remainder) \(plural(remainder, one: "минута", few: "минуты", many: "минут"))")
        }
        return parts.joined(separator: " ")
    }

    private static func plural(_ value: Int, one: String, few: String, many: String) -> String {
        if (11 ... 14).contains(value % 100) {
            return many
        }
        switch value % 10 {
        case 1: return one
        case 2 ... 4: return few
        default: return many
        }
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
                name: "Малыш",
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
                name: "Малыш",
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
        case let .awake(since), let .sleepPaused(since, _): strideDates(base: since, after: now, until: limit)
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
