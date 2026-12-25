import CoreData
@testable import Malysh
import XCTest

@MainActor
final class MilestonePersistenceTests: XCTestCase {
    // MI-P: concurrent backfill is durable and a complete snapshot changes only on explicit refresh.
    func testConcurrentBackfillAndHistoricalSnapshotRefresh() async throws {
        let directory = temporaryDirectory()
        let fixture = MilestoneFixture.edgeCases()
        let persistence = Persistence(directory: directory)
        try await persistence.load()
        try persistence.saveBaby(fixture.baby)
        let timer = fixture.events[4]
        try persistence.saveEvent(timer)
        let reader = try XCTUnwrap(persistence.diaryReader)
        _ = try await reader.bootstrap()
        let repository = CoreDataMilestoneRepository(persistence: persistence)
        let secondRepository = CoreDataMilestoneRepository(persistence: persistence)
        let generation = persistence.generation
        let babyID = fixture.baby.id
        async let first = repository.generate(babyID: babyID, generation: generation, asOf: fixture.asOf)
        async let second = secondRepository.generate(babyID: babyID, generation: generation, asOf: fixture.asOf)
        let (firstPass, secondPass) = try await (first, second)
        XCTAssertEqual(firstPass, secondPass)
        let preliminary = try XCTUnwrap(firstPass.first)
        XCTAssertEqual(preliminary.revision, 1)
        XCTAssertEqual(preliminary.payload.status, .preliminary)
        XCTAssertEqual(try storedRows(in: persistence).count, 1)
        XCTAssertEqual(try storedRows(in: persistence).first?.objectID.persistentStore, persistence.privateStore)

        let milestoneOnly = try await reader.drain()
        XCTAssertFalse(milestoneOnly.replacesProjection)
        XCTAssertTrue(milestoneOnly.upserts.isEmpty)
        XCTAssertTrue(milestoneOnly.removals.isEmpty)
        XCTAssertTrue(milestoneOnly.partnerEventCandidates.isEmpty)

        let event = fixture.events[5]
        try persistence.saveEvent(event)
        var finished = timer
        finished.end = fixture.asOf
        try persistence.saveEvent(finished)
        let backfilled = try await repository.generate(babyID: babyID, generation: generation, asOf: fixture.asOf)
        XCTAssertEqual(backfilled.first?.payload.totals.feeding.formulaML, 85)
        XCTAssertEqual(backfilled.first?.revision, 2)
        let complete = try XCTUnwrap(backfilled.first)
        XCTAssertEqual(complete.payload.status, .complete)
        let noOp = try await repository.refresh(id: preliminary.id, generation: generation, asOf: fixture.asOf + 1)
        XCTAssertEqual(noOp, complete)

        var edited = event
        edited.volumeML = 110
        try persistence.saveEvent(edited)
        var renamed = fixture.baby
        renamed.name = "Новое имя"
        try persistence.saveBaby(renamed)
        let later = try await repository.generate(babyID: babyID, generation: generation, asOf: fixture.asOf + 2)
        XCTAssertEqual(later, [complete])
        let refreshed = try await repository.refresh(id: preliminary.id, generation: generation, asOf: fixture.asOf + 2)
        XCTAssertEqual(refreshed.revision, 3)
        XCTAssertEqual(refreshed.payload.babyName, renamed.name)
        XCTAssertEqual(refreshed.payload.totals.feeding.formulaML, 110)
        try persistence.deleteEvent(id: event.id)
        let afterRemoval = try await repository.refresh(
            id: preliminary.id,
            generation: generation,
            asOf: fixture.asOf + 3
        )
        XCTAssertEqual(afterRemoval.revision, 4)
        XCTAssertEqual(afterRemoval.payload.totals.feeding.formulaCount, 0)

        let localMidnight = try XCTUnwrap(afterRemoval.payload.window.period.endDayExclusive.date(
            calendar: Calendar(identifier: .gregorian)
        ))
        let yesterday = try await repository.generate(babyID: babyID, generation: generation, asOf: localMidnight - 1)
        XCTAssertEqual(yesterday, [])
        XCTAssertEqual(try storedRows(in: persistence).count, 1)
        let restored = try await repository.generate(babyID: babyID, generation: generation, asOf: fixture.asOf + 3)
        XCTAssertEqual(restored, [afterRemoval])

        await repository.waitForPendingOperations()
        let reopened = Persistence(directory: directory)
        try await reopened.load()
        let durable = try await CoreDataMilestoneRepository(persistence: reopened).fetch(
            babyID: babyID, generation: reopened.generation
        )
        XCTAssertEqual(durable, [afterRemoval])
        renamed.birthDay = CivilDay(date: MilestoneFixture.date("2024-01-30T12:00:00Z"), timeZone: .gmt)
        try reopened.saveBaby(renamed)
        let corrected = try await CoreDataMilestoneRepository(persistence: reopened).generate(
            babyID: babyID, generation: reopened.generation, asOf: fixture.asOf + 4
        )
        XCTAssertEqual(corrected.first?.id, afterRemoval.id)
        XCTAssertEqual(corrected.first?.revision, 5)
        XCTAssertNotEqual(corrected.first?.payload.window, afterRemoval.payload.window)
    }

    // MI-P: local midnight unlocks the celebration even if the statistics zone is still on yesterday.
    func testLocalCivilDayCanUnlockPreliminaryBeforeStatisticsWindowCloses() async throws {
        let persistence = Persistence(directory: temporaryDirectory())
        try await persistence.load()
        let baby = MilestoneFixture.baby(born: "2024-01-31T20:00:00Z", zone: "Etc/GMT+12")
        try persistence.saveBaby(baby)
        let window = try XCTUnwrap(MilestoneCalendar.windows(for: baby).first)
        var local = Calendar(identifier: .gregorian)
        local.timeZone = .current
        let localMidnight = try XCTUnwrap(window.period.endDayExclusive.date(calendar: local))
        let repository = CoreDataMilestoneRepository(persistence: persistence)
        let generation = persistence.generation
        let before = try await repository.generate(babyID: baby.id, generation: generation, asOf: localMidnight - 1)
        XCTAssertEqual(before, [])
        let atMidnight = try await repository.generate(babyID: baby.id, generation: generation, asOf: localMidnight)
        XCTAssertEqual(atMidnight.first?.id, window.id)
        XCTAssertEqual(atMidnight.first?.payload.asOf, localMidnight)
        XCTAssertEqual(
            atMidnight.first?.payload.status,
            localMidnight < window.period.endExclusive ? .preliminary : .complete
        )
        let closed = try await repository.generate(
            babyID: baby.id, generation: generation, asOf: max(localMidnight, window.period.endExclusive)
        )
        XCTAssertEqual(closed.first?.payload.status, .complete)
    }

    // MI-P: a second writer can import duplicate rows; a read must not mutate them.
    func testDeduplicationSelectsHighestRevisionAndOnlyWriterRemovesDuplicates() async throws {
        let fixture = MilestoneFixture.edgeCases()
        let persistence = Persistence(directory: temporaryDirectory())
        try await persistence.load()
        try persistence.saveBaby(fixture.baby)
        let repository = CoreDataMilestoneRepository(persistence: persistence)
        let generation = persistence.generation
        let generated = try await repository.generate(
            babyID: fixture.baby.id,
            generation: generation,
            asOf: fixture.asOf
        )
        let complete = try XCTUnwrap(generated.first)
        let payload = MilestoneAggregation.makePayload(
            window: complete.payload.window, babyName: fixture.baby.name, events: [], measurements: [],
            asOf: fixture.asOf, status: .preliminary
        )
        let higherRevision = MilestoneSnapshot(payload: payload, generatedAt: complete.generatedAt, revision: 7)
        let higherComplete = MilestoneSnapshot(
            payload: complete.payload,
            generatedAt: complete.generatedAt,
            revision: 7
        )
        let other = persistence.container.newBackgroundContext()
        let root = try XCTUnwrap(persistence.babyObject(id: fixture.baby.id)?.objectID)
        try await other.perform {
            let baby = try other.existingObject(with: root)
            for snapshot in [higherRevision, higherComplete] {
                let record = NSEntityDescription.insertNewObject(forEntityName: "MilestoneRecord", into: other)
                try other.assign(record, to: XCTUnwrap(root.persistentStore))
                try record.setValue(MilestoneJSON.encode(snapshot), forKey: "payload")
                record.setValue(snapshot.id.babyID, forKey: "babyID")
                record.setValue(snapshot.id.kind.rawValue, forKey: "kind")
                record.setValue(snapshot.generatedAt, forKey: "generatedAt")
                record.setValue(baby, forKey: "baby")
            }
            try other.save()
        }
        XCTAssertEqual(try storedRows(in: persistence).count, 3)
        let fetched = try await repository.fetch(babyID: fixture.baby.id, generation: generation)
        XCTAssertEqual(fetched, [higherComplete])
        XCTAssertEqual(try storedRows(in: persistence).count, 3)
        let compacted = try await repository.generate(
            babyID: fixture.baby.id,
            generation: generation,
            asOf: fixture.asOf
        )
        XCTAssertEqual(compacted, [higherComplete])
        XCTAssertEqual(try storedRows(in: persistence).count, 1)
    }

    // MI-P: a cancelled transaction cannot leave rows behind; old generations cannot publish after a reopen.
    func testCancellationAndStoreGenerationRejectStaleWrites() async throws {
        let fixture = MilestoneFixture.edgeCases()
        let persistence = Persistence(directory: temporaryDirectory()) { $0.cloudKitContainerOptions = nil }
        persistence.storeAccountProvider = { "account-A" }
        try await persistence.load()
        try persistence.saveBaby(fixture.baby)
        let repository = CoreDataMilestoneRepository(persistence: persistence)
        let previous = persistence.generation
        let pending = Task {
            try await repository.generate(babyID: fixture.baby.id, generation: previous, asOf: fixture.asOf)
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while !persistence.milestoneOperationRunning, ContinuousClock.now < deadline {
            await Task.yield()
        }
        XCTAssertTrue(persistence.milestoneOperationRunning)
        pending.cancel()
        do {
            _ = try await pending.value
            XCTFail("Cancelled generation published a snapshot")
        } catch is CancellationError {}
        await repository.waitForPendingOperations()
        XCTAssertTrue(try storedRows(in: persistence).isEmpty)

        XCTAssertNil(persistence.milestoneCloudOpenedAt)
        try await persistence.switchCloud(to: true)
        XCTAssertNotEqual(persistence.generation, previous)
        do {
            _ = try await repository.generate(babyID: fixture.baby.id, generation: previous, asOf: fixture.asOf)
            XCTFail("Old generation accepted a write")
        } catch Persistence.Failure.diaryChanged {}
        XCTAssertTrue(try storedRows(in: persistence).isEmpty)
        let current = try await repository.generate(
            babyID: fixture.baby.id, generation: persistence.generation, asOf: fixture.asOf
        )
        let preliminary = try XCTUnwrap(current.first)
        XCTAssertEqual(preliminary.payload.status, .preliminary)
        do {
            _ = try await repository.refresh(id: preliminary.id, generation: persistence.generation, asOf: fixture.asOf)
            XCTFail("Manual refresh completed before initial import")
        } catch MilestoneRepositoryFailure.importPending {}
        let retained = try await repository.fetch(babyID: fixture.baby.id, generation: persistence.generation)
        XCTAssertEqual(retained, [preliminary])

        try await persistence.switchCloud(to: false)
        XCTAssertNil(persistence.milestoneCloudOpenedAt)
        let beforeReopen = Date()
        try await persistence.switchCloud(to: true)
        let openedAt = try XCTUnwrap(persistence.milestoneCloudOpenedAt)
        XCTAssertGreaterThanOrEqual(openedAt, beforeReopen)
        do {
            _ = try await repository.refresh(id: preliminary.id, generation: persistence.generation, asOf: fixture.asOf)
            XCTFail("Manual refresh completed before the reopened store imported")
        } catch MilestoneRepositoryFailure.importPending {}
    }

    // MI-P: migrate both V6 SQLite files with care payloads, preserving their physical store.
    func testV6MigrationPreservesPrivateAndSharedRootsAndEvents() async throws {
        let directory = temporaryDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let modelDirectory = try XCTUnwrap(Bundle.main.url(forResource: "Malysh", withExtension: "momd"))
        let model =
            try XCTUnwrap(NSManagedObjectModel(contentsOf: modelDirectory.appendingPathComponent("MalyshV6.mom")))
        var pairs: [(Baby, CareEvent)] = []
        for (index, name) in ["private", "shared"].enumerated() {
            let baby = MilestoneFixture.baby(born: "2024-01-31T16:00:00Z", key: index + 1)
            let event = CareEvent(id: MilestoneFixture.uuid(30 + index), babyID: baby.id, kind: .bottle,
                                  start: baby.birthDate, createdAt: baby.birthDate, volumeML: 75)
            let legacy = NSPersistentContainer(name: "Malysh", managedObjectModel: model)
            let description = NSPersistentStoreDescription(url: directory
                .appendingPathComponent("Malysh-\(name).sqlite"))
            description.shouldAddStoreAsynchronously = false
            legacy.persistentStoreDescriptions = [description]
            legacy.loadPersistentStores { _, error in XCTAssertNil(error) }
            let context = legacy.viewContext
            let root = NSEntityDescription.insertNewObject(forEntityName: "BabyRecord", into: context)
            root.setValue(baby.id, forKey: "id")
            root.setValue(baby.name, forKey: "name")
            root.setValue(baby.birthDate, forKey: "birthDate")
            try root.setValue(JSONEncoder().encode(baby), forKey: "payload")
            let record = NSEntityDescription.insertNewObject(forEntityName: "EventRecord", into: context)
            record.setValue(event.id, forKey: "id")
            record.setValue(event.babyID, forKey: "babyID")
            record.setValue(event.start, forKey: "start")
            record.setValue(event.modifiedAt, forKey: "modifiedAt")
            try record.setValue(JSONEncoder().encode(event), forKey: "payload")
            record.setValue(root, forKey: "baby")
            try context.save()
            context.reset()
            let coordinator = legacy.persistentStoreCoordinator
            try coordinator.remove(XCTUnwrap(coordinator.persistentStores.first))
            pairs.append((baby, event))
        }

        try DiaryStoreOwnership.local.write(in: directory)
        let persistence = Persistence(directory: directory)
        try await persistence.load()
        // Inspect migrated payloads with explicit read access, then remove
        // that proof before exercising the unavailable shared-store path.
        persistence.sharedAccessOverride = { _ in .readOnly }
        for (index, (baby, event)) in pairs.enumerated() {
            XCTAssertEqual(try persistence.baby(id: baby.id), baby)
            XCTAssertEqual(try persistence.events(babyID: baby.id), [event])
            let store = index == 0 ? persistence.privateStore : persistence.sharedStore
            XCTAssertEqual(try persistence.babyObject(id: baby.id)?.objectID.persistentStore, store)
        }
        persistence.sharedAccessOverride = nil
        let repository = CoreDataMilestoneRepository(persistence: persistence)
        let asOf = MilestoneFixture.date("2024-02-08T06:00:00Z")
        let generated = try await repository.generate(
            babyID: pairs[0].0.id,
            generation: persistence.generation,
            asOf: asOf
        )
        XCTAssertEqual(generated.first?.payload.totals.feeding.formulaML, 75)
        do {
            _ = try await repository.generate(babyID: pairs[1].0.id, generation: persistence.generation, asOf: asOf)
            XCTFail("Local shared SQLite is not proof of access")
        } catch MilestoneRepositoryFailure.unavailable {}
        XCTAssertEqual(try storedRows(in: persistence).map { $0.value(forKey: "babyID") as? UUID }, [pairs[0].0.id])

        // Exercise the same physical shared-store writer below the live CKShare permissions boundary.
        let transaction = MilestoneRepositoryTransaction(container: persistence.container)
        let sharedID = pairs[1].0.id
        let root = try await transaction.prepare(babyID: sharedID)
        let shared = try await transaction.stage(root: root, operation: .generate, asOf: asOf, cloudOpenedAt: nil)
        try await transaction.save()
        await transaction.reset()
        XCTAssertEqual(shared.first?.payload.totals.feeding.formulaML, 75)
        let written = try XCTUnwrap(storedRows(in: persistence)
            .first { $0.value(forKey: "babyID") as? UUID == sharedID })
        XCTAssertEqual(written.objectID.persistentStore, persistence.sharedStore)
        let related = try XCTUnwrap(written.value(forKey: "baby") as? NSManagedObject)
        XCTAssertEqual(related.objectID.persistentStore, persistence.sharedStore)
    }

    // MI-P: a genuinely read-only private SQLite store supports fetch but never refresh or backfill.
    func testReadOnlyStoreReturnsDurableSnapshotWithoutWriting() async throws {
        let directory = temporaryDirectory()
        let fixture = MilestoneFixture.edgeCases()
        let writable = Persistence(directory: directory)
        try await writable.load()
        try writable.saveBaby(fixture.baby)
        let repository = CoreDataMilestoneRepository(persistence: writable)
        let snapshots = try await repository.generate(
            babyID: fixture.baby.id, generation: writable.generation, asOf: fixture.asOf
        )
        let snapshot = try XCTUnwrap(snapshots.first)

        let readOnly = Persistence(directory: directory) { description in
            if description.url?.lastPathComponent == "Malysh-private.sqlite" {
                description.setOption(true as NSNumber, forKey: NSReadOnlyPersistentStoreOption)
            }
        }
        try await readOnly.load()
        XCTAssertEqual(readOnly.privateStore?.isReadOnly, true)
        // DA/MI-P: the common command policy must not advertise a write
        // which the repository refuses on the same physical private store.
        XCTAssertEqual(try readOnly.diaryAccess(babyID: fixture.baby.id), .readOnly)
        let reader = CoreDataMilestoneRepository(persistence: readOnly)
        let fetched = try await reader.fetch(babyID: fixture.baby.id, generation: readOnly.generation)
        XCTAssertEqual(fetched, snapshots)
        let generated = try await reader.generate(
            babyID: fixture.baby.id, generation: readOnly.generation, asOf: fixture.asOf + 31 * 86400
        )
        XCTAssertEqual(generated, snapshots)
        do {
            _ = try await reader.refresh(id: snapshot.id, generation: readOnly.generation, asOf: fixture.asOf)
            XCTFail("Read-only store accepted manual refresh")
        } catch MilestoneRepositoryFailure.readOnly {}
        XCTAssertEqual(try storedRows(in: writable).count, 1)
    }

    // MI-PERF: measure only generation, not fixture construction or the SQLite import.
    func testMeasureFirstGenerationFromLargeSQLiteDiary() async throws {
        let baby = MilestoneFixture.baby(born: "2024-01-31T16:00:00Z")
        let window = try XCTUnwrap(MilestoneCalendar.windows(for: baby).last)
        let first = try XCTUnwrap(window.monthPeriods.first?.start)
        let count = 12000
        let events = (0 ..< count).map { offset in
            CareEvent(id: MilestoneFixture.uuid(offset + 100), babyID: baby.id, kind: .bottle,
                      start: first + Double(offset * 2400), createdAt: first, volumeML: 90)
        }
        let persistence = Persistence(directory: temporaryDirectory())
        try await persistence.load()
        _ = try await persistence.importDiary(DiarySnapshot(baby: baby, events: events, measurements: []))
        let repository = CoreDataMilestoneRepository(persistence: persistence)
        let clock = ContinuousClock()
        let start = clock.now
        let result = try await repository.generate(babyID: baby.id, generation: persistence.generation,
                                                   asOf: window.period.endExclusive + 86400)
        let elapsed = start.duration(to: clock.now)
        let attachment = XCTAttachment(string: "First milestone generation, \(count) SQLite events: \(elapsed)")
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertEqual(result.map(\.id.kind), MilestoneKind.allCases)
        XCTAssertEqual(result.last?.payload.yearlyStatistics?.feeding.formulaCount, count)
    }

    private func temporaryDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func storedRows(in persistence: Persistence) throws -> [NSManagedObject] {
        try persistence.container.viewContext.fetch(NSFetchRequest<NSManagedObject>(entityName: "MilestoneRecord"))
    }
}
