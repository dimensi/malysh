import EventKit
@testable import Malysh
import XCTest

@MainActor
final class HealthCalendarIntegrationTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let babyID = UUID()
    private let visitID = UUID()

    // HE-I: a sibling occurrence cannot replace the selected occurrence.
    func testRecurringLinkResolvesMovedOccurrenceButNotItsSibling() async throws {
        let selected = event(occurrence: start)
        let sibling = event(occurrence: start.addingTimeInterval(3600), offset: 3600)
        let directory = try temporaryDirectory()
        let access = HealthAccess(babyID: babyID, scope: "account:A")
        let storage = HealthStorage(inMemory: false, testing: false, directory: directory,
                                    validateCalendarEvent: { _ in })
        let visitRecord = HealthRecord(
            id: visitID, babyID: babyID, body: .visit(MedicalVisit(title: "Visit", start: start))
        )
        let records = try await storage.write(.restore([visitRecord]), access: access)
        let saved = try XCTUnwrap(records.first)
        let identity = try await storage.calendarVisitIdentity(saved, access: access)
        try await storage.writeCalendar(.select(selected, visit), identity: identity, expectedRevision: nil)
        try await storage.closeForTesting()
        let reopenedStorage = HealthStorage(inMemory: false, testing: false, directory: directory)
        let persisted = try await reopenedStorage.calendarRecord(identity)
        let link = try XCTUnwrap(persisted.link)
        let moved = event(occurrence: start, offset: 2 * 86400)
        let reopened = store(events: [sibling, moved])
        guard case let .event(resolved) = await reopened.resolve(link.id, near: link.calendarStart) else {
            return XCTFail("Expected the selected occurrence after its move")
        }
        XCTAssertEqual(resolved, moved)
        guard case .unavailable = await store(events: [sibling]).resolve(link.id, near: link.calendarStart) else {
            return XCTFail("A sibling cannot stand in for a deleted occurrence")
        }
        try await reopenedStorage.closeForTesting()
    }

    // HE-I: revoked rights, deletion and an ambiguous fallback cannot validate a selection.
    func testUnavailableSelectionCannotOverwriteExistingLink() async throws {
        let selected = event()
        let candidates = [event(item: "replacement-1"), event(item: "replacement-2")]
        let revoked = HealthCalendarIntegrationStore(lookup: .init(
            authorization: { .writeOnly },
            candidates: { _, _ in XCTFail("Calendar queried without full access"); return [selected] }
        ))
        let deleted = store(events: [])
        let ambiguous = store(events: candidates)
        guard case .revoked = await revoked.resolve(selected.id, near: selected.start),
              case .unavailable = await deleted.resolve(selected.id, near: selected.start),
              case .ambiguous = await ambiguous.resolve(selected.id, near: selected.start)
        else {
            return XCTFail("Permission loss, deletion and ambiguous identity need distinct outcomes")
        }
        for source in [revoked, deleted, ambiguous] {
            do {
                try await source.check(selected)
                XCTFail("An unavailable selection reached confirmation")
            } catch is HealthCalendarSelectionChanged {}
        }
    }

    // HE-I: refresh reports a changed event without accepting an old confirmation.
    func testCalendarChangesStayUnappliedUntilFreshConfirmation() async throws {
        let selected = event()
        let link = HealthCalendarIntegrationStore.Link(event: selected, visit: visit)
        let changed = event(title: "Изменённое событие", offset: 3600, minutes: 45)
        let reopened = store(events: [changed])
        guard case let .event(proposal) = await reopened.resolve(link.id, near: link.calendarStart) else {
            return XCTFail("Expected a changed event to remain linked")
        }
        do {
            try await reopened.check(selected)
            XCTFail("The old event snapshot must not be accepted")
        } catch is HealthCalendarSelectionChanged {}
        XCTAssertTrue(link.titleChanged(proposal))
        XCTAssertEqual(link.visitStart, visit.start)
        XCTAssertEqual(link.visitMinutes, visit.minutes)
        try await reopened.check(proposal)
    }

    /// HE-I / HE-S: stale cleanup, picker, unlink and account scope cannot mutate
    /// a replacement or a reimported visit with the same domain UUID.
    func testCleanupRemovesOnlyTheIntendedLocalLinks() async throws {
        let directory = try temporaryDirectory()
        let storage = HealthStorage(inMemory: false, testing: false, directory: directory,
                                    validateCalendarEvent: { _ in })
        let access = HealthAccess(babyID: babyID, scope: "account:A")
        let otherAccess = HealthAccess(babyID: babyID, scope: "account:B")
        let visitRecord = HealthRecord(
            id: visitID, babyID: babyID, body: .visit(MedicalVisit(title: "Visit", start: start))
        )
        let sibling = HealthRecord(babyID: babyID, body: .visit(MedicalVisit(title: "Sibling", start: start)))
        let originalRecords = try await storage.write(.restore([visitRecord]), access: access)
        let originalRecord = try XCTUnwrap(originalRecords.first)
        let siblings = try await storage.write(.restore([sibling]), access: access)
        let otherRecords = try await storage.write(.restore([visitRecord]), access: otherAccess)
        let old = try await storage.calendarVisitIdentity(originalRecord, access: access)
        let other = try await storage.calendarVisitIdentity(XCTUnwrap(otherRecords.first), access: otherAccess)
        let siblingIdentity = try await storage.calendarVisitIdentity(XCTUnwrap(siblings.first), access: access)
        let first = HealthCalendarIntegrationStore.Link(event: event(), visit: visit)
        try await storage.writeCalendar(.select(event(), visit), identity: other, expectedRevision: nil)
        try await storage.writeCalendar(.select(event(), visit), identity: siblingIdentity, expectedRevision: nil)
        try await storage.writeCalendar(.select(event(), visit), identity: old, expectedRevision: nil)
        let saved = try await storage.calendarRecord(old)
        try await storage.writeCalendar(.copied, identity: old, expectedRevision: saved.revision)
        let copied = try await storage.calendarRecord(old)
        XCTAssertTrue(copied.copied)
        let replacementEvent = event(item: "replacement")
        try await storage.writeCalendar(
            .select(replacementEvent, visit),
            identity: old,
            expectedRevision: copied.revision
        )
        for delayed in [
            HealthStorage.CalendarWrite.unlink,
            .select(event(), visit),
            .copied,
        ] {
            do {
                try await storage.writeCalendar(delayed, identity: old, expectedRevision: copied.revision)
                XCTFail("A stale operation changed the replacement")
            } catch is HealthCalendarSelectionChanged {}
        }
        let afterDelay = try await storage.calendarRecord(old)
        XCTAssertEqual(afterDelay.link?.id, replacementEvent.id)
        let replacement = try XCTUnwrap(afterDelay.link)
        let unavailable = HealthStorage(inMemory: false, testing: false, directory: directory,
                                        validateCalendarEvent: { _ in throw HealthCalendarSelectionChanged() })
        do {
            try await unavailable.writeCalendar(.select(event(), visit), identity: old,
                                                expectedRevision: afterDelay.revision)
            XCTFail("An unavailable calendar selection must not overwrite the link")
        } catch is HealthCalendarSelectionChanged {}
        try await unavailable.closeForTesting()
        let retainedAfterUnavailable = try await storage.calendarRecord(old)
        XCTAssertEqual(retainedAfterUnavailable.link?.id, replacementEvent.id)
        let started = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        let delayedStorage = HealthStorage(inMemory: false, testing: false, directory: directory,
                                           validateCalendarEvent: { _ in started.signal(); resume.wait() })
        let delayedEvent = event()
        let delayedVisit = visit
        let pending = Task.detached {
            try await delayedStorage.writeCalendar(.select(delayedEvent, delayedVisit), identity: old,
                                                   expectedRevision: afterDelay.revision)
        }
        XCTAssertEqual(started.wait(timeout: .now() + 5), .success)
        pending.cancel()
        resume.signal()
        do {
            try await pending.value
            XCTFail("A cancelled selection must not be saved")
        } catch is CancellationError {}
        try await delayedStorage.closeForTesting()
        let retainedAfterCancellation = try await storage.calendarRecord(old)
        XCTAssertEqual(retainedAfterCancellation.link?.id, replacementEvent.id)
        let otherRecord = try await storage.calendarRecord(other)
        XCTAssertEqual(otherRecord.link?.id, first.id)
        let moved = event(item: "replacement", offset: 3600, minutes: 45)
        var replacementVisit = originalRecord
        if case var .visit(value) = replacementVisit.body {
            value.start = moved.start
            value.durationMinutes = moved.minutes
            replacementVisit.body = .visit(value)
        }
        do {
            _ = try await storage.applyCalendarTime(
                replacementVisit, request: .init(event: moved, link: replacement, identity: old,
                                                 expectedRevision: copied.revision)
            )
            XCTFail("A stale calendar confirmation must not update the visit")
        } catch is HealthCalendarSelectionChanged {}
        let beforeApply = try await storage.read(access)
        XCTAssertEqual(beforeApply.records.first(where: { $0.id == visitID }), originalRecord)
        let committed = try await storage.applyCalendarTime(
            replacementVisit, request: .init(event: moved, link: replacement, identity: old,
                                             expectedRevision: afterDelay.revision)
        )
        XCTAssertTrue(committed.savedLink)
        let applied = try await storage.calendarRecord(old)
        XCTAssertEqual(applied.link?.visitStart, moved.start)
        XCTAssertEqual(applied.link?.visitMinutes, 45)

        let root = directory.appendingPathComponent("HealthCalendarIntegration", isDirectory: true)
        let folder = root.appendingPathComponent("v2", isDirectory: true)
        let held = root.appendingPathComponent("held", isDirectory: true)
        let oldFile = folder.appendingPathComponent(old.incarnation.uuidString)
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldFile.path))
        try FileManager.default.moveItem(at: folder, to: held)
        _ = try await storage.write(.delete(committed.record), access: access)
        try FileManager.default.moveItem(at: held, to: folder)
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldFile.path))
        _ = try await storage.read(access)
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldFile.path))
        let restored = try await storage.write(.restore([visitRecord]), access: access)
        let fresh = try await storage.calendarVisitIdentity(XCTUnwrap(restored.first), access: access)
        XCTAssertNotEqual(old.incarnation, fresh.incarnation)
        do {
            _ = try await storage.calendarVisitIdentity(originalRecord, access: access)
            XCTFail("An old screen must not acquire the recreated visit")
        } catch is HealthStorageError {}
        do {
            try await storage.writeCalendar(.unlink, identity: old, expectedRevision: applied.revision)
            XCTFail("A deleted visit must not authorize a late operation")
        } catch is HealthStorageError {}
        let freshRecord = try await storage.calendarRecord(fresh)
        XCTAssertNil(freshRecord.link)
        let siblingRecord = try await storage.calendarRecord(siblingIdentity)
        XCTAssertEqual(siblingRecord.link?.id, first.id)
        try await storage.closeForTesting()
        let reopened = HealthStorage(inMemory: false, testing: false, directory: directory)
        let afterReopen = try await reopened.calendarRecord(fresh)
        XCTAssertNil(afterReopen.link)
        let siblingFile = folder.appendingPathComponent(siblingIdentity.incarnation.uuidString)
        let otherFile = folder.appendingPathComponent(other.incarnation.uuidString)
        XCTAssertTrue(FileManager.default.fileExists(atPath: siblingFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: otherFile.path))
        _ = try await reopened.purge([babyID], scopes: [access.scope])
        XCTAssertFalse(FileManager.default.fileExists(atPath: siblingFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: otherFile.path))
        let retainedOther = try await reopened.calendarRecord(other)
        XCTAssertEqual(retainedOther.link?.id, first.id)
        try await reopened.closeForTesting()
    }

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

    func testCalendarLinkFingerprintsCanonicalTitleWhileCopyUsesLocalizedDisplayTitle() {
        let localizedVisit = HealthCalendarIntegrationStore.Visit(
            title: "Педиатр", displayTitle: "Pediatrician", doctor: "", facility: "",
            start: start, minutes: 20, timeZoneID: "UTC"
        )
        XCTAssertEqual(localizedVisit.displayTitle, "Pediatrician")
        let link = HealthCalendarIntegrationStore.Link(event: event(title: "Pediatrician"), visit: localizedVisit)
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

    private func store(events: [HealthCalendarIntegrationStore.Event]) -> HealthCalendarIntegrationStore {
        .init(lookup: .init(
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
        return folder
    }
}
