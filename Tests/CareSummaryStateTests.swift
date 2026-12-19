@testable import Malysh
import XCTest

final class CareSummaryStateTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func state(
        events: [CareEvent],
        active: [CareEvent] = [],
        includesBreastfeeding: Bool = true,
        dueAt: ((CareEvent) -> Date?)? = nil
    ) -> CareSummaryState {
        CareSummaryState(
            now: now,
            events: events,
            active: active,
            includesBreastfeeding: includesBreastfeeding,
            dueAt: dueAt ?? { _ in nil }
        )
    }

    func testFeedingProximityUsesInternalBoundaries() {
        XCTAssertEqual(FeedingSchedule(lastFeeding: now, anchor: now, dueAt: now.addingTimeInterval(1799))
            .proximity(at: now), .soon)
        XCTAssertEqual(FeedingSchedule(lastFeeding: now, anchor: now, dueAt: now.addingTimeInterval(1800))
            .proximity(at: now), .balanced)
        XCTAssertEqual(FeedingSchedule(lastFeeding: now, anchor: now, dueAt: now.addingTimeInterval(5400))
            .proximity(at: now), .balanced)
        XCTAssertEqual(FeedingSchedule(lastFeeding: now, anchor: now, dueAt: now.addingTimeInterval(5401))
            .proximity(at: now), .distant)
    }

    func testExcludedFeedStaysLastFeedingButNotReminderAnchor() {
        let anchor = CareEvent(babyID: UUID(), kind: .bottle, start: now.addingTimeInterval(-7200))
        var excluded = CareEvent(babyID: UUID(), kind: .bottle, start: now.addingTimeInterval(-3600))
        excluded.excludedFromReminders = true
        let due = now.addingTimeInterval(600)
        let upcoming = state(events: [anchor, excluded]) { event in
            event.id == anchor.id ? due : nil
        }

        guard case let .upcoming(schedule) = upcoming.feeding else {
            return XCTFail("Expected upcoming feeding")
        }
        XCTAssertEqual(schedule.lastFeeding, excluded.feedingReferenceDate)
        XCTAssertEqual(schedule.anchor, anchor.feedingReferenceDate)
        XCTAssertEqual(schedule.dueAt, due)

        let overdue = state(events: [anchor, excluded]) { event in
            event.id == anchor.id ? self.now : nil
        }
        guard case let .overdue(overdueSchedule) = overdue.feeding else {
            return XCTFail("Expected overdue feeding")
        }
        XCTAssertEqual(overdueSchedule.lastFeeding, excluded.feedingReferenceDate)
        XCTAssertEqual(overdueSchedule.anchor, anchor.feedingReferenceDate)
        XCTAssertEqual(overdueSchedule.dueAt, now)
    }

    func testActiveTimersTakePrecedenceAndKeepMultipleEvents() {
        let sleepA = CareEvent(babyID: UUID(), kind: .sleep, start: now.addingTimeInterval(-3600))
        let sleepB = CareEvent(babyID: UUID(), kind: .sleep, start: now.addingTimeInterval(-600))
        let breast = CareEvent(babyID: UUID(), kind: .breast, start: now.addingTimeInterval(-120))
        let state = state(events: [], active: [sleepA, sleepB, breast])

        guard case let .sleeping(events) = state.sleep,
              case let .active(active) = state.feeding
        else {
            XCTFail("Expected active sleep and feeding")
            return
        }
        XCTAssertEqual(events.map(\.id), [sleepA.id, sleepB.id])
        XCTAssertEqual(active.map(\.id), [breast.id])
    }

    func testDueAtNowIsOverdueAndBreastfeedingOffRemovesAnchor() {
        let bottle = CareEvent(babyID: UUID(), kind: .bottle, start: now.addingTimeInterval(-3600))
        let overdue = state(events: [bottle]) { _ in self.now }
        XCTAssertEqual(overdue.feeding, .overdue(FeedingSchedule(
            lastFeeding: bottle.feedingReferenceDate,
            anchor: bottle.feedingReferenceDate,
            dueAt: now
        )))

        let breast = CareEvent(babyID: UUID(), kind: .breast, start: now.addingTimeInterval(-7200),
                               end: now.addingTimeInterval(-3600))
        let off = state(events: [breast], includesBreastfeeding: false) { _ in self.now.addingTimeInterval(600) }
        XCTAssertEqual(off.feeding, .empty)
    }
}
