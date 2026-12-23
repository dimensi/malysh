import AppIntents
import Foundation

struct LastFeedingIntent: AppIntent {
    static let title: LocalizedStringResource = "Последнее кормление"
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Date> & ProvidesDialog {
        do {
            let runtime = try await CareShortcutAccess.require()
            let snapshot = try CareShortcutQuerySnapshot(store: runtime.store)
            let start = await CareShortcutQueries.lastFeeding(in: snapshot.events, now: snapshot.now)
            try snapshot.validate(in: runtime.store)
            guard let start else { throw AppIntentError(wrapping: NoFeedingError()) }

            return .result(
                value: start,
                dialog: "Последнее кормление началось \(start.formatted(date: .abbreviated, time: .shortened))."
            )
        } catch let error as CareShortcutAccess.Failure {
            throw AppIntentError(wrapping: error)
        }
    }
}

struct SleepTodayIntent: AppIntent {
    static let title: LocalizedStringResource = "Сон за сегодня"
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        do {
            let runtime = try await CareShortcutAccess.require()
            let snapshot = try CareShortcutQuerySnapshot(store: runtime.store)
            let minutes = await CareShortcutQueries.sleepToday(
                in: snapshot.events,
                now: snapshot.now,
                calendar: .current
            )
            try snapshot.validate(in: runtime.store)

            return .result(value: minutes, dialog: "Сон за сегодня: \(minutes) мин.")
        } catch let error as CareShortcutAccess.Failure {
            throw AppIntentError(wrapping: error)
        }
    }
}

struct DiarySummaryIntent: AppIntent {
    static let title: LocalizedStringResource = "Сводка дневника"
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(
        title: "Период",
        supportedValues: [
            .today, .yesterday, .last3Days, .last7Days, .last30Days,
            .last1Hour, .last2Hours, .last3Hours, .last4Hours, .last5Hours, .last6Hours,
            .last8Hours, .last10Hours, .last12Hours, .last24Hours,
        ]
    )
    var period: DiaryExportShortcutPeriod?

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        do {
            let runtime = try await CareShortcutAccess.require()
            let selectedPeriod = period ?? .today
            guard case let .range(period) = selectedPeriod.selection else {
                throw AppIntentError(wrapping: DiaryAutoExportError.invalidPeriod)
            }
            let snapshot = try CareShortcutQuerySnapshot(store: runtime.store)
            let summary = try await CareShortcutQueries.summary(
                in: snapshot.events, period: period, now: snapshot.now, calendar: .current
            )
            try snapshot.validate(in: runtime.store)

            let summaryResource: LocalizedStringResource = """
            \(selectedPeriod.localizedStringResource). Кормления: \(summary.feedings). Из бутылочки: \
            \(summary.bottleML) мл. Сон: \(summary.sleepMinutes) мин. Подгузники: \(summary.diapers).
            """
            return .result(
                value: String(localized: summaryResource),
                dialog: IntentDialog(summaryResource)
            )
        } catch let error as CareShortcutAccess.Failure {
            throw AppIntentError(wrapping: error)
        }
    }
}

private struct NoFeedingError: Error, CustomLocalizedStringResourceConvertible {
    var localizedStringResource: LocalizedStringResource {
        "В выбранном дневнике пока нет записей о кормлении грудью или из бутылочки."
    }
}

@MainActor
private struct CareShortcutQuerySnapshot {
    let diaryID: UUID
    let generation: UUID
    let accessRevision: UUID
    let events: [CareEvent]
    let now = Date()

    init(store: AppStore) throws {
        guard let diaryID = store.selectedID else { throw CareShortcutAccess.Failure.diaryUnavailable }
        self.diaryID = diaryID
        generation = store.persistence.generation
        accessRevision = store.autoExportAccessRevision
        events = store.events
    }

    func validate(in store: AppStore) throws {
        try Task.checkCancellation()
        guard CareShortcutAccess.isAllowed else { throw CareShortcutAccess.Failure.locked }
        guard store.autoExportAccessRevision == accessRevision,
              store.canUseCareShortcuts(for: diaryID, generation: generation)
        else { throw CareShortcutAccess.Failure.diaryUnavailable }
    }
}

enum CareShortcutQueries {
    struct Summary: Equatable, Sendable {
        var feedings = 0
        var bottleML = 0
        var sleepMinutes = 0
        var diapers = 0
    }

    @concurrent
    static func lastFeeding(in events: [CareEvent], now: Date) async -> Date? {
        events.lazy
            .filter { $0.start <= now && ($0.kind == .breast || $0.kind == .bottle) }
            .map(\.start)
            .max()
    }

    @concurrent
    static func sleepToday(in events: [CareEvent], now: Date, calendar: Calendar) async -> Int {
        let today = DailyStatistics(events: events, day: now, calendar: calendar, now: now)
        return Int(today.sleepSeconds / 60)
    }

    @concurrent
    static func summary(
        in events: [CareEvent], period: DiaryExportPeriod, now: Date, calendar: Calendar
    ) async throws -> Summary {
        let range = try period.resolve(now: now, calendar: calendar)
        let cutoff = min(now, range.endExclusive)
        var result = Summary()
        var sleeps: [DateInterval] = []
        for event in events {
            if event.kind == .sleep {
                let start = max(event.start, range.start)
                let end = min(event.end ?? now, cutoff)
                if end > start {
                    sleeps.append(DateInterval(start: start, end: end))
                }
            } else if range.contains(event.start, asOf: now) {
                switch event.kind {
                case .breast:
                    result.feedings += 1
                case .bottle:
                    result.feedings += 1
                    result.bottleML += max(0, event.volumeML)
                case .diaper:
                    result.diapers += 1
                case .sleep:
                    break
                }
            }
        }

        var sleepSeconds: TimeInterval = 0
        var coveredThrough = range.start
        for sleep in sleeps.sorted(by: { $0.start < $1.start }) where sleep.end > coveredThrough {
            sleepSeconds += sleep.end.timeIntervalSince(max(sleep.start, coveredThrough))
            coveredThrough = sleep.end
        }
        result.sleepMinutes = Int(sleepSeconds / 60)

        return result
    }
}
