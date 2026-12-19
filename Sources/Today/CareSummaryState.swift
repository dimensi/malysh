import Foundation

enum SleepState: Equatable {
    case empty
    case sleeping([CareEvent])
    case awake(since: Date)
}

struct FeedingSchedule: Equatable {
    /// Последнее фактическое кормление — его время показывают подписи сводки.
    let lastFeeding: Date
    /// Кормление, от которого считается интервал напоминания. Может отличаться от `lastFeeding`.
    let anchor: Date
    let dueAt: Date

    func proximity(at now: Date) -> FeedingProximity {
        let remaining = dueAt.timeIntervalSince(now)
        if remaining < 30 * 60 {
            return .soon
        }
        if remaining <= 90 * 60 {
            return .balanced
        }
        return .distant
    }

    func countdown(at now: Date) -> String {
        durationText(ceil(dueAt.timeIntervalSince(now) / 60) * 60)
    }
}

enum FeedingProximity {
    case distant
    case balanced
    case soon
}

enum FeedingState: Equatable {
    case empty
    case active([CareEvent])
    case last(at: Date)
    case upcoming(FeedingSchedule)
    case overdue(since: Date)
}

struct CareSummaryState: Equatable {
    let now: Date
    let includesBreastfeeding: Bool
    let sleep: SleepState
    let feeding: FeedingState

    init(
        now: Date,
        events: [CareEvent],
        active: [CareEvent],
        includesBreastfeeding: Bool,
        dueAt: (CareEvent) -> Date?
    ) {
        self.now = now
        self.includesBreastfeeding = includesBreastfeeding
        let sleepEvents = active.filter { $0.kind == .sleep }
        let breastEvents = active.filter { $0.kind == .breast }
        let wakeTime = events.lazy
            .filter { $0.kind == .sleep }
            .compactMap(\.end)
            .filter { $0 <= now }
            .max()

        let latestFeed = CareEvent.latestFeedingAnchor(
            in: events,
            at: now,
            includesBreastfeeding: includesBreastfeeding
        )
        // «Последнее кормление» reports the latest feed, excluded from reminders or not;
        // only the countdown and the overdue line follow the last feed that counts.
        let lastFeeding = events.lazy.filter {
            ($0.kind == .bottle || (includesBreastfeeding && $0.kind == .breast && $0.end != nil))
                && $0.feedingReferenceDate <= now
        }.map(\.feedingReferenceDate).max()

        let schedule = if breastEvents.isEmpty, let latestFeed, let dueAt = dueAt(latestFeed) {
            FeedingSchedule(
                lastFeeding: lastFeeding ?? latestFeed.feedingReferenceDate,
                anchor: latestFeed.feedingReferenceDate,
                dueAt: dueAt
            )
        } else {
            nil as FeedingSchedule?
        }

        if sleepEvents.isEmpty {
            if let wakeTime {
                sleep = .awake(since: wakeTime)
            } else {
                sleep = .empty
            }
        } else {
            sleep = .sleeping(sleepEvents)
        }

        if !breastEvents.isEmpty {
            feeding = .active(breastEvents)
        } else if let schedule {
            feeding = schedule.dueAt <= now ? .overdue(since: schedule.anchor) : .upcoming(schedule)
        } else if let lastFeeding {
            feeding = .last(at: lastFeeding)
        } else {
            feeding = .empty
        }
    }

    init(now: Date, includesBreastfeeding: Bool, sleep: SleepState, feeding: FeedingState) {
        self.now = now
        self.includesBreastfeeding = includesBreastfeeding
        self.sleep = sleep
        self.feeding = feeding
    }

    var feedingProximity: FeedingProximity? {
        guard case let .upcoming(schedule) = feeding else { return nil }
        return schedule.proximity(at: now)
    }
}
