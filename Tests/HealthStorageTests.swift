import CoreData
import CryptoKit
import Foundation
@testable import Malysh
import Synchronization
import XCTest

@MainActor
final class HealthStorageTests: XCTestCase {
    func testReadOnlyAccessInvalidatesOpenEditorButKeepsHealthReadable() async throws {
        let baby = UUID()
        let store = HealthStore(inMemory: true)
        store.bind(babyID: baby, scope: "account:owner")
        await store.waitForLoad()
        let original = HealthRecord(babyID: baby, body: .visit(MedicalVisit(title: "Визит", start: .now)))
        try await store.commit(creating: [original], updating: [], epoch: store.epoch)
        let persisted = try XCTUnwrap(store.records.first)
        let writableEpoch = store.epoch
        store.bind(babyID: baby, scope: "account:owner", writable: false)
        await store.waitForLoad()
        XCTAssertEqual(store.records, [persisted])
        XCTAssertFalse(store.canAccessEditor(babyID: baby, epoch: store.epoch))
        let next = HealthRecord(babyID: baby, body: .visit(MedicalVisit(title: "Новый", start: .now)))
        await assertError(.contextChanged) {
            try await store.commit(creating: [next], updating: [], epoch: writableEpoch)
        }
        await assertError(.contextChanged) {
            try await store.commit(creating: [next], updating: [], epoch: store.epoch)
        }
        XCTAssertEqual(store.records, [persisted])

        // Invalidation must not return while a previously authorized storage
        // commit can still establish an account binding.
        let access = HealthAccess(babyID: baby, scope: "account:owner")
        let entered = AsyncStream<Void>.makeStream()
        let attempted = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0)
        let invalidated = Mutex(false)
        let commit = Task.detached {
            try access.whileValid {
                entered.continuation.yield()
                release.wait()
            }
        }
        var entries = entered.stream.makeAsyncIterator()
        _ = await entries.next()
        let invalidate = Task.detached {
            attempted.continuation.yield()
            access.invalidate()
            invalidated.withLock { $0 = true }
        }
        var attempts = attempted.stream.makeAsyncIterator()
        _ = await attempts.next()
        XCTAssertFalse(invalidated.withLock { $0 })
        release.signal()
        try await commit.value
        await invalidate.value
        XCTAssertTrue(invalidated.withLock { $0 })
        XCTAssertThrowsError(try access.whileValid {})
        entered.continuation.finish()
        attempted.continuation.finish()
    }

    /// DR / HE-S / HE-DRAFT: an ambiguous replacement survives a relaunch
    /// and a later broad cleanup without inheriting or losing the old data.
    func testAmbiguousDiaryPreservesHealthAndDraftAcrossRestartAndPurge() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let baby = UUID()
        let other = UUID()
        let scope = "account:owner"
        let store = HealthStore(testing: false, directory: directory)
        store.bind(babyID: baby, scope: scope)
        await store.waitForLoad()
        let record = HealthRecord(babyID: baby, body: .calendar("RU"))
        try await store.create([record], epoch: store.epoch)
        let context = HealthDraftContext.visit(recordID: nil, rescheduling: false, items: [])
        let draft = try XCTUnwrap(store.queueEditorDraft(
            "saved draft", context: context, creationID: UUID(), babyID: baby, epoch: store.epoch
        ))
        await draft.value
        let drafts = directory.appendingPathComponent("HealthDrafts")
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: drafts, includingPropertiesForKeys: nil))
        let draftFiles = enumerator.compactMap { $0 as? URL }.filter { $0.pathExtension == "json" }
        let draftFile = try XCTUnwrap(draftFiles.first)
        let originalDraft = try Data(contentsOf: draftFile)
        store.bind(babyID: other, scope: scope)
        await store.waitForLoad()
        try await store.create([HealthRecord(babyID: other, body: .calendar("RU"))], epoch: store.epoch)
        try await store.preserveAmbiguousDiary(baby)
        try await store.closeForTesting()

        let reopened = HealthStore(testing: false, directory: directory)
        reopened.bind(babyID: baby, scope: scope, promoteLocal: true)
        await reopened.waitForLoad()
        XCTAssertFalse(reopened.isReady)
        XCTAssertTrue(reopened.records.isEmpty)
        let cleanup = try await reopened.purge(nil, scopes: [scope, "local"], unboundLocalDiaries: [baby, other])
        XCTAssertEqual(cleanup.preserved, [baby])
        let occupied = try await reopened.occupiedDiaries([baby, other])
        XCTAssertEqual(occupied, [baby])
        XCTAssertEqual(try Data(contentsOf: draftFile), originalDraft)
        try await reopened.closeForTesting()
    }

    // HE-DRAFT: protected recovery is independent of official medical records and store lifetime.
    func testEditorDraftSurvivesReopenButNotAnotherContext() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory.appendingPathComponent("HealthDrafts")) }
        let baby = UUID()
        let item = HealthPlanItem(key: "plan-item", title: "Вакцина", kind: .vaccine)
        let context = HealthDraftContext.fact(kind: .vaccine, recordID: nil, items: [item],
                                              visitID: nil, manualDose: nil)
        let otherForm = HealthDraftContext.visit(recordID: nil, rescheduling: false, items: [item])
        let memory = HealthStore(inMemory: true)
        memory.bind(babyID: baby, scope: "local")
        await memory.waitForLoad()
        let empty = try await memory.readEditorDraft(HealthFactDraftSnapshot.self, context: context,
                                                     babyID: baby, epoch: memory.epoch)
        XCTAssertNil(empty)
        let editID = UUID()
        XCTAssertEqual(
            HealthDraftContext.fact(
                kind: .vaccine,
                recordID: editID,
                items: [item],
                visitID: UUID(),
                manualDose: nil
            ),
            HealthDraftContext.fact(kind: .exam, recordID: editID, items: [], visitID: nil, manualDose: nil)
        )
        XCTAssertEqual(
            HealthDraftContext.visit(recordID: editID, rescheduling: false, items: [item]),
            HealthDraftContext.visit(recordID: editID, rescheduling: false, items: [])
        )
        XCTAssertNotEqual(
            HealthDraftContext.visit(recordID: editID, rescheduling: false, items: []),
            HealthDraftContext.visit(recordID: editID, rescheduling: true, items: [])
        )
        let dose = HealthVaccineDose(direction: .acwy, productID: "product", schemeID: "manual",
                                     ordinal: 1, rulesVersion: 1)
        XCTAssertNotEqual(
            HealthDraftContext.fact(kind: .vaccine, recordID: nil, items: [], visitID: nil, manualDose: dose),
            HealthDraftContext.fact(kind: .vaccine, recordID: nil, items: [], visitID: nil, manualDose: nil)
        )
        XCTAssertNotEqual(context, HealthDraftContext.fact(kind: .vaccine, recordID: nil, items: [item],
                                                           visitID: UUID(), manualDose: nil))
        let day = CivilDay(date: Date(), timeZone: .current)
        let visitDraft = HealthPastVisitDraft(id: UUID(), title: "Визит", day: day, facility: nil,
                                              doctor: "Врач", titleIsAutomatic: true)
        let fact = HealthFact(title: "Прививка", kind: .vaccine, day: day, items: [item],
                              visitID: visitDraft.id, doctor: "Врач", note: "Заметка", lot: "123")
        let snapshot = HealthFactDraftSnapshot(
            recordRevision: nil, creationID: UUID(), fact: fact, pastVisit: visitDraft,
            titleIsAutomatic: false, dateIsManual: true, facilityIsManual: false,
            doctorIsManual: true, followsPlanInfections: false
        )
        let first = HealthStore(testing: false, directory: directory)
        first.bind(babyID: baby, scope: "account:first")
        await first.waitForLoad()
        let firstEpoch = first.epoch
        let write = try XCTUnwrap(first.queueEditorDraft(
            snapshot,
            context: context,
            creationID: snapshot.creationID,
            babyID: baby,
            epoch: firstEpoch
        ))
        await write.value
        XCTAssertTrue(first.records.isEmpty)
        let reopened = HealthStore(testing: false, directory: directory)
        reopened.bind(babyID: baby, scope: "account:first")
        await reopened.waitForLoad()
        let epoch = reopened.epoch
        let resumed = try await reopened.readEditorDraft(HealthFactDraftSnapshot.self, context: context,
                                                         babyID: baby, epoch: epoch)
        let unrelated = try await reopened.readEditorDraft(HealthFactDraftSnapshot.self, context: otherForm,
                                                           babyID: baby, epoch: epoch)
        XCTAssertTrue(reopened.records.isEmpty)
        let recovered = try XCTUnwrap(resumed)
        XCTAssertEqual(recovered, snapshot)
        let recoveredVisit = try XCTUnwrap(recovered.pastVisit)
        // Stable UUID protects the create/checkpoint cleanup window even if the draft file survives.
        let visit = HealthFactEditor.draftVisitRecord(for: recoveredVisit, fact: recovered.fact, babyID: baby)
        let created = HealthRecord(id: recovered.creationID, babyID: baby, body: .fact(recovered.fact))
        await assertError(.conflict) {
            try await reopened.commit(creating: [visit, created], updating: [], epoch: epoch, validating: { false })
        }
        XCTAssertTrue(reopened.records.isEmpty)
        try await reopened.commit(creating: [visit, created], updating: [], epoch: epoch)
        await assertError(.conflict) {
            try await reopened.commit(creating: [visit, created], updating: [], epoch: epoch)
        }
        let partial = HealthRecord(babyID: baby, body: .visit(MedicalVisit(title: "Другая", start: .now)))
        await assertError(.conflict) {
            try await reopened.commit(creating: [partial, created], updating: [], epoch: epoch)
        }
        XCTAssertEqual(Set(reopened.records.map(\.id)), [visitDraft.id, snapshot.creationID])
        XCTAssertNil(unrelated)
        await assertError(.contextChanged) {
            _ = try await reopened.readEditorDraft(HealthFactDraftSnapshot.self, context: context,
                                                   babyID: UUID(), epoch: epoch)
        }

        reopened.bind(babyID: baby, scope: "account:second")
        await reopened.waitForLoad()
        let anotherAccount = try await reopened.readEditorDraft(
            HealthFactDraftSnapshot.self, context: context, babyID: baby, epoch: reopened.epoch
        )
        XCTAssertNil(anotherAccount)
        XCTAssertNil(reopened.queueEditorDraft("Не сохранять", context: context, creationID: snapshot.creationID,
                                               babyID: baby, epoch: epoch))

        reopened.bind(babyID: baby, scope: "account:first")
        await reopened.waitForLoad()
        try await reopened.removeEditorDraft(context: context, babyID: baby, epoch: reopened.epoch)
        let discarded = try await reopened.readEditorDraft(
            HealthFactDraftSnapshot.self, context: context, babyID: baby, epoch: reopened.epoch
        )
        XCTAssertNil(discarded)

        let savedAgain = try XCTUnwrap(reopened.queueEditorDraft(
            "Перед удалением", context: context, creationID: snapshot.creationID, babyID: baby, epoch: reopened.epoch
        ))
        await savedAgain.value
        await assertError(.damagedRecords) {
            _ = try await reopened.readEditorDraft(
                HealthFactDraftSnapshot.self, context: context, babyID: baby, epoch: reopened.epoch
            )
        }
        let lateWrite = try XCTUnwrap(reopened.queueEditorDraft(
            "В очереди перед удалением", context: context, creationID: snapshot.creationID,
            babyID: baby, epoch: reopened.epoch
        ))
        _ = try await reopened.purge([baby], scopes: ["account:first"])
        await lateWrite.value
        reopened.bind(babyID: baby, scope: "account:first")
        await reopened.waitForLoad()
        let afterPurge = try await reopened.readEditorDraft(
            String.self, context: context, babyID: baby, epoch: reopened.epoch
        )
        XCTAssertNil(afterPurge)

        try await closeStores([reopened, first, memory], directory: directory)
    }

    // HE-DRAFT: an inaccessible draft root must not let purge delete the Health rows.
    func testDraftIOFailureDoesNotPurgeHealth() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory.appendingPathComponent("HealthDrafts")) }
        let diary = UUID()
        let context = HealthDraftContext.visit(recordID: nil, rescheduling: false, items: [])
        let store = HealthStore(directory: directory)
        store.bind(babyID: diary, scope: "account:first")
        await store.waitForLoad()
        let calendar = HealthRecord(babyID: diary, body: .calendar("RU"))
        try await store.create([calendar], epoch: store.epoch)
        let write = try XCTUnwrap(store.queueEditorDraft("draft", context: context, creationID: diary,
                                                         babyID: diary, epoch: store.epoch))
        await write.value
        let root = directory.appendingPathComponent("HealthDrafts")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        let draftFile = try XCTUnwrap(files.allObjects.compactMap { $0 as? URL }.first { $0.pathExtension == "json" })
        try Data("damaged".utf8).write(to: draftFile)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -15 * 24 * 60 * 60)], ofItemAtPath: draftFile.path
        )
        let reopened = HealthStore(directory: directory)
        reopened.bind(babyID: diary, scope: "account:first")
        await reopened.waitForLoad()
        await assertError(.damagedRecords) {
            _ = try await reopened.readEditorDraft(String.self, context: context, babyID: diary, epoch: reopened.epoch)
        }
        let repaired = try XCTUnwrap(store.queueEditorDraft("draft", context: context, creationID: diary,
                                                            babyID: diary, epoch: store.epoch))
        await repaired.value
        let backup = directory.appendingPathComponent("HealthDrafts-held")
        try FileManager.default.moveItem(at: root, to: backup)
        XCTAssertTrue(FileManager.default.createFile(atPath: root.path, contents: Data()))
        await assertError(.unavailable) {
            _ = try await store.readEditorDraft(String.self, context: context, babyID: diary, epoch: store.epoch)
        }
        await assertError(.unavailable) {
            try await store.removeEditorDraft(context: context, babyID: diary, epoch: store.epoch)
        }
        do {
            _ = try await store.purge([diary], scopes: ["account:first"])
            XCTFail("Expected draft purge to report an inaccessible directory")
        } catch {}
        try FileManager.default.removeItem(at: root)
        try FileManager.default.moveItem(at: backup, to: root)
        store.bind(babyID: diary, scope: "account:first")
        await store.waitForLoad()
        XCTAssertEqual(store.records.map(\.id), [calendar.id])
        let removed = try await store.purge([diary], scopes: ["account:first"])
        XCTAssertEqual(removed[diary], [calendar.id])
        try await closeStores([reopened, store], directory: directory)
    }

    // HE-OV-S: a course is an ordinary record for the sync machinery — the pending
    // journal, checkpoint base and applied state all include it, stored in SQLite.
    func testOptionalCourseUsesOrdinarySyncBookkeeping() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let babyID = UUID()
        let access = HealthAccess(babyID: babyID, scope: "local")
        let storage = HealthStorage(inMemory: false, testing: false, directory: directory)
        let plan = HealthRecord(babyID: babyID, body: .plan(HealthPlanItem(title: "План", kind: .exam)))
        let course = HealthVaccinationCourse(direction: .acwy, enabled: true)
        let record = HealthRecord(babyID: babyID, body: .vaccinationCourse(course))
        let local = try await storage.write(.commit(creating: [plan, record], updating: []), access: access)
        let before = try await storage.syncState(channel: "fixture", access: access)
        XCTAssertEqual(HealthSyncMerge.ordered(before.local), HealthSyncMerge.ordered(local))
        try await storage.markSyncPending(
            channel: "fixture", access: access, expected: before.local, records: before.local,
            version: before.version + 1
        )
        let journaled = try await storage.syncState(channel: "fixture", access: access)
        XCTAssertEqual(journaled.pending?.version, before.version + 1)
        XCTAssertEqual(HealthSyncMerge.ordered(journaled.pending?.records ?? []), HealthSyncMerge.ordered(before.local))

        let merged = local.map { item -> HealthRecord in
            guard case var .vaccinationCourse(stored) = item.body else { return item }
            stored.enabled = false
            var updated = item
            updated.body = .vaccinationCourse(stored)
            return updated
        }
        try await storage.applySync(
            channel: "fixture", access: access, expected: before.local, records: HealthSyncMerge.ordered(merged),
            version: before.version + 1
        )
        let after = try await storage.syncState(channel: "fixture", access: access)
        XCTAssertNil(after.pending)
        XCTAssertEqual(after.version, before.version + 1)
        XCTAssertEqual(HealthSyncMerge.ordered(after.base), HealthSyncMerge.ordered(merged))
        XCTAssertEqual(HealthSyncMerge.ordered(after.local), HealthSyncMerge.ordered(merged))
    }

    // HE-S: direction is a per-diary singleton even with stale or parallel editors.
    func testOptionalCourseSingletonIsScopedAndUsesCAS() async throws {
        let store = HealthStore(inMemory: true)
        let first = UUID()
        let second = UUID()
        store.bind(babyID: first, scope: "local")
        await store.waitForLoad()
        let course = HealthVaccinationCourse(direction: .acwy, enabled: true)
        let record = HealthRecord(babyID: first, body: .vaccinationCourse(course))
        try await store.create([record], epoch: store.epoch)
        let stored = try XCTUnwrap(store.records.first)
        let duplicate = HealthRecord(babyID: first, body: record.body)
        await assertError(.conflict) {
            try await store.create([duplicate], epoch: store.epoch)
        }

        var disabledCourse = course
        disabledCourse.enabled = false
        var disabled = stored
        disabled.body = .vaccinationCourse(disabledCourse)
        try await store.save([disabled], epoch: store.epoch)
        await assertError(.conflict) {
            try await store.save([stored], epoch: store.epoch)
        }
        store.bind(babyID: second, scope: "local")
        await store.waitForLoad()
        XCTAssertTrue(store.records.isEmpty)
        try await store.create([HealthRecord(babyID: second, body: record.body)], epoch: store.epoch)
        XCTAssertEqual(store.records.count, 1)
    }

    // HE-S: a stale visit change or sync snapshot must not overwrite the
    // winner, leave orphan facts, or advance the sync base.
    func testVisitOutcomeCommitRollsBackOnStaleRevision() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory.appendingPathComponent("HealthDrafts")) }
        let babyID = UUID()
        let access = HealthAccess(babyID: babyID, scope: "local")
        let store = HealthStore(directory: directory)
        store.bind(babyID: babyID, scope: access.scope)
        await store.waitForLoad()
        XCTAssertTrue(store.isReady)

        var syncRequests = 0
        var writes = 0
        store.syncNow = { syncRequests += 1 }
        store.didWrite = { writes += 1 }
        let date = Date()
        let visit = HealthRecord(babyID: babyID, body: .visit(MedicalVisit(title: "Visit", start: date)))
        try await store.applySync(channel: "channel", epoch: store.epoch, expected: [], records: [visit], version: 1)
        XCTAssertEqual(store.records, [visit])
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(syncRequests, 0)
        var completed = try XCTUnwrap(store.records.first)
        let stale = completed
        completed.body = .visit(MedicalVisit(title: "Visit", start: date, status: .partial))
        let fact = HealthRecord(babyID: babyID, body: .fact(HealthFact(
            title: "Completed item", kind: .vaccine, day: CivilDay(date: date), visitID: visit.id
        )))
        try await store.commit(creating: [fact], updating: [completed], epoch: store.epoch)
        let saved = try XCTUnwrap(store.records.first { $0.id == visit.id })
        XCTAssertNotEqual(saved.revision, stale.revision)
        XCTAssertEqual(saved.body, completed.body)
        XCTAssertEqual(syncRequests, 1)

        let orphan = HealthRecord(babyID: babyID, body: fact.body)
        await assertError(.conflict) {
            try await store.commit(creating: [orphan], updating: [stale], epoch: store.epoch)
        }
        await assertError(.conflict) {
            try await store.applySync(channel: "channel", epoch: store.epoch,
                                      expected: [stale], records: [orphan], version: 2)
        }
        let currentSync = try await store.syncState(channel: "channel", epoch: store.epoch)
        XCTAssertEqual(currentSync.version, 1)
        XCTAssertEqual(currentSync.base, [visit])
        try await store.applySync(channel: "channel", epoch: store.epoch, expected: currentSync.local,
                                  records: Array(currentSync.local.reversed()), version: 2)
        XCTAssertEqual(writes, 2)
        XCTAssertEqual(syncRequests, 1)
        let reopened = HealthStorage(inMemory: false, testing: false, directory: directory)
        let persisted = try await reopened.read(access)
        XCTAssertEqual(Set(persisted.records.map(\.id)), [visit.id, fact.id])
        XCTAssertEqual(persisted.records.first { $0.id == visit.id }, saved)

        try await store.delete(saved, epoch: store.epoch)
        await assertError(.conflict) {
            try await store.save([saved], epoch: store.epoch)
        }
        try await reopened.closeForTesting()
        try await store.closeForTesting()
        try FileManager.default.removeItem(at: directory)
    }

    // HE-S: reselecting the same diary does not reactivate an old editor;
    // losing access purges that diary without touching others, reset purges all.
    func testSelectionRevocationAndResetRemainIsolatedOnDisk() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory.appendingPathComponent("HealthDrafts")) }
        let storage = HealthStorage(inMemory: false, testing: false, directory: directory)
        let first = HealthAccess(babyID: UUID(), scope: "account:first")
        let second = HealthAccess(babyID: UUID(), scope: first.scope)
        let other = HealthAccess(babyID: first.babyID, scope: "account:other")
        let record = HealthRecord(babyID: first.babyID, body: .calendar("RU"))
        let otherDiaryRecord = HealthRecord(babyID: second.babyID, body: .calendar("RU"))
        _ = try await storage.write(.restore([record]), access: first)
        let repeated = try await storage.write(.restore([record]), access: first)
        XCTAssertTrue(repeated.isEmpty)
        _ = try await storage.write(.restore([otherDiaryRecord]), access: second)
        let otherScope = try await storage.read(other)
        XCTAssertTrue(otherScope.records.isEmpty)
        await assertError(.conflict) {
            _ = try await storage.write(.restore([record]), access: second)
        }

        let store = HealthStore(directory: directory)
        store.bind(babyID: first.babyID, scope: first.scope)
        await store.waitForLoad()
        let epoch = store.epoch
        let old = try XCTUnwrap(store.records.first)
        store.bind(babyID: second.babyID, scope: second.scope)
        XCTAssertTrue(store.records.isEmpty)
        await store.waitForLoad()
        XCTAssertEqual(store.records.map(\.id), [otherDiaryRecord.id])
        store.bind(babyID: first.babyID, scope: first.scope)
        await store.waitForLoad()
        await assertError(.contextChanged) {
            try await store.save([old], epoch: epoch)
        }
        await assertError(.contextChanged) {
            try await store.applySync(channel: "channel", epoch: epoch, expected: [old], records: [], version: 1)
        }

        let revokedEpoch = store.epoch
        try await store.purge([first.babyID], scopes: [first.scope])
        XCTAssertNil(store.babyID)
        XCTAssertTrue(store.records.isEmpty)
        first.invalidate()
        await assertError(.contextChanged) {
            _ = try await storage.read(first)
        }
        await assertError(.contextChanged) {
            try await store.create([record], epoch: revokedEpoch)
        }
        let reopened = HealthStorage(inMemory: false, testing: false, directory: directory)
        let occupiedAfterRevoke = try await reopened.occupiedDiaries([first.babyID, second.babyID])
        XCTAssertEqual(occupiedAfterRevoke, [second.babyID])
        try await store.purge(scopes: [first.scope])
        let occupiedAfterReset = try await reopened.occupiedDiaries([first.babyID, second.babyID])
        XCTAssertTrue(occupiedAfterReset.isEmpty)
        try await closeStores([store], storage: [reopened, storage], directory: directory)
    }

    // HE-S: damaged rows are isolated in protected SQLite; malformed rows cannot
    // be exported through sync or silently replaced by restore.
    func testDamagedPayloadIsIsolatedInProtectedSQLite() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let access = HealthAccess(babyID: UUID(), scope: "local")
        let good = HealthRecord(babyID: access.babyID, body: .calendar("RU"))
        let bad = HealthRecord(babyID: access.babyID, body: .calendar("RU"))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("Health.sqlite")
        try insertRows([(good, JSONEncoder().encode(good)), (bad, Data([0xFF]))], scope: access.scope, at: url)
        let reopened = HealthStorage(inMemory: false, testing: false, directory: directory)
        let snapshot = try await reopened.read(access)
        XCTAssertTrue(snapshot.hasDamage)
        XCTAssertEqual(snapshot.records, [good])
        let values = try directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
        // Check the option passed to Core Data, not whether the simulator
        // preserves it on the opened store.
        XCTAssertEqual(HealthStorage.sqliteOptions[NSPersistentStoreFileProtectionKey] as? String,
                       FileProtectionType.completeUntilFirstUserAuthentication.rawValue)
        #if !targetEnvironment(simulator)
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            XCTAssertEqual(attributes[.protectionKey] as? String,
                           FileProtectionType.completeUntilFirstUserAuthentication.rawValue)
        #endif

        await assertError(.damagedRecords) {
            _ = try await reopened.syncState(channel: "channel", access: access)
        }
        await assertError(.conflict) {
            _ = try await reopened.write(.restore([bad]), access: access)
        }
    }

    // HE-S: an unreadable, incompatible store must not be destroyed on open.
    func testIncompatibleHealthStoreIsNotDestroyedOnOpen() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("Health.sqlite")
        let legacy = NSManagedObjectModel()
        let entity = NSEntityDescription()
        entity.name = "UnrecognizedHealthData"
        entity.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
        let value = NSAttributeDescription()
        value.name = "value"
        value.attributeType = .stringAttributeType
        entity.properties = [value]
        legacy.entities = [entity]
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: legacy)
        let persistentStore = try coordinator.addPersistentStore(
            ofType: NSSQLiteStoreType, configurationName: nil, at: url, options: nil
        )
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        try context.performAndWait {
            let row = NSEntityDescription.insertNewObject(forEntityName: "UnrecognizedHealthData", into: context)
            row.setValue("keep", forKey: "value")
            try context.save()
        }
        try coordinator.remove(persistentStore)
        let metadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(
            ofType: NSSQLiteStoreType, at: url, options: nil
        )
        let storage = HealthStorage(inMemory: false, testing: false, directory: directory)
        do {
            _ = try await storage.read(HealthAccess(babyID: UUID(), scope: "local"))
            XCTFail("An incompatible Health store must not be silently replaced")
        } catch {}
        let after = try NSPersistentStoreCoordinator.metadataForPersistentStore(
            ofType: NSSQLiteStoreType, at: url, options: nil
        )
        XCTAssertEqual(metadata[NSStoreUUIDKey] as? String, after[NSStoreUUIDKey] as? String)
        try await storage.closeForTesting()
        let reopened = try coordinator.addPersistentStore(
            ofType: NSSQLiteStoreType, configurationName: nil, at: url, options: nil
        )
        try context.performAndWait {
            let rows = try context.fetch(NSFetchRequest<NSManagedObject>(entityName: "UnrecognizedHealthData"))
            XCTAssertEqual(rows.count, 1)
            XCTAssertEqual(rows.first?.value(forKey: "value") as? String, "keep")
            context.reset()
        }
        try coordinator.remove(reopened)
    }

    /// DP / HE-S: the receipt and batch are one transaction, survive reopening
    /// and later edits/deletions, and cannot authorize a different scope or owner.
    func testPairedRecoveryReceiptIsAtomicScopedAndBounded() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let baby = UUID()
        let owner = Data("owner-A".utf8)
        let access = HealthAccess(babyID: baby, scope: "account:A")
        let otherScope = HealthAccess(babyID: baby, scope: "account:B")
        let receipt = HealthRecoveryReceipt(operationID: UUID(), babyID: baby, ownership: owner)
        let storage = HealthStorage(inMemory: false, testing: false, directory: directory)
        let calendar = HealthRecord(babyID: baby, body: .calendar("RU"))
        _ = try await storage.write(.restore([calendar]), access: access)
        let initial = try await storage.read(access)
        let savedCalendar = try XCTUnwrap(initial.records.first)
        let conflicting = HealthRecord(babyID: baby, body: .calendar("US"))
        let visit = HealthRecord(babyID: baby, body: .visit(MedicalVisit(title: "Visit", start: .now)))
        await assertError(.conflict) {
            _ = try await storage.write(.pairedRestore([visit, conflicting], receipt), access: access)
        }
        let rolledBack = try await storage.read(access)
        XCTAssertEqual(rolledBack.records, [savedCalendar])
        _ = try await storage.write(.delete(savedCalendar), access: access)
        let imported = try await storage.write(.pairedRestore([visit], receipt), access: access)
        var edited = try XCTUnwrap(imported.first)
        if case var .visit(value) = edited.body {
            value.title = "Edited"
            edited.body = .visit(value)
        }
        let changed = try await storage.write(.commit(creating: [], updating: [edited]), access: access)
        _ = try await storage.write(.pairedRestore([visit], receipt), access: access)
        let afterEdit = try await storage.read(access)
        XCTAssertEqual(afterEdit.records, changed)
        let editedVisit = try XCTUnwrap(changed.first)
        _ = try await storage.write(.delete(editedVisit), access: access)
        try await storage.closeForTesting()

        let reopened = HealthStorage(inMemory: false, testing: false, directory: directory)
        _ = try await reopened.write(.pairedRestore([visit], receipt), access: access)
        let afterDelete = try await reopened.read(access)
        XCTAssertTrue(afterDelete.records.isEmpty)
        await assertError(.conflict) {
            _ = try await reopened.write(.pairedRestore([visit], receipt), access: otherScope)
        }
        let differentOwner = HealthRecoveryReceipt(operationID: receipt.operationID, babyID: baby,
                                                   ownership: Data("owner-B".utf8))
        await assertError(.conflict) {
            _ = try await reopened.write(.pairedRestore([visit], differentOwner), access: access)
        }
        let otherBaby = UUID()
        let differentBaby = HealthRecoveryReceipt(operationID: receipt.operationID, babyID: otherBaby, ownership: owner)
        await assertError(.conflict) {
            _ = try await reopened.write(
                .pairedRestore([], differentBaby), access: HealthAccess(babyID: otherBaby, scope: access.scope)
            )
        }
        let next = HealthRecoveryReceipt(operationID: UUID(), babyID: baby, ownership: owner)
        _ = try await reopened.write(.pairedRestore([], next), access: access)
        try await reopened.clearRecoveryReceipt(receipt)
        try await reopened.closeForTesting()

        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: HealthStorage.model())
        let persistentStore = try coordinator.addPersistentStore(
            ofType: NSSQLiteStoreType, configurationName: nil, at: directory.appendingPathComponent("Health.sqlite"),
            options: [NSReadOnlyPersistentStoreOption: true]
        )
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        try context.performAndWait {
            let rows = try context.fetch(NSFetchRequest<NSManagedObject>(entityName: "HealthRecoveryReceipt"))
            XCTAssertEqual(rows.count, 1)
            XCTAssertEqual(rows.first?.value(forKey: "operationID") as? UUID, next.operationID)
            context.reset()
        }
        try coordinator.remove(persistentStore)
        let final = HealthStorage(inMemory: false, testing: false, directory: directory)
        try await final.clearRecoveryReceipt(next)
        try await final.closeForTesting()
        let emptyStore = try coordinator.addPersistentStore(
            ofType: NSSQLiteStoreType, configurationName: nil, at: directory.appendingPathComponent("Health.sqlite"),
            options: [NSReadOnlyPersistentStoreOption: true]
        )
        try context.performAndWait {
            XCTAssertEqual(
                try context.count(for: NSFetchRequest<NSFetchRequestResult>(entityName: "HealthRecoveryReceipt")),
                0
            )
            context.reset()
        }
        try coordinator.remove(emptyStore)
    }

    /// DP / HE-S: the same confirmed owner may reopen a local fallback in the
    /// account scope. The receipt follows even if the last visit was deleted.
    func testPairedRecoveryReceiptFollowsConfirmedScopeTransfer() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let baby = UUID()
        let receipt = HealthRecoveryReceipt(operationID: UUID(), babyID: baby, ownership: Data("owner".utf8))
        let visit = HealthRecord(babyID: baby, body: .visit(MedicalVisit(title: "Visit", start: .now)))
        let local = HealthAccess(babyID: baby, scope: "local", localMode: true)
        let storage = HealthStorage(inMemory: false, testing: false, directory: directory)
        let created = try await storage.write(.pairedRestore([visit], receipt), access: local)
        let saved = try XCTUnwrap(created.first)
        _ = try await storage.write(.delete(saved), access: local)
        try await storage.closeForTesting()

        let reopened = HealthStorage(inMemory: false, testing: false, directory: directory)
        let account = HealthAccess(babyID: baby, scope: "account:A", promoteLocal: true)
        _ = try await reopened.write(.pairedRestore([visit], receipt), access: account)
        await assertError(.conflict) {
            _ = try await reopened.write(
                .pairedRestore([visit], receipt), access: HealthAccess(babyID: baby, scope: "local")
            )
        }
        let afterAccount = try await reopened.read(account)
        XCTAssertTrue(afterAccount.records.isEmpty)
        let offline = HealthAccess(babyID: baby, scope: "account:A", localMode: true)
        _ = try await reopened.write(.pairedRestore([visit], receipt), access: offline)
        await assertError(.conflict) {
            _ = try await reopened.write(
                .pairedRestore([visit], receipt), access: HealthAccess(babyID: baby, scope: "account:A")
            )
        }
        let afterOffline = try await reopened.read(offline)
        XCTAssertTrue(afterOffline.records.isEmpty)
        try await reopened.closeForTesting()
    }

    // HE-S: previously shipped schemas and the pre-receipt model migrate
    // without dropping rows, bindings or the Health Sync checkpoint.
    func testLegacyHealthStoresMigrateWithoutLosingRecords() async throws {
        for kind in 0 ... 3 {
            let hasSync = kind != 0
            let directory = temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: directory) }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent("Health.sqlite")
            let access = HealthAccess(babyID: UUID(), scope: "account:owner")
            let record = HealthRecord(babyID: access.babyID, body: .calendar("RU"))
            let sourceModel = if kind == 3 {
                HealthStorage.model(includeRecoveryReceipt: false)
            } else if kind == 2 {
                HealthStorage.model(includeCalendarIncarnation: false, includeRecoveryReceipt: false)
            } else {
                HealthStorage.legacyModel(hasSync: hasSync)
            }
            try insertRows(
                [(record, JSONEncoder().encode(record))], scope: access.scope, at: url,
                model: sourceModel,
                syncBase: hasSync
            )
            let storage = HealthStorage(inMemory: false, testing: false, directory: directory)
            let snapshot = try await storage.read(access)
            XCTAssertEqual(snapshot.records, [record])
            if hasSync {
                XCTAssertTrue(snapshot.isBound)
                let sync = try await storage.syncState(channel: "family", access: access)
                XCTAssertEqual(sync.version, 2)
                XCTAssertEqual(sync.base, [record])
                XCTAssertEqual(sync.pending?.version, 3)
                XCTAssertEqual(sync.pending?.records, [record])
            }
            try await storage.closeForTesting()
        }
    }

    /// HE-I / HE-S: the same domain UUID can be reimported or exist in another
    /// Health scope without inheriting an earlier local calendar identity.
    func testCalendarVisitIdentitySurvivesEditsButNotDeletionOrScopeChange() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let babyID = UUID()
        let first = HealthAccess(babyID: babyID, scope: "account:first")
        let second = HealthAccess(babyID: babyID, scope: "account:second")
        let storage = HealthStorage(inMemory: false, testing: false, directory: directory)
        let original = HealthRecord(babyID: babyID, body: .visit(MedicalVisit(title: "Visit", start: .now)))
        let firstRecords = try await storage.write(.restore([original]), access: first)
        let firstRecord = try XCTUnwrap(firstRecords.first)
        let secondRecords = try await storage.write(.restore([original]), access: second)
        let secondRecord = try XCTUnwrap(secondRecords.first)
        let firstIdentity = try await storage.calendarVisitIdentity(firstRecord, access: first)
        let secondIdentity = try await storage.calendarVisitIdentity(secondRecord, access: second)
        XCTAssertNotEqual(firstIdentity.incarnation, secondIdentity.incarnation)
        let sameIdentity = try await storage.calendarVisitIdentity(firstRecord, access: first)
        XCTAssertEqual(firstIdentity.incarnation, sameIdentity.incarnation)
        _ = try await storage.write(.delete(firstRecord), access: first)
        let replacements = try await storage.write(.restore([original]), access: first)
        let replacementRecord = try XCTUnwrap(replacements.first)
        let replacement = try await storage.calendarVisitIdentity(replacementRecord, access: first)
        XCTAssertNotEqual(firstIdentity.incarnation, replacement.incarnation)
        let unchanged = try await storage.calendarVisitIdentity(secondRecord, access: second)
        XCTAssertEqual(secondIdentity.incarnation, unchanged.incarnation)
        try await storage.closeForTesting()
        let reopened = HealthStorage(inMemory: false, testing: false, directory: directory)
        let reopenedIdentity = try await reopened.calendarVisitIdentity(replacementRecord, access: first)
        XCTAssertEqual(replacement.incarnation, reopenedIdentity.incarnation)
        try await reopened.closeForTesting()
    }

    /// HE-I / HE-SYNC: a normal remote edit retains the link, while a visit
    /// recreated with the same UUID or changed by a legacy client cannot.
    func testCalendarVisitIdentityAcrossSyncAndRepeatedRestore() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let babyID = UUID()
        let owner = HealthAccess(babyID: babyID, scope: "account:owner")
        let guest = HealthAccess(babyID: babyID, scope: "account:guest")
        let storage = HealthStorage(inMemory: false, testing: false, directory: directory)
        let original = HealthRecord(babyID: babyID, body: .visit(MedicalVisit(title: "Visit", start: .now)))
        let initial = try await storage.write(.restore([original]), access: owner)
        let first = try XCTUnwrap(initial.first)
        XCTAssertNotNil(first.visitInstanceID)
        let repeated = try await storage.write(.restore([original]), access: owner)
        XCTAssertTrue(repeated.isEmpty)
        _ = try await storage.applySync(channel: "family", access: guest, expected: [], records: initial, version: 1)
        let guestIdentity = try await storage.calendarVisitIdentity(first, access: guest)

        var edited = first
        if case var .visit(visit) = edited.body {
            visit.title = "Edited"
            edited.body = .visit(visit)
        }
        let editedRecords = try await storage.write(.commit(creating: [], updating: [edited]), access: owner)
        let changed = try XCTUnwrap(editedRecords.first)
        XCTAssertEqual(changed.visitInstanceID, first.visitInstanceID)
        _ = try await storage.applySync(channel: "family", access: guest, expected: initial,
                                        records: editedRecords, version: 2)
        let afterEdit = try await storage.calendarVisitIdentity(changed, access: guest)
        XCTAssertEqual(afterEdit.incarnation, guestIdentity.incarnation)
        // HE-I: a calendar editor opened before this ordinary remote edit
        // still marks the same visit instance, not its obsolete snapshot.
        try await storage.writeCalendar(.copied, identity: guestIdentity, expectedRevision: nil)
        let retained = try await storage.calendarRecord(afterEdit)
        XCTAssertTrue(retained.copied)

        _ = try await storage.write(.delete(changed), access: owner)
        let recreated = try await storage.write(.restore([original]), access: owner)
        let recreatedRecord = try XCTUnwrap(recreated.first)
        XCTAssertNotEqual(recreatedRecord.visitInstanceID, first.visitInstanceID)
        let repeatedAgain = try await storage.write(.restore([original]), access: owner)
        XCTAssertTrue(repeatedAgain.isEmpty)
        _ = try await storage.applySync(channel: "family", access: guest, expected: editedRecords,
                                        records: recreated, version: 3)
        let afterRestore = try await storage.calendarVisitIdentity(recreatedRecord, access: guest)
        XCTAssertNotEqual(afterRestore.incarnation, guestIdentity.incarnation)
        let cleared = try await storage.calendarRecord(afterRestore)
        XCTAssertFalse(cleared.copied)

        var legacy = recreatedRecord
        legacy.visitInstanceID = nil
        legacy.revision = UUID()
        _ = try await storage.applySync(channel: "family", access: guest, expected: recreated,
                                        records: [legacy], version: 4)
        let afterLegacy = try await storage.calendarVisitIdentity(legacy, access: guest)
        XCTAssertNotEqual(afterLegacy.incarnation, afterRestore.incarnation)

        let legacyBaby = UUID()
        let legacyOwner = HealthAccess(babyID: legacyBaby, scope: "account:owner")
        let legacyGuest = HealthAccess(babyID: legacyBaby, scope: "account:guest")
        let legacyVisit = HealthRecord(babyID: legacyBaby, body: .visit(MedicalVisit(title: "Legacy", start: .now)))
        _ = try await storage.applySync(channel: "legacy", access: legacyOwner, expected: [],
                                        records: [legacyVisit], version: 1)
        _ = try await storage.applySync(channel: "legacy", access: legacyGuest, expected: [],
                                        records: [legacyVisit], version: 1)
        let legacyIdentity = try await storage.calendarVisitIdentity(legacyVisit, access: legacyGuest)
        try await storage.writeCalendar(.copied, identity: legacyIdentity, expectedRevision: nil)
        var legacyEdited = legacyVisit
        if case var .visit(value) = legacyEdited.body {
            value.title = "Edited"
            legacyEdited.body = .visit(value)
        }
        let promoted = try await storage.write(.commit(creating: [], updating: [legacyEdited]), access: legacyOwner)
        let promotedVisit = try XCTUnwrap(promoted.first)
        XCTAssertEqual(promotedVisit.visitInstanceID, legacyVisit.revision)
        _ = try await storage.applySync(channel: "legacy", access: legacyGuest, expected: [legacyVisit],
                                        records: promoted, version: 2)
        let afterPromotion = try await storage.calendarVisitIdentity(promotedVisit, access: legacyGuest)
        XCTAssertEqual(afterPromotion.incarnation, legacyIdentity.incarnation)
        let retainedLegacyLink = try await storage.calendarRecord(afterPromotion)
        XCTAssertTrue(retainedLegacyLink.copied)
        try await storage.closeForTesting()
    }

    // HE-S: rejoining a shared diary under another Apple ID imports the same
    // record UUIDs without colliding with the previous account's isolated rows.
    func testAccountSwitchReimportsSameRecordIdentityWithoutTouchingPreviousAccount() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory.appendingPathComponent("HealthDrafts")) }
        let babyID = UUID()
        let first = HealthAccess(babyID: babyID, scope: "account:first")
        let second = HealthAccess(babyID: babyID, scope: "account:second")
        let storage = HealthStorage(inMemory: false, testing: false, directory: directory)
        let original = HealthRecord(babyID: babyID, body: .calendar("RU"))
        let firstRecords = try await storage.write(.restore([original]), access: first)
        let firstRecord = try XCTUnwrap(firstRecords.first)

        let imported = try await storage.applySync(
            channel: "family", access: second, expected: [], records: firstRecords, version: 1
        )
        XCTAssertTrue(imported)
        let firstAfterImport = try await storage.read(first).records
        XCTAssertEqual(firstAfterImport, [firstRecord])
        let secondRecords = try await storage.read(second).records
        XCTAssertEqual(secondRecords, [firstRecord])

        var edited = try XCTUnwrap(secondRecords.first)
        edited.body = .calendar("KZ")
        let updated = try await storage.write(.commit(creating: [], updating: [edited]), access: second)
        let firstAfterEdit = try await storage.read(first).records
        let secondAfterEdit = try await storage.read(second).records
        XCTAssertEqual(firstAfterEdit, [firstRecord])
        XCTAssertEqual(secondAfterEdit, updated)
        _ = try await storage.write(.delete(XCTUnwrap(updated.first)), access: second)
        let firstAfterDelete = try await storage.read(first).records
        let secondAfterDelete = try await storage.read(second).records
        XCTAssertEqual(firstAfterDelete, [firstRecord])
        XCTAssertTrue(secondAfterDelete.isEmpty)
        try await storage.closeForTesting()
        try FileManager.default.removeItem(at: directory)
    }

    // HE-S: first confirmed owner gets the existing local records, never a
    // second account, even after the first account deletes its last record.
    func testFirstConfirmedOwnerAtomicallyAdoptsLocalRows() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory.appendingPathComponent("HealthDrafts")) }
        let babyID = UUID()
        let local = HealthAccess(babyID: babyID, scope: "local")
        let owner = HealthAccess(babyID: babyID, scope: "account:first", promoteLocal: true)
        let other = HealthAccess(babyID: babyID, scope: "account:other", promoteLocal: true)
        let storage = HealthStorage(inMemory: false, testing: false, directory: directory)
        let record = HealthRecord(babyID: babyID, body: .calendar("RU"))
        let initial = try await storage.write(.restore([record]), access: local)
        let store = HealthStore(testing: false, directory: directory)
        let context = HealthDraftContext.visit(recordID: nil, rescheduling: false, items: [])
        store.bind(babyID: babyID, scope: "local", localMode: true)
        await store.waitForLoad()
        let firstDraft = try XCTUnwrap(store.queueEditorDraft(
            "before verification", context: context, creationID: babyID, babyID: babyID, epoch: store.epoch
        ))
        await firstDraft.value
        store.bind(babyID: babyID, scope: owner.scope, localMode: true)
        await store.waitForLoad()
        let afterVerification = try await store.readEditorDraft(
            String.self, context: context, babyID: babyID, epoch: store.epoch
        )
        XCTAssertEqual(afterVerification, "before verification")
        let secondDraft = try XCTUnwrap(store.queueEditorDraft(
            "after verification", context: context, creationID: babyID, babyID: babyID, epoch: store.epoch
        ))
        await secondDraft.value
        store.bind(babyID: babyID, scope: "local", localMode: true)
        await store.waitForLoad()
        let beforeVerification = try await store.readEditorDraft(
            String.self, context: context, babyID: babyID, epoch: store.epoch
        )
        XCTAssertEqual(beforeVerification, "after verification")
        let draftFiles = try XCTUnwrap(FileManager.default.enumerator(
            at: directory.appendingPathComponent("HealthDrafts"), includingPropertiesForKeys: nil
        ))
        let localFile = try XCTUnwrap(draftFiles.allObjects.compactMap { $0 as? URL }.first {
            $0.pathExtension == "json"
        })
        let intendedOwner = SHA256.hash(data: Data(owner.scope.utf8)).map { String(format: "%02x", $0) }.joined()
        let marker = localFile.deletingLastPathComponent().appendingPathComponent(".first-owner-" + intendedOwner)
        try FileManager.default.createDirectory(at: marker, withIntermediateDirectories: false)
        store.bind(babyID: babyID, scope: owner.scope, promoteLocal: true)
        await store.waitForLoad()
        XCTAssertFalse(store.isReady)
        let failedBindingRows = try await storage.read(local)
        XCTAssertEqual(failedBindingRows.records, initial)
        try FileManager.default.removeItem(at: marker)
        store.retry()
        await store.waitForLoad()
        XCTAssertTrue(store.isReady)
        let adoptedDraft = try await store.readEditorDraft(
            String.self, context: context, babyID: babyID, epoch: store.epoch
        )
        XCTAssertEqual(adoptedDraft, "after verification")
        let migrated = try await storage.read(owner)
        XCTAssertEqual(migrated.records, initial)
        let repeated = try await storage.write(.restore([record]), access: owner)
        XCTAssertTrue(repeated.isEmpty)
        let source = try await storage.read(local)
        XCTAssertTrue(source.records.isEmpty)

        let saved = try XCTUnwrap(migrated.records.first)
        _ = try await storage.write(.delete(saved), access: owner)
        let offline = HealthRecord(babyID: babyID, body: .calendar("RU"))
        _ = try await storage.write(.restore([offline]), access: local)
        let reopened = HealthStorage(inMemory: false, testing: false, directory: directory)
        let foreign = try await reopened.read(other)
        XCTAssertTrue(foreign.records.isEmpty)
        let remaining = try await reopened.read(local)
        XCTAssertEqual(remaining.records.map(\.id), [offline.id])
        store.bind(babyID: babyID, scope: other.scope, promoteLocal: true)
        await store.waitForLoad()
        let foreignDraft = try await store.readEditorDraft(
            String.self, context: context, babyID: babyID, epoch: store.epoch
        )
        XCTAssertNil(foreignDraft)
        try await store.purge([babyID], scopes: [owner.scope, "offline:" + owner.scope])
        store.bind(babyID: babyID, scope: "local")
        await store.waitForLoad()
        let localAfterPurge = try await store.readEditorDraft(
            String.self, context: context, babyID: babyID, epoch: store.epoch
        )
        XCTAssertNil(localAfterPurge)
        try await closeStores([store], storage: [reopened, storage], directory: directory)
    }

    // HE-DRAFT: a destination collision interrupts a draft-only transfer after DB commit.
    func testDraftFirstBindingCollisionRetainsBothUntilRetry() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory.appendingPathComponent("HealthDrafts")) }
        let owner = HealthAccess(babyID: UUID(), scope: "account:first", promoteLocal: true)
        let other = HealthAccess(babyID: owner.babyID, scope: "account:other", promoteLocal: true)
        let context = HealthDraftContext.visit(recordID: nil, rescheduling: false, items: [])
        let store = HealthStore(testing: false, directory: directory)
        let draftOnly = UUID()
        store.bind(babyID: draftOnly, scope: "local", localMode: true)
        await store.waitForLoad()
        let pending = try XCTUnwrap(store.queueEditorDraft(
            "local draft only", context: context, creationID: draftOnly, babyID: draftOnly, epoch: store.epoch
        ))
        await pending.value
        let root = directory.appendingPathComponent("HealthDrafts")
        let localHash = SHA256.hash(data: Data("local".utf8)).map { String(format: "%02x", $0) }.joined()
        let ownerHash = SHA256.hash(data: Data(owner.scope.utf8)).map { String(format: "%02x", $0) }.joined()
        let sourceFolder = root.appendingPathComponent(localHash).appendingPathComponent(draftOnly.uuidString)
        let sourceFile = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: sourceFolder, includingPropertiesForKeys: nil
        ).first { $0.pathExtension == "json" })
        let sourceData = try Data(contentsOf: sourceFile)
        let targetFolder = root.appendingPathComponent(ownerHash).appendingPathComponent(draftOnly.uuidString)
        try FileManager.default.createDirectory(at: targetFolder, withIntermediateDirectories: true)
        let newerID = UUID()
        let newerHash = SHA256.hash(data: Data(newerID.uuidString.utf8)).map { String(format: "%02x", $0) }.joined()
        let targetFile = targetFolder.appendingPathComponent(
            String(sourceFile.lastPathComponent.prefix(65)) + "-" + newerHash + ".json"
        )
        let existingData = Data("existing target".utf8)
        try existingData.write(to: targetFile)
        store.bind(babyID: draftOnly, scope: owner.scope, promoteLocal: true)
        await store.waitForLoad()
        XCTAssertTrue(store.isReady)
        do {
            _ = try await store.readEditorDraft(String.self, context: context, babyID: draftOnly, epoch: store.epoch)
            XCTFail("A pending collision must not expose or overwrite either draft")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: sourceFile), sourceData)
        XCTAssertEqual(try Data(contentsOf: targetFile), existingData)
        let restarted = HealthStore(testing: false, directory: directory)
        restarted.bind(babyID: draftOnly, scope: other.scope, promoteLocal: true)
        await restarted.waitForLoad()
        let notForeign = try await restarted.readEditorDraft(
            String.self, context: context, babyID: draftOnly, epoch: restarted.epoch
        )
        XCTAssertNil(notForeign)
        try await restarted.purge([draftOnly], scopes: [other.scope, "offline:" + other.scope])
        XCTAssertEqual(try Data(contentsOf: sourceFile), sourceData)
        XCTAssertEqual(try Data(contentsOf: targetFile), existingData)
        try FileManager.default.removeItem(at: targetFile)
        restarted.bind(babyID: draftOnly, scope: owner.scope, promoteLocal: true)
        await restarted.waitForLoad()
        let recovered = try await restarted.readEditorDraft(
            String.self, context: context, babyID: draftOnly, epoch: restarted.epoch
        )
        XCTAssertEqual(recovered, "local draft only")
        XCTAssertFalse(FileManager.default.fileExists(atPath: sourceFolder.path))
        let otherContext = HealthDraftContext.fact(
            kind: .vaccine, recordID: nil, items: [], visitID: nil, manualDose: nil
        )
        let trigger = try XCTUnwrap(restarted.queueEditorDraft(
            "keep", context: otherContext, creationID: UUID(), babyID: draftOnly, epoch: restarted.epoch
        ))
        await trigger.value
        let movedFile = targetFolder.appendingPathComponent(sourceFile.lastPathComponent)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -15 * 24 * 60 * 60)], ofItemAtPath: movedFile.path
        )
        try Data().write(to: targetFolder.appendingPathComponent(".first-owner-" + ownerHash))
        let pruning = HealthStore(testing: false, directory: directory)
        pruning.bind(babyID: draftOnly, scope: owner.scope, promoteLocal: true)
        await pruning.waitForLoad()
        let kept = try await pruning.readEditorDraft(
            String.self, context: otherContext, babyID: draftOnly, epoch: pruning.epoch
        )
        XCTAssertEqual(kept, "keep")
        XCTAssertFalse(FileManager.default.fileExists(atPath: movedFile.path))
        try await pruning.closeForTesting()
        try await restarted.purge([draftOnly], scopes: [owner.scope, "offline:" + owner.scope])
        restarted.bind(babyID: draftOnly, scope: "local")
        await restarted.waitForLoad()
        let afterDraftOnlyPurge = try await restarted.readEditorDraft(
            String.self, context: context, babyID: draftOnly, epoch: restarted.epoch
        )
        XCTAssertNil(afterDraftOnlyPurge)
        try await closeStores([restarted, store], directory: directory)
    }

    // HE-DRAFT: pending first-owner transfers preserve addressable discard and scoped purge.
    func testPendingFirstBindingDraftDeletionAndPurge() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory.appendingPathComponent("HealthDrafts")) }
        let owner = HealthAccess(babyID: UUID(), scope: "account:first", promoteLocal: true)
        let context = HealthDraftContext.visit(recordID: nil, rescheduling: false, items: [])
        let root = directory.appendingPathComponent("HealthDrafts")
        let localHash = SHA256.hash(data: Data("local".utf8)).map { String(format: "%02x", $0) }.joined()
        let ownerHash = SHA256.hash(data: Data(owner.scope.utf8)).map { String(format: "%02x", $0) }.joined()
        let restarted = HealthStore(testing: false, directory: directory)
        let cases = [
            (false, false), (false, true), (true, false), (true, true),
            (false, false), (false, false), (false, false),
        ]
        for (index, flags) in cases.enumerated() {
            let action = max(0, index - 3)
            let (reset, foreign) = flags
            let pendingPurge = UUID()
            restarted.bind(babyID: pendingPurge, scope: "local", localMode: true)
            await restarted.waitForLoad()
            let pendingWrite = try XCTUnwrap(restarted.queueEditorDraft(
                "pending purge", context: context, creationID: pendingPurge, babyID: pendingPurge,
                epoch: restarted.epoch
            ))
            await pendingWrite.value
            let pendingSource = root.appendingPathComponent(localHash).appendingPathComponent(pendingPurge.uuidString)
            let pendingFile = try XCTUnwrap(FileManager.default.contentsOfDirectory(
                at: pendingSource, includingPropertiesForKeys: nil
            ).first { $0.pathExtension == "json" })
            let pendingTarget = root.appendingPathComponent(ownerHash).appendingPathComponent(pendingPurge.uuidString)
            try FileManager.default.createDirectory(at: pendingTarget, withIntermediateDirectories: true)
            let targetName: String
            if action == 2 {
                let other = SHA256.hash(data: Data(UUID().uuidString.utf8)).map { String(format: "%02x", $0) }.joined()
                targetName = String(pendingFile.lastPathComponent.prefix(65)) + "-" + other + ".json"
            } else {
                targetName = pendingFile.lastPathComponent
            }
            let pendingTargetFile = pendingTarget.appendingPathComponent(targetName)
            try Data("collision".utf8).write(to: pendingTargetFile)
            restarted.bind(babyID: pendingPurge, scope: owner.scope, promoteLocal: true)
            await restarted.waitForLoad()
            XCTAssertTrue(restarted.isReady)
            if action == 0 {
                if !foreign {
                    try Data().write(to: pendingSource.appendingPathComponent(".first-owner-" + localHash))
                }
                let unbound = UUID()
                let unboundFolder = root.appendingPathComponent(localHash).appendingPathComponent(unbound.uuidString)
                restarted.bind(babyID: unbound, scope: "local", localMode: true)
                await restarted.waitForLoad()
                let unboundWrite = try XCTUnwrap(restarted.queueEditorDraft(
                    "unbound draft", context: context, creationID: unbound, babyID: unbound, epoch: restarted.epoch
                ))
                await unboundWrite.value
                let unboundFile = try XCTUnwrap(FileManager.default.contentsOfDirectory(
                    at: unboundFolder, includingPropertiesForKeys: nil
                ).first { $0.pathExtension == "json" })
                let foreignHash = SHA256.hash(data: Data("account:other".utf8))
                    .map { String(format: "%02x", $0) }.joined()
                let foreignFolder = root.appendingPathComponent(foreignHash)
                    .appendingPathComponent(pendingPurge.uuidString)
                restarted.bind(babyID: pendingPurge, scope: "account:other")
                await restarted.waitForLoad()
                let foreignWrite = try XCTUnwrap(restarted.queueEditorDraft(
                    "foreign draft", context: context, creationID: pendingPurge, babyID: pendingPurge,
                    epoch: restarted.epoch
                ))
                await foreignWrite.value
                let foreignFile = try XCTUnwrap(FileManager.default.contentsOfDirectory(
                    at: foreignFolder, includingPropertiesForKeys: nil
                ).first { $0.pathExtension == "json" })
                let scopes: Set<String> = foreign ? ["local", "account:other", "offline:account:other"] : ["local"]
                try await restarted.purge(reset ? nil : [pendingPurge], scopes: scopes,
                                          unboundLocalDiaries: reset && !foreign ? [] : [unbound])
                XCTAssertTrue(FileManager.default.fileExists(atPath: pendingFile.path))
                XCTAssertTrue(FileManager.default.fileExists(atPath: pendingTargetFile.path))
                XCTAssertEqual(FileManager.default.fileExists(atPath: unboundFile.path), !reset)
                XCTAssertEqual(FileManager.default.fileExists(atPath: foreignFile.path), !foreign)
                try FileManager.default.removeItem(at: pendingTargetFile)
                restarted.bind(babyID: pendingPurge, scope: owner.scope, promoteLocal: true)
                await restarted.waitForLoad()
                let recovered = try await restarted.readEditorDraft(
                    String.self, context: context, babyID: pendingPurge, epoch: restarted.epoch
                )
                XCTAssertEqual(recovered, "pending purge")
            } else if action == 1 {
                try await restarted.removeEditorDraft(context: context, babyID: pendingPurge, epoch: restarted.epoch)
                XCTAssertFalse(FileManager.default.fileExists(atPath: pendingFile.path))
                XCTAssertFalse(FileManager.default.fileExists(atPath: pendingTargetFile.path))
            } else if action == 2 {
                let record = HealthRecord(id: pendingPurge, babyID: pendingPurge,
                                          body: .visit(MedicalVisit(title: "Visit", start: .now)))
                try await restarted.create([record], epoch: restarted.epoch)
                let saved = try XCTUnwrap(restarted.records.first { $0.id == record.id })
                try await restarted.delete(saved, epoch: restarted.epoch)
                XCTAssertFalse(FileManager.default.fileExists(atPath: pendingFile.path))
                XCTAssertEqual(try Data(contentsOf: pendingTargetFile), Data("collision".utf8))
            }
            try await restarted.purge([pendingPurge], scopes: [owner.scope, "offline:" + owner.scope])
            XCTAssertFalse(FileManager.default.fileExists(atPath: pendingFile.path))
            XCTAssertEqual(FileManager.default.fileExists(atPath: pendingSource.path), action == 0 && !foreign)
            restarted.bind(babyID: pendingPurge, scope: "local")
            await restarted.waitForLoad()
            let afterPendingPurge = try await restarted.readEditorDraft(
                String.self, context: context, babyID: pendingPurge, epoch: restarted.epoch
            )
            XCTAssertNil(afterPendingPurge)
        }
        try await closeStores([restarted], directory: directory)
    }

    func testFirstOwnerBindingDoesNotPartiallyMoveConflictingLocalRows() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory.appendingPathComponent("HealthDrafts")) }
        let babyID = UUID()
        let local = HealthAccess(babyID: babyID, scope: "local")
        let account = HealthAccess(babyID: babyID, scope: "account:owner")
        let confirmed = HealthAccess(babyID: babyID, scope: account.scope, promoteLocal: true)
        let storage = HealthStorage(inMemory: false, testing: false, directory: directory)
        let calendar = HealthRecord(babyID: babyID, body: .calendar("RU"))
        let facility = HealthRecord(babyID: babyID, body: .facility(MedicalFacility(name: "Local")))
        let conflict = HealthRecord(babyID: babyID, body: .calendar("RU"))
        let source = try await storage.write(.restore([calendar, facility]), access: local)
        let target = try await storage.write(.restore([conflict]), access: account)
        await assertError(.conflict) {
            _ = try await storage.read(confirmed)
        }
        let unchangedSource = try await storage.read(local)
        let unchangedTarget = try await storage.read(account)
        XCTAssertEqual(Set(unchangedSource.records.map(\.id)), Set(source.map(\.id)))
        XCTAssertEqual(unchangedTarget.records, target)

        let store = HealthStore(testing: false, directory: directory)
        let context = HealthDraftContext.visit(recordID: nil, rescheduling: false, items: [])
        let root = directory.appendingPathComponent("HealthDrafts")
        XCTAssertTrue(FileManager.default.createFile(atPath: root.path, contents: Data()))
        store.bind(babyID: UUID(), scope: "account:empty", promoteLocal: true)
        await store.waitForLoad()
        XCTAssertTrue(store.isReady)
        try FileManager.default.removeItem(at: root)
        let localHash = SHA256.hash(data: Data("local".utf8)).map { String(format: "%02x", $0) }.joined()
        let staleOwner = SHA256.hash(data: Data(account.scope.utf8)).map { String(format: "%02x", $0) }.joined()
        for shouldAdopt in [true, false] {
            let diary = UUID()
            store.bind(babyID: diary, scope: "local", localMode: true)
            await store.waitForLoad()
            let draft = try XCTUnwrap(store.queueEditorDraft(
                "local draft", context: context, creationID: diary, babyID: diary, epoch: store.epoch
            ))
            await draft.value
            let folder = root.appendingPathComponent(localHash).appendingPathComponent(diary.uuidString)
            let marker = folder.appendingPathComponent(".first-owner-" + staleOwner)
            try Data().write(to: marker)
            if shouldAdopt {
                let cancelled = HealthAccess(babyID: diary, scope: account.scope, promoteLocal: true)
                await assertError(.contextChanged) {
                    _ = try await storage.read(cancelled, beforeFirstBinding: { _ in cancelled.invalidate() })
                }
            }
            if !shouldAdopt {
                _ = try await storage.write(
                    .restore([HealthRecord(babyID: diary, body: .calendar("RU"))]),
                    access: HealthAccess(babyID: diary, scope: "account:foreign")
                )
            }
            store.bind(babyID: diary, scope: "account:second", promoteLocal: true)
            await store.waitForLoad()
            XCTAssertTrue(store.isReady)
            let adopted = try await store.readEditorDraft(
                String.self, context: context, babyID: diary, epoch: store.epoch
            )
            XCTAssertEqual(adopted, shouldAdopt ? "local draft" : nil)
            XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
            store.bind(babyID: diary, scope: shouldAdopt ? account.scope : "local")
            await store.waitForLoad()
            let previousOwner = try await store.readEditorDraft(
                String.self, context: context, babyID: diary, epoch: store.epoch
            )
            XCTAssertEqual(previousOwner, shouldAdopt ? nil : "local draft")
        }
        try await store.closeForTesting()
        try await storage.closeForTesting()
        try FileManager.default.removeItem(at: directory)
    }

    // HE-S: losing an upload ACK and reopening after a local deletion
    // preserves the sent snapshot without restoring the deleted record.
    func testPendingSnapshotSurvivesLocalDeletionAndReopen() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory.appendingPathComponent("HealthDrafts")) }
        let babyID = UUID()
        let scope = "account:owner"
        let channel = "channel"
        let store = HealthStore(directory: directory)
        store.bind(babyID: babyID, scope: scope)
        await store.waitForLoad()

        let record = HealthRecord(babyID: babyID, body: .calendar("RU"))
        try await store.create([record], epoch: store.epoch)
        let beforeMark = try await store.syncState(channel: channel, epoch: store.epoch)
        XCTAssertNil(beforeMark.pending)
        let sent = beforeMark.local
        try await store.markSyncPending(channel: channel, epoch: store.epoch, expected: sent, records: sent, version: 1)
        let afterMark = try await store.syncState(channel: channel, epoch: store.epoch)
        XCTAssertEqual(afterMark.pending?.version, 1)
        try await store.delete(XCTUnwrap(sent.first), epoch: store.epoch)
        let afterDelete = try await store.syncState(channel: channel, epoch: store.epoch)
        XCTAssertTrue(afterDelete.local.isEmpty)
        await assertError(.conflict) {
            try await store.markSyncPending(channel: channel, epoch: store.epoch,
                                            expected: sent, records: sent, version: 2)
        }
        await assertError(.conflict) {
            try await store.applySync(channel: channel, epoch: store.epoch, expected: sent, records: sent, version: 1)
        }

        let reopened = HealthStore(directory: directory)
        reopened.bind(babyID: babyID, scope: scope)
        await reopened.waitForLoad()
        let recovered = try await reopened.syncState(channel: channel, epoch: reopened.epoch)
        XCTAssertEqual(recovered.version, 0)
        XCTAssertTrue(recovered.base.isEmpty)
        XCTAssertTrue(recovered.local.isEmpty)
        let pending = try XCTUnwrap(recovered.pending)
        XCTAssertEqual(pending.version, 1)
        XCTAssertEqual(pending.expected, sent)
        XCTAssertEqual(pending.records, sent)

        try await reopened.applySync(channel: channel, epoch: reopened.epoch, expected: [], records: [], version: 2)
        let synced = try await reopened.syncState(channel: channel, epoch: reopened.epoch)
        XCTAssertEqual(synced.version, 2)
        XCTAssertTrue(synced.local.isEmpty)
        XCTAssertNil(synced.pending)

        let visit = MedicalVisit(title: "Запланированный визит", start: .now, note: "Заполнено")
        let newVisit = HealthRecord(babyID: babyID, body: .visit(visit))
        let context = HealthDraftContext.visit(recordID: nil, rescheduling: false, items: [])
        let snapshot = HealthVisitEditor.DraftSnapshot(recordRevision: nil, creationID: newVisit.id,
                                                       visit: visit, end: visit.end, showsCustomEnd: false)
        let checkpoint = try XCTUnwrap(reopened.queueEditorDraft(
            snapshot, context: context, creationID: newVisit.id, babyID: babyID, epoch: reopened.epoch
        ))
        await checkpoint.value
        try await reopened.create([newVisit], epoch: reopened.epoch)
        let otherContext = HealthDraftContext.fact(
            kind: .vaccine, recordID: nil, items: [], visitID: nil, manualDose: nil
        )
        let otherDraft = try XCTUnwrap(reopened.queueEditorDraft(
            "other form", context: otherContext, creationID: UUID(), babyID: babyID, epoch: reopened.epoch
        ))
        await otherDraft.value
        await assertError(.conflict) {
            try await reopened.applySync(channel: channel, epoch: reopened.epoch, expected: [], records: [], version: 3)
        }
        let keptAfterConflict = try await reopened.readEditorDraft(
            HealthVisitEditor.DraftSnapshot.self, context: context, babyID: babyID, epoch: reopened.epoch
        )
        XCTAssertEqual(keptAfterConflict, snapshot)
        let beforeRemoteDelete = try await reopened.syncState(channel: channel, epoch: reopened.epoch)
        await assertError(.conflict) {
            try await reopened.applySync(channel: channel, epoch: reopened.epoch, expected: beforeRemoteDelete.local,
                                         records: [], version: 1)
        }
        let keptAfterOldVersion = try await reopened.readEditorDraft(
            HealthVisitEditor.DraftSnapshot.self, context: context, babyID: babyID, epoch: reopened.epoch
        )
        XCTAssertEqual(keptAfterOldVersion, snapshot)
        try await reopened.applySync(channel: channel, epoch: reopened.epoch, expected: beforeRemoteDelete.local,
                                     records: [], version: 3)
        let afterRemoteDelete = HealthStore(directory: directory)
        afterRemoteDelete.bind(babyID: babyID, scope: scope)
        await afterRemoteDelete.waitForLoad()
        XCTAssertTrue(afterRemoteDelete.records.isEmpty)
        let deletedDraft = try await afterRemoteDelete.readEditorDraft(
            HealthVisitEditor.DraftSnapshot.self, context: context, babyID: babyID, epoch: afterRemoteDelete.epoch
        )
        XCTAssertNil(deletedDraft)
        let unrelated = try await afterRemoteDelete.readEditorDraft(
            String.self, context: otherContext, babyID: babyID, epoch: afterRemoteDelete.epoch
        )
        XCTAssertEqual(unrelated, "other form")
        try await afterRemoteDelete.closeForTesting()
        try await reopened.closeForTesting()
        try await store.closeForTesting()
        try FileManager.default.removeItem(at: directory)
    }

    // HE-S: switching iCloud off moves the owner's base with their records.
    // A deletion remains pending after reopen; scoped purge drops the base.
    func testConfirmedOwnerRoundTripsThroughLocalModeAcrossReopen() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory.appendingPathComponent("HealthDrafts")) }
        let babyID = UUID()
        let local = HealthAccess(babyID: babyID, scope: "local")
        let online = HealthAccess(babyID: babyID, scope: "account:owner", promoteLocal: true)
        let offline = HealthAccess(babyID: babyID, scope: online.scope, localMode: true)
        let guest = HealthAccess(babyID: babyID, scope: "account:guest")
        let storage = HealthStorage(inMemory: false, testing: false, directory: directory)
        let original = HealthRecord(babyID: babyID, body: .calendar("RU"))
        let ownerRows = try await storage.write(.restore([original]), access: local)
        _ = try await storage.read(online)
        let store = HealthStore(testing: false, directory: directory)
        let context = HealthDraftContext.visit(recordID: nil, rescheduling: false, items: [])
        store.bind(babyID: babyID, scope: online.scope, promoteLocal: true)
        await store.waitForLoad()
        let draft = try XCTUnwrap(store.queueEditorDraft(
            "owner draft", context: context, creationID: babyID, babyID: babyID, epoch: store.epoch
        ))
        await draft.value
        store.bind(babyID: babyID, scope: online.scope, localMode: true)
        await store.waitForLoad()
        let offlineDraft = try await store.readEditorDraft(
            String.self, context: context, babyID: babyID, epoch: store.epoch
        )
        XCTAssertEqual(offlineDraft, "owner draft")
        let draftReopened = HealthStore(testing: false, directory: directory)
        draftReopened.bind(babyID: babyID, scope: online.scope, localMode: true)
        await draftReopened.waitForLoad()
        let reopenedDraft = try await draftReopened.readEditorDraft(
            String.self, context: context, babyID: babyID, epoch: draftReopened.epoch
        )
        XCTAssertEqual(reopenedDraft, "owner draft")
        draftReopened.bind(babyID: babyID, scope: "local", localMode: true)
        await draftReopened.waitForLoad()
        XCTAssertFalse(draftReopened.isReady)
        draftReopened.bind(babyID: babyID, scope: "account:other", localMode: true)
        await draftReopened.waitForLoad()
        let otherDraft = try await draftReopened.readEditorDraft(
            String.self, context: context, babyID: babyID, epoch: draftReopened.epoch
        )
        XCTAssertNil(otherDraft)
        store.bind(babyID: babyID, scope: online.scope, promoteLocal: true)
        await store.waitForLoad()
        let channel = "channel"
        let initialSync = try await storage.syncState(channel: channel, access: online)
        XCTAssertEqual(initialSync.version, 0)
        XCTAssertTrue(initialSync.base.isEmpty)
        XCTAssertEqual(initialSync.local, ownerRows)
        _ = try await storage.applySync(channel: channel, access: online,
                                        expected: ownerRows, records: ownerRows, version: 1)
        let guestRows = try await storage.write(.restore([
            HealthRecord(babyID: babyID, body: original.body),
        ]), access: guest)
        let movedOffline = try await storage.read(offline)
        XCTAssertEqual(movedOffline.records, ownerRows)
        _ = try await storage.write(.delete(XCTUnwrap(ownerRows.first)), access: offline)
        let rawOnline = HealthAccess(babyID: babyID, scope: online.scope)
        let afterMove = try await storage.syncState(channel: channel, access: rawOnline)
        XCTAssertTrue(afterMove.local.isEmpty)
        XCTAssertEqual(afterMove.version, 0)

        let reopened = HealthStorage(inMemory: false, testing: false, directory: directory)
        let unverified = HealthAccess(babyID: babyID, scope: "local", localMode: true)
        await assertError(.unavailable) { _ = try await reopened.read(unverified) }
        let changedAccount = HealthAccess(babyID: babyID, scope: "account:other", localMode: true)
        let changedSnapshot = try await reopened.read(changedAccount)
        XCTAssertTrue(changedSnapshot.records.isEmpty)
        let backOnline = try await reopened.syncState(channel: channel, access: online)
        XCTAssertEqual(backOnline.version, 1)
        XCTAssertEqual(backOnline.base, ownerRows)
        XCTAssertTrue(backOnline.local.isEmpty)
        let guestSnapshot = try await reopened.syncState(channel: channel, access: guest)
        XCTAssertEqual(guestSnapshot.local, guestRows)
        XCTAssertEqual(guestSnapshot.version, 0)

        try await reopened.purge([babyID], scopes: [online.scope, "offline:" + online.scope])
        let afterPurge = try await reopened.syncState(channel: channel, access: online)
        XCTAssertEqual(afterPurge.version, 0)
        XCTAssertTrue(afterPurge.base.isEmpty)
        try await reopened.closeForTesting()
        try await draftReopened.closeForTesting()
        try await store.closeForTesting()
        try await storage.closeForTesting()
        try FileManager.default.removeItem(at: directory)
    }

    // HE-S: both addressed removal and "start over" apply to the account,
    // including its offline rows, not to a foreign row with the same baby ID.
    func testScopedDeletionAndResetPreserveOtherAccount() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory.appendingPathComponent("HealthDrafts")) }
        let babyID = UUID()
        let otherBabyID = UUID()
        let owner = HealthAccess(babyID: babyID, scope: "account:owner", promoteLocal: true)
        let offline = HealthAccess(babyID: babyID, scope: owner.scope, localMode: true)
        let otherDiary = HealthAccess(babyID: otherBabyID, scope: owner.scope)
        let foreign = HealthAccess(babyID: babyID, scope: "account:foreign")
        let unbound = HealthAccess(babyID: UUID(), scope: "local")
        let unrelated = HealthAccess(babyID: UUID(), scope: "local")
        let foreignSameUUID = HealthAccess(babyID: unbound.babyID, scope: foreign.scope)
        let storage = HealthStorage(inMemory: false, testing: false, directory: directory)
        _ = try await storage.read(owner)
        for access in [offline, otherDiary, foreign, unbound, unrelated, foreignSameUUID] {
            _ = try await storage.write(.restore([
                HealthRecord(babyID: access.babyID, body: .calendar("RU")),
            ]), access: access)
        }
        let scopes: Set<String> = [owner.scope, "offline:" + owner.scope]
        let removedIDs = try await storage.purge([babyID], scopes: scopes)
        let removed = try await storage.read(offline)
        let kept = try await storage.read(otherDiary)
        XCTAssertEqual(removedIDs[babyID]?.count, 1)
        XCTAssertEqual(Set(removedIDs.keys), [babyID])
        XCTAssertTrue(removed.records.isEmpty)
        XCTAssertEqual(kept.records.count, 1)

        try await storage.purge(nil, scopes: scopes, unboundLocalDiaries: [unbound.babyID])
        let afterReset = try await storage.read(otherDiary)
        let foreignAfterReset = try await storage.read(foreign)
        let unboundAfterReset = try await storage.read(unbound)
        let unrelatedAfterReset = try await storage.read(unrelated)
        let sameUUIDAfterReset = try await storage.read(foreignSameUUID)
        XCTAssertTrue(afterReset.records.isEmpty)
        XCTAssertEqual(foreignAfterReset.records.count, 1)
        XCTAssertTrue(unboundAfterReset.records.isEmpty)
        XCTAssertEqual(unrelatedAfterReset.records.count, 1)
        XCTAssertEqual(sameUUIDAfterReset.records.count, 1)
        // Draft-only diaries still obey the diary filter and account binding.
        let store = HealthStore(directory: directory)
        let context = HealthDraftContext.visit(recordID: nil, rescheduling: false, items: [])
        let target = UUID()
        let outside = UUID()
        let bound = UUID()
        store.bind(babyID: bound, scope: owner.scope, promoteLocal: true)
        await store.waitForLoad()
        XCTAssertTrue(store.records.isEmpty)
        for id in [target, outside, bound] {
            store.bind(babyID: id, scope: "local")
            await store.waitForLoad()
            let pending = try XCTUnwrap(store.queueEditorDraft(
                id.uuidString, context: context, creationID: id, babyID: id, epoch: store.epoch
            ))
            await pending.value
            XCTAssertTrue(store.records.isEmpty)
        }
        _ = try await store.purge(
            [target, bound], scopes: [owner.scope], unboundLocalDiaries: [target, outside, bound]
        )
        for (id, shouldRemain) in [(target, false), (outside, true), (bound, true)] {
            store.bind(babyID: id, scope: "local")
            await store.waitForLoad()
            let value = try await store.readEditorDraft(
                String.self, context: context, babyID: id, epoch: store.epoch
            )
            XCTAssertEqual(value, shouldRemain ? id.uuidString : nil)
        }
        try await store.closeForTesting()
        try await storage.closeForTesting()
        try FileManager.default.removeItem(at: directory)
    }

    // HE-S: a later write can occupy a semantic key after import preview.
    // Storage rejects that conflict, including duplicates within one batch.
    func testPlanAndCalendarKeysAreUniquePerDiaryAndScope() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let access = HealthAccess(babyID: UUID(), scope: "local")
        let storage = HealthStorage(inMemory: false, testing: false, directory: directory)
        let store = HealthStore(directory: directory)
        store.bind(babyID: access.babyID, scope: access.scope)
        await store.waitForLoad()

        let plan = HealthBody.plan(HealthPlanItem(key: "dose-1", title: "Dose", kind: .vaccine))
        for body in [plan, .calendar("RU")] {
            let winner = HealthRecord(babyID: access.babyID, body: body)
            let duplicate = HealthRecord(babyID: access.babyID, body: body)
            await assertError(.conflict) {
                try await store.create([winner, duplicate], epoch: store.epoch)
            }
            let afterRollback = try await storage.read(access)
            XCTAssertFalse(afterRollback.records.contains { $0.id == winner.id || $0.id == duplicate.id })
            try await store.create([winner], epoch: store.epoch)
            await assertError(.conflict) {
                try await store.restore([duplicate], epoch: store.epoch)
            }
            let other = HealthAccess(babyID: access.babyID, scope: "account:other")
            _ = try await storage.write(.restore([duplicate]), access: other)
        }

        // A personalization update keyed by the same item key replaces the row instead of duplicating it.
        let initial = HealthRecord(babyID: access.babyID, body: .plan(HealthPlanItem(
            key: "personalized", title: "План", kind: .exam,
            personalization: HealthPlanPersonalization(note: "Было")
        )))
        try await store.create([initial], epoch: store.epoch)
        var updated = try XCTUnwrap(store.records.first { $0.id == initial.id })
        updated.body = .plan(HealthPlanItem(
            key: "personalized", title: "План", kind: .exam,
            personalization: HealthPlanPersonalization(
                disposition: .deferred, date: CivilDay(date: Date(timeIntervalSince1970: 1_800_000_000)), note: "Стало"
            )
        ))
        try await store.save([updated], epoch: store.epoch)
        let reopened = HealthStore(directory: directory)
        reopened.bind(babyID: access.babyID, scope: access.scope)
        await reopened.waitForLoad()
        let savedPlan = try XCTUnwrap(reopened.records.first { $0.id == initial.id })
        XCTAssertEqual(savedPlan.body, updated.body)
        XCTAssertEqual(reopened.records.filter { record in
            guard case let .plan(item) = record.body else { return false }
            return item.key == "personalized"
        }.count, 1)
    }

    // HE-V: the vaccination the editor creates — including stage and dose details — survives a
    // store reopen; its deletion stays gone.
    func testVaccinationSurvivesReopenAndStaysDeleted() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory.appendingPathComponent("HealthDrafts")) }
        let babyID = UUID()
        let access = HealthAccess(babyID: babyID, scope: "local")
        let store = HealthStore(directory: directory)
        store.bind(babyID: babyID, scope: access.scope)
        await store.waitForLoad()
        let vaccination = HealthRecord(
            babyID: babyID,
            body: .fact(HealthFact(
                title: "Корь", kind: .vaccine, day: CivilDay(date: Date()),
                dose: "Первая", vaccinationStage: "Первая", administeredDose: "0,5", doseUnit: "мл"
            ))
        )
        guard case let .fact(value) = vaccination.body else { return XCTFail("Expected vaccination") }
        let context = HealthDraftContext.fact(kind: .vaccine, recordID: nil, items: [], visitID: nil, manualDose: nil)
        let snapshot = HealthFactDraftSnapshot(
            recordRevision: nil, creationID: vaccination.id, fact: value, pastVisit: nil,
            titleIsAutomatic: false, dateIsManual: true, facilityIsManual: false,
            doctorIsManual: false, followsPlanInfections: false
        )
        let pending = try XCTUnwrap(store.queueEditorDraft(
            snapshot, context: context, creationID: vaccination.id, babyID: babyID, epoch: store.epoch
        ))
        await pending.value
        try await store.create([vaccination], epoch: store.epoch)
        let newer = HealthFactDraftSnapshot(
            recordRevision: nil, creationID: UUID(), fact: value, pastVisit: nil,
            titleIsAutomatic: false, dateIsManual: true, facilityIsManual: false,
            doctorIsManual: false, followsPlanInfections: false
        )
        let next = try XCTUnwrap(store.queueEditorDraft(
            newer, context: context, creationID: newer.creationID, babyID: babyID, epoch: store.epoch
        ))
        await next.value
        let editing = HealthDraftContext.fact(
            kind: .vaccine, recordID: vaccination.id, items: [], visitID: nil, manualDose: nil
        )
        let editDraft = try XCTUnwrap(store.queueEditorDraft(
            "edit stays", context: editing, babyID: babyID, epoch: store.epoch
        ))
        await editDraft.value
        let foreign = HealthStore(directory: directory)
        foreign.bind(babyID: babyID, scope: "account:other")
        await foreign.waitForLoad()
        let foreignDraft = try XCTUnwrap(foreign.queueEditorDraft(
            snapshot, context: context, creationID: vaccination.id, babyID: babyID, epoch: foreign.epoch
        ))
        await foreignDraft.value
        let unsavedContext = HealthDraftContext.fact(
            kind: .doctor, recordID: nil, items: [], visitID: nil, manualDose: nil
        )
        let unsavedID = UUID()
        let unsavedDraft = try XCTUnwrap(store.queueEditorDraft(
            "unsaved", context: unsavedContext, creationID: unsavedID, babyID: babyID, epoch: store.epoch
        ))
        await unsavedDraft.value
        let invalid = HealthRecord(id: unsavedID, babyID: babyID, body: .fact(value))
        await assertError(.conflict) {
            try await store.commit(creating: [invalid, invalid], updating: [], epoch: store.epoch)
        }
        let stillUnsaved = try await store.readEditorDraft(
            String.self, context: unsavedContext, babyID: babyID, epoch: store.epoch
        )
        XCTAssertEqual(stillUnsaved, "unsaved")

        let reopened = HealthStore(directory: directory)
        reopened.bind(babyID: babyID, scope: access.scope)
        await reopened.waitForLoad()
        let saved = try XCTUnwrap(reopened.records.first { $0.id == vaccination.id })
        XCTAssertEqual(saved.body, vaccination.body)
        let scopeHash = SHA256.hash(data: Data(access.scope.utf8)).map { String(format: "%02x", $0) }.joined()
        let draftFolder = directory.appendingPathComponent("HealthDrafts")
            .appendingPathComponent(scopeHash).appendingPathComponent(babyID.uuidString)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: draftFolder.path)
        await assertError(.unavailable) {
            try await reopened.delete(saved, epoch: reopened.epoch)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: draftFolder.path)
        XCTAssertTrue(reopened.records.contains { $0.id == saved.id })
        let scopeFolder = draftFolder.deletingLastPathComponent()
        let heldFolder = scopeFolder.deletingLastPathComponent().appendingPathComponent("held-scope")
        try FileManager.default.moveItem(at: scopeFolder, to: heldFolder)
        XCTAssertTrue(FileManager.default.createFile(atPath: scopeFolder.path, contents: Data()))
        await assertError(.unavailable) {
            try await reopened.delete(saved, epoch: reopened.epoch)
        }
        try FileManager.default.removeItem(at: scopeFolder)
        try FileManager.default.moveItem(at: heldFolder, to: scopeFolder)
        XCTAssertTrue(reopened.records.contains { $0.id == saved.id })
        let queuedBeforeDelete = try XCTUnwrap(reopened.queueEditorDraft(
            snapshot, context: context, creationID: vaccination.id, babyID: babyID, epoch: reopened.epoch
        ))
        try await reopened.delete(saved, epoch: reopened.epoch)
        await queuedBeforeDelete.value

        let afterDelete = HealthStore(directory: directory)
        afterDelete.bind(babyID: babyID, scope: access.scope)
        await afterDelete.waitForLoad()
        XCTAssertTrue(afterDelete.records.isEmpty)
        let staleDraft = try await afterDelete.readEditorDraft(
            HealthFactDraftSnapshot.self, context: context, babyID: babyID, epoch: afterDelete.epoch
        )
        XCTAssertEqual(staleDraft, newer)
        let keptEdit = try await afterDelete.readEditorDraft(
            String.self, context: editing, babyID: babyID, epoch: afterDelete.epoch
        )
        XCTAssertEqual(keptEdit, "edit stays")
        let keptForeign = try await foreign.readEditorDraft(
            HealthFactDraftSnapshot.self, context: context, babyID: babyID, epoch: foreign.epoch
        )
        XCTAssertEqual(keptForeign, snapshot)
        let keptUnsaved = try await afterDelete.readEditorDraft(
            String.self, context: unsavedContext, babyID: babyID, epoch: afterDelete.epoch
        )
        XCTAssertEqual(keptUnsaved, "unsaved")
        try await foreign.closeForTesting()
        try await afterDelete.closeForTesting()
        try await reopened.closeForTesting()
        try await store.closeForTesting()
        try FileManager.default.removeItem(at: directory)
    }

    private func insertRows(
        _ records: [(HealthRecord, Data)], scope: String, at url: URL,
        model: NSManagedObjectModel = HealthStorage.model(), syncBase: Bool = false
    ) throws {
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        let store = try coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: url,
                                                       options: HealthStorage.sqliteOptions)
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        try context.performAndWait {
            for (record, payload) in records {
                let row = NSEntityDescription.insertNewObject(forEntityName: "HealthRow", into: context)
                row.setValue(record.id, forKey: "id")
                row.setValue(record.babyID, forKey: "babyID")
                row.setValue(scope, forKey: "scope")
                row.setValue(payload, forKey: "payload")
            }
            if syncBase, let record = records.first?.0 {
                let base = NSEntityDescription.insertNewObject(forEntityName: "HealthSyncBase", into: context)
                base.setValue(record.babyID, forKey: "babyID")
                base.setValue(scope, forKey: "scope")
                base.setValue("family", forKey: "channel")
                base.setValue(Int64(2), forKey: "version")
                try base.setValue(JSONEncoder().encode([record]), forKey: "payload")
                let pending = HealthSyncPending(version: 3, expected: [record], records: [record])
                try base.setValue(JSONEncoder().encode(pending), forKey: "pending")
                let binding = NSEntityDescription.insertNewObject(forEntityName: "HealthAccountBinding", into: context)
                binding.setValue(record.babyID, forKey: "babyID")
            }
            try context.save()
        }
        try coordinator.remove(store)
    }

    private func assertError(_ expected: HealthStorageError, file: StaticString = #filePath, line: UInt = #line,
                             _ operation: () async throws -> Void) async
    {
        do {
            try await operation()
            XCTFail("Expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? HealthStorageError, expected, file: file, line: line)
        }
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    private func closeStores(
        _ stores: [HealthStore], storage: [HealthStorage] = [], directory: URL
    ) async throws {
        for store in stores {
            try await store.closeForTesting()
        }
        for item in storage {
            try await item.closeForTesting()
        }
        try FileManager.default.removeItem(at: directory)
    }
}
