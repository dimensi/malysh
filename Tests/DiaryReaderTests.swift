import CoreData
import Foundation
@testable import Malysh
import XCTest

@MainActor
final class DiaryReaderTests: XCTestCase {
    func testPartnerCandidatesDistinguishImportFromLocalHistory() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory, cloudEnabled: true) {
            $0.cloudKitContainerOptions = nil
        }
        persistence.storeAccountProvider = { "test-account" }
        try await persistence.load()
        let baby = Baby(name: "Дневник")
        try persistence.saveBaby(baby)
        let reader = try XCTUnwrap(persistence.diaryReader)
        _ = try await reader.bootstrap()

        // A payload-only row (no scalars) is imported, the backfill then
        // indexes it, and both transactions land in the same drain.
        let imported = CareEvent(
            babyID: baby.id, kind: .diaper, diaperType: .mixed,
            stoolDetails: .init(color: .mustard, consistency: .loose, containsBlood: true),
            createdBy: .init(id: "user-other")
        )
        let importContext = persistence.container.newBackgroundContext()
        importContext.transactionAuthor = "NSCloudKitMirroringDelegate.import"
        try await importContext.perform {
            let request = NSFetchRequest<NSManagedObject>(entityName: "BabyRecord")
            request.predicate = NSPredicate(format: "id == %@", baby.id as NSUUID)
            let record = try XCTUnwrap(importContext.fetch(request).first)
            let row = NSEntityDescription.insertNewObject(forEntityName: "EventRecord", into: importContext)
            try importContext.assign(row, to: XCTUnwrap(record.objectID.persistentStore))
            row.setValue(imported.id, forKey: "id")
            row.setValue(imported.babyID, forKey: "babyID")
            row.setValue(imported.start, forKey: "start")
            row.setValue(imported.modifiedAt, forKey: "modifiedAt")
            row.setValue(record, forKey: "baby")
            try row.setValue(JSONEncoder().encode(imported), forKey: "payload")
            try importContext.save()
        }
        let local = CareEvent(babyID: baby.id, kind: .bottle)
        try persistence.saveEvent(local, transactionAuthor: "Malysh")
        try await persistence.backfillEventScalars()
        let delta = try await reader.drain()
        XCTAssertTrue(delta.upserts.contains(.event(local)))
        XCTAssertTrue(delta.upserts.contains(.event(imported)))
        XCTAssertEqual(delta.importedEventIDs, [imported.id])
        XCTAssertEqual(delta.partnerEventCandidates, [.event(imported)])
    }

    // H: An external write during bootstrap must be present, even though the
    // pinned snapshot was taken before the write.
    func testBootstrapCatchesCommitAfterPinning() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory)
        try await persistence.load()
        let baby = Baby(name: "Дневник")
        try persistence.saveBaby(baby)
        let external = Persistence(directory: directory)
        try await external.load()
        let reader = try XCTUnwrap(persistence.diaryReader)
        let event = CareEvent(babyID: baby.id, kind: .sleep)
        let writer = external.container.newBackgroundContext()
        let payload = try JSONEncoder().encode(event)
        let result = try await reader.bootstrap {
            writer.performAndWait {
                let request = NSFetchRequest<NSManagedObject>(entityName: "BabyRecord")
                request.predicate = NSPredicate(format: "id == %@", baby.id as NSUUID)
                do {
                    let record = try XCTUnwrap(writer.fetch(request).first)
                    let row = NSEntityDescription.insertNewObject(forEntityName: "EventRecord", into: writer)
                    try writer.assign(row, to: XCTUnwrap(record.objectID.persistentStore))
                    row.setValue(record, forKey: "baby")
                    row.setValue(event.id, forKey: "id")
                    row.setValue(event.babyID, forKey: "babyID")
                    row.setValue(event.start, forKey: "start")
                    row.setValue(payload, forKey: "payload")
                    try writer.save()
                } catch {
                    XCTFail("Fixture write failed: \(error)")
                }
            }
        }
        XCTAssertTrue(result.upserts.contains(.event(event)))
    }

    // H: Deltas carry only changed rows; delete without an observed identity
    // forces a replacement. Reader state cannot survive a reopened store pair.
    func testHistoryDeltasAndGenerationRecovery() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory)
        try await persistence.load()
        let baby = Baby(name: "Дневник")
        try persistence.saveBaby(baby)
        let reader = try XCTUnwrap(persistence.diaryReader)
        let initial = try await reader.bootstrap()
        XCTAssertEqual(initial.upserts, [.baby(baby, shared: false)])
        var event = CareEvent(babyID: baby.id, kind: .sleep)
        let original = event
        try persistence.saveEvent(event)
        let insertion = try await reader.drain()
        XCTAssertFalse(insertion.replacesProjection)
        XCTAssertEqual(insertion.upserts, [.event(original)])
        #if DEBUG
            let before = await reader.decodedRows()
        #endif
        let idle = try await reader.drain()
        XCTAssertTrue(idle.upserts.isEmpty)
        XCTAssertTrue(idle.removals.isEmpty)
        #if DEBUG
            let after = await reader.decodedRows()
            XCTAssertEqual(after, before)
        #endif
        event.finish(at: event.start.addingTimeInterval(60))
        try persistence.saveEvent(event)
        let edit = try await reader.drain()
        XCTAssertEqual(edit.upserts, [.event(event)])
        try persistence.deleteEvent(id: event.id)
        try persistence.saveEvent(event)
        let reinserted = try await reader.drain()
        XCTAssertFalse(reinserted.replacesProjection)
        XCTAssertEqual(reinserted.upserts, [.event(event)])
        XCTAssertEqual(reinserted.removals, [DiaryRecord.event(event).key])
        try persistence.deleteEvent(id: event.id)
        let deletion = try await reader.drain()
        XCTAssertEqual(deletion.removals, [DiaryRecord.event(event).key])
        let transient = CareEvent(babyID: baby.id, kind: .sleep)
        try persistence.saveEvent(transient)
        try persistence.deleteEvent(id: transient.id)
        let recovery = try await reader.drain()
        XCTAssertTrue(recovery.replacesProjection)
        XCTAssertEqual(recovery.upserts, initial.upserts)
        try await persistence.switchCloud(to: false, reopen: true)
        let reopened = try XCTUnwrap(persistence.diaryReader)
        let replacement = try await reopened.drain()
        XCTAssertNotEqual(replacement.generation, initial.generation)
        XCTAssertEqual(replacement.upserts, initial.upserts)
        do {
            _ = try await reader.drain()
            XCTFail("Detached reader must fail")
        } catch Persistence.Failure.missingStore {}
    }

    // H: Draining one SQLite store cannot consume changes from the other store.
    func testHistoryCursorIsScopedToChangedStore() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory)
        try await persistence.load()
        let privateStore = try XCTUnwrap(persistence.privateStore)
        let sharedStore = try XCTUnwrap(persistence.sharedStore)
        let reader = try XCTUnwrap(persistence.diaryReader)
        _ = try await reader.bootstrap()
        let diary = Baby(name: "Личный")
        let sharedDiary = Baby(name: "Общий")
        try persistence.saveBaby(diary)
        let context = persistence.container.viewContext
        let row = NSEntityDescription.insertNewObject(forEntityName: "BabyRecord", into: context)
        context.assign(row, to: sharedStore)
        row.setValue(sharedDiary.id, forKey: "id")
        row.setValue(sharedDiary.name, forKey: "name")
        row.setValue(sharedDiary.birthDate, forKey: "birthDate")
        try row.setValue(JSONEncoder().encode(sharedDiary), forKey: "payload")
        try context.save()
        let local = try await reader.drain(changedStores: [privateStore.identifier])
        XCTAssertFalse(local.replacesProjection)
        XCTAssertEqual(local.upserts, [.baby(diary, shared: false)])
        let shared = try await reader.drain(changedStores: [sharedStore.identifier])
        XCTAssertFalse(shared.replacesProjection)
        XCTAssertEqual(shared.upserts, [.baby(sharedDiary, shared: true)])
    }

    // H: A pruned token must replace the projection instead of skipping rows.
    func testExpiredHistoryCursorReplacesProjection() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory)
        try await persistence.load()
        let diary = Baby(name: "Личный")
        try persistence.saveBaby(diary)
        let reader = try XCTUnwrap(persistence.diaryReader)
        _ = try await reader.bootstrap()
        let event = CareEvent(babyID: diary.id, kind: .sleep)
        try persistence.saveEvent(event)
        let request = NSPersistentHistoryChangeRequest.deleteHistory(before: Date().addingTimeInterval(1))
        request.affectedStores = try [XCTUnwrap(persistence.privateStore)]
        try persistence.container.viewContext.execute(request)
        let later = CareEvent(babyID: diary.id, kind: .sleep)
        try persistence.saveEvent(later)
        let recovered = try await reader.drain()
        XCTAssertTrue(recovered.replacesProjection)
        XCTAssertEqual(recovered.upserts.count, 3)
        XCTAssertTrue(recovered.upserts.contains(.event(event)))
        XCTAssertTrue(recovered.upserts.contains(.event(later)))
    }

    // H: Failed materialization keeps the last projection, and repairing the row
    // lets the same history cursor catch up without reopening the diary.
    func testCorruptDeltaDoesNotPublishOrAdvanceCursor() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory)
        try await persistence.load()
        let baby = Baby(name: "Дневник")
        let event = CareEvent(babyID: baby.id, kind: .sleep)
        try persistence.saveBaby(baby)
        try persistence.saveEvent(event)
        let store = AppStore(persistence: persistence)
        await store.load()

        let context = persistence.container.viewContext
        let request = NSFetchRequest<NSManagedObject>(entityName: "EventRecord")
        let row = try XCTUnwrap(context.fetch(request).first)
        row.setValue(Data("not JSON".utf8), forKey: "payload")
        try context.save()
        do {
            try await store.refresh()
            XCTFail("Corrupt history must fail the read")
        } catch is DecodingError {}
        XCTAssertEqual(store.events, [event])
        XCTAssertNotNil(store.readFailure)

        var repaired = event
        repaired.finish(at: event.start.addingTimeInterval(60))
        try persistence.saveEvent(repaired)
        try await store.refresh()
        XCTAssertEqual(store.events, [repaired])
        XCTAssertNil(store.readFailure)
    }

    #if DEBUG
        // H: A signal during each failing drain must schedule another attempt.
        func testSignalDuringFailedDrainIsRetried() async throws {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let persistence = Persistence(directory: directory)
            let store = AppStore(persistence: persistence)
            await store.load()
            try store.createFirstDiary(name: "Малыш", birthDate: nil)
            let event = try CareEvent(babyID: XCTUnwrap(store.selectedID), kind: .sleep)
            try persistence.saveEvent(event)
            try await store.refresh()
            let context = persistence.container.viewContext
            let row = try XCTUnwrap(context.fetch(NSFetchRequest<NSManagedObject>(entityName: "EventRecord")).first)
            row.setValue(Data("not JSON".utf8), forKey: "payload")
            try context.save()
            var repaired = event
            repaired.finish(at: event.start.addingTimeInterval(60))
            var reads: [Bool] = []
            store.didReadDiary = { [weak store] succeeded in
                reads.append(succeeded)
                if !succeeded, reads.count <= 2 {
                    store?.scheduleRefresh()
                    if reads.count == 2 {
                        do { try persistence.saveEvent(repaired) } catch { XCTFail("Repair failed: \(error)") }
                    }
                }
            }
            defer { store.didReadDiary = nil }
            store.scheduleRefresh()
            await store.flushScheduledRefresh()
            XCTAssertEqual(reads, [false, false, true])
            XCTAssertEqual(store.events, [repaired])
            XCTAssertNil(store.readFailure)
        }
    #endif
}
