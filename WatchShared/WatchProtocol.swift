import Foundation

struct WatchOperation: Codable, Equatable, Sendable {
    let id: UUID
    let babyID: UUID
    let eventID: UUID
    let date: Date
    let action: WatchAction
    /// For a bottle, when Save was pressed as stamped on the Watch (`LastBottleVolume.updatedAt`).
    /// `date` keeps the wall-clock event time; older Watch apps omit it.
    var volumeChosenAt: Date?
    /// Shared writes are acknowledged by the cloud authority, not projected optimistically.
    var requiresCloudConfirmation: Bool?
    var sharedSleepGeneration: Int?
    var sharedSleepBinding: String?

    func sleepRequiresConfirmation(in diary: WatchDiary) -> Bool {
        switch action {
        case .startSleep: diary.usesSharedSleep == true
        case .setSleepPaused, .finish, .adjustStart:
            diary.usesSharedSleep == true
                && diary.active(.sleep).map { $0.id == eventID && $0.sleepSession != nil } == true
        default: false
        }
    }

    init(id: UUID = UUID(), babyID: UUID, eventID: UUID? = nil, date: Date = Date(), action: WatchAction) {
        self.id = id
        self.babyID = babyID
        self.eventID = eventID ?? id
        self.date = date
        self.action = action
    }

    func applying(to events: [CareEvent], now: Date = Date()) throws -> CareEvent {
        var event: CareEvent
        switch action {
        case let .startBreast(side):
            event = try newEvent(.breast, in: events, side: side)
        case .startSleep:
            event = try newEvent(.sleep, in: events)
        case let .bottle(type, volume):
            event = try newEvent(.bottle, in: events)
            event.bottleType = type
            event.volumeML = volume
        case let .diaper(type):
            event = try newEvent(.diaper, in: events)
            event.diaperType = type
        case let .stoolDetails(details, expectedType: type, start: start):
            try validateStoolDetailsCommand(now: now)
            event = try supplementDiaper(in: events, details: details, type: type, start: start)
        case let .switchBreast(to: side, expected: expected):
            event = try activeTimer(in: events, expected: expected)
            guard event.kind == .breast, event.side != side else { throw WatchRejection.timerChanged }
            event.switchSide(at: date)
        case let .adjustStart(newStart, expected: expected):
            event = try adjustedStart(in: events, newStart: newStart, expected: expected, now: now)
        case let .setSleepPaused(paused, expected):
            event = try activeTimer(in: events, expected: expected)
            guard event.setSleepPaused(paused, at: date, expectedRevision: expected.sleepRevision, newRevision: id)
            else { throw WatchRejection.timerChanged }
        case let .finish(expected: expected):
            event = try activeTimer(in: events, expected: expected)
            if event.sleepSession != nil {
                // Callers that support a split finish use applyingEvents.
                throw WatchRejection.invalidOperation
            }
            event.finish(at: date)
        }
        do {
            try event.validate(now: now)
        } catch {
            throw WatchRejection.invalidOperation
        }
        return event
    }

    func applyingEvents(to events: [CareEvent], now: Date = Date()) throws -> [CareEvent] {
        if case let .finish(expected) = action {
            let event = try activeTimer(in: events, expected: expected)
            if event.sleepSession != nil {
                guard let segments = event.finishingSleep(at: date) else { throw WatchRejection.invalidOperation }
                do {
                    for segment in segments { try segment.validate(now: now) }
                } catch {
                    throw WatchRejection.invalidOperation
                }
                return segments
            }
        }
        return [try applying(to: events, now: now)]
    }

    private func adjustedStart(in events: [CareEvent], newStart: Date, expected: WatchTimerVersion,
                               now: Date) throws -> CareEvent
    {
        let event = try activeTimer(in: events, expected: expected)
        do {
            return try event.adjustingActiveStart(to: newStart, now: now, sleepRevision: id)
        } catch {
            throw WatchRejection.invalidOperation
        }
    }

    private func newEvent(_ kind: EventKind, in events: [CareEvent], side: BreastSide = .left) throws -> CareEvent {
        guard eventID == id else { throw WatchRejection.invalidOperation }
        let timed = kind == .breast || kind == .sleep
        if timed, events.contains(where: { $0.babyID == babyID && $0.kind == kind && $0.end == nil }) {
            throw WatchRejection.timerChanged
        }
        return CareEvent(id: id, babyID: babyID, kind: kind, start: date, end: timed ? nil : date,
                         createdAt: date, side: side)
    }

    private func activeTimer(in events: [CareEvent], expected: WatchTimerVersion) throws -> CareEvent {
        guard let event = events.first(where: { $0.id == eventID && $0.babyID == babyID }),
              event.end == nil, event.kind == .breast || event.kind == .sleep,
              WatchTimerVersion(event) == expected, date >= max(event.start, event.sideStartedAt ?? event.start)
        else { throw WatchRejection.timerChanged }
        return event
    }

    private func supplementDiaper(in events: [CareEvent], details: StoolDetails, type: DiaperType, start: Date) throws
        -> CareEvent
    {
        guard var event = events.first(where: { $0.id == eventID && $0.babyID == babyID }),
              event.kind == .diaper, event.start == start, event.diaperType == type, event.stoolDetails == nil
        else { throw WatchRejection.diaperChanged }
        event.stoolDetails = details

        return event
    }

    func validateStoolDetailsCommand(now: Date = Date()) throws {
        guard case let .stoolDetails(details, expectedType: type, start: start) = action,
              id != eventID, !details.isEmpty, type != .wet, start <= now
        else { throw WatchRejection.invalidOperation }
    }
}

enum WatchAction: Codable, Equatable, Sendable {
    case startBreast(BreastSide)
    case bottle(BottleType, Int)
    case diaper(DiaperType)
    case stoolDetails(StoolDetails, expectedType: DiaperType, start: Date)
    case startSleep
    case switchBreast(to: BreastSide, expected: WatchTimerVersion)
    case adjustStart(Date, expected: WatchTimerVersion)
    case setSleepPaused(Bool, expected: WatchTimerVersion)
    case finish(expected: WatchTimerVersion)

    var createsEvent: Bool {
        switch self {
        case .startBreast, .startSleep, .bottle, .diaper: true
        case .switchBreast, .adjustStart, .setSleepPaused, .finish, .stoolDetails: false
        }
    }

    var startedTimerKind: EventKind? {
        switch self {
        case .startBreast: .breast
        case .startSleep: .sleep
        default: nil
        }
    }
}

/// Compare only the fields that determine a timer transition, independent of edit attribution.
struct WatchTimerVersion: Codable, Equatable, Sendable {
    private let kind: EventKind
    private let start: Date
    private let side: BreastSide
    private let sideStartedAt: Date?
    private let leftSeconds: TimeInterval
    private let rightSeconds: TimeInterval
    let sleepRevision: UUID?

    init(_ event: CareEvent) {
        kind = event.kind
        start = event.start
        side = event.side
        sideStartedAt = event.sideStartedAt
        leftSeconds = event.leftSeconds
        rightSeconds = event.rightSeconds
        sleepRevision = event.sleepSession?.revision
    }
}

enum WatchRejection: String, Codable, Equatable, LocalizedError, Sendable {
    case diaryUnavailable, timerChanged, diaperChanged, invalidOperation

    var errorDescription: String? {
        switch self {
        case .diaryUnavailable: "Дневник больше недоступен для записи."
        case .timerChanged: "Таймер уже идёт или изменился. Проверьте его состояние."
        case .diaperChanged: "Запись о подгузнике изменилась или была удалена. Подробности не сохранены."
        case .invalidOperation: "Не удалось сохранить запись с такими данными."
        }
    }
}

struct WatchDiary: Codable, Equatable, Identifiable, Sendable {
    struct FeedingInterval: Codable, Equatable, Sendable {
        let minutes: Int
        let confirmedFeedID: UUID?
        let confirmedDueAt: Date?
    }

    struct StatisticsEntry: Codable, Equatable, Sendable {
        let id: UUID
        let kind: EventKind
        let start: Date
        let sleepEnd: Date?
        let sleepSessionID: UUID?
        let bottleML: Int?
        let diaperType: DiaperType?

        init(_ event: CareEvent) {
            id = event.id
            kind = event.kind
            start = event.start
            sleepEnd = event.kind == .sleep ? event.end : nil
            sleepSessionID = event.sleepSessionID
            bottleML = event.kind == .bottle ? event.volumeML : nil
            diaperType = event.kind == .diaper ? event.diaperType : nil
        }

        func event(babyID: UUID) -> CareEvent {
            var event = CareEvent(id: id, babyID: babyID, kind: kind, start: start, end: sleepEnd, createdAt: start,
                                  volumeML: bottleML ?? 0, diaperType: diaperType ?? .wet)
            event.sleepSessionID = sleepSessionID
            return event
        }
    }

    struct StatisticsWindow: Codable, Equatable, Sendable {
        let start: Date
        let entries: [StatisticsEntry]
    }

    let id: UUID
    let name: String
    let canWrite: Bool
    var events: [CareEvent]
    /// Partner events delivered by push before their CloudKit import: their
    /// timers run read-only on the Watch. Older snapshots decode nil.
    var pendingEventIDs: Set<UUID>?
    var feedingInterval: FeedingInterval?
    var statisticsWindow: StatisticsWindow?
    var supportsStoolDetails: Bool?
    var supportsSleepPauses: Bool?
    var usesSharedSleep: Bool?
    var sharedSleepGeneration: Int?
    var sharedSleepBinding: String?
    let birthDay: CivilDay?
    private let countsBreastfeeding: Bool?

    var includesBreastfeeding: Bool {
        countsBreastfeeding ?? true
    }

    init(id: UUID, name: String, canWrite: Bool, events: [CareEvent], pendingEventIDs: Set<UUID>? = nil,
         feedingInterval: FeedingInterval? = nil, statisticsWindow: StatisticsWindow? = nil,
         supportsStoolDetails: Bool? = nil, birthDay: CivilDay? = nil, includesBreastfeeding: Bool = true)
    {
        self.id = id
        self.name = name
        self.canWrite = canWrite
        self.events = events
        self.pendingEventIDs = pendingEventIDs
        self.feedingInterval = feedingInterval
        self.statisticsWindow = statisticsWindow
        self.supportsStoolDetails = supportsStoolDetails
        self.birthDay = birthDay
        countsBreastfeeding = includesBreastfeeding ? nil : false
    }

    /// True for an event whose row still waits for the CloudKit import.
    func isPendingPartnerEvent(_ id: UUID) -> Bool {
        pendingEventIDs?.contains(id) == true
    }

    /// The latest feed of any kind, a running breast included. The phone snapshot keeps it
    /// for history and totals.
    var latestFeeding: CareEvent? {
        events.filter { $0.kind == .breast || $0.kind == .bottle }.max(by: Self.earlierFeeding)
    }

    /// The latest completed feed of the source the interval counts, whether or not it is
    /// excluded from reminders: the last feeding the Watch reports.
    func lastFeeding(at date: Date) -> CareEvent? {
        events.filter {
            ($0.kind == .bottle || (includesBreastfeeding && $0.kind == .breast && $0.end != nil))
                && $0.feedingReferenceDate <= date
        }.max(by: Self.earlierFeeding)
    }

    /// The last feed that counts for reminders: it anchors the interval.
    var latestCompletedFeeding: CareEvent? {
        latestCompletedFeeding(at: .now)
    }

    func latestCompletedFeeding(at date: Date) -> CareEvent? {
        CareEvent.latestFeedingAnchor(in: events, at: date, includesBreastfeeding: includesBreastfeeding)
    }

    var nextFeedingAt: Date? {
        guard let feedingInterval, !includesBreastfeeding || active(.breast) == nil,
              let feed = latestCompletedFeeding else { return nil }
        if feed.id == feedingInterval.confirmedFeedID, let due = feedingInterval.confirmedDueAt {
            return due
        }
        return feed.feedingReferenceDate.addingTimeInterval(TimeInterval(feedingInterval.minutes * 60))
    }

    var latestCompletedSleep: CareEvent? {
        events.filter { $0.kind == .sleep && $0.end != nil }.max {
            if $0.end != $1.end {
                return ($0.end ?? $0.start) < ($1.end ?? $1.start)
            }
            return Self.earlier($0, $1)
        }
    }

    var latestDiaper: CareEvent? {
        events.filter { $0.kind == .diaper }.max(by: Self.earlier)
    }

    func statistics(at date: Date) -> DailyStatistics? {
        let calendar = Calendar.current
        guard let statisticsWindow, calendar.startOfDay(for: date) >= statisticsWindow.start else { return nil }
        let projectedIDs = Set(events.map(\.id))
        let remaining = statisticsWindow.entries.filter { !projectedIDs.contains($0.id) }.map { $0.event(babyID: id) }
        return DailyStatistics(events: events + remaining, day: date, calendar: calendar, now: date)
    }

    func active(_ kind: EventKind) -> CareEvent? {
        events.filter { $0.kind == kind && $0.end == nil }.max(by: Self.earlier)
    }

    private static func earlierFeeding(_ lhs: CareEvent, _ rhs: CareEvent) -> Bool {
        if lhs.feedingReferenceDate != rhs.feedingReferenceDate {
            return lhs.feedingReferenceDate < rhs.feedingReferenceDate
        }
        return earlier(lhs, rhs)
    }

    private static func earlier(_ lhs: CareEvent, _ rhs: CareEvent) -> Bool {
        if lhs.start != rhs.start {
            return lhs.start < rhs.start
        }
        return lhs.id.uuidString < rhs.id.uuidString
    }
}

/// The volume the last new bottle was saved with. `updatedAt` lets the Watch keep
/// its own fresher choice when an older phone snapshot arrives after an offline save.
struct LastBottleVolume: Codable, Equatable, Sendable {
    let volumeML: Int
    let updatedAt: Date
}

extension LastBottleVolume {
    /// A save on this device is the latest choice, even after a clock correction moved
    /// the clock behind a value received from the other device.
    static func local(volumeML: Int, now: Date = Date(), replacing current: LastBottleVolume?) -> LastBottleVolume {
        LastBottleVolume(volumeML: volumeML,
                         updatedAt: max(now, (current?.updatedAt ?? .distantPast).addingTimeInterval(1)))
    }

    /// The fresher choice wins: an offline Watch save survives an older phone snapshot.
    static func newest(_ candidate: LastBottleVolume, _ current: LastBottleVolume?) -> LastBottleVolume? {
        candidate.updatedAt > (current?.updatedAt ?? .distantPast) ? candidate : current
    }
}

struct WatchSnapshot: Codable, Equatable, Sendable {
    static let freshnessInterval: TimeInterval = 6 * 60 * 60

    let streamID: UUID
    let revision: UInt64
    let generatedAt: Date
    let selectedID: UUID?
    let diaries: [WatchDiary]
    var resolvingDiaryIDs: Set<UUID>?
    var lastBottleVolume: LastBottleVolume?

    var staleAt: Date {
        generatedAt.addingTimeInterval(Self.freshnessInterval)
    }
}

struct WatchReceipt: Codable, Equatable, Sendable {
    let operationID: UUID
    let rejection: WatchRejection?
    let snapshot: WatchSnapshot
}

enum WatchWire {
    static let operation = "malysh.watch.v1.operation"
    static let snapshot = "malysh.watch.v1.snapshot"
    static let receipt = "malysh.watch.v1.receipt"
    static let refresh = "malysh.watch.v1.refresh"
}
