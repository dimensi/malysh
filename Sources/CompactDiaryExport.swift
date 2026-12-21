import Foundation

enum DiaryExportPeriod: String, CaseIterable, Codable, Sendable, Identifiable {
    case today, yesterday, last3Days, last7Days, last30Days, custom
    case last1Hour, last2Hours, last3Hours, last4Hours, last5Hours, last6Hours
    case last8Hours, last10Hours, last12Hours, last24Hours

    var id: String {
        rawValue
    }

    var label: String {
        switch self {
        case .last1Hour: "Последний час"
        case .last2Hours: "Последние 2 часа"
        case .last3Hours: "Последние 3 часа"
        case .last4Hours: "Последние 4 часа"
        case .last5Hours: "Последние 5 часов"
        case .last6Hours: "Последние 6 часов"
        case .last8Hours: "Последние 8 часов"
        case .last10Hours: "Последние 10 часов"
        case .last12Hours: "Последние 12 часов"
        case .last24Hours: "Последние 24 часа"
        case .today: "Сегодня"
        case .yesterday: "Вчера"
        case .last3Days: "Последние 3 дня"
        case .last7Days: "Последние 7 дней"
        case .last30Days: "Последние 30 дней"
        case .custom: "Свой период"
        }
    }

    var hourCount: Int? {
        switch self {
        case .last1Hour: 1
        case .last2Hours: 2
        case .last3Hours: 3
        case .last4Hours: 4
        case .last5Hours: 5
        case .last6Hours: 6
        case .last8Hours: 8
        case .last10Hours: 10
        case .last12Hours: 12
        case .last24Hours: 24
        case .today, .yesterday, .last3Days, .last7Days, .last30Days, .custom: nil
        }
    }

    func resolve(now: Date, calendar: Calendar, customStart: CivilDay? = nil,
                 customEnd: CivilDay? = nil) throws -> DiaryExportRange
    {
        if let hourCount {
            return DiaryExportRange(
                start: now.addingTimeInterval(-TimeInterval(hourCount * 3600)),
                endExclusive: now,
                timeZone: calendar.timeZone.identifier
            )
        }

        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let start: Date
        let lastDay: Date
        if self == .custom {
            guard let customStart, let customEnd,
                  let first = customStart.date(calendar: gregorian),
                  let last = customEnd.date(calendar: gregorian),
                  CivilDay(date: first, timeZone: gregorian.timeZone) == customStart,
                  CivilDay(date: last, timeZone: gregorian.timeZone) == customEnd,
                  first <= last
            else { throw DiaryExportPeriodError.invalidRange }
            start = gregorian.startOfDay(for: first)
            lastDay = last
        } else {
            let offset: Int = switch self {
            case .yesterday: -1
            case .last3Days: -2
            case .last7Days: -6
            case .last30Days: -29
            default: 0
            }
            guard let first = gregorian.date(byAdding: .day, value: offset, to: now) else {
                throw DiaryExportPeriodError.invalidRange
            }
            start = gregorian.startOfDay(for: first)
            lastDay = self == .yesterday ? first : now
        }
        guard let end = gregorian.dateInterval(of: .day, for: lastDay)?.end else {
            throw DiaryExportPeriodError.invalidRange
        }

        return DiaryExportRange(start: start, endExclusive: end, timeZone: gregorian.timeZone.identifier)
    }
}

private enum DiaryExportPeriodError: LocalizedError {
    case invalidRange

    var errorDescription: String? {
        "Выберите корректные даты периода."
    }
}

struct DiaryExportRange: Codable, Hashable, Sendable {
    let start: Date
    let endExclusive: Date
    let timeZone: String

    func contains(_ date: Date, asOf: Date) -> Bool {
        date >= start && date < endExclusive && date <= asOf
    }
}

struct DiaryExportSummary: Sendable, Equatable {
    let eventCount: Int
    let measurementCount: Int
}

struct CompactDiaryExport: Sendable {
    let data: Data
    let summary: DiaryExportSummary

    static func sample(range: DiaryExportRange, asOf: Date) throws -> Self {
        let instant = min(asOf, range.endExclusive.addingTimeInterval(-1))
        let syntheticID = UUID()
        let events = [
            CareEvent(babyID: syntheticID, kind: .sleep, start: max(range.start, instant.addingTimeInterval(-1800)),
                      end: instant),
            CareEvent(babyID: syntheticID, kind: .bottle, start: instant, volumeML: 90, bottleType: .expressed),
        ].compactMap { CompactDiaryBody.Event($0, range: range, asOf: asOf) }
        let measurements = range.contains(instant, asOf: asOf)
            ? [CompactDiaryBody.Measurement(
                ChildMeasurement(babyID: syntheticID, type: .weight, measuredAt: instant, value: 4200)
            )]
            : []

        return try CompactDiaryBody(
            range: range, asOf: asOf, generatedAt: asOf, events: events, measurements: measurements
        ).encoded()
    }
}

struct CompactDiaryBody: Encodable {
    struct Event: Encodable {
        let kind: EventKind
        let start: Date
        let note: String?
        var end: Date?
        var durationSeconds: TimeInterval?
        var startedEarlier: Bool?
        var continuesAfterPeriod: Bool?
        var activeAtCutoff: Bool?
        // The last recorded side is not necessarily the side at the clipped cutoff.
        var lastRecordedSide: BreastSide?
        var leftSeconds: TimeInterval?
        var rightSeconds: TimeInterval?
        var volumeML: Int?
        var bottleType: BottleType?
        var diaperType: DiaperType?
        var stoolDetails: StoolDetails?

        /// A paused/continued timer has multiple actual spans but compact JSON v1
        /// has no session IDs. Export those spans using the existing timer shape.
        static func projection(_ event: CareEvent, range: DiaryExportRange, asOf: Date) -> [Self] {
            guard event.kind == .sleep, let session = event.sleepSession else {
                return Event(event, range: range, asOf: asOf).map { [$0] } ?? []
            }
            var ordinary = event
            ordinary.sleepSession = nil
            var spans = session.closed.compactMap { span in
                ordinary.start = span.start
                ordinary.end = span.end
                return Event(ordinary, range: range, asOf: asOf)
            }
            if let current = session.currentStart {
                ordinary.start = current
                ordinary.end = nil
                if let open = Event(ordinary, range: range, asOf: asOf) {
                    spans.append(open)
                }
            }
            return spans
        }

        init?(_ event: CareEvent, range: DiaryExportRange, asOf: Date) {
            guard event.start < range.endExclusive, event.start <= asOf else { return nil }
            kind = event.kind
            note = event.note.isEmpty ? nil : event.note
            switch kind {
            case .bottle, .diaper:
                guard range.contains(event.start, asOf: asOf) else { return nil }
                start = event.start
                if kind == .bottle {
                    volumeML = event.volumeML
                    bottleType = event.bottleType
                } else {
                    diaperType = event.diaperType
                    stoolDetails = Self.exportableStoolDetails(event.stoolDetails)
                }
            case .breast, .sleep:
                let cutoff = min(range.endExclusive, asOf)
                let clippedStart = max(range.start, event.start)
                let clippedEnd = min(event.end ?? cutoff, cutoff)
                // Keep a timer that has just started, but not an older interval ending at the left boundary.
                guard clippedEnd > clippedStart
                    || (clippedEnd == clippedStart && range.contains(event.start, asOf: asOf))
                else { return nil }
                start = clippedStart
                end = clippedEnd
                durationSeconds = clippedEnd.timeIntervalSince(clippedStart)
                startedEarlier = event.start < clippedStart
                continuesAfterPeriod = event.end.map { $0 > range.endExclusive } ?? (asOf >= range.endExclusive)
                activeAtCutoff = event.end.map { $0 > cutoff } ?? true
                if kind == .breast {
                    setBreastDurations(event, clippedEnd: clippedEnd)
                }
            }
        }

        private static func exportableStoolDetails(_ stoolDetails: StoolDetails?) -> StoolDetails? {
            guard var details = stoolDetails else { return nil }
            if case .unknown? = details.color {
                details.color = nil
            }
            if case .unknown? = details.consistency {
                details.consistency = nil
            }

            return details.isEmpty ? nil : details
        }

        private mutating func setBreastDurations(_ event: CareEvent, clippedEnd: Date) {
            if let sideStart = event.sideStartedAt, clippedEnd > max(start, sideStart) {
                lastRecordedSide = event.side
            }
            if let sideStart = event.sideStartedAt, start >= sideStart {
                let seconds = clippedEnd.timeIntervalSince(start)
                guard seconds > 0 else { return }
                leftSeconds = event.side == .left ? seconds : 0
                rightSeconds = event.side == .right ? seconds : 0
            } else if start == event.start,
                      event.sideStartedAt.map({ $0 <= clippedEnd }) ?? (event.end == clippedEnd)
            {
                if let sideStart = event.sideStartedAt,
                   abs(event.leftSeconds + event.rightSeconds - sideStart.timeIntervalSince(start)) > 0.001
                {
                    return
                }
                let totals = event.breastDurations(now: clippedEnd)
                // Manual/legacy sessions can have non-zero elapsed time but no recorded side split.
                if totals.left + totals.right > 0 {
                    leftSeconds = totals.left
                    rightSeconds = totals.right
                    if event.sideStartedAt == nil, (totals.left > 0) != (totals.right > 0) {
                        lastRecordedSide = totals.left > 0 ? .left : .right
                    }
                }
            }
        }
    }

    struct Measurement: Encodable {
        let type: MeasurementType
        let measuredAt: Date
        let value: Double
        let unit: String
        let note: String?

        init(_ measurement: ChildMeasurement) {
            type = measurement.type
            measuredAt = measurement.measuredAt
            value = measurement.value
            unit = type == .weight ? "g" : "cm"
            note = measurement.note.flatMap { $0.isEmpty ? nil : $0 }
        }
    }

    struct Period: Encodable {
        let start: Date
        let endExclusive: Date
    }

    let format = "malysh.diary-period"
    let schemaVersion = 1
    let generatedAt: Date
    let timeZone: String
    let period: Period
    let asOf: Date
    let events: [Event]
    let measurements: [Measurement]

    init(range: DiaryExportRange, asOf: Date, generatedAt: Date = .now,
         events: [Event], measurements: [Measurement])
    {
        self.generatedAt = generatedAt
        timeZone = range.timeZone
        period = Period(start: range.start, endExclusive: range.endExclusive)
        self.asOf = asOf
        self.events = events
        self.measurements = measurements
    }

    func encoded() throws -> CompactDiaryExport {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var value = encoder.singleValueContainer()
            try value.encode(date.ISO8601Format(.init(includingFractionalSeconds: true, timeZone: .gmt)))
        }
        encoder.outputFormatting = [.sortedKeys]

        return try CompactDiaryExport(
            data: encoder.encode(self),
            summary: DiaryExportSummary(eventCount: events.count, measurementCount: measurements.count)
        )
    }
}
