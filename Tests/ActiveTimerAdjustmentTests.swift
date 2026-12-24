import Foundation
@testable import Malysh
import XCTest

@MainActor
final class ActiveTimerAdjustmentTests: XCTestCase {
    private func closeStores(_ persistence: Persistence) {
        persistence.container.viewContext.reset()
        for store in persistence.container.persistentStoreCoordinator.persistentStores {
            try? persistence.container.persistentStoreCoordinator.remove(store)
        }
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // D/AT: sleep keeps its UUID and crosses midnight; future starts are rejected and
    // the corrected timer survives a restart and can still finish.
    func testSleepAdjustmentKeepsIdentityAcrossMidnightRestartAndFinish() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let anchor = Date(timeIntervalSince1970: 1_700_000_000)
        let midnight = Calendar.current.startOfDay(for: anchor)
        let now = midnight.addingTimeInterval(1800)
        let start = midnight.addingTimeInterval(60)
        let author = EventAuthor(id: "owner", nameSnapshot: "Мама", role: .mother)
        let eventID = UUID()
        let event = CareEvent(
            id: eventID, babyID: UUID(), kind: .sleep, start: start,
            createdAt: start.addingTimeInterval(-60), modifiedAt: start,
            note: "Ночной сон", createdBy: author
        )

        let store = AppStore(persistence: Persistence(directory: directory))
        await store.load(checkCloudAccount: false)
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let babyID = try XCTUnwrap(store.selectedID)
        var seeded = event
        seeded.babyID = babyID
        try store.persistence.saveEvent(seeded)
        try await store.refresh()
        let original = try XCTUnwrap(store.selectedEvent(id: eventID))

        let back = try store.adjustActiveStart(
            eventID: eventID, babyID: babyID, to: midnight.addingTimeInterval(-840),
            expected: original, now: now
        )
        XCTAssertEqual(back.id, eventID)
        XCTAssertEqual(back.babyID, babyID)
        XCTAssertEqual(back.start, midnight.addingTimeInterval(-840))
        XCTAssertEqual(back.elapsed(now: now), 2640)
        XCTAssertNil(back.end)
        XCTAssertEqual(back.createdAt, seeded.createdAt)
        XCTAssertEqual(back.createdBy, author)
        XCTAssertEqual(back.note, "Ночной сон")
        XCTAssertEqual(store.events.count, 1)
        XCTAssertEqual(try store.persistence.events(babyID: babyID).filter { $0.id == eventID }.count, 1)
        XCTAssertTrue(Calendar.current.isDate(back.start, inSameDayAs: midnight.addingTimeInterval(-60)))
        let replayed = try store.adjustActiveStart(
            eventID: eventID, babyID: babyID, to: back.start,
            expected: original, now: now
        )
        XCTAssertEqual(replayed.start, back.start, "A repeated Save of the same start is idempotent")
        XCTAssertEqual(store.events.count, 1)
        XCTAssertEqual(try store.persistence.events(babyID: babyID).count, 1)

        let afterBack = try XCTUnwrap(store.selectedEvent(id: eventID))
        let forward = try store.adjustActiveStart(
            eventID: eventID, babyID: babyID, to: afterBack.start.addingTimeInterval(600),
            expected: afterBack, now: now
        )
        XCTAssertEqual(forward.start, back.start.addingTimeInterval(600))
        XCTAssertEqual(forward.elapsed(now: now), 2040)
        XCTAssertEqual(store.events.count, 1)

        do {
            _ = try store.adjustActiveStart(
                eventID: eventID, babyID: babyID, to: now.addingTimeInterval(1),
                expected: forward, now: now
            )
            XCTFail("A future start must be rejected")
        } catch let error as ActiveTimerStartAdjustmentError {
            XCTAssertEqual(error, .futureStart)
        }
        XCTAssertEqual(try store.persistence.event(id: eventID, babyID: babyID)?.start, forward.start)

        closeStores(store.persistence)
        let reopened = AppStore(persistence: Persistence(directory: directory))
        await reopened.load(checkCloudAccount: false)
        try reopened.selectAndReload(babyID)
        let restored = try XCTUnwrap(reopened.selectedEvent(id: eventID))
        XCTAssertEqual(restored.start, forward.start)
        XCTAssertEqual(reopened.active.map(\.id), [eventID])

        try reopened.finish(eventID: eventID, babyID: babyID, at: now)
        let finished = try XCTUnwrap(reopened.selectedEvent(id: eventID))
        XCTAssertEqual(finished.end, now)
        XCTAssertEqual(finished.start, forward.start)
        XCTAssertEqual(finished.elapsed(now: now), now.timeIntervalSince(forward.start))
        XCTAssertEqual(try reopened.persistence.events(babyID: babyID).count, 1)
        XCTAssertTrue(reopened.active.isEmpty)
        closeStores(reopened.persistence)
    }

    // D/AT: changing the start of a breast timer extends only the first interval,
    // leaves every switch timestamp and the running side untouched, and rejects
    // a start later than the first switch.
    func testBreastAdjustmentPreservesSwitchTimesAndRunningSide() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let start = now.addingTimeInterval(-1200)
        let firstSwitch = now.addingTimeInterval(-600)
        let secondSwitch = now.addingTimeInterval(-300)
        let eventID = UUID()
        let author = EventAuthor(id: "owner", nameSnapshot: "Мама", role: .mother)
        let store = AppStore(persistence: Persistence(inMemory: true))
        await store.load(checkCloudAccount: false)
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let babyID = try XCTUnwrap(store.selectedID)
        try store.persistence.saveEvent(CareEvent(
            id: eventID, babyID: babyID, kind: .breast, start: start, createdAt: start,
            modifiedAt: start, side: .left, note: "Кормление", createdBy: author
        ))
        try await store.refresh()

        try store.switchSide(eventID: eventID, babyID: babyID, to: .right, at: firstSwitch)
        let beforeAdjustment = try XCTUnwrap(store.selectedEvent(id: eventID))
        XCTAssertEqual(beforeAdjustment.leftSeconds, 600)
        XCTAssertEqual(beforeAdjustment.breastSwitchTimes, [firstSwitch])

        let adjusted = try store.adjustActiveStart(
            eventID: eventID, babyID: babyID, to: now.addingTimeInterval(-1500),
            expected: beforeAdjustment, now: now
        )
        var sides = adjusted.breastDurations(now: now)
        XCTAssertEqual(sides.left, 900)
        XCTAssertEqual(sides.right, 600)
        XCTAssertEqual(adjusted.start, now.addingTimeInterval(-1500))
        XCTAssertEqual(adjusted.side, .right)
        XCTAssertEqual(adjusted.sideStartedAt, firstSwitch)
        XCTAssertEqual(adjusted.breastSwitchTimes, [firstSwitch])
        XCTAssertEqual(adjusted.id, eventID)
        XCTAssertEqual(adjusted.createdAt, start)
        XCTAssertEqual(adjusted.createdBy, author)
        XCTAssertEqual(adjusted.note, "Кормление")
        XCTAssertEqual(try store.persistence.events(babyID: babyID).count, 1)

        try store.switchSide(eventID: eventID, babyID: babyID, to: .left, at: secondSwitch)
        let afterSecondSwitch = try XCTUnwrap(store.selectedEvent(id: eventID))
        XCTAssertEqual(afterSecondSwitch.breastSwitchTimes, [firstSwitch, secondSwitch])
        let adjustedAgain = try store.adjustActiveStart(
            eventID: eventID, babyID: babyID, to: now.addingTimeInterval(-1800),
            expected: afterSecondSwitch, now: now
        )
        sides = adjustedAgain.breastDurations(now: now)
        XCTAssertEqual(sides.left, 1500)
        XCTAssertEqual(sides.right, 300)
        XCTAssertEqual(adjustedAgain.start, now.addingTimeInterval(-1800))
        XCTAssertEqual(adjustedAgain.side, .left)
        XCTAssertEqual(adjustedAgain.sideStartedAt, secondSwitch)
        XCTAssertEqual(adjustedAgain.breastSwitchTimes, [firstSwitch, secondSwitch])
        XCTAssertEqual(adjustedAgain.elapsed(now: now), 1800)

        do {
            _ = try store.adjustActiveStart(
                eventID: eventID, babyID: babyID, to: firstSwitch.addingTimeInterval(1),
                expected: adjustedAgain, now: now
            )
            XCTFail("A start later than the first switch must be rejected")
        } catch let error as ActiveTimerStartAdjustmentError {
            XCTAssertEqual(error, .afterFirstSideSwitch(firstSwitch))
        }
        XCTAssertEqual(try store.persistence.event(id: eventID, babyID: babyID)?.start,
                       adjustedAgain.start)

        try store.finish(eventID: eventID, babyID: babyID, at: now)
        let finished = try XCTUnwrap(store.persistence.event(id: eventID, babyID: babyID))
        XCTAssertEqual(finished.end, now)
        XCTAssertEqual(finished.start, adjustedAgain.start)
        XCTAssertEqual(finished.leftSeconds, 1500)
        XCTAssertEqual(finished.rightSeconds, 300)
        XCTAssertEqual(finished.id, eventID)
        XCTAssertEqual(try store.persistence.events(babyID: babyID).count, 1)
    }

    // AT/H: a partner change rejects the opened draft and keeps the remote value.
    func testActiveStartAdjustmentRejectsPartnerChange() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let store = AppStore(persistence: Persistence(directory: directory))
        await store.load(checkCloudAccount: false)
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let babyID = try XCTUnwrap(store.selectedID)
        let eventID = UUID()
        try store.save(CareEvent(id: eventID, babyID: babyID, kind: .sleep,
                                 start: now.addingTimeInterval(-1200)))
        let original = try XCTUnwrap(store.selectedEvent(id: eventID))

        var remote = try XCTUnwrap(store.persistence.event(id: eventID, babyID: babyID))
        remote.note = "Другой родитель"
        try store.persistence.saveEvent(remote)
        try await store.refresh()
        XCTAssertThrowsError(try store.adjustActiveStart(
            eventID: eventID, babyID: babyID, to: original.start.addingTimeInterval(-300),
            expected: original, now: now
        )) { error in
            guard let profileError = error as? ChildProfileError, case .conflict = profileError else {
                return XCTFail("Expected a conflict, got \(error)")
            }
        }
        let changed = try XCTUnwrap(store.persistence.event(id: eventID, babyID: babyID))
        XCTAssertEqual(changed.start, original.start)
        XCTAssertEqual(changed.note, "Другой родитель")

        let sameStart = original.start.addingTimeInterval(-300)
        var remoteWithSameStart = changed
        remoteWithSameStart.start = sameStart
        try store.persistence.saveEvent(remoteWithSameStart)
        try await store.refresh()
        XCTAssertThrowsError(try store.adjustActiveStart(
            eventID: eventID, babyID: babyID, to: sameStart,
            expected: original, now: now
        )) { error in
            guard let profileError = error as? ChildProfileError, case .conflict = profileError else {
                return XCTFail("A same-start partner edit must still conflict, got \(error)")
            }
        }
        let kept = try XCTUnwrap(store.persistence.event(id: eventID, babyID: babyID))
        XCTAssertEqual(kept.start, sameStart)
        XCTAssertEqual(kept.note, "Другой родитель")
        closeStores(store.persistence)
    }

    // AT/H: a timer finished by another device while the editor is open is not
    // rewritten and keeps its committed end.
    func testActiveStartAdjustmentRejectsFinishedTimer() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let store = AppStore(persistence: Persistence(directory: directory))
        await store.load(checkCloudAccount: false)
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let babyID = try XCTUnwrap(store.selectedID)
        let eventID = UUID()
        try store.save(CareEvent(id: eventID, babyID: babyID, kind: .sleep,
                                 start: now.addingTimeInterval(-1200)))
        let fresh = try XCTUnwrap(store.selectedEvent(id: eventID))
        try store.finish(eventID: eventID, babyID: babyID, at: now)
        XCTAssertThrowsError(try store.adjustActiveStart(
            eventID: eventID, babyID: babyID, to: now.addingTimeInterval(-1800),
            expected: fresh, now: now
        )) { error in
            guard let profileError = error as? ChildProfileError, case .conflict = profileError else {
                return XCTFail("Expected a conflict, got \(error)")
            }
        }
        XCTAssertNotNil(try store.persistence.event(id: eventID, babyID: babyID)?.end)
        closeStores(store.persistence)
    }

    // AT/H: a timer deleted by another device while the editor is open is not
    // recreated by a stale save.
    func testActiveStartAdjustmentRejectsDeletedTimer() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let store = AppStore(persistence: Persistence(directory: directory))
        await store.load(checkCloudAccount: false)
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let babyID = try XCTUnwrap(store.selectedID)
        let deletedID = UUID()
        try store.save(CareEvent(id: deletedID, babyID: babyID, kind: .sleep,
                                 start: now.addingTimeInterval(-600)))
        let beforeDelete = try XCTUnwrap(store.selectedEvent(id: deletedID))
        try store.delete(beforeDelete)
        XCTAssertThrowsError(try store.adjustActiveStart(
            eventID: deletedID, babyID: babyID, to: beforeDelete.start.addingTimeInterval(-300),
            expected: beforeDelete, now: now
        )) { error in
            guard let profileError = error as? ChildProfileError, case .conflict = profileError else {
                return XCTFail("Expected a conflict, got \(error)")
            }
        }
        XCTAssertNil(try store.persistence.event(id: deletedID, babyID: babyID))
        closeStores(store.persistence)
    }

    // AT/H: a failing store write rolls back completely and the same draft can
    // be saved once the store is writable again.
    func testActiveStartAdjustmentRollsBackFailedSaveAndRetries() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let store = AppStore(persistence: Persistence(directory: directory))
        await store.load(checkCloudAccount: false)
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let babyID = try XCTUnwrap(store.selectedID)
        let failureID = UUID()
        try store.save(CareEvent(id: failureID, babyID: babyID, kind: .sleep,
                                 start: now.addingTimeInterval(-600)))
        let beforeFailure = try XCTUnwrap(store.selectedEvent(id: failureID))
        let persistedBefore = try XCTUnwrap(store.persistence.event(id: failureID, babyID: babyID))
        store.persistence.privateStore?.isReadOnly = true
        XCTAssertThrowsError(try store.adjustActiveStart(
            eventID: failureID, babyID: babyID, to: beforeFailure.start.addingTimeInterval(-300),
            expected: beforeFailure, now: now
        ))
        XCTAssertFalse(store.persistence.container.viewContext.hasChanges)
        XCTAssertEqual(try store.persistence.event(id: failureID, babyID: babyID), persistedBefore)
        XCTAssertEqual(store.selectedEvent(id: failureID)?.start, persistedBefore.start)
        store.persistence.privateStore?.isReadOnly = false

        let retried = try store.adjustActiveStart(
            eventID: failureID, babyID: babyID, to: beforeFailure.start.addingTimeInterval(-300),
            expected: beforeFailure, now: now
        )
        XCTAssertEqual(retried.start, beforeFailure.start.addingTimeInterval(-300))
        XCTAssertEqual(try store.persistence.event(id: failureID, babyID: babyID)?.start, retried.start)
        closeStores(store.persistence)
    }

    // AT/W/L: sleep overlap is a confirmable warning (the domain permits overlap),
    // feeding/sleep overlap is not blocked, and widget plus Activity snapshots get
    // the same record in place with the new start.
    func testActiveStartAdjustmentOverlapAndOutputs() async throws {
        let cacheDirectory = try temporaryDirectory()
        let cache = WidgetSnapshotStore(directory: cacheDirectory)
        let coordinator = RecordingCareCoordinator()
        let store = AppStore(persistence: Persistence(inMemory: true),
                             activityCoordinator: coordinator, widgetSnapshotStore: cache)
        await store.load(checkCloudAccount: false)
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let babyID = try XCTUnwrap(store.selectedID)
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let previous = CareEvent(babyID: babyID, kind: .sleep,
                                 start: now.addingTimeInterval(-7200), end: now.addingTimeInterval(-4000))
        try store.save(previous)
        let activeID = UUID()
        try store.save(CareEvent(id: activeID, babyID: babyID, kind: .sleep,
                                 start: now.addingTimeInterval(-3600)))
        let before = try XCTUnwrap(store.selectedEvent(id: activeID))
        let overlaps = store.overlappingSleeps(
            forEventID: activeID, newStart: now.addingTimeInterval(-5000), now: now
        )
        XCTAssertEqual(overlaps.map(\.id), [previous.id])
        let adjusted = try store.adjustActiveStart(
            eventID: activeID, babyID: babyID, to: now.addingTimeInterval(-5000),
            expected: before, now: now
        )
        XCTAssertEqual(adjusted.start, now.addingTimeInterval(-5000))
        XCTAssertEqual(try store.persistence.events(babyID: babyID).count, 2)
        await store.flushWidgetSnapshot()
        let snapshot = try XCTUnwrap(cache.read())
        XCTAssertEqual(snapshot.activeEvents.count, 1)
        XCTAssertEqual(snapshot.activeEvents.first?.id, activeID)
        XCTAssertEqual(snapshot.activeEvents.first?.start, now.addingTimeInterval(-5000))
        XCTAssertEqual(coordinator.events.filter { $0.id == activeID }.count, 1)
        XCTAssertEqual(coordinator.events.first { $0.id == activeID }?.start, now.addingTimeInterval(-5000))

        let breastID = UUID()
        try store.save(CareEvent(id: breastID, babyID: babyID, kind: .breast,
                                 start: now.addingTimeInterval(-1700), side: .left))
        let breastBefore = try XCTUnwrap(store.selectedEvent(id: breastID))
        let breastAdjusted = try store.adjustActiveStart(
            eventID: breastID, babyID: babyID, to: now.addingTimeInterval(-6500),
            expected: breastBefore, now: now
        )
        XCTAssertEqual(breastAdjusted.start, now.addingTimeInterval(-6500))
        XCTAssertTrue(store.overlappingSleeps(
            forEventID: breastID, newStart: now.addingTimeInterval(-6500), now: now
        ).isEmpty, "Sleep/feeding overlap is not a warning")
        await store.flushWidgetSnapshot()
        let updated = try XCTUnwrap(cache.read())
        XCTAssertEqual(updated.activeEvents.first { $0.id == breastID }?.start,
                       now.addingTimeInterval(-6500))
        XCTAssertEqual(updated.activeEvents.count, 2)
        XCTAssertEqual(coordinator.events.filter { $0.id == breastID }.count, 1)
        XCTAssertEqual(coordinator.events.first { $0.id == breastID }?.start,
                       now.addingTimeInterval(-6500))
    }

    // D/AT: legacy payloads without switch history still reconstruct the unambiguous
    // one-switch case; a genuinely ambiguous multi-switch legacy row is not guessed.
    func testLegacyBreastStartAdjustmentAndEncodingRoundTrip() throws {
        let now = Date(timeIntervalSince1970: 1_700_001_200)
        let original = Date(timeIntervalSince1970: 1_700_000_000)
        var legacy = CareEvent(babyID: UUID(), kind: .breast, start: original, side: .right,
                               sideStartedAt: original.addingTimeInterval(600),
                               leftSeconds: 600, rightSeconds: 0)
        let adjusted = try legacy.adjustingActiveStart(to: original.addingTimeInterval(-300), now: now)
        XCTAssertEqual(adjusted.start, original.addingTimeInterval(-300))
        XCTAssertEqual(adjusted.leftSeconds, 900)
        XCTAssertEqual(adjusted.rightSeconds, 0)
        XCTAssertEqual(adjusted.breastSwitchTimes, [original.addingTimeInterval(600)])
        XCTAssertEqual(adjusted.breastDurations(now: now).left, 900)
        XCTAssertEqual(adjusted.breastDurations(now: now).right, 600)
        let decoded = try JSONDecoder().decode(CareEvent.self, from: JSONEncoder().encode(adjusted))
        XCTAssertEqual(decoded.breastSwitchTimes, adjusted.breastSwitchTimes)

        let ambiguous = CareEvent(babyID: legacy.babyID, kind: .breast, start: original, side: .left,
                                  sideStartedAt: original.addingTimeInterval(900),
                                  leftSeconds: 300, rightSeconds: 300)
        XCTAssertThrowsError(try ambiguous.adjustingActiveStart(
            to: original.addingTimeInterval(-300), now: now
        )) { error in
            XCTAssertEqual(error as? ActiveTimerStartAdjustmentError, .unknownBreastHistory)
        }
        XCTAssertEqual(legacy.start, original)
        var switched = adjusted
        let nextSwitch = now.addingTimeInterval(-60)
        switched.switchSide(at: nextSwitch)
        XCTAssertEqual(switched.breastSwitchTimes, [original.addingTimeInterval(600), nextSwitch])
        XCTAssertEqual(switched.side, .left)
    }
}
