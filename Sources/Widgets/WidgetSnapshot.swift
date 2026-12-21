import Foundation

/// A disposable projection of the selected diary. Core Data remains the source of truth.
struct WidgetSnapshot: Codable, Equatable, Sendable {
    static let currentVersion = 1
    static let historyLimit = 4096
    let version: Int
    let generatedAt: Date
    let babyID: UUID?
    let babyName: String?
    let sharedSleepGeneration: Int?
    let sharedSleepBinding: String?
    let events: [WidgetSnapshotEvent]
    let birthDate: Date?
    let birthDay: CivilDay?
    let nextFeedingAt: Date?
    private let countsBreastfeeding: Bool?
    let avatarJPEG: Data?
    let avatarPhotoID: UUID?
    private let activeEventValues: [WidgetActiveEvent]?
    private let earliestAdditionalActiveSleepStart: Date?
    private let activeSleepProjection: ActiveSleepProjection?

    private struct ActiveSleepProjection: Codable, Equatable, Sendable {
        let closed: [SleepSessionInterval]
        let runningStart: Date?
    }
    private let actionToken: UUID?
    var activeEvents: [WidgetActiveEvent] {
        activeEventValues ?? []
    }

    var includesBreastfeeding: Bool {
        countsBreastfeeding ?? true
    }

    /// Stable for a rendered snapshot; a refreshed snapshot permits the next point event.
    func commandID(for action: WidgetCareAction) -> UUID {
        var bytes = (actionToken ?? babyID ?? UUID(uuidString: "00000000-0000-0000-0000-000000000000")!).uuid
        bytes.15 ^= UInt8(WidgetCareAction.allCases.firstIndex(of: action)! + 1)
        return UUID(uuid: bytes)
    }

    init(baby: Baby?, events: [CareEvent], generatedAt: Date = Date(), makeActionToken: Bool = true,
         nextFeedingAt: Date? = nil, avatarJPEG: Data? = nil, avatarPhotoID: UUID? = nil,
         pendingPartnerEventIDs: Set<UUID> = [], includesBreastfeeding: Bool = true,
         sharedSleepGeneration: Int? = nil, sharedSleepBinding: String? = nil)
    {
        version = Self.currentVersion
        self.generatedAt = generatedAt
        babyID = baby?.id
        babyName = baby?.name
        self.sharedSleepGeneration = sharedSleepGeneration
        self.sharedSleepBinding = sharedSleepBinding
        birthDate = baby?.birthDateConfirmed == true ? baby?.birthDate : nil
        birthDay = baby?.birthDateConfirmed == true ? baby?.birthDay : nil
        actionToken = makeActionToken ? UUID() : nil
        let active = events.filter {
            $0.babyID == baby?.id && $0.end == nil && $0.start <= generatedAt &&
                ($0.kind == .breast || $0.kind == .sleep)
        }.sorted { $0.start == $1.start ? $0.id.uuidString < $1.id.uuidString : $0.start > $1.start }
        activeEventValues = [EventKind.breast, .sleep].compactMap { kind in
            active.first { $0.kind == kind }.map {
                WidgetActiveEvent($0, pending: pendingPartnerEventIDs.contains($0.id))
            }
        }
        let latestSleepStart = active.first { $0.kind == .sleep }?.start
        let earliestSleepStart = active.last { $0.kind == .sleep }?.start
        // All running sleeps end at the projection date, so the earliest start covers their union.
        earliestAdditionalActiveSleepStart = earliestSleepStart != latestSleepStart ? earliestSleepStart : nil
        let activeSleeps = active.filter { $0.kind == .sleep }
        if activeSleeps.contains(where: { $0.sleepSession != nil }) {
            let closed = activeSleeps.flatMap { $0.sleepSession?.closed ?? [] }
            let runningStart = activeSleeps.compactMap { event in
                event.sleepSession == nil ? event.start : event.sleepSession?.currentStart
            }.min()
            activeSleepProjection = .init(closed: closed, runningStart: runningStart)
        } else {
            activeSleepProjection = nil
        }
        countsBreastfeeding = includesBreastfeeding ? nil : false
        let blocksFeedingInterval = includesBreastfeeding && active.contains { $0.kind == .breast }
        self.nextFeedingAt = baby != nil && !blocksFeedingInterval ? nextFeedingAt : nil
        self.avatarJPEG = baby != nil ? avatarJPEG : nil
        self.avatarPhotoID = self.avatarJPEG != nil ? avatarPhotoID : nil
        // Retain a week for offline day/time-zone projection and the latest category
        // events in quiet diaries. Never serialize notes or authors.
        let normalizedEvents: [CareEvent] = events.map { event in
            var normalized = event
            // Imported point events can omit end or contain a legacy interval.
            // Their recorded start is authoritative, just as in AppStore.save.
            if normalized.kind == .bottle || normalized.kind == .diaper {
                normalized.end = normalized.start
            }
            return normalized
        }
        let completed = normalizedEvents.filter {
            $0.babyID == baby?.id && $0.end != nil && $0.start <= generatedAt &&
                $0.end! >= $0.start && $0.end! <= generatedAt
        }.sorted { $0.start == $1.start ? $0.id.uuidString < $1.id.uuidString : $0.start > $1.start }
        let cutoff = generatedAt.addingTimeInterval(-8 * 86400)
        let anchors = Array(completed.prefix(3)) + [
            // The reported last feed keeps its row in a quiet diary even when it is excluded
            // from reminders and newer unrelated records have pushed it out of the prefix.
            completed.lazy.filter { $0.kind.isFeed(includesBreastfeeding: includesBreastfeeding) }.max {
                Self.earlier($0.end!, $0.id, than: $1.end!, $1.id)
            },
            CareEvent.latestFeedingAnchor(in: completed, at: generatedAt, includesBreastfeeding: true),
            includesBreastfeeding ? nil : CareEvent.latestFeedingAnchor(in: completed, at: generatedAt,
                                                                        includesBreastfeeding: false),
            completed.lazy.filter { $0.kind == .sleep }.max {
                Self.earlier($0.end!, $0.id, than: $1.end!, $1.id)
            },
            completed.first { $0.kind == .diaper && $0.diaperType != .dirty },
            completed.first { $0.kind == .diaper && $0.diaperType != .wet },
        ].compactMap(\.self)
        // Reserve distinct anchors before filling recent history so a full cache
        // cannot evict one anchor while making room for another.
        var retained: [CareEvent] = []
        var retainedIDs: Set<UUID> = []
        for anchor in anchors where retainedIDs.insert(anchor.id).inserted {
            retained.append(anchor)
        }
        for event in completed where event.end! >= cutoff && retained.count < Self.historyLimit {
            if retainedIDs.insert(event.id).inserted {
                retained.append(event)
            }
        }
        retained.sort { $0.start == $1.start ? $0.id.uuidString < $1.id.uuidString : $0.start > $1.start }
        self.events = retained.map(WidgetSnapshotEvent.init)
    }

    private init(content: Self, actionToken: UUID?) {
        version = content.version
        generatedAt = content.generatedAt
        babyID = content.babyID
        babyName = content.babyName
        sharedSleepGeneration = content.sharedSleepGeneration
        sharedSleepBinding = content.sharedSleepBinding
        birthDate = content.birthDate
        birthDay = content.birthDay
        nextFeedingAt = content.nextFeedingAt
        countsBreastfeeding = content.countsBreastfeeding
        avatarJPEG = content.avatarJPEG
        avatarPhotoID = content.avatarPhotoID
        events = content.events
        activeEventValues = content.activeEventValues
        earliestAdditionalActiveSleepStart = content.earliestAdditionalActiveSleepStart
        activeSleepProjection = content.activeSleepProjection
        self.actionToken = actionToken
    }

    func forPublication(keepingCommandsFrom previous: Self? = nil) -> Self {
        if let previous, hasSameContent(as: previous, includingAvatar: false) {
            return Self(content: self, actionToken: previous.actionToken)
        }
        return Self(content: self, actionToken: UUID())
    }

    func hasSameContent(as other: Self, includingAvatar: Bool = true) -> Bool {
        babyID == other.babyID && babyName == other.babyName && birthDate == other.birthDate &&
            sharedSleepGeneration == other.sharedSleepGeneration && sharedSleepBinding == other.sharedSleepBinding &&
            birthDay == other.birthDay && events == other.events && activeEvents == other.activeEvents &&
            earliestAdditionalActiveSleepStart == other.earliestAdditionalActiveSleepStart &&
            activeSleepProjection == other.activeSleepProjection &&
            nextFeedingAt == other.nextFeedingAt && includesBreastfeeding == other.includesBreastfeeding &&
            (!includingAvatar || (avatarJPEG == other.avatarJPEG && avatarPhotoID == other.avatarPhotoID))
    }

    private static func earlier(_ lhs: Date, _ lhsID: UUID, than rhs: Date, _ rhsID: UUID) -> Bool {
        lhs == rhs ? lhsID.uuidString < rhsID.uuidString : lhs < rhs
    }

    func summary(at date: Date = Date(), calendar: Calendar = .current) -> WidgetSummary {
        let completed = events.filter { $0.end <= date && $0.start <= date }
            .sorted { $0.start == $1.start ? $0.id.uuidString < $1.id.uuidString : $0.start > $1.start }
        // «Последнее кормление» reports the latest feed of the chosen source, excluded from
        // reminders or not. Only the interval follows the last feed that counts for them;
        // the plots, totals and recent list below keep every feed.
        let lastFeeding = completed.lazy.filter { $0.kind.isFeed(includesBreastfeeding: includesBreastfeeding) }
            .max { Self.earlier($0.end, $0.id, than: $1.end, $1.id) }
        let feedingAnchor = completed.lazy.filter {
            $0.excludedFromReminders != true && $0.kind.isFeed(includesBreastfeeding: includesBreastfeeding)
        }
        .max { Self.earlier($0.end, $0.id, than: $1.end, $1.id) }
        let activeSleepStart = if let activeSleepProjection {
            activeSleepProjection.runningStart
        } else {
            earliestAdditionalActiveSleepStart ?? activeEvents.first { $0.kind == .sleep }?.start
        }
        let day = WidgetDayProjection(completed: completed, activeSleepStart: activeSleepStart,
                                      activeSleepClosed: activeSleepProjection?.closed ?? [],
                                      date: date, calendar: calendar)
        let feedingProgress: Double? = if let nextFeedingAt, let feedingAnchor, nextFeedingAt > feedingAnchor.end,
                                          !activeEvents.contains(where: { $0.kind == .breast })
        {
            min(1, max(0, date.timeIntervalSince(feedingAnchor.end) /
                    nextFeedingAt.timeIntervalSince(feedingAnchor.end)))
        } else {
            nil
        }

        return WidgetSummary(babyID: babyID, babyName: babyName, day: day, lastFeeding: lastFeeding,
                             lastSleep: completed.lazy.filter { $0.kind == .sleep }.max {
                                 Self.earlier($0.end, $0.id, than: $1.end, $1.id)
                             },
                             lastWetDiaper: completed.first { $0.kind == .diaper && $0.diaperType != .dirty },
                             lastStool: completed.first { $0.kind == .diaper && $0.diaperType != .wet },
                             feedingProgress: feedingProgress,
                             recentEvents: Array(completed.prefix(3)), generatedAt: generatedAt, birthDate: birthDate,
                             birthDay: birthDay, activeEvents: activeEvents)
    }
}

struct WidgetSnapshotEvent: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let kind: EventKind
    let start: Date
    let end: Date
    let volumeML: Int
    let diaperType: DiaperType
    let side: BreastSide?
    /// `true` only for a feed excluded from reminders; nil in older snapshots.
    let excludedFromReminders: Bool?

    init(_ event: CareEvent) {
        id = event.id
        kind = event.kind
        start = event.start
        end = event.end ?? event.start
        volumeML = event.kind == .bottle ? event.volumeML : 0
        diaperType = event.kind == .diaper ? event.diaperType : .wet
        side = event.kind == .breast ? event.side : nil
        excludedFromReminders = event.excludedFromReminders ? true : nil
    }
}

struct WidgetSummary: Equatable, Sendable {
    let babyID: UUID?
    let babyName: String?
    let day: WidgetDayProjection
    let lastFeeding: WidgetSnapshotEvent?
    let lastSleep: WidgetSnapshotEvent?
    let lastWetDiaper: WidgetSnapshotEvent?
    let lastStool: WidgetSnapshotEvent?
    let feedingProgress: Double?
    let recentEvents: [WidgetSnapshotEvent]
    let generatedAt: Date
    let birthDate: Date?
    let birthDay: CivilDay?
    let activeEvents: [WidgetActiveEvent]

    var feeds: Int {
        day.feedingHours.count
    }

    var wetDiapers: Int {
        day.wetHours.count
    }

    var sleepSeconds: TimeInterval {
        day.completedSleepSeconds
    }
}

/// Shared by both Home Screen plots. Hours are local clock positions, not fractions of elapsed day length.
struct WidgetDayProjection: Equatable, Sendable {
    private(set) var feedingHours: [Double] = []
    private(set) var wetHours: [Double] = []
    private(set) var sleepHours: [Range<Double>] = []
    private(set) var sleepSeconds: TimeInterval = 0
    private(set) var completedSleepSeconds: TimeInterval = 0

    init(completed: [WidgetSnapshotEvent], activeSleepStart: Date?,
         activeSleepClosed: [SleepSessionInterval] = [], date: Date, calendar: Calendar)
    {
        guard let day = calendar.dateInterval(of: .day, for: date) else { return }
        var completedSleeps: [Range<Date>] = []
        for event in completed {
            switch event.kind {
            case .sleep:
                if let span = Self.clippedSleep(from: event.start, to: event.end, day: day) {
                    completedSleeps.append(span)
                }
            case .breast, .bottle, .diaper:
                guard event.start >= day.start, event.start < day.end else { continue }
                let hour = Self.wallHour(event.start, calendar: calendar)
                if event.kind != .diaper {
                    feedingHours.append(hour)
                } else if event.diaperType != .dirty {
                    wetHours.append(hour)
                }
            }
        }

        let mergedCompleted = Self.merged(completedSleeps)
        completedSleepSeconds = Self.duration(mergedCompleted)
        var projected = activeSleepClosed.compactMap { Self.clippedSleep(from: $0.start, to: min($0.end, date), day: day) }
        if let start = activeSleepStart, let span = Self.clippedSleep(from: start, to: date, day: day) {
            projected.append(span)
        }
        let merged = projected.isEmpty ? mergedCompleted : Self.merged(mergedCompleted + projected)
        sleepSeconds = Self.duration(merged)
        sleepHours = Self.merged(merged.flatMap { Self.wallHours($0, calendar: calendar) })
    }

    private static func clippedSleep(from start: Date, to end: Date, day: DateInterval) -> Range<Date>? {
        let lower = max(start, day.start)
        let upper = min(end, day.end)
        return lower < upper ? lower ..< upper : nil
    }

    private static func duration(_ spans: [Range<Date>]) -> TimeInterval {
        spans.reduce(0) { $0 + $1.upperBound.timeIntervalSince($1.lowerBound) }
    }

    private static func wallHour(_ date: Date, calendar: Calendar) -> Double {
        let parts = calendar.dateComponents([.hour, .minute, .second, .nanosecond], from: date)
        return Double(parts.hour ?? 0) + Double(parts.minute ?? 0) / 60 + Double(parts.second ?? 0) / 3600 +
            Double(parts.nanosecond ?? 0) / 3_600_000_000_000
    }

    private static func wallHours(_ span: Range<Date>, calendar: Calendar) -> [Range<Double>] {
        var hours: [Range<Double>] = []
        var start = span.lowerBound
        while start < span.upperBound {
            let transition = calendar.timeZone.nextDaylightSavingTimeTransition(after: start) ?? span.upperBound
            let end = min(transition, span.upperBound)
            let lower = wallHour(start, calendar: calendar)
            // Within a single offset, elapsed time gives the endpoint on the old side of a clock change
            // (and gives 24 rather than 00 when the span ends at midnight).
            let upper = min(24, lower + end.timeIntervalSince(start) / 3600)
            hours.append(lower ..< upper)
            start = end
        }

        return hours
    }

    private static func merged<Bound: Comparable>(_ ranges: [Range<Bound>]) -> [Range<Bound>] {
        var merged: [Range<Bound>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let previous = merged.last, range.lowerBound <= previous.upperBound {
                merged[merged.count - 1] = previous.lowerBound ..< max(previous.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }

        return merged
    }
}

/// Only timer display data; notes and identities never enter the shared cache.
struct WidgetActiveEvent: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let kind: EventKind
    let start: Date
    let side: BreastSide
    let sideStartedAt: Date?
    let leftSeconds: TimeInterval
    let rightSeconds: TimeInterval
    let pending: Bool?
    let sleepTimerOrigin: Date?
    let sleepPauseStartedAt: Date?
    let sleepRevision: UUID?

    var displayClockStart: Date { sleepPauseStartedAt ?? sleepTimerOrigin ?? start }
    var isSleepPaused: Bool { sleepPauseStartedAt != nil }

    init(_ event: CareEvent, pending: Bool) {
        id = event.id
        kind = event.kind
        start = event.start
        side = event.side
        sideStartedAt = event.sideStartedAt
        leftSeconds = event.leftSeconds
        rightSeconds = event.rightSeconds
        self.pending = pending ? true : nil
        sleepTimerOrigin = event.sleepSession == nil ? nil : event.sleepTimerOrigin
        sleepPauseStartedAt = event.sleepSession?.pauseStartedAt
        sleepRevision = event.sleepSession?.revision
    }
}

private extension EventKind {
    /// A feed of the source the interval counts. The per-event reminder exclusion is not
    /// applied: the last feeding is reported either way, only the interval skips it.
    func isFeed(includesBreastfeeding: Bool) -> Bool {
        self == .bottle || (includesBreastfeeding && self == .breast)
    }
}
