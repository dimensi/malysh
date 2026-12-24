import CryptoKit
import Foundation
@testable import Malysh
import UserNotifications
import XCTest

final class HealthReminderTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_893_456_000)
    private let utc = TimeZone(secondsFromGMT: 0)!
    private let baby = Baby(name: "PRIVATE-CHILD")

    // HE-R: moving a visit replaces its requests; cancellation or access loss clears only Health.
    func testVisitNotificationsAreNeutralAndReconciledWithoutTouchingFeeding() throws {
        let start = now.addingTimeInterval(2 * 86400)
        let original = visit(start: start)
        let initial = changes(records: [original])
        let ids = initial.add.map(\.identifier)
        let feeding = FeedingReminderNotification.requestID
        XCTAssertEqual(Set(ids).count, 3) // A custom 60-minute alert must not duplicate the default.
        XCTAssertEqual(try Set(initial.add.map(fireDate)), Set([
            start.addingTimeInterval(-86400), start.addingTimeInterval(-3600), start.addingTimeInterval(1800),
        ]))
        for request in initial.add {
            XCTAssertEqual(request.content.title, "Напоминание")
            XCTAssertEqual(request.content.body, "Откройте приложение, чтобы посмотреть подробности.")
            XCTAssertTrue(request.content.subtitle.isEmpty)
            XCTAssertEqual(request.content.userInfo.count, 2)
            XCTAssertEqual(
                request.content.userInfo[HealthReminderNotification.localizationVersionKey] as? Int,
                HealthReminderNotification.currentLocalizationVersion
            )
            let url = try XCTUnwrap(HealthReminderNotification.route(from: request))
            let link = try XCTUnwrap(HealthLink(url: url))
            XCTAssertEqual(link.route, .visit(original.id))
            XCTAssertEqual(link.babyID, baby.id)
            XCTAssertTrue(link.containsTarget(in: [original]))
            XCTAssertFalse(link.containsTarget(in: [visit(start: start)]))
            XCTAssertFalse(url.absoluteString.contains("PRIVATE"))
            XCTAssertFalse(request.identifier.contains("PRIVATE"))
        }
        let localizedRequest = try XCTUnwrap(initial.add.first)
        XCTAssertTrue(HealthReminderNotification.staleLocalization(in: [localizedRequest]).isEmpty)
        let legacyContent = try XCTUnwrap(
            localizedRequest.content.mutableCopy() as? UNMutableNotificationContent
        )
        legacyContent.userInfo.removeValue(forKey: HealthReminderNotification.localizationVersionKey)
        let legacyRequest = UNNotificationRequest(
            identifier: localizedRequest.identifier, content: legacyContent, trigger: localizedRequest.trigger
        )
        XCTAssertEqual(
            HealthReminderNotification.staleLocalization(in: [legacyRequest]),
            [localizedRequest.identifier]
        )
        let unchanged = changes(records: [original], pending: ids + [feeding], delivered: ids + [feeding])
        XCTAssertTrue(unchanged.add.isEmpty)
        XCTAssertTrue(unchanged.removePending.isEmpty)
        XCTAssertTrue(unchanged.removeDelivered.isEmpty)

        let moved = visit(id: original.id, start: start.addingTimeInterval(7200), status: .rescheduled)
        let replacement = changes(records: [moved], pending: ids + [feeding], delivered: ids + [feeding])
        let movedIDs = replacement.add.map(\.identifier)
        XCTAssertEqual(movedIDs.count, 3)
        XCTAssertTrue(Set(movedIDs).isDisjoint(with: ids))
        XCTAssertEqual(replacement.removePending, Set(ids))
        XCTAssertEqual(replacement.removeDelivered, Set(ids))

        let cancelled = visit(id: moved.id, start: start.addingTimeInterval(7200), status: .cancelled)
        let pending = movedIDs + [feeding]
        let resolving = changes(
            records: [],
            pending: pending,
            delivered: pending,
            hasAccess: false,
            accessPending: true
        )
        XCTAssertTrue(resolving.add.isEmpty)
        XCTAssertTrue(resolving.removePending.isEmpty)
        XCTAssertTrue(resolving.removeDelivered.isEmpty)
        for cleanup in [
            changes(records: [cancelled], pending: pending, delivered: pending),
            changes(records: [moved], pending: pending, delivered: pending, hasAccess: false),
        ] {
            XCTAssertTrue(cleanup.add.isEmpty)
            XCTAssertEqual(cleanup.removePending, Set(movedIDs))
            XCTAssertEqual(cleanup.removeDelivered, Set(movedIDs))
        }
    }

    // HE-R: civil reminders stay at 09:00 locally, but visit alerts remain absolute.
    func testTimezoneKeepsFloatingCivilAndAbsoluteVisitRequests() throws {
        let start = now.addingTimeInterval(10 * 86400)
        let day = CivilDay(date: start, timeZone: utc)
        let item = HealthPlanItem(
            key: "PRIVATE-PLAN", title: "PRIVATE-EXAM", kind: .exam, recommended: day, disposition: .deferred
        )
        let records = [visit(start: start), HealthRecord(babyID: baby.id, body: .plan(item))]
        let original = changes(records: records)
        let civil = original.add.filter { HealthReminderNotification.route(from: $0)?.path == "/" }
        let oldCivilIDs = Set(civil.map(\.identifier))
        XCTAssertEqual(civil.count, 2)
        XCTAssertTrue(civil.allSatisfy { !$0.identifier.contains(item.key) })
        for request in civil {
            let trigger = try XCTUnwrap(request.trigger as? UNCalendarNotificationTrigger)
            XCTAssertEqual(trigger.dateComponents.hour, 9)
            XCTAssertNil(trigger.dateComponents.calendar)
            XCTAssertNil(trigger.dateComponents.timeZone)
        }
        for request in original.add where !oldCivilIDs.contains(request.identifier) {
            let trigger = try XCTUnwrap(request.trigger as? UNCalendarNotificationTrigger)
            XCTAssertEqual(trigger.dateComponents.timeZone?.secondsFromGMT(), 0)
        }

        let zone = try XCTUnwrap(TimeZone(secondsFromGMT: 3 * 3600))
        let moved = changes(
            records: records, pending: original.add.map(\.identifier), delivered: Array(oldCivilIDs), timeZone: zone
        )
        XCTAssertTrue(moved.removePending.isEmpty)
        XCTAssertTrue(moved.removeDelivered.isEmpty)
        XCTAssertTrue(moved.add.isEmpty)
    }

    // HE-R: constrain Health work to the earliest reminders without consuming reserved system capacity.
    func testBudgetKeepsEarliestRequestsAndReservesSpaceForOtherNotifications() throws {
        let start = now.addingTimeInterval(2 * 86400)
        let records = (0 ..< 10).map { visit(start: start.addingTimeInterval(Double($0) * 86400)) }
        let healthOnly = changes(records: records)
        XCTAssertEqual(healthOnly.add.count, 16)

        let other = [FeedingReminderNotification.requestID] + (0 ..< 57).map { "other.\($0)" }
        let constrained = changes(records: records, pending: other, delivered: other)
        XCTAssertEqual(try constrained.add.map(fireDate), try healthOnly.add.prefix(2).map(fireDate))
        XCTAssertEqual(constrained.add.count, 2)
        XCTAssertTrue(constrained.removePending.isEmpty)
        XCTAssertTrue(constrained.removeDelivered.isEmpty)
    }

    // HE-T: the same projection used by Today stops surfacing a stale visit after a change or diary switch.
    func testTodayUpdatesAtVisitEndAndDropsCancelledDeletedOrForeignVisits() {
        let start = now.addingTimeInterval(3600)
        let original = visit(start: start)
        func today(_ records: [HealthRecord], at date: Date, diary: Baby? = nil) -> HealthProjection.Attention? {
            HealthProjection(baby: diary ?? baby, records: records, now: date, timeZone: utc, schedule: nil).today
        }

        XCTAssertEqual(today([original], at: now), .imminent(original))
        let moved = visit(id: original.id, start: start, status: .rescheduled)
        XCTAssertEqual(today([moved], at: now), .imminent(moved))
        let end = start.addingTimeInterval(1800)
        XCTAssertEqual(today([moved], at: end), .postVisit(moved))
        XCTAssertEqual(today([original], at: end), .postVisit(original))
        XCTAssertNil(today([original], at: end, diary: Baby(name: "Другой дневник")))
        XCTAssertNil(today([], at: end))
        XCTAssertNil(today([visit(id: original.id, start: start, status: .cancelled)], at: end))
    }

    // HE-R: a deferred personalization schedules plan reminders at its explicit date and keeps it
    // across a birth date change, while the dynamic calendar item recomputes; exempt and
    // inapplicable items never produce plan reminders. The reminder service always projects the
    // bundled calendar, so assertions filter requests by the item's key hash.
    func testPersonalizedDeferredAndExemptPlanRemindersFollowProjection() throws {
        let schedule = try XCTUnwrap(HealthSchedule.russian)
        var child = Baby(name: "PRIVATE-CHILD", birthDate: civilDate(2026, 12, 1), birthDateConfirmed: true)
        child.birthDay = CivilDay(date: child.birthDate, timeZone: utc)
        let baselineItem = try XCTUnwrap(
            schedule.plan(for: child, today: CivilDay(date: now, timeZone: utc), allAges: true)
                .first { $0.key == "doctor-pediatrician-48m" }
        )
        let preferences = HealthReminderPreferences(
            enabled: true, booking: true, bookingDays: 7, deadline: false,
            dayBefore: false, hourBefore: false, afterVisit: false
        )
        let keyHash = SHA256.hash(data: Data("doctor-pediatrician-48m".utf8)).description
        func planChanges(baby: Baby, records: [HealthRecord]) -> [UNNotificationRequest] {
            HealthReminderService.changes(
                for: .init(baby: baby, records: records, preferences: preferences, timeZone: utc),
                authorized: true, pending: [], delivered: [], now: now
            ).add
        }
        func requests(_ changes: [UNNotificationRequest], hash: String) -> [UNNotificationRequest] {
            changes.filter { $0.identifier.contains(hash) }
        }

        // The personal deferral keeps its explicit date across a birth date change.
        var item = baselineItem
        let deferredDay = CivilDay(date: now.addingTimeInterval(20 * 86400), timeZone: utc)
        item.personalization = HealthPlanPersonalization(disposition: .deferred, date: deferredDay)
        let deferredBefore = requests(
            planChanges(baby: child, records: [HealthRecord(babyID: child.id, body: .plan(item))]),
            hash: keyHash
        )
        XCTAssertEqual(deferredBefore.count, 1)
        let bookingDay = try CivilDay(
            date: XCTUnwrap(try CivilDay.healthCalendar.date(
                byAdding: .day, value: -7, to: XCTUnwrap(deferredDay.healthDate)
            )),
            timeZone: utc
        )
        let trigger = try XCTUnwrap(deferredBefore[0].trigger as? UNCalendarNotificationTrigger)
        XCTAssertEqual(trigger.dateComponents.year, bookingDay.year)
        XCTAssertEqual(trigger.dateComponents.month, bookingDay.month)
        XCTAssertEqual(trigger.dateComponents.day, bookingDay.day)
        XCTAssertEqual(trigger.dateComponents.hour, 9)
        XCTAssertNil(trigger.dateComponents.timeZone)
        var grown = child
        grown.birthDay = CivilDay(date: civilDate(2027, 1, 31), timeZone: utc)
        let deferredAfter = requests(
            planChanges(baby: grown, records: [HealthRecord(babyID: grown.id, body: .plan(item))]),
            hash: keyHash
        )
        XCTAssertEqual(deferredAfter.count, 1)
        XCTAssertEqual(Set(deferredBefore.map(\.identifier)), Set(deferredAfter.map(\.identifier)))

        // Without a stored copy the calendar items follow the recomputed birth date: for the
        // original date the 3-year checkup reminder is already past, after the change it is scheduled.
        let nearHash = SHA256.hash(data: Data("doctor-pediatrician-36m".utf8)).description
        let dynamicBefore = requests(planChanges(baby: child, records: []), hash: nearHash)
        XCTAssertTrue(dynamicBefore.isEmpty)
        let dynamicAfter = requests(planChanges(baby: grown, records: []), hash: nearHash)
        XCTAssertEqual(dynamicAfter.count, 1)

        // Exempt and inapplicable items never produce plan reminders.
        for disposition in [HealthDisposition.exempt, .notApplicable] {
            item.personalization = HealthPlanPersonalization(disposition: disposition, reason: "Причина")
            let silent = requests(
                planChanges(baby: child, records: [HealthRecord(babyID: child.id, body: .plan(item))]),
                hash: keyHash
            )
            XCTAssertTrue(silent.isEmpty)
        }
    }

    private func civilDate(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var components = DateComponents(year: year, month: month, day: day)
        components.timeZone = utc

        return Calendar(identifier: .gregorian).date(from: components)!
    }

    private func visit(id: UUID = UUID(), start: Date, status: HealthVisitStatus = .planned) -> HealthRecord {
        HealthRecord(id: id, babyID: baby.id, body: .visit(MedicalVisit(
            title: "PRIVATE-VISIT", start: start, doctor: "PRIVATE-DOCTOR", note: "PRIVATE-NOTE",
            facility: HealthFacilitySnapshot(id: UUID(), facility: MedicalFacility(name: "PRIVATE-FACILITY")),
            status: status, reminderMinutes: 60
        )))
    }

    private func changes(
        records: [HealthRecord], pending: [String] = [], delivered: [String] = [],
        timeZone: TimeZone? = nil, hasAccess: Bool = true, accessPending: Bool = false
    ) -> HealthReminderService.Changes {
        let preferences = HealthReminderPreferences(
            enabled: true, booking: true, bookingDays: 7, deadline: true, dayBefore: true,
            hourBefore: true, afterVisit: true
        )
        let input = HealthReminderInput(
            baby: hasAccess ? baby : nil, records: records, preferences: preferences, timeZone: timeZone ?? utc,
            accessPending: accessPending
        )

        return HealthReminderService.changes(
            for: input,
            authorized: true,
            pending: pending,
            delivered: delivered,
            now: now
        )
    }

    private func fireDate(_ request: UNNotificationRequest) throws -> Date {
        let trigger = try XCTUnwrap(request.trigger as? UNCalendarNotificationTrigger)
        let components = trigger.dateComponents

        return try XCTUnwrap(components.calendar?.date(from: components))
    }
}
