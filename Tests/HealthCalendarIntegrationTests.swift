import EventKit
@testable import Malysh
import XCTest

@MainActor
final class HealthCalendarIntegrationTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let babyID = UUID()
    private let visitID = UUID()

    // HE-I: a sibling occurrence (even with the same series ID) must never replace the selected one.
    func testRecurringLinkResolvesMovedOccurrenceButNotItsSibling() async throws {
        let selected = event(occurrence: start)
        let sibling = event(occurrence: start.addingTimeInterval(3600), offset: 3600)
        let directory = try temporaryDirectory()
        let initial = store(directory, events: [sibling, selected])
        try await initial.link(selected, visit: visit, babyID: babyID, visitID: visitID)

        let moved = event(occurrence: start, offset: 2 * 86400)
        let reopened = store(directory, events: [sibling, moved])
        let record = try await reopened.record(babyID: babyID, visitID: visitID)
        let link = try XCTUnwrap(record.link)
        guard case let .event(resolved) = await reopened.resolve(link.id, near: link.calendarStart) else {
            return XCTFail("Expected the selected occurrence after its move")
        }
        XCTAssertEqual(resolved, moved)

        let withoutSelected = store(directory, events: [sibling])
        guard case .unavailable = await withoutSelected.resolve(link.id, near: link.calendarStart) else {
            return XCTFail("A sibling cannot stand in for a deleted occurrence")
        }
    }

    // HE-I: revoked rights, deletion and an ambiguous fallback must block changes without discarding the user's link.
    func testUnavailableSelectionCannotOverwriteExistingLink() async throws {
        let selected = event()
        let directory = try temporaryDirectory()
        try await store(directory, events: [selected]).link(selected, visit: visit, babyID: babyID, visitID: visitID)
        let candidates = [event(item: "replacement-1"), event(item: "replacement-2")]
        let revoked = HealthCalendarIntegrationStore(directory: directory, lookup: .init(
            authorization: { .writeOnly },
            candidates: { _, _ in XCTFail("Calendar queried without full access"); return [selected] }
        ))
        let deleted = store(directory, events: [])
        let ambiguous = store(directory, events: candidates)
        let revokedStatus = await revoked.resolve(selected.id, near: selected.start)
        let deletedStatus = await deleted.resolve(selected.id, near: selected.start)
        let ambiguousStatus = await ambiguous.resolve(selected.id, near: selected.start)
        guard case .revoked = revokedStatus, case .unavailable = deletedStatus, case .ambiguous = ambiguousStatus else {
            return XCTFail("Permission loss, deletion and ambiguous identity need distinct outcomes")
        }
        for source in [revoked, deleted, ambiguous] {
            do {
                try await source.link(selected, visit: visit, babyID: babyID, visitID: visitID)
                XCTFail("An unavailable selection reached confirmation")
            } catch is HealthCalendarSelectionChanged {
                let record = try await source.record(babyID: babyID, visitID: visitID)
                XCTAssertEqual(record.link?.id, selected.id)
            }
        }
    }

    // HE-I: refresh reports a changed event without accepting the new time/title or validating a stale confirmation.
    func testCalendarChangesStayUnappliedUntilFreshConfirmation() async throws {
        let selected = event()
        let directory = try temporaryDirectory()
        try await store(directory, events: [selected]).link(selected, visit: visit, babyID: babyID, visitID: visitID)
        let changed = event(title: "Изменённое событие", offset: 3600, minutes: 45)
        let reopened = store(directory, events: [changed])
        guard case let .event(proposal) = await reopened.resolve(selected.id, near: selected.start) else {
            return XCTFail("Expected a changed event to remain linked")
        }
        do {
            try await reopened.check(selected)
            XCTFail("The old event snapshot must not be accepted")
        } catch is HealthCalendarSelectionChanged {}
        let afterRefresh = try await reopened.record(babyID: babyID, visitID: visitID)
        let link = try XCTUnwrap(afterRefresh.link)
        XCTAssertTrue(link.titleChanged(proposal))
        XCTAssertEqual(link.visitStart, visit.start)
        XCTAssertEqual(link.visitMinutes, visit.minutes)

        try await reopened.check(proposal)
        try await reopened.recordAppliedTime(proposal, link: link, babyID: babyID, visitID: visitID)
        let applied = try await reopened.record(babyID: babyID, visitID: visitID)
        XCTAssertEqual(applied.link?.visitStart, changed.start)
        XCTAssertEqual(applied.link?.visitMinutes, 45)
        XCTAssertTrue(try XCTUnwrap(applied.link).titleChanged(proposal))
    }

    // HE-S: scoped cleanup preserves sibling visits and the same visit ID in another file.
    func testCleanupRemovesOnlyTheIntendedLocalLinks() async throws {
        let directory = try temporaryDirectory()
        let selected = event()
        let original = store(directory, events: [selected])
        let otherBaby = UUID()
        let otherVisit = UUID()
        try await original.link(selected, visit: visit, babyID: babyID, visitID: visitID)
        try await original.link(selected, visit: visit, babyID: babyID, visitID: otherVisit)
        try await original.link(selected, visit: visit, babyID: otherBaby, visitID: visitID)
        let record = try await original.record(babyID: babyID, visitID: visitID)
        let link = try XCTUnwrap(record.link)

        try await original.setLink(nil, babyID: babyID, visitID: visitID)
        let reopened = store(directory, events: [selected])
        let unlinked = try await reopened.record(babyID: babyID, visitID: visitID)
        let retained = try await reopened.record(babyID: babyID, visitID: otherVisit)
        XCTAssertNil(unlinked.link)
        XCTAssertNotNil(retained.link)

        try await reopened.link(selected, visit: visit, babyID: babyID, visitID: visitID)
        let targetedLink = try await reopened.record(babyID: babyID, visitID: visitID).link
        try await reopened.removeVisits([babyID: [visitID]])
        let sibling = try await original.record(babyID: babyID, visitID: otherVisit)
        XCTAssertNotNil(sibling.link)
        try await reopened.recordAppliedTime(selected, link: XCTUnwrap(targetedLink), babyID: babyID, visitID: visitID)
        try await reopened.recordAppliedTime(selected, link: link, babyID: babyID, visitID: visitID)
        try await reopened.removeVisits([babyID: [otherVisit]])
        try await reopened.removeVisits([babyID: [otherVisit]])
        let diaryFile = directory.appendingPathComponent(babyID.uuidString).appendingPathExtension("json")
        XCTAssertFalse(FileManager.default.fileExists(atPath: diaryFile.path))
        let removed = try await original.record(babyID: babyID, visitID: otherVisit)
        let notResurrected = try await original.record(babyID: babyID, visitID: visitID)
        let otherDiary = try await original.record(babyID: otherBaby, visitID: visitID)
        XCTAssertNil(removed.link)
        XCTAssertNil(notResurrected.link)
        XCTAssertNotNil(otherDiary.link)

        try await original.removeAll()
        try await original.removeAll()
        let signedOut = try await reopened.record(babyID: otherBaby, visitID: visitID)
        XCTAssertNil(signedOut.link)
    }

    // HE-I: a visit shortly after local midnight searches its own day, independent of device zone.
    func testDaySearchUsesVisitTimeZoneAcrossDaylightSavingChange() throws {
        let parser = ISO8601DateFormatter()
        let start = try XCTUnwrap(parser.date(from: "2026-03-08T08:30:00Z"))
        let visit = HealthCalendarIntegrationStore.Visit(
            title: "", doctor: "", facility: "", start: start, minutes: 30, timeZoneID: "America/Los_Angeles"
        )
        let interval = try XCTUnwrap(visit.searchInterval(days: 0))
        XCTAssertEqual(interval.start, parser.date(from: "2026-03-08T08:00:00Z"))
        XCTAssertEqual(interval.end, parser.date(from: "2026-03-09T07:00:00Z"))
    }

    func testCalendarLinkFingerprintsCanonicalTitleWhileCopyUsesLocalizedDisplayTitle() async throws {
        let directory = try temporaryDirectory()
        let localizedVisit = HealthCalendarIntegrationStore.Visit(
            title: "Педиатр", displayTitle: "Pediatrician", doctor: "", facility: "",
            start: start, minutes: 20, timeZoneID: "UTC"
        )
        XCTAssertEqual(localizedVisit.displayTitle, "Pediatrician")
        let selected = event(title: "Pediatrician")
        let store = store(directory, events: [selected])
        try await store.link(selected, visit: localizedVisit, babyID: babyID, visitID: visitID)
        let record = try await store.record(babyID: babyID, visitID: visitID)
        let link = try XCTUnwrap(record.link)
        XCTAssertFalse(link.visitTitleChanged("Педиатр"))
        XCTAssertTrue(link.visitTitleChanged("Pediatrician"))
    }

    private var visit: HealthCalendarIntegrationStore.Visit {
        .init(title: "Визит", doctor: "", facility: "", start: start, minutes: 20, timeZoneID: "UTC")
    }

    private func event(
        item: String = "original", occurrence: Date? = nil,
        title: String = "Встреча", offset: TimeInterval = 0, minutes: Int = 30
    ) -> HealthCalendarIntegrationStore.Event {
        let eventStart = start.addingTimeInterval(offset)

        return .init(
            id: .init(calendar: "calendar", source: "account", item: item, external: "series", occurrence: occurrence),
            title: title, calendar: "Calendar", location: "", start: eventStart,
            end: eventStart.addingTimeInterval(TimeInterval(minutes * 60))
        )
    }

    private func store(_ directory: URL,
                       events: [HealthCalendarIntegrationStore.Event]) -> HealthCalendarIntegrationStore
    {
        .init(directory: directory, lookup: .init(
            authorization: { .fullAccess },
            candidates: { _, interval in
                guard let interval else { return events }

                return events.filter { interval.contains($0.start) }
            }
        ))
    }

    private func temporaryDirectory() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }

        return folder.appendingPathComponent("CalendarLinks", isDirectory: true)
    }
}
