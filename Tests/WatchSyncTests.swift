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

    func testPhoneRejectsLateTimerEditsAndValidatesBottleVolume() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AppStore(persistence: Persistence(directory: directory))
        defer { closeStores(store.persistence) }
        await store.load(checkCloudAccount: false)
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let baby = try XCTUnwrap(store.baby)
        let sync = WatchPhoneSync(store: store, directory: directory.appending(path: "receipts"))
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
        XCTAssertTrue(store.visibleBabies.contains { $0.id == shared.id })

        let sync = WatchPhoneSync(store: store, directory: directory.appending(path: "receipts"))
        let pendingShared = WatchOperation(babyID: shared.id, action: .diaper(.mixed))
        let receipt = try sync.receive(pendingShared)
        XCTAssertEqual(receipt.rejection, .diaryUnavailable)
        XCTAssertEqual(receipt.snapshot.diaries.map(\.id), [privateID])
        XCTAssertTrue(try persistence.events(babyID: shared.id).isEmpty)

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
        let shared = try await insertCachedSharedDiary(in: store)
        try store.selectAndReload(shared.id)
        let receipts = directory.appending(path: "receipts")
        var access: WatchPhoneSync.DiaryAccess = .readWrite
        let sync = WatchPhoneSync(store: store, directory: receipts, sharedAccess: { _, _ in access })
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
        XCTAssertThrowsError(try sync.receive(operation))
        XCTAssertFalse(FileManager.default.fileExists(atPath: receipts.appending(path: operation.id.uuidString).path))
        XCTAssertTrue(try persistence.events(babyID: shared.id).isEmpty)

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
        try store.selectAndReload(shared.id)
        legacyState.receive(resolving)
        XCTAssertEqual(legacyState.rejection, .diaryUnavailable)

        access = .readWrite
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
