import CoreData
@testable import Malysh
import XCTest

@MainActor
final class WatchSyncTests: XCTestCase {
    func testOfflineQueueReopensAndReplaysBothTimers() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "WatchDiary.json")
        let babyID = UUID()
        let start = Date().addingTimeInterval(-120)
        var state = WatchLocalState()
        state.receive(snapshot(1, babyID: babyID))
        XCTAssertNil(state.selectedDiary?.statistics(at: .now))
        XCTAssertNil(state.selectedDiary?.nextFeedingAt)
        let breast = WatchOperation(babyID: babyID, date: start, action: .startBreast(.left))
        let sleep = WatchOperation(babyID: babyID, date: start, action: .startSleep)
        try state.enqueue(breast)
        try state.enqueue(sleep)

        let initialBreast = try XCTUnwrap(state.selectedDiary?.active(.breast))
        let switchSide = WatchOperation(babyID: babyID, eventID: breast.id, date: start.addingTimeInterval(20),
                                        action: .switchBreast(to: .right, expected: WatchTimerVersion(initialBreast)))
        try state.enqueue(switchSide)
        try state.write(to: url)
        state = try WatchLocalState.read(from: url)
        XCTAssertEqual(state.pending, [breast, sleep, switchSide])
        XCTAssertEqual(state.selectedDiary?.active(.sleep)?.id, sleep.id)
        let switched = try XCTUnwrap(state.selectedDiary?.active(.breast))
        XCTAssertEqual(switched.leftSeconds, 20)
        XCTAssertEqual(switched.side, .right)

        let finishBreast = WatchOperation(babyID: babyID, eventID: breast.id, date: start.addingTimeInterval(50),
                                          action: .finish(expected: WatchTimerVersion(switched)))
        let activeSleep = try XCTUnwrap(state.selectedDiary?.active(.sleep))
        let finishSleep = WatchOperation(babyID: babyID, eventID: sleep.id, date: start.addingTimeInterval(60),
                                         action: .finish(expected: WatchTimerVersion(activeSleep)))
        try state.enqueue(finishBreast)
        try state.enqueue(finishSleep)
        try state.write(to: url)
        state = try WatchLocalState.read(from: url)
        let finished = try XCTUnwrap(state.selectedDiary?.latestFeeding)
        XCTAssertEqual(finished.leftSeconds, 20)
        XCTAssertEqual(finished.rightSeconds, 30)
        XCTAssertNil(state.selectedDiary?.active(.breast))
        XCTAssertNil(state.selectedDiary?.active(.sleep))
        XCTAssertEqual(state.pending, [breast, sleep, switchSide, finishBreast, finishSleep])
    }

    func testStaleAndOutOfOrderReceiptsCannotRestoreRevokedDiaryOrAdvanceTheWrongHead() throws {
        let babyID = UUID()
        let authorized = snapshot(1, babyID: babyID)
        let revoked = WatchSnapshot(streamID: streamID, revision: 2, generatedAt: Date(), selectedID: nil, diaries: [])
        let first = WatchOperation(babyID: babyID, action: .diaper(.mixed))
        let second = WatchOperation(babyID: babyID, action: .bottle(.formula, 60))
        var state = WatchLocalState()
        state.receive(authorized)
        try state.enqueue(first)
        try state.enqueue(second)
        state.receive(WatchReceipt(operationID: second.id, rejection: nil, snapshot: authorized))
        XCTAssertEqual(state.pending, [first, second])
        state.receive(revoked)
        state.receive(WatchReceipt(operationID: first.id, rejection: .diaryUnavailable, snapshot: authorized))
        XCTAssertEqual(state.pending, [second])
        XCTAssertNil(state.selectedDiary)
        XCTAssertEqual(state.rejection, .diaryUnavailable)
        XCTAssertThrowsError(try state.enqueue(WatchOperation(babyID: babyID, action: .startSleep)))

        let replacement = WatchSnapshot(
            streamID: UUID(),
            revision: 1,
            generatedAt: Date(),
            selectedID: nil,
            diaries: []
        )
        state.receive(replacement)
        state.receive(authorized)
        state.receive(WatchReceipt(operationID: second.id, rejection: nil, snapshot: revoked))
        XCTAssertEqual(state.snapshot, replacement)
        XCTAssertEqual(state.pending, [second])
        state.receive(WatchReceipt(operationID: second.id, rejection: .diaryUnavailable, snapshot: replacement))
        XCTAssertTrue(state.pending.isEmpty)
        let fallback = WatchDiary(id: UUID(), name: "Личный", canWrite: true, events: [])
        let restored = WatchSnapshot(streamID: replacement.streamID, revision: 2, generatedAt: Date(),
                                     selectedID: fallback.id, diaries: [fallback] + authorized.diaries)
        state.receive(restored)
        XCTAssertEqual(state.rejection, .diaryUnavailable)
        state.acknowledgeRejection()
        let acknowledged = try JSONEncoder().encode(state)
        state = try JSONDecoder().decode(WatchLocalState.self, from: acknowledged)
        XCTAssertNil(state.rejection)
    }

    func testPhoneRetriesAfterCommitAndDeletionWithoutResurrectingEvent() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AppStore(persistence: Persistence(directory: directory))
        defer { closeStores(store.persistence) }
        await store.load(checkCloudAccount: false)
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let baby = try XCTUnwrap(store.baby)
        let receipts = directory.appending(path: "receipts")
        let sync = WatchPhoneSync(store: store, directory: receipts)
        let operation = WatchOperation(babyID: baby.id, action: .diaper(.wet))
        let first = try sync.receive(operation)
        XCTAssertNil(first.rejection)
        let event = try XCTUnwrap(store.events.first)
        XCTAssertEqual(event.id, operation.id)

        // Model a process killed after the Core Data transaction but before its receipt file.
        try FileManager.default.removeItem(at: receipts.appending(path: operation.id.uuidString))
        try store.delete(event)
        closeStores(store.persistence)
        let reopened = AppStore(persistence: Persistence(directory: directory))
        defer { closeStores(reopened.persistence) }
        await reopened.load(checkCloudAccount: false)
        let restarted = WatchPhoneSync(store: reopened, directory: receipts)
        let retry = try restarted.receive(operation)
        XCTAssertNil(retry.rejection)
        XCTAssertGreaterThan(retry.snapshot.revision, first.snapshot.revision)
        XCTAssertTrue(reopened.events.isEmpty)
        XCTAssertNil(try restarted.receive(operation).rejection)
        XCTAssertTrue(reopened.events.isEmpty)
    }

    // SO/AW: a second durable operation updates the same diaper, even after it
    // leaves the latest slot; replay and conflicts must never write a second row.
    func testWatchSnapshotUpdatesConfirmedBirthDayAfterProfileEdit() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory)
        defer { closeStores(persistence) }
        let store = AppStore(persistence: persistence)
        await store.load(checkCloudAccount: false)
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let babyID = try XCTUnwrap(store.selectedID)
        let sync = WatchPhoneSync(store: store, directory: directory.appending(path: "receipts"))
        let legacy = try JSONEncoder().encode(snapshot(1, babyID: babyID))
        let legacyDiary = try XCTUnwrap(JSONDecoder().decode(WatchSnapshot.self, from: legacy).diaries.first)
        XCTAssertNil(legacyDiary.birthDay)
        XCTAssertNil(try sync.snapshot().diaries.first?.birthDay)

        var legacyProfile = try XCTUnwrap(store.baby)
        let bornAt = Date(timeIntervalSince1970: 1_700_000_000)
        var birthCalendar = Calendar(identifier: .gregorian)
        birthCalendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        legacyProfile.birthDate = bornAt
        legacyProfile.birthDateConfirmed = true
        legacyProfile.birthDay = nil
        legacyProfile.birthTime = CivilTime(date: bornAt, calendar: birthCalendar)
        legacyProfile.birthTimeZoneIdentifier = birthCalendar.timeZone.identifier
        try persistence.saveBaby(legacyProfile)
        try await store.refresh()
        let beforeEdit = try sync.snapshot()
        XCTAssertEqual(beforeEdit.diaries.first?.birthDay, CivilDay(date: bornAt, timeZone: birthCalendar.timeZone))
        let wire = try XCTUnwrap(String(bytes: JSONEncoder().encode(beforeEdit), encoding: .utf8))
        for key in ["birthDate", "birthTime", "birthTimeZoneIdentifier"] {
            XCTAssertFalse(wire.contains("\"\(key)\""))
        }

        let correctedDate = bornAt.addingTimeInterval(2 * 86400)
        let expectedBirthDay = CivilDay(date: correctedDate)
        var publishedProfileEdit = false
        store.watchSnapshotDidChange = { publishedProfileEdit = true }
        try store.updateChildProfile(babyID: babyID, name: legacyProfile.name, birthDate: correctedDate,
                                     birthDateConfirmed: true, replacing: legacyProfile)
        store.watchSnapshotDidChange = nil
        XCTAssertTrue(publishedProfileEdit)
        let afterEdit = try sync.snapshot()
        XCTAssertGreaterThan(afterEdit.revision, beforeEdit.revision)
        XCTAssertEqual(afterEdit.diaries.first?.birthDay, expectedBirthDay)
        XCTAssertEqual(try sync.snapshot().revision, afterEdit.revision)

        let stateURL = directory.appending(path: "WatchDiary.json")
        var state = WatchLocalState()
        state.receive(afterEdit)
        try state.write(to: stateURL)
        XCTAssertEqual(try WatchLocalState.read(from: stateURL).selectedDiary?.birthDay, expectedBirthDay)
    }

    func testOfflineStoolDetailsReplayForTheOriginalDiaper() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory)
        defer { closeStores(persistence) }
        let store = AppStore(persistence: persistence)
        await store.load(checkCloudAccount: false)
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let babyID = try XCTUnwrap(store.selectedID)
        let receipts = directory.appending(path: "receipts")
        let sync = WatchPhoneSync(store: store, directory: receipts)
        let stateURL = directory.appending(path: "WatchDiary.json")
        let diaper = WatchOperation(babyID: babyID, action: .diaper(.mixed))
        let details = StoolDetails(color: .mustard, containsBlood: false)
        let supplement = WatchOperation(babyID: babyID, eventID: diaper.id,
                                        action: .stoolDetails(details, expectedType: .mixed, start: diaper.date))

        var state = WatchLocalState()
        let legacy = try JSONEncoder().encode(snapshot(1, babyID: babyID))
        XCTAssertNil(try JSONDecoder().decode(WatchSnapshot.self, from: legacy).diaries.first?.supportsStoolDetails)
        try state.receive(sync.snapshot())
        XCTAssertEqual(state.selectedDiary?.supportsStoolDetails, true)
        try state.enqueue(diaper)
        var editing = state
        try state.enqueue(supplement)
        try state.write(to: stateURL)
        state = try WatchLocalState.read(from: stateURL)
        XCTAssertEqual(state.pending, [diaper, supplement])
        XCTAssertEqual(state.selectedDiary?.latestDiaper?.stoolDetails, details)
        XCTAssertEqual(state.selectedDiary?.statistics(at: diaper.date)?.wetDiapers, 1)
        XCTAssertEqual(state.selectedDiary?.statistics(at: diaper.date)?.dirtyDiapers, 1)

        let created = try sync.receive(diaper)
        XCTAssertNil(created.rejection)
        let original = try XCTUnwrap(persistence.event(id: diaper.id, babyID: babyID))
        var withNote = original
        withNote.note = "Private note"
        withNote.createdBy = EventAuthor(id: "original-parent")
        try persistence.saveEvent(withNote, replacing: original)
        let other = WatchOperation(babyID: babyID, action: .diaper(.wet))
        let newerSnapshot = try sync.receive(other).snapshot
        state.receive(newerSnapshot)
        XCTAssertEqual(state.selectedDiary?.latestDiaper?.id, other.id)
        state.receive(created)
        try state.write(to: stateURL)
        state = try WatchLocalState.read(from: stateURL)
        state.receive(created)
        XCTAssertEqual(state.pending, [supplement])
        XCTAssertFalse(state.selectedDiary?.events.contains { $0.id == diaper.id } ?? true)
        XCTAssertEqual(state.selectedDiary?.statistics(at: other.date)?.dirtyDiapers, 1)

        // The form may still be open when the original moves into the statistics window.
        editing.receive(created)
        var withStatistics = editing
        withStatistics.receive(newerSnapshot)
        try withStatistics.enqueue(supplement)
        XCTAssertEqual(withStatistics.pending, [supplement])
        XCTAssertEqual(withStatistics.selectedDiary?.statistics(at: other.date)?.dirtyDiapers, 1)

        // Midnight or the statistics budget can omit A altogether without proving deletion.
        var compactDiary = try XCTUnwrap(newerSnapshot.diaries.first)
        compactDiary.statisticsWindow = nil
        let compact = WatchSnapshot(streamID: newerSnapshot.streamID, revision: newerSnapshot.revision,
                                    generatedAt: newerSnapshot.generatedAt, selectedID: babyID, diaries: [compactDiary])
        editing.receive(compact)
        let empty = WatchOperation(babyID: babyID, eventID: diaper.id,
                                   action: .stoolDetails(.init(), expectedType: .mixed, start: diaper.date))
        XCTAssertThrowsError(try editing.enqueue(empty))
        try editing.enqueue(supplement)
        try editing.write(to: stateURL)
        editing = try WatchLocalState.read(from: stateURL)
        XCTAssertEqual(editing.pending, [supplement])
        XCTAssertEqual(editing.selectedDiary?.events.map(\.id), [other.id])
        XCTAssertNil(editing.selectedDiary?.statistics(at: other.date))

        let recorded = try sync.receive(supplement)
        editing.receive(recorded)
        XCTAssertNil(recorded.rejection)
        XCTAssertTrue(editing.pending.isEmpty)
        let updated = try XCTUnwrap(persistence.event(id: diaper.id, babyID: babyID))
        XCTAssertEqual(updated.stoolDetails, details)
        XCTAssertEqual(updated.note, withNote.note)
        XCTAssertEqual(updated.createdAt, original.createdAt)
        XCTAssertEqual(updated.createdBy, withNote.createdBy)
        XCTAssertEqual(try persistence.events(babyID: babyID).count, 2)
        let wire = try XCTUnwrap(String(bytes: JSONEncoder().encode(recorded), encoding: .utf8))
        XCTAssertFalse(wire.contains("\"stoolDetails\""))
        XCTAssertFalse(wire.contains("Private note"))

        let competing = WatchOperation(babyID: babyID, eventID: diaper.id,
                                       action: .stoolDetails(.init(containsBlood: true),
                                                             expectedType: .mixed, start: diaper.date))
        XCTAssertEqual(try sync.receive(competing).rejection, .diaperChanged)
        XCTAssertEqual(try persistence.event(id: diaper.id, babyID: babyID), updated)
        try store.delete(updated)
        let deleted = WatchOperation(babyID: babyID, eventID: diaper.id, action: supplement.action)
        XCTAssertEqual(try sync.receive(deleted).rejection, .diaperChanged)
        try FileManager.default.removeItem(at: receipts.appending(path: supplement.id.uuidString))
        XCTAssertNil(try sync.receive(supplement).rejection)
        XCTAssertEqual(try persistence.events(babyID: babyID).map(\.id), [other.id])
    }

    func testPhoneRejectsLateTimerEditsAndValidatesBottleVolume() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "feeding-reminder-watch-tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let reminders = FeedingReminderService(defaults: defaults, scheduler: IsolatedFeedingReminderScheduler(
            authorization: .unavailable, liveActivitiesEnabled: false
        ))
        let store = AppStore(persistence: Persistence(directory: directory), feedingReminders: reminders,
                             lastBottleVolumeDefaults: defaults)
        defer { closeStores(store.persistence) }
        await store.load(checkCloudAccount: false)
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let baby = try XCTUnwrap(store.baby)
        let sync = WatchPhoneSync(store: store, directory: directory.appending(path: "receipts"))
        store.feedingReminders.setShowsInterval(true)
        let start = Date().addingTimeInterval(-120)
        let breast = WatchOperation(babyID: baby.id, date: start, action: .startBreast(.left))
        let initial = try XCTUnwrap(sync.receive(breast).snapshot.diaries.first?.active(.breast))
        let switchSide = WatchOperation(babyID: baby.id, eventID: breast.id, date: start.addingTimeInterval(30),
                                        action: .switchBreast(to: .right, expected: WatchTimerVersion(initial)))
        let switched = try XCTUnwrap(sync.receive(switchSide).snapshot.diaries.first?.active(.breast))
        XCTAssertEqual(switched.leftSeconds, 30)
        XCTAssertNil(try sync.receive(switchSide).rejection)
        let lateFinish = WatchOperation(babyID: baby.id, eventID: breast.id, date: start.addingTimeInterval(45),
                                        action: .finish(expected: WatchTimerVersion(initial)))
        XCTAssertEqual(try sync.receive(lateFinish).rejection, .timerChanged)
        XCTAssertEqual(try sync.snapshot().diaries.first?.active(.breast), switched)
        let finish = WatchOperation(babyID: baby.id, eventID: breast.id, date: start.addingTimeInterval(60),
                                    action: .finish(expected: WatchTimerVersion(switched)))
        let finished = try sync.receive(finish)
        XCTAssertNil(finished.rejection)
        XCTAssertNil(finished.snapshot.diaries.first?.active(.breast))
        XCTAssertEqual(finished.snapshot.diaries.first?.latestFeeding?.rightSeconds, 30)
        let invalid = WatchOperation(babyID: baby.id, action: .bottle(.formula, 2001))
        XCTAssertEqual(try sync.receive(invalid).rejection, .invalidOperation)
        XCTAssertEqual(store.events.count, 1)

        // AW: the compact phone projection and the offline queue must agree on the
        // next feeding, completed sleep and intersecting/overlapping sleep totals.
        let sleepEnd = Date()
        let dayStart = Calendar.current.startOfDay(for: sleepEnd)
        let sleep = CareEvent(babyID: baby.id, kind: .sleep, start: dayStart.addingTimeInterval(-120),
                              end: sleepEnd.addingTimeInterval(-1), note: "Private")
        let overlapping = CareEvent(babyID: baby.id, kind: .sleep, start: sleepEnd.addingTimeInterval(-30),
                                    end: sleepEnd)
        try store.save(sleep)
        try store.save(overlapping)

        // SO: only the type of the latest diaper is needed on Watch, not its stool details.
        let olderDiaper = CareEvent(babyID: baby.id, kind: .diaper, start: start, end: start)
        let stoolDetails = StoolDetails(color: .mustard, consistency: .loose, containsBlood: true, containsMucus: false)
        let latestDiaper = CareEvent(babyID: baby.id, kind: .diaper, start: sleepEnd, end: sleepEnd,
                                     diaperType: .mixed, stoolDetails: stoolDetails)
        try store.save(olderDiaper)
        try store.save(latestDiaper)
        XCTAssertEqual(store.events.first { $0.id == latestDiaper.id }?.stoolDetails, stoolDetails)

        let snapshot = try sync.snapshot()
        XCTAssertEqual(snapshot.diaries.first?.latestCompletedSleep?.id, overlapping.id)
        XCTAssertEqual(snapshot.diaries.first?.latestDiaper?.id, latestDiaper.id)
        XCTAssertEqual(snapshot.diaries.first?.latestDiaper?.diaperType, .mixed)
        XCTAssertEqual(snapshot.diaries.first?.nextFeedingAt, finish.date.addingTimeInterval(180 * 60))
        XCTAssertEqual(snapshot.diaries.first?.statistics(at: snapshot.generatedAt),
                       DailyStatistics(events: store.events, day: snapshot.generatedAt, now: snapshot.generatedAt))
        // AW: before the first new bottle nothing is remembered on the phone or in its snapshot.
        XCTAssertNil(store.lastBottleVolumeML)
        XCTAssertNil(snapshot.lastBottleVolume)
        let wire = try XCTUnwrap(String(bytes: JSONEncoder().encode(snapshot), encoding: .utf8))
        XCTAssertFalse(wire.contains("Private"))
        XCTAssertFalse(wire.contains("\"stoolDetails\""))

        // AW: the compact snapshot keeps nursing for history/totals but has no interval anchor without a bottle.
        store.feedingReminders.setIncludesBreastfeeding(false)
        let withoutBottle = try XCTUnwrap(sync.snapshot().diaries.first)
        XCTAssertFalse(withoutBottle.includesBreastfeeding)
        XCTAssertEqual(withoutBottle.latestFeeding?.id, breast.id)
        XCTAssertNil(withoutBottle.latestCompletedFeeding)
        XCTAssertNil(withoutBottle.nextFeedingAt)

        // AW: behind a later nursing, the newest bottle excluded from reminders is still the
        // Watch's last feeding, while the interval keeps the counted bottle and the day totals
        // count every feed once. The rows arrive like an import: saving the snack in the app
        // would also make it the phone's remembered bottle volume.
        let counted = CareEvent(babyID: baby.id, kind: .bottle, start: start.addingTimeInterval(10),
                                end: start.addingTimeInterval(10))
        var snack = CareEvent(babyID: baby.id, kind: .bottle, start: start.addingTimeInterval(20),
                              end: start.addingTimeInterval(20), volumeML: 30)
        snack.excludedFromReminders = true
        try store.persistence.saveEvent(counted)
        try store.persistence.saveEvent(snack)
        try await store.refresh()
        let withSnack = try XCTUnwrap(sync.snapshot().diaries.first)
        XCTAssertEqual(withSnack.latestFeeding?.id, breast.id)
        XCTAssertEqual(withSnack.lastFeeding(at: .now)?.id, snack.id)
        XCTAssertEqual(withSnack.latestCompletedFeeding?.id, counted.id)
        XCTAssertEqual(withSnack.nextFeedingAt, counted.start.addingTimeInterval(180 * 60))
        XCTAssertEqual(withSnack.statistics(at: .now),
                       DailyStatistics(events: store.events, day: .now, now: .now))

        var local = WatchLocalState()
        local.receive(snapshot)
        let bottle = WatchOperation(babyID: baby.id, action: .bottle(.expressed, 80))
        let diaper = WatchOperation(babyID: baby.id, action: .diaper(.mixed))
        try local.enqueue(bottle)
        try local.enqueue(diaper)
        XCTAssertEqual(local.selectedDiary?.nextFeedingAt, bottle.date.addingTimeInterval(180 * 60))
        XCTAssertEqual(local.selectedDiary?.latestDiaper?.id, diaper.id)
        XCTAssertEqual(local.selectedDiary?.statistics(at: .now)?.bottleML, 80)
        XCTAssertEqual(local.selectedDiary?.statistics(at: .now)?.latestBottleML, 80)

        // AW: the queued Watch bottle and the accepted iPhone record keep the chosen milk type and volume.
        let queued = try XCTUnwrap(local.selectedDiary?.latestFeeding)
        XCTAssertEqual(queued.bottleType, .expressed)
        XCTAssertEqual(queued.volumeML, 80)
        let accepted = try sync.receive(bottle)
        XCTAssertNil(accepted.rejection)
        let saved = try XCTUnwrap(store.events.first { $0.id == bottle.id })
        XCTAssertEqual(saved.bottleType, .expressed)
        XCTAssertEqual(saved.volumeML, 80)

        // AW: a new bottle is remembered by the phone and returned in the receipt; editing
        // the saved bottle keeps the remembered volume, which survives reopening the store.
        XCTAssertEqual(store.lastBottleVolumeML, 80)
        XCTAssertEqual(accepted.snapshot.lastBottleVolume?.volumeML, 80)
        var edited = saved
        edited.volumeML = 30
        try store.save(edited)
        XCTAssertEqual(store.lastBottleVolumeML, 80)
        let reopenedDirectory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: reopenedDirectory) }
        let reopened = AppStore(persistence: Persistence(directory: reopenedDirectory),
                                feedingReminders: reminders, lastBottleVolumeDefaults: defaults)
        defer { closeStores(reopened.persistence) }
        XCTAssertEqual(reopened.lastBottleVolumeML, 80)

        let bottleOnlySnapshot = try JSONDecoder().decode(
            WatchSnapshot.self,
            from: JSONEncoder().encode(accepted.snapshot)
        )
        var bottleOnly = WatchLocalState()
        bottleOnly.receive(bottleOnlySnapshot)
        let due = bottle.date.addingTimeInterval(180 * 60)
        XCTAssertEqual(bottleOnly.selectedDiary?.nextFeedingAt, due)
        let offlineBreast = WatchOperation(babyID: baby.id, action: .startBreast(.left))
        try bottleOnly.enqueue(offlineBreast)
        let offlineTimer = try XCTUnwrap(bottleOnly.selectedDiary?.active(.breast))
        XCTAssertEqual(bottleOnly.selectedDiary?.nextFeedingAt, due)
        let offlineFinish = WatchOperation(babyID: baby.id, eventID: offlineBreast.id,
                                           action: .finish(expected: WatchTimerVersion(offlineTimer)))
        try bottleOnly.enqueue(offlineFinish)
        XCTAssertEqual(bottleOnly.selectedDiary?.latestFeeding?.id, offlineBreast.id)
        XCTAssertEqual(bottleOnly.selectedDiary?.latestCompletedFeeding?.id, bottle.id)
        XCTAssertEqual(bottleOnly.selectedDiary?.nextFeedingAt, due)

        // AW: the snapshot carries the remembered volume to the Watch, and the fresher choice
        // wins: an offline Watch save survives older phone snapshots and adopts a newer one.
        XCTAssertEqual(bottleOnly.lastBottleVolume?.volumeML, 80)
        var offlineChoice = WatchLocalState()
        offlineChoice.rememberBottleVolume(150, now: Date().addingTimeInterval(600))
        offlineChoice.receive(snapshot)
        offlineChoice.receive(bottleOnlySnapshot)
        XCTAssertEqual(offlineChoice.lastBottleVolume?.volumeML, 150)
        let newerPhone = WatchSnapshot(
            streamID: bottleOnlySnapshot.streamID, revision: bottleOnlySnapshot.revision + 1, generatedAt: Date(),
            selectedID: bottleOnlySnapshot.selectedID, diaries: bottleOnlySnapshot.diaries,
            resolvingDiaryIDs: bottleOnlySnapshot.resolvingDiaryIDs,
            lastBottleVolume: .init(volumeML: 110, updatedAt: Date().addingTimeInterval(1200))
        )
        offlineChoice.receive(newerPhone)
        XCTAssertEqual(offlineChoice.lastBottleVolume?.volumeML, 110)

        // Older state files decode without the volume; a rewritten file keeps it.
        let stateURL = directory.appending(path: "WatchDiary.json")
        try Data(#"{"retiredStreams":[],"pending":[]}"#.utf8).write(to: stateURL)
        XCTAssertNil(try WatchLocalState.read(from: stateURL).lastBottleVolume)
        try offlineChoice.write(to: stateURL)
        XCTAssertEqual(try WatchLocalState.read(from: stateURL).lastBottleVolume?.volumeML, 110)

        // AW: a Watch save is remembered by the time it was made on the Watch, so a delayed
        // delivery cannot replace a newer iPhone choice; the diary event is still saved.
        let newerChoice = CareEvent(babyID: baby.id, kind: .bottle, start: Date(), end: Date(), volumeML: 120)
        try store.save(newerChoice)
        XCTAssertEqual(store.lastBottleVolumeML, 120)
        let delayed = WatchOperation(babyID: baby.id, date: Date().addingTimeInterval(-600),
                                     action: .bottle(.formula, 60))
        let delayedReceipt = try sync.receive(delayed)
        XCTAssertNil(delayedReceipt.rejection)
        XCTAssertTrue(store.events.contains { $0.id == delayed.id })
        XCTAssertEqual(store.lastBottleVolumeML, 120)
        XCTAssertEqual(delayedReceipt.snapshot.lastBottleVolume?.volumeML, 120)

        // The Watch that made the older offline choice adopts the newer iPhone choice, and a
        // local save stays the latest even when its clock moved behind the received value.
        var delayedWatch = WatchLocalState()
        delayedWatch.rememberBottleVolume(60, now: delayed.date)
        XCTAssertEqual(delayedWatch.lastBottleVolume?.volumeML, 60)
        delayedWatch.receive(delayedReceipt.snapshot)
        XCTAssertEqual(delayedWatch.lastBottleVolume?.volumeML, 120)
        delayedWatch.rememberBottleVolume(90, now: delayed.date)
        XCTAssertEqual(delayedWatch.lastBottleVolume?.volumeML, 90)
        XCTAssertEqual(delayedWatch.lastBottleVolume?.updatedAt,
                       delayedReceipt.snapshot.lastBottleVolume?.updatedAt.addingTimeInterval(1))

        // AW: a Watch command carries the adjusted choice time next to the event date, so after
        // a clock correction the phone accepts the newer Watch choice and both compare the same
        // version; commands from older Watch apps fall back to the event date.
        var corrected = WatchOperation(babyID: baby.id, date: delayed.date, action: .bottle(.formula, 90))
        corrected.volumeChosenAt = delayedWatch.lastBottleVolume?.updatedAt
        XCTAssertGreaterThan(try XCTUnwrap(corrected.volumeChosenAt),
                             try XCTUnwrap(delayedReceipt.snapshot.lastBottleVolume?.updatedAt))
        let correctedReceipt = try sync.receive(corrected)
        XCTAssertNil(correctedReceipt.rejection)
        XCTAssertEqual(store.lastBottleVolumeML, 90)
        XCTAssertEqual(correctedReceipt.snapshot.lastBottleVolume?.updatedAt, corrected.volumeChosenAt)
        delayedWatch.receive(correctedReceipt.snapshot)
        XCTAssertEqual(delayedWatch.lastBottleVolume?.volumeML, 90)
        let decoded = try JSONDecoder().decode(WatchOperation.self, from: JSONEncoder().encode(corrected))
        XCTAssertEqual(decoded.volumeChosenAt, corrected.volumeChosenAt)
        let legacy = try JSONDecoder().decode(WatchOperation.self, from: JSONEncoder().encode(
            WatchOperation(babyID: baby.id, date: delayed.date, action: .bottle(.formula, 90))
        ))
        XCTAssertNil(legacy.volumeChosenAt)

        // AW: saves on both devices after a clock correction can carry the same adjusted stamp;
        // the phone's choice then wins on the Watch too, so both converge on one volume.
        let adjustedStamp = try XCTUnwrap(corrected.volumeChosenAt)
        var tied = WatchOperation(babyID: baby.id, date: delayed.date, action: .bottle(.formula, 150))
        tied.volumeChosenAt = adjustedStamp.addingTimeInterval(1)
        let tiedReceipt = try sync.receive(tied)
        XCTAssertNil(tiedReceipt.rejection)
        XCTAssertEqual(store.lastBottleVolumeML, 150)
        var tiedWatch = delayedWatch
        tiedWatch.rememberBottleVolume(160, now: delayed.date)
        XCTAssertEqual(tiedWatch.lastBottleVolume?.volumeML, 160)
        XCTAssertEqual(tiedWatch.lastBottleVolume?.updatedAt, tied.volumeChosenAt)
        var tiedWatchCommand = WatchOperation(babyID: baby.id, date: delayed.date, action: .bottle(.formula, 160))
        tiedWatchCommand.volumeChosenAt = tiedWatch.lastBottleVolume?.updatedAt
        XCTAssertNil(try sync.receive(tiedWatchCommand).rejection)
        XCTAssertEqual(store.lastBottleVolumeML, 150)
        tiedWatch.receive(tiedReceipt.snapshot)
        XCTAssertEqual(tiedWatch.lastBottleVolume?.volumeML, 150)
        XCTAssertEqual(tiedWatch.lastBottleVolume?.updatedAt, tied.volumeChosenAt)
    }

    // PR: a partner timer known only from a card or alert marker rejects the same-kind start.
    func testPhoneRejectsWatchStartWhilePartnerTimerRunsBeforeImport() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AppStore(persistence: Persistence(directory: directory))
        defer { closeStores(store.persistence) }
        await store.load(checkCloudAccount: false)
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let baby = try XCTUnwrap(store.baby)
        let sync = WatchPhoneSync(store: store, directory: directory.appending(path: "receipts"),
                                  activePartnerTimer: { _, kind in kind == .sleep })
        let operation = WatchOperation(babyID: baby.id, action: .startSleep)
        XCTAssertEqual(try sync.receive(operation).rejection, .timerChanged)
        XCTAssertTrue(try store.persistence.events(babyID: baby.id).isEmpty)
    }

    // PR: a pending partner timer overlays the Watch snapshot marked as waiting for
    // sync, rejects a same-kind start without a row and survives the conflict
    // receipt it produced.
    func testPendingPartnerTimerOverlaysWatchSnapshotAndRejectsStart() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AppStore(persistence: Persistence(directory: directory))
        defer { closeStores(store.persistence) }
        await store.load(checkCloudAccount: false)
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let baby = try XCTUnwrap(store.baby)
        let pending = CareEvent(babyID: baby.id, kind: .sleep, start: Date().addingTimeInterval(-300))
        store.pendingPartnerEventsLoader = { [pending] }
        await store.refreshPendingPartnerEvents()
        let sync = WatchPhoneSync(store: store, directory: directory.appending(path: "receipts"),
                                  activePartnerTimer: { babyID, kind in
                                      store.hasPendingPartnerTimer(babyID: babyID, kind: kind)
                                  })

        let snapshot = try sync.snapshot()
        let diary = try XCTUnwrap(snapshot.diaries.first)
        XCTAssertEqual(diary.active(.sleep)?.id, pending.id)
        XCTAssertEqual(diary.pendingEventIDs, [pending.id])

        // The Watch's local duplicate guard relies on the pending timer being carried.
        var state = WatchLocalState()
        try state.receive(snapshot)
        XCTAssertThrowsError(try state.enqueue(WatchOperation(babyID: baby.id, action: .startSleep))) { error in
            XCTAssertEqual(error as? WatchRejection, .timerChanged)
        }

        let operation = WatchOperation(babyID: baby.id, action: .startSleep)
        let receipt = try sync.receive(operation)
        XCTAssertEqual(receipt.rejection, .timerChanged)
        XCTAssertTrue(try store.persistence.events(babyID: baby.id).isEmpty)
        // The conflict receipt must not erase the pending timer it was rejecting.
        let rejectedDiary = try XCTUnwrap(receipt.snapshot.diaries.first)
        XCTAssertEqual(rejectedDiary.active(.sleep)?.id, pending.id)
        XCTAssertEqual(rejectedDiary.pendingEventIDs, [pending.id])
    }

    // PR: a conflict receipt for a pending-ended timer replaces the persisted
    // active row with the ended overlay instead of restoring a running timer.
    func testConflictReceiptReplacesStaleTimerRowWithPendingOverlay() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "feeding-reminder-watch-tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let reminders = FeedingReminderService(defaults: defaults, scheduler: IsolatedFeedingReminderScheduler(
            authorization: .unavailable, liveActivitiesEnabled: false
        ))
        let store = AppStore(persistence: Persistence(directory: directory), feedingReminders: reminders)
        defer { closeStores(store.persistence) }
        await store.load(checkCloudAccount: false)
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let baby = try XCTUnwrap(store.baby)

        let timer = CareEvent(babyID: baby.id, kind: .breast, start: Date().addingTimeInterval(-300))
        try store.persistence.saveEvent(timer)
        try await store.refresh()
        var ended = timer
        ended.finish(at: timer.start.addingTimeInterval(120))
        let endedAt = try XCTUnwrap(ended.end)

        // PR/AW: a partner snack excluded from reminders arrives by push before its import: it
        // becomes the latest feeding for history, while the interval stays on the ended breast.
        store.feedingReminders.setShowsInterval(true)
        let snackStart = endedAt.addingTimeInterval(60)
        var snack = CareEvent(babyID: baby.id, kind: .bottle, start: snackStart, end: snackStart, volumeML: 30)
        snack.excludedFromReminders = true
        store.pendingPartnerEventsLoader = { [snack] }
        await store.refreshPendingPartnerEvents()
        store.applyPendingPartnerEnd(ended)

        // The Watch saw a side the persisted row never had: the expected
        // version mismatches, so the finish is rejected with a conflict receipt.
        var expected = timer
        expected.switchSide(at: timer.start.addingTimeInterval(15))
        let operation = WatchOperation(babyID: baby.id, eventID: timer.id, date: timer.start.addingTimeInterval(60),
                                       action: .finish(expected: WatchTimerVersion(expected)))
        let sync = WatchPhoneSync(store: store, directory: directory.appending(path: "receipts"))
        let receipt = try sync.receive(operation)
        XCTAssertEqual(receipt.rejection, .timerChanged)
        let rejectedDiary = try XCTUnwrap(receipt.snapshot.diaries.first)
        XCTAssertNil(rejectedDiary.active(.breast))
        XCTAssertEqual(rejectedDiary.latestCompletedFeeding?.id, ended.id)
        XCTAssertEqual(rejectedDiary.pendingEventIDs, [ended.id, snack.id])
        XCTAssertEqual(rejectedDiary.latestFeeding?.id, snack.id)
        XCTAssertEqual(rejectedDiary.lastFeeding(at: .now)?.id, snack.id)
        XCTAssertEqual(rejectedDiary.nextFeedingAt, endedAt.addingTimeInterval(180 * 60))

        // The flag rides the wire only for the excluded feed; the Watch side keeps the same anchor.
        let decoded = try JSONDecoder().decode(WatchSnapshot.self, from: JSONEncoder().encode(receipt.snapshot))
        let decodedDiary = try XCTUnwrap(decoded.diaries.first)
        XCTAssertEqual(decodedDiary.events.first { $0.id == snack.id }?.excludedFromReminders, true)
        XCTAssertEqual(decodedDiary.events.first { $0.id == ended.id }?.excludedFromReminders, false)
        var watch = WatchLocalState()
        watch.receive(decoded)
        XCTAssertEqual(watch.selectedDiary?.latestFeeding?.id, snack.id)
        XCTAssertEqual(watch.selectedDiary?.lastFeeding(at: .now)?.id, snack.id)
        XCTAssertEqual(watch.selectedDiary?.latestCompletedFeeding?.id, ended.id)
        XCTAssertEqual(watch.selectedDiary?.nextFeedingAt, endedAt.addingTimeInterval(180 * 60))
    }

    // AW: the runtime coalesces only overlapping pending-overlay reads; a push
    // written after the last read must still mark the timer pending in the Watch
    // command's snapshot instead of waiting for a later republish.
    func testWatchCommandSeesPendingTimerWrittenAfterCoalescedOverlayRead() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory.appending(path: "store"))
        defer { closeStores(persistence) }
        let runtime = CareActivityRuntime(persistence: persistence, coordinator: RecordingCareCoordinator())
        await runtime.ensureReady(checkCloudAccount: false)
        try runtime.store.createFirstDiary(name: "Малыш", birthDate: nil)
        let babyID = try XCTUnwrap(runtime.store.selectedID)
        let pending = CareEvent(babyID: babyID, kind: .sleep, start: Date().addingTimeInterval(-300))
        // The partner push writes the pending cache after the coalesced overlay read.
        runtime.store.pendingPartnerEventsLoader = { [pending] }
        let bridge = WatchPhoneBridge(
            runtime: runtime,
            sync: WatchPhoneSync(store: runtime.store, directory: directory.appending(path: "receipts")),
            session: nil
        )

        let reply = await bridge.handle(operation: nil, refresh: true)
        let snapshotData = try XCTUnwrap(reply[WatchWire.snapshot] as? Data)
        let snapshot = try JSONDecoder().decode(WatchSnapshot.self, from: snapshotData)
        let diary = try XCTUnwrap(snapshot.diaries.first)
        XCTAssertEqual(diary.active(.sleep)?.id, pending.id)
        XCTAssertEqual(diary.pendingEventIDs, [pending.id])
    }

    // AW: a later intent on the loaded store re-reads the pending overlay even
    // though the store generation did not change. Skipping that read leaves the
    // timer unseen and lets a widget start persist a second timer of that kind.
    func testRuntimeRefreshPicksUpPendingTimerWrittenAfterLoad() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory.appending(path: "store"))
        defer { closeStores(persistence) }
        let runtime = CareActivityRuntime(persistence: persistence, coordinator: RecordingCareCoordinator())
        await runtime.ensureReady(checkCloudAccount: false)
        try runtime.store.createFirstDiary(name: "Малыш", birthDate: nil)
        let babyID = try XCTUnwrap(runtime.store.selectedID)
        let pending = CareEvent(babyID: babyID, kind: .sleep, start: Date().addingTimeInterval(-300))
        runtime.store.pendingPartnerEventsLoader = { [pending] }

        await runtime.ensureReady(checkCloudAccount: false)
        let sync = WatchPhoneSync(store: runtime.store, directory: directory.appending(path: "receipts"))
        let diary = try XCTUnwrap(try sync.snapshot().diaries.first)
        XCTAssertEqual(diary.active(.sleep)?.id, pending.id)
        XCTAssertEqual(diary.pendingEventIDs, [pending.id])
    }

    // H: Phone refresh is not the authority for a subsequent Watch command.
    func testPhoneRejectsTimerChangesCommittedAfterRefresh() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory)
        let store = AppStore(persistence: persistence)
        defer { closeStores(persistence) }
        await store.load(checkCloudAccount: false)
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let babyID = try XCTUnwrap(store.selectedID)
        let sync = WatchPhoneSync(store: store, directory: directory.appending(path: "receipts"))
        let date = Date().addingTimeInterval(-120)
        let timer = CareEvent(babyID: babyID, kind: .breast, start: date)
        try persistence.saveEvent(timer)
        try await store.refresh()

        var newer = timer
        newer.switchSide(at: date.addingTimeInterval(15))
        try persistence.saveEvent(newer)
        let finish = WatchOperation(babyID: babyID, eventID: timer.id, date: date.addingTimeInterval(30),
                                    action: .finish(expected: WatchTimerVersion(timer)))
        let sideReceipt = try sync.receive(finish)
        XCTAssertEqual(sideReceipt.rejection, .timerChanged)
        XCTAssertEqual(sideReceipt.snapshot.diaries.first(where: { $0.id == babyID })?.active(.breast)?.side, .right)
        XCTAssertEqual(try sync.receive(finish).snapshot, sideReceipt.snapshot)
        XCTAssertEqual(try persistence.event(id: timer.id, babyID: babyID), newer)

        try await store.refresh()
        var completed = newer
        completed.finish(at: date.addingTimeInterval(40))
        try persistence.saveEvent(completed)
        let changeSide = WatchOperation(babyID: babyID, eventID: timer.id, date: date.addingTimeInterval(45),
                                        action: .switchBreast(to: .left, expected: WatchTimerVersion(newer)))
        let finishedReceipt = try sync.receive(changeSide)
        XCTAssertEqual(finishedReceipt.rejection, .timerChanged)
        let finishedDiary = try XCTUnwrap(finishedReceipt.snapshot.diaries.first(where: { $0.id == babyID }))
        XCTAssertNil(finishedDiary.active(.breast))
        XCTAssertEqual(finishedDiary.latestCompletedFeeding?.end, completed.end)
        XCTAssertGreaterThan(finishedReceipt.snapshot.revision, sideReceipt.snapshot.revision)

        try await store.refresh()
        try persistence.deleteEvent(id: timer.id)
        let finishDeleted = WatchOperation(babyID: babyID, eventID: timer.id, date: date.addingTimeInterval(50),
                                           action: .finish(expected: WatchTimerVersion(newer)))
        let deletedReceipt = try sync.receive(finishDeleted)
        XCTAssertEqual(deletedReceipt.rejection, .timerChanged)
        XCTAssertEqual(deletedReceipt.snapshot.diaries.first(where: { $0.id == babyID })?.events, [])
        XCTAssertNil(try persistence.event(id: timer.id, babyID: babyID))

        try await store.refresh()
        try persistence.saveEvent(newer)
        let start = WatchOperation(babyID: babyID, date: date.addingTimeInterval(60), action: .startBreast(.left))
        let duplicateReceipt = try sync.receive(start)
        XCTAssertEqual(duplicateReceipt.rejection, .timerChanged)
        XCTAssertEqual(
            duplicateReceipt.snapshot.diaries.first(where: { $0.id == babyID })?.active(.breast)?.id,
            timer.id
        )
        XCTAssertEqual(try persistence.events(babyID: babyID), [newer])
    }

    func testCachedSharedDiaryIsUnavailableWithCloudOffAndDoesNotBlockPrivateOperations() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory)
        defer { closeStores(persistence) }
        let store = AppStore(persistence: persistence)
        await store.load(checkCloudAccount: false)
        try store.createFirstDiary(name: "Личный", birthDate: nil)
        let privateID = try XCTUnwrap(store.baby?.id)

        let shared = try await insertCachedSharedDiary(in: store)
        XCTAssertFalse(store.visibleBabies.contains { $0.id == shared.id })

        // SI: a cached shared diary without confirmed access is neither visible nor usable by shortcuts.
        XCTAssertFalse(store.canUseCareShortcuts(for: shared.id, generation: persistence.generation, writing: true))
        XCTAssertFalse(store.canUseCareShortcuts(for: shared.id, generation: persistence.generation, writing: false))
        try store.selectAndReload(privateID)

        let sync = WatchPhoneSync(store: store, directory: directory.appending(path: "receipts"))
        let pendingShared = WatchOperation(babyID: shared.id, action: .diaper(.mixed))
        let receipt = try sync.receive(pendingShared)
        XCTAssertEqual(receipt.rejection, .diaryUnavailable)
        XCTAssertEqual(receipt.snapshot.diaries.map(\.id), [privateID])
        XCTAssertThrowsError(try persistence.events(babyID: shared.id))

        let pendingPrivate = WatchOperation(babyID: privateID, action: .bottle(.expressed, 120))
        XCTAssertNil(try sync.receive(pendingPrivate).rejection)
        XCTAssertEqual(try persistence.events(babyID: privateID).map(\.id), [pendingPrivate.id])
    }

    func testPhoneRetriesSharedOperationWhenWriteAccessBecomesKnown() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory)
        defer { closeStores(persistence) }
        let store = AppStore(persistence: persistence)
        await store.load(checkCloudAccount: false)
        try store.createFirstDiary(name: "Личный", birthDate: nil)
        let privateID = try XCTUnwrap(store.baby?.id)
        var access: DiaryAccessDecision = .readWrite
        persistence.sharedAccessOverride = { _ in access }
        let shared = try await insertCachedSharedDiary(in: store)
        try store.selectAndReload(shared.id)
        // RE/AW: auto-export and Watch use the same current access decision.
        // Resolving must stop delivery without treating the diary as revoked.
        XCTAssertNoThrow(try DiaryAutoExportRuntime.requireReadableDiary(shared.id, in: persistence))
        access = .readOnly
        XCTAssertNoThrow(try DiaryAutoExportRuntime.requireReadableDiary(shared.id, in: persistence))
        access = .resolving
        XCTAssertThrowsError(try DiaryAutoExportRuntime.requireReadableDiary(shared.id, in: persistence))
        access = .unavailable
        XCTAssertThrowsError(try DiaryAutoExportRuntime.requireReadableDiary(shared.id, in: persistence))
        access = .readWrite
        let receipts = directory.appending(path: "receipts")
        let sync = WatchPhoneSync(store: store, directory: receipts)
        var state = WatchLocalState()
        try state.receive(sync.snapshot())
        state.select(shared.id)
        let operation = WatchOperation(babyID: shared.id, action: .startSleep)
        try state.enqueue(operation)

        // An older phone snapshot omitted the diary and an older Watch stored an untagged warning.
        var legacyState = state
        access = .unavailable
        try legacyState.receive(sync.snapshot())
        XCTAssertEqual(legacyState.rejection, .diaryUnavailable)
        var taggedState = legacyState
        let saved = try JSONEncoder().encode(legacyState)
        var legacyJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        legacyJSON.removeValue(forKey: "rejectionSource")
        let legacyData = try JSONSerialization.data(withJSONObject: legacyJSON)
        legacyState = try JSONDecoder().decode(WatchLocalState.self, from: legacyData)

        access = .resolving
        try store.refreshAccess()
        XCTAssertFalse(store.visibleBabies.contains { $0.id == shared.id })
        XCTAssertThrowsError(try sync.receive(operation))
        XCTAssertFalse(FileManager.default.fileExists(atPath: receipts.appending(path: operation.id.uuidString).path))
        XCTAssertThrowsError(try persistence.events(babyID: shared.id))

        let resolving = try sync.snapshot()
        let message = try JSONEncoder().encode(resolving)
        try state.receive(JSONDecoder().decode(WatchSnapshot.self, from: message))
        XCTAssertEqual(state.diaries.map(\.id), [privateID])
        XCTAssertEqual(state.selectedID, shared.id)
        XCTAssertNil(state.selectedDiary)
        XCTAssertTrue(state.isResolvingSelectedDiary)
        XCTAssertEqual(state.pending, [operation])
        XCTAssertNil(state.rejection)

        var coldState = WatchLocalState()
        coldState.receive(resolving)
        XCTAssertEqual(coldState.selectedID, shared.id)
        XCTAssertNil(coldState.selectedDiary)
        var manuallySwitched = coldState
        manuallySwitched.select(privateID)
        XCTAssertEqual(manuallySwitched.selectedDiary?.id, privateID)
        try store.selectAndReload(privateID)
        try coldState.receive(sync.snapshot())
        XCTAssertEqual(coldState.selectedDiary?.id, privateID)
        XCTAssertThrowsError(try store.selectAndReload(shared.id))
        legacyState.receive(resolving)
        XCTAssertEqual(legacyState.rejection, .diaryUnavailable)

        access = .readWrite
        // AW: permission can recover before the hidden projection is restored.
        // A terminal receipt here would discard the queued start on the Watch.
        XCTAssertThrowsError(try sync.receive(operation))
        XCTAssertFalse(FileManager.default.fileExists(atPath: receipts.appending(path: operation.id.uuidString).path))
        XCTAssertTrue(try sync.snapshot().resolvingDiaryIDs?.contains(shared.id) == true)
        try await store.refresh()
        try store.selectAndReload(shared.id)
        XCTAssertTrue(try persistence.events(babyID: shared.id).isEmpty)
        let receipt = try sync.receive(operation)
        state.receive(receipt)
        legacyState.receive(receipt)
        XCTAssertNil(legacyState.rejection)
        taggedState.receive(receipt)
        XCTAssertNil(taggedState.rejection)
        manuallySwitched.receive(receipt.snapshot)
        XCTAssertEqual(manuallySwitched.selectedID, privateID)
        XCTAssertNil(receipt.rejection)
        XCTAssertTrue(state.pending.isEmpty)
        XCTAssertEqual(state.selectedID, shared.id)
        XCTAssertEqual(state.selectedDiary?.active(.sleep)?.id, operation.id)
        XCTAssertNil(try sync.receive(operation).rejection)
        XCTAssertEqual(try persistence.events(babyID: shared.id).map(\.id), [operation.id])
    }

    func testRedactedSnapshotClearsOldDiaryAndKeepsPendingOperation() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory)
        defer { closeStores(persistence) }
        let store = AppStore(persistence: persistence)
        await store.load(checkCloudAccount: false)
        try store.createFirstDiary(name: "Частный дневник", birthDate: nil)
        let babyID = try XCTUnwrap(store.baby?.id)
        let sync = WatchPhoneSync(store: store, directory: directory)
        var watch = WatchLocalState()
        let initial = try sync.snapshot()
        watch.receive(initial)
        var operation = WatchOperation(babyID: babyID, action: .diaper(.wet))
        operation.rootURI = try XCTUnwrap(initial.diaries.first?.rootURI)
        try watch.enqueue(operation)

        let redacted = try sync.redactedSnapshot()
        XCTAssertEqual(redacted.streamID, initial.streamID)
        XCTAssertGreaterThan(redacted.revision, initial.revision)
        XCTAssertTrue(redacted.diaries.isEmpty)
        XCTAssertEqual(redacted.allDiariesResolving, true)
        watch.receive(redacted)
        XCTAssertTrue(watch.diaries.isEmpty)
        XCTAssertTrue(watch.isResolvingSelectedDiary)
        XCTAssertEqual(watch.pending, [operation])

        let original = try XCTUnwrap(store.baby)
        let context = persistence.container.viewContext
        try context.delete(XCTUnwrap(persistence.babyObject(id: babyID)))
        try context.save()
        try persistence.saveBaby(original)
        try await store.refresh()
        let replacement = try sync.snapshot()
        XCTAssertNotEqual(replacement.diaries.first?.rootURI, operation.rootURI)
        watch.receive(replacement)
        XCTAssertTrue(try XCTUnwrap(watch.selectedDiary).events.isEmpty)
        XCTAssertEqual(try sync.receive(operation).rejection, .diaryUnavailable)
        XCTAssertTrue(try persistence.events(babyID: babyID).isEmpty)
    }

    // H: the Watch command path reads only the target and active timers, not the whole diary.
    func testWatchCommandSucceedsWithUnrelatedCorruptPayload() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory)
        let store = AppStore(persistence: persistence)
        defer { closeStores(persistence) }
        await store.load(checkCloudAccount: false)
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let babyID = try XCTUnwrap(store.selectedID)
        let date = Date().addingTimeInterval(-120)
        let breast = CareEvent(babyID: babyID, kind: .breast, start: date)
        try persistence.saveEvent(breast)
        try await store.refresh()

        let bottleDate = date.addingTimeInterval(-60)
        let bottle = CareEvent(babyID: babyID, kind: .bottle, start: bottleDate, end: bottleDate, volumeML: 60)
        try persistence.saveEvent(bottle)
        let context = persistence.container.viewContext
        let request = NSFetchRequest<NSManagedObject>(entityName: "EventRecord")
        request.predicate = NSPredicate(format: "id == %@", bottle.id as NSUUID)
        let row = try XCTUnwrap(context.fetch(request).first)
        row.setValue(Data("not JSON".utf8), forKey: "payload")
        try context.save()

        let sync = WatchPhoneSync(store: store, directory: directory.appending(path: "receipts"))
        let finish = WatchOperation(babyID: babyID, eventID: breast.id, date: date.addingTimeInterval(30),
                                    action: .finish(expected: WatchTimerVersion(breast)))
        let receipt = try sync.receive(finish)
        XCTAssertNil(receipt.rejection)
        XCTAssertEqual(try persistence.event(id: breast.id, babyID: babyID)?.end, finish.date)
        XCTAssertNil(receipt.snapshot.diaries.first(where: { $0.id == babyID })?.active(.breast))
    }

    // AW/L: ActivityKit refuses a new Live Activity from a WatchConnectivity background
    // delivery. The timer must persist, the fallback must explain the deferred card, and
    // the next foreground publish must allow the coordinator to start it.
    func testBackgroundWatchStartDefersLiveActivityAndSchedulesFallback() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory.appending(path: "store"))
        defer { closeStores(persistence) }
        let coordinator = RecordingCareCoordinator()
        var active = false
        let runtime = CareActivityRuntime(
            persistence: persistence,
            coordinator: coordinator,
            isApplicationActive: { active }
        )
        await runtime.ensureReady(checkCloudAccount: false)
        try runtime.store.createFirstDiary(name: "Малыш", birthDate: nil)
        let babyID = try XCTUnwrap(runtime.store.selectedID)
        let fallback = RecordingWatchFallback()
        let bridge = WatchPhoneBridge(
            runtime: runtime,
            sync: WatchPhoneSync(store: runtime.store, directory: directory.appending(path: "receipts")),
            fallback: fallback,
            liveActivitiesEnabled: { true },
            hasActiveActivity: { _ in false },
            session: nil
        )
        let start = Date().addingTimeInterval(-60)
        let operation = WatchOperation(babyID: babyID, date: start, action: .startSleep)

        let operationData = try JSONEncoder().encode(operation)
        let reply = await bridge.handle(operation: operationData, refresh: false)
        let receiptData = try XCTUnwrap(reply[WatchWire.receipt] as? Data)
        let receipt = try JSONDecoder().decode(WatchReceipt.self, from: receiptData)
        XCTAssertNil(receipt.rejection)
        XCTAssertGreaterThan(coordinator.calls, 0)
        XCTAssertTrue(coordinator.events.contains { $0.id == operation.eventID && $0.end == nil })
        XCTAssertFalse(coordinator.allowStart)
        XCTAssertEqual(fallback.started.map(\.eventID), [operation.eventID])
        XCTAssertEqual(fallback.started.map(\.kind), [.sleep])
        XCTAssertEqual(try runtime.store.persistence.events(babyID: babyID).map(\.id), [operation.eventID])

        // The Watch can deliver the same operation through both transports; both receipts
        // are valid and only one hint is scheduled.
        let replayReply = await bridge.handle(operation: operationData, refresh: false)
        let replayData = try XCTUnwrap(replayReply[WatchWire.receipt] as? Data)
        XCTAssertNil(try JSONDecoder().decode(WatchReceipt.self, from: replayData).rejection)
        XCTAssertEqual(fallback.started.count, 1)

        active = true
        runtime.store.publishOutputsNow()
        XCTAssertTrue(coordinator.allowStart)
        XCTAssertTrue(coordinator.events.contains { $0.id == operation.eventID && $0.end == nil })

        let event = try XCTUnwrap(runtime.store.activeEvents[operation.eventID])
        var changed = event
        changed.start = event.start.addingTimeInterval(1)
        let staleFinish = WatchOperation(babyID: babyID, eventID: operation.eventID, action: .finish(
            expected: WatchTimerVersion(changed)
        ))
        let staleData = try JSONEncoder().encode(staleFinish)
        let staleReply = await bridge.handle(operation: staleData, refresh: false)
        let staleReceiptData = try XCTUnwrap(staleReply[WatchWire.receipt] as? Data)
        let staleReceipt = try JSONDecoder().decode(WatchReceipt.self, from: staleReceiptData)
        XCTAssertEqual(staleReceipt.rejection, .timerChanged)
        XCTAssertTrue(fallback.stopped.isEmpty)

        let finish = WatchOperation(babyID: babyID, eventID: operation.eventID, action: .finish(
            expected: WatchTimerVersion(event)
        ))
        let finishData = try JSONEncoder().encode(finish)
        _ = await bridge.handle(operation: finishData, refresh: false)
        XCTAssertTrue(fallback.stopped.contains(operation.eventID))

        // A finish rejected because the timer already ended clears the stale hint.
        let lateFinish = WatchOperation(babyID: babyID, eventID: operation.eventID, action: .finish(
            expected: WatchTimerVersion(event)
        ))
        let lateFinishData = try JSONEncoder().encode(lateFinish)
        _ = await bridge.handle(operation: lateFinishData, refresh: false)
        XCTAssertGreaterThanOrEqual(fallback.stopped.filter { $0 == operation.eventID }.count, 2)

        // A late replay of the successful start must not resurrect the ended timer's hint.
        let startsBeforeLateReplay = fallback.started.count
        let lateReply = await bridge.handle(operation: operationData, refresh: false)
        let lateData = try XCTUnwrap(lateReply[WatchWire.receipt] as? Data)
        XCTAssertNil(try JSONDecoder().decode(WatchReceipt.self, from: lateData).rejection)
        XCTAssertEqual(fallback.started.count, startsBeforeLateReplay)
        XCTAssertGreaterThanOrEqual(fallback.stopped.filter { $0 == operation.eventID }.count, 3)

        // A widget or Live Activity stop also runs through the runtime without a scene.
        active = false
        let breastStart = Date().addingTimeInterval(-60)
        let breast = WatchOperation(babyID: babyID, date: breastStart, action: .startBreast(.left))
        let breastData = try JSONEncoder().encode(breast)
        _ = await bridge.handle(operation: breastData, refresh: false)
        XCTAssertTrue(fallback.started.contains { $0.eventID == breast.eventID })
        try await runtime.finish(eventID: breast.eventID, babyID: babyID)
        XCTAssertTrue(fallback.stopped.contains(breast.eventID))

        // A partner completion imported into the projection clears the hint too.
        active = false
        let remoteStart = Date().addingTimeInterval(-30)
        let remoteOperation = WatchOperation(babyID: babyID, date: remoteStart, action: .startSleep)
        let remoteData = try JSONEncoder().encode(remoteOperation)
        _ = await bridge.handle(operation: remoteData, refresh: false)
        XCTAssertTrue(fallback.started.contains { $0.eventID == remoteOperation.eventID })
        var remote = try XCTUnwrap(runtime.store.activeEvents[remoteOperation.eventID])
        remote.finish(at: Date())
        try runtime.store.persistence.saveEvent(remote)
        try await runtime.store.refresh()
        XCTAssertTrue(fallback.stopped.contains(remoteOperation.eventID))
    }

    // AW/DA: the notification callback can outlive the store generation that
    // committed the timer. Do not transmit its old snapshot on either transport.
    func testWatchReplyCannotOutliveAccountDuringFallback() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory.appending(path: "store"), cloudEnabled: true) {
            $0.cloudKitContainerOptions = nil
        }
        persistence.storeAccountProvider = { "account-A" }
        try await persistence.load()
        let diary = Baby(name: "A")
        try persistence.saveBaby(diary)
        let runtime = CareActivityRuntime(persistence: persistence, coordinator: RecordingCareCoordinator(),
                                          isApplicationActive: { false })
        let fallback = RecordingWatchFallback()
        fallback.onStarted = { persistence.handleAccountChanged() }
        let bridge = WatchPhoneBridge(
            runtime: runtime,
            sync: WatchPhoneSync(store: runtime.store, directory: directory.appending(path: "receipts")),
            fallback: fallback, liveActivitiesEnabled: { true }, hasActiveActivity: { _ in false }, session: nil
        )
        let operation = WatchOperation(babyID: diary.id, action: .startSleep)
        let data = try JSONEncoder().encode(operation)
        let reply = await bridge.handle(operation: data, refresh: false)
        XCTAssertEqual(fallback.started.map(\.eventID), [operation.eventID])
        XCTAssertFalse(persistence.isLoaded)
        XCTAssertTrue(fallback.stopped.contains(operation.eventID))
        XCTAssertTrue(reply.isEmpty)
        await persistence.waitForAccountInvalidation()

        // A cold background delivery under B must not use A's durable success
        // to reopen the pair or return a snapshot before the scene is ready.
        let cold = Persistence(directory: directory.appending(path: "store"), cloudEnabled: true) {
            $0.cloudKitContainerOptions = nil
        }
        let coldContainer = cold.container
        cold.storeAccountProvider = { "account-B" }
        let other = CareActivityRuntime(persistence: cold, coordinator: RecordingCareCoordinator(),
                                        isApplicationActive: { false })
        let retry = WatchPhoneBridge(
            runtime: other,
            sync: WatchPhoneSync(store: other.store, directory: directory.appending(path: "receipts")),
            fallback: fallback, session: nil
        )
        let denied = await retry.handle(operation: data, refresh: false)
        XCTAssertTrue(denied.isEmpty)
        XCTAssertFalse(cold.isLoaded)
        XCTAssertTrue(coldContainer.persistentStoreCoordinator.persistentStores.isEmpty)
        XCTAssertTrue(other.store.visibleBabies.isEmpty)

        fallback.onStarted = nil
        let replay = await bridge.handle(operation: data, refresh: false)
        let receipt = try JSONDecoder().decode(WatchReceipt.self, from: XCTUnwrap(replay[WatchWire.receipt] as? Data))
        XCTAssertNil(receipt.rejection)
        XCTAssertEqual(try persistence.events(babyID: diary.id).map(\.id), [operation.eventID])
        try await persistence.closeStoresForTesting()
    }

    // AW/AT: a start correction moves the same timer on the phone, keeps its side
    // switch time, rejects a stale expectation, and replays from the offline queue.
    func testWatchStartAdjustmentSyncsAndReplaysOffline() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AppStore(persistence: Persistence(directory: directory))
        defer { closeStores(store.persistence) }
        await store.load(checkCloudAccount: false)
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let baby = try XCTUnwrap(store.baby)
        let sync = WatchPhoneSync(store: store, directory: directory.appending(path: "receipts"))
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let start = now.addingTimeInterval(-600)
        let startOperation = WatchOperation(babyID: baby.id, date: start, action: .startBreast(.left))
        let initial = try XCTUnwrap(
            try sync.receive(startOperation).snapshot.diaries.first?.active(.breast)
        )
        let firstSwitch = start.addingTimeInterval(300)
        let switchOperation = WatchOperation(
            babyID: baby.id, eventID: startOperation.eventID, date: firstSwitch,
            action: .switchBreast(to: .right, expected: WatchTimerVersion(initial))
        )
        let switched = try XCTUnwrap(
            try sync.receive(switchOperation).snapshot.diaries.first?.active(.breast)
        )
        XCTAssertEqual(switched.leftSeconds, 300)

        let newStart = start.addingTimeInterval(-300)
        let adjustOperation = WatchOperation(
            babyID: baby.id, eventID: switched.id, date: now,
            action: .adjustStart(newStart, expected: WatchTimerVersion(switched))
        )
        let receipt = try sync.receive(adjustOperation)
        XCTAssertNil(receipt.rejection)
        let saved = try XCTUnwrap(store.persistence.event(id: switched.id, babyID: baby.id))
        XCTAssertEqual(saved.start, newStart)
        XCTAssertEqual(saved.leftSeconds, 600)
        XCTAssertEqual(saved.rightSeconds, 0)
        XCTAssertEqual(saved.side, .right)
        XCTAssertEqual(saved.sideStartedAt, firstSwitch)
        XCTAssertEqual(saved.breastSwitchTimes, [firstSwitch])
        XCTAssertEqual(saved.id, startOperation.eventID)
        XCTAssertEqual(try store.persistence.events(babyID: baby.id).count, 1)
        XCTAssertEqual(receipt.snapshot.diaries.first?.active(.breast)?.start, newStart)
        let replay = try sync.receive(adjustOperation)
        XCTAssertNil(replay.rejection)
        XCTAssertEqual(try store.persistence.event(id: switched.id, babyID: baby.id), saved)
        XCTAssertEqual(try store.persistence.events(babyID: baby.id).count, 1)

        let stale = WatchOperation(
            babyID: baby.id, eventID: switched.id, date: now,
            action: .adjustStart(newStart.addingTimeInterval(-60), expected: WatchTimerVersion(initial))
        )
        XCTAssertEqual(try sync.receive(stale).rejection, .timerChanged)
        XCTAssertEqual(try store.persistence.event(id: switched.id, babyID: baby.id)?.start, newStart)

        var local = WatchLocalState()
        local.receive(receipt.snapshot)
        let current = try XCTUnwrap(local.selectedDiary?.active(.breast))
        let offlineStart = newStart.addingTimeInterval(-60)
        let offline = WatchOperation(
            babyID: baby.id, eventID: current.id, date: now.addingTimeInterval(60),
            action: .adjustStart(offlineStart, expected: WatchTimerVersion(current))
        )
        try local.enqueue(offline)
        XCTAssertEqual(local.pending.map(\.id), [offline.id])
        XCTAssertEqual(local.selectedDiary?.active(.breast)?.start, offlineStart)
        XCTAssertEqual(local.selectedDiary?.active(.breast)?.leftSeconds, 660)

        let stateURL = directory.appending(path: "WatchDiary.json")
        try local.write(to: stateURL)
        var restored = try WatchLocalState.read(from: stateURL)
        XCTAssertEqual(restored.pending, [offline])
        XCTAssertEqual(restored.selectedDiary?.active(.breast)?.start, offlineStart)

        let offlineReceipt = try sync.receive(offline)
        XCTAssertNil(offlineReceipt.rejection)
        XCTAssertEqual(try store.persistence.event(id: current.id, babyID: baby.id)?.start, offlineStart)
        restored.receive(offlineReceipt)
        XCTAssertTrue(restored.pending.isEmpty)
        XCTAssertEqual(restored.selectedDiary?.active(.breast)?.start, offlineStart)
        XCTAssertEqual(try store.persistence.events(babyID: baby.id).count, 1)
    }

    private func insertCachedSharedDiary(in store: AppStore) async throws -> Baby {
        let persistence = store.persistence
        let shared = Baby(name: "Семейный")
        let context = persistence.container.viewContext
        let record = NSEntityDescription.insertNewObject(forEntityName: "BabyRecord", into: context)
        try context.assign(record, to: XCTUnwrap(persistence.sharedStore))
        record.setValue(shared.id, forKey: "id")
        record.setValue(shared.name, forKey: "name")
        record.setValue(shared.birthDate, forKey: "birthDate")
        try record.setValue(JSONEncoder().encode(shared), forKey: "payload")
        try context.save()
        try await store.refresh()
        return shared
    }

    private let streamID = UUID()

    private func snapshot(_ revision: UInt64, babyID: UUID) -> WatchSnapshot {
        WatchSnapshot(streamID: streamID, revision: revision, generatedAt: Date(), selectedID: babyID,
                      diaries: [WatchDiary(id: babyID, name: "Малыш", canWrite: true, events: [])])
    }

    private func closeStores(_ persistence: Persistence) {
        let context = persistence.container.viewContext
        context.reset()
        let coordinator = persistence.container.persistentStoreCoordinator
        for store in coordinator.persistentStores {
            try? coordinator.remove(store)
        }
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

@MainActor
private final class RecordingWatchFallback: WatchTimerFallbackNotifying {
    var started: [(eventID: UUID, kind: EventKind)] = []
    var stopped: [UUID] = []
    var onStarted: (() -> Void)?

    func timerStarted(eventID: UUID, kind: EventKind) async {
        started.append((eventID, kind))
        onStarted?()
    }

    func timerStopped(eventID: UUID) {
        stopped.append(eventID)
    }

    func retain(activeEventIDs: @escaping () -> Set<UUID>) {
        for eventID in Set(started.map(\.eventID)).subtracting(activeEventIDs()) {
            timerStopped(eventID: eventID)
        }
    }
}
