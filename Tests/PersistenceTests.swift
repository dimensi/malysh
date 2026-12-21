import CoreData
@testable import Malysh
import XCTest

@MainActor
final class PersistenceTests: XCTestCase {
    // P: A paused root, its accumulated spans, and stale command revision survive
    // restart; finishing while paused swaps the root and inserts spans exactly once.
    func testPausedSleepFinishesDurablyFromReopenedLocalStore() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        let baby = Baby(name: "Тест")
        let start = Date().addingTimeInterval(-3_600)
        let pause = UUID()
        let resumed = UUID()
        let secondPause = UUID()
        let timer = CareEvent(babyID: baby.id, kind: .sleep, start: start)
        do {
            let store = AppStore(persistence: Persistence(directory: folder))
            await store.load()
            try store.persistence.saveBaby(baby)
            try await store.refresh()
            // Turning mirroring off may leave an older owner root in the same
            // SQLite store. An unmarked root cannot acquire pause state.
            let older = CareEvent(babyID: baby.id, kind: .sleep, start: start.addingTimeInterval(-60))
            try store.persistence.saveEvent(older)
            XCTAssertFalse(store.canPauseSleep(older))
            XCTAssertThrowsError(try store.setSleepPaused(eventID: older.id, babyID: baby.id,
                                                            paused: true, expectedRevision: nil,
                                                            at: start.addingTimeInterval(100)))
            try store.delete(older)
            try store.save(timer)
            let armed = try XCTUnwrap(store.persistence.event(id: timer.id, babyID: baby.id))
            XCTAssertEqual(armed.sleepPauseLocalOnly, true)
            store.requestCloud(true)
            XCTAssertFalse(store.cloudRequested)
            try store.setSleepPaused(eventID: timer.id, babyID: baby.id, paused: true,
                                     expectedRevision: nil, at: start.addingTimeInterval(300), commandID: pause)
            try store.setSleepPaused(eventID: timer.id, babyID: baby.id, paused: false,
                                     expectedRevision: pause, at: start.addingTimeInterval(360), commandID: resumed)
            try store.setSleepPaused(eventID: timer.id, babyID: baby.id, paused: true,
                                     expectedRevision: resumed, at: start.addingTimeInterval(480), commandID: secondPause)
        }
        let reopened = AppStore(persistence: Persistence(directory: folder))
        await reopened.load()
        let saved = try XCTUnwrap(reopened.persistence.event(id: timer.id, babyID: baby.id))
        XCTAssertTrue(saved.isSleepPaused)
        XCTAssertEqual(saved.sleepSession?.revision, secondPause)
        XCTAssertEqual(saved.sleepElapsed(at: start.addingTimeInterval(600)), 420)
        // A share invitation asks for the same cloud transition after local bootstrap.
        reopened.requestCloud(true)
        XCTAssertFalse(reopened.cloudRequested)
        XCTAssertFalse(reopened.cloudSwitchInProgress)
        XCTAssertFalse(reopened.persistence.cloudEnabled)
        try reopened.setSleepPaused(eventID: timer.id, babyID: baby.id, paused: false,
                                   expectedRevision: pause, at: start.addingTimeInterval(600))
        XCTAssertEqual(try reopened.persistence.event(id: timer.id, babyID: baby.id), saved)
        try reopened.finish(eventID: timer.id, babyID: baby.id, at: start.addingTimeInterval(601))
        try reopened.finish(eventID: timer.id, babyID: baby.id, at: start.addingTimeInterval(602))
        let finished = try reopened.persistence.events(babyID: baby.id).sorted { $0.start < $1.start }
        XCTAssertEqual(finished.map(\.id), [timer.id, resumed])
        XCTAssertEqual(finished.map(\.sleepSessionID), [timer.id, timer.id])
        XCTAssertEqual(finished.map(\.end), [start.addingTimeInterval(300), start.addingTimeInterval(480)])
        XCTAssertTrue(finished.allSatisfy { $0.sleepSession == nil && $0.sleepPauseLocalOnly == nil })
    }

    func testCloudModeReopensBothSQLiteStoresAndSavesPendingChanges() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let privateBaby = Baby(name: "Личный")
        let sharedBaby = Baby(name: "Семейный")
        var configuredCloudStores: [String] = []
        let persistence = Persistence(directory: directory) { description in
            if let options = description.cloudKitContainerOptions, let name = description.url?.lastPathComponent {
                XCTAssertEqual(options.databaseScope, name == "Malysh-private.sqlite" ? .private : .shared)
                configuredCloudStores.append(name)
                // Exercise the SQLite pair and scope configuration without requiring an Apple ID.
                description.cloudKitContainerOptions = nil
            }
        }
        try await persistence.load()
        let privateID = try XCTUnwrap(persistence.privateStore?.identifier)
        let sharedID = try XCTUnwrap(persistence.sharedStore?.identifier)
        try persistence.saveBaby(privateBaby)
        let context = persistence.container.viewContext
        let sharedRecord = NSEntityDescription.insertNewObject(forEntityName: "BabyRecord", into: context)
        try context.assign(sharedRecord, to: XCTUnwrap(persistence.sharedStore))
        sharedRecord.setValue(sharedBaby.id, forKey: "id")
        sharedRecord.setValue(sharedBaby.name, forKey: "name")
        sharedRecord.setValue(sharedBaby.birthDate, forKey: "birthDate")
        try sharedRecord.setValue(JSONEncoder().encode(sharedBaby), forKey: "payload")

        for enabled in [true, false, true, false] {
            try await persistence.switchCloud(to: enabled)
            XCTAssertTrue(persistence.isLoaded)
            XCTAssertEqual(persistence.cloudEnabled, enabled)
            XCTAssertEqual(persistence.privateStore?.identifier, privateID)
            XCTAssertEqual(persistence.sharedStore?.identifier, sharedID)
            XCTAssertEqual(try Set(persistence.babies().map(\.id)), [privateBaby.id, sharedBaby.id])
            XCTAssertEqual(
                try persistence.babyObject(id: sharedBaby.id)?.objectID.persistentStore,
                persistence.sharedStore
            )
        }
        XCTAssertEqual(configuredCloudStores.sorted(), [
            "Malysh-private.sqlite", "Malysh-private.sqlite", "Malysh-shared.sqlite", "Malysh-shared.sqlite",
        ])
    }

    func testFailedCloudOpenRollsBackToUsableLocalStores() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory) { description in
            guard description.cloudKitContainerOptions != nil else { return }
            description.cloudKitContainerOptions = nil
            if description.url?.lastPathComponent == "Malysh-shared.sqlite" {
                description.url = directory
            }
        }
        try await persistence.load()
        let baby = Baby(name: "До переключения")
        try persistence.saveBaby(baby)

        do {
            try await persistence.switchCloud(to: true)
            XCTFail("Expected the shared store to fail opening")
        } catch {
            XCTAssertFalse(error is Persistence.Failure)
        }
        XCTAssertTrue(persistence.isLoaded)
        XCTAssertFalse(persistence.cloudEnabled)
        XCTAssertNotNil(persistence.sharedStore)
        XCTAssertEqual(try persistence.babies(), [baby])
        let event = CareEvent(babyID: baby.id, kind: .bottle, volumeML: 80)
        try persistence.saveEvent(event)
        XCTAssertEqual(try persistence.events(babyID: baby.id), [event])
    }

    func testCloudOpenAndRollbackFailureAllowRetry() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        var failSharedStore = false
        let persistence = Persistence(directory: directory) { description in
            description.cloudKitContainerOptions = nil
            if failSharedStore, description.url?.lastPathComponent == "Malysh-shared.sqlite" {
                description.url = directory
            }
        }
        try await persistence.load()
        let baby = Baby(name: "До ошибки")
        try persistence.saveBaby(baby)
        failSharedStore = true

        do {
            try await persistence.switchCloud(to: true)
            XCTFail("Expected the switch and rollback to fail")
        } catch {
            guard case Persistence.Failure.cloudRollbackFailed = error else {
                return XCTFail("Expected a rollback failure, got \(error)")
            }
        }
        XCTAssertFalse(persistence.isLoaded)
        XCTAssertNil(persistence.privateStore)
        XCTAssertNil(persistence.sharedStore)
        XCTAssertThrowsError(try persistence.babies())

        failSharedStore = false
        try await persistence.switchCloud(to: false)
        XCTAssertTrue(persistence.isLoaded)
        XCTAssertFalse(persistence.cloudEnabled)
        XCTAssertNotNil(persistence.sharedStore)
        XCTAssertEqual(try persistence.babies(), [baby])
    }

    func testLightweightMigrationFromBaselineV2PreservesBabyAndEvent() async throws {
        try await verifyMigration(storeName: "private", modelName: "Malysh")
        try await verifyMigration(storeName: "shared", modelName: "Malysh")
    }

    func testLightweightMigrationFromV4PreservesPrivateAndSharedData() async throws {
        try await verifyMigration(storeName: "private", modelName: "MalyshV4")
        try await verifyMigration(storeName: "shared", modelName: "MalyshV4")
    }

    private func verifyMigration(storeName: String, modelName: String) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let modelDirectory = try XCTUnwrap(Bundle.main.url(forResource: "Malysh", withExtension: "momd"))
        let oldModel =
            try XCTUnwrap(NSManagedObjectModel(contentsOf: modelDirectory.appendingPathComponent("\(modelName).mom")))
        let baby = Baby(name: "До обновления")
        let event = CareEvent(babyID: baby.id, kind: .bottle, volumeML: 135, note: "Сохранить при обновлении")
        let old = NSPersistentContainer(name: "Malysh", managedObjectModel: oldModel)
        let description = NSPersistentStoreDescription(url: directory
            .appendingPathComponent("Malysh-\(storeName).sqlite"))
        description.shouldAddStoreAsynchronously = false
        old.persistentStoreDescriptions = [description]
        old.loadPersistentStores { _, error in XCTAssertNil(error) }
        let babyObject = NSEntityDescription.insertNewObject(forEntityName: "BabyRecord", into: old.viewContext)
        babyObject.setValue(baby.id, forKey: "id")
        babyObject.setValue(baby.name, forKey: "name")
        babyObject.setValue(baby.birthDate, forKey: "birthDate")
        var legacyJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(baby)) as? [String: Any])
        legacyJSON.removeValue(forKey: "birthDateConfirmed")
        legacyJSON.removeValue(forKey: "birthDay")
        try babyObject.setValue(JSONSerialization.data(withJSONObject: legacyJSON), forKey: "payload")
        let eventObject = NSEntityDescription.insertNewObject(forEntityName: "EventRecord", into: old.viewContext)
        eventObject.setValue(event.id, forKey: "id")
        eventObject.setValue(event.babyID, forKey: "babyID")
        eventObject.setValue(event.start, forKey: "start")
        eventObject.setValue(event.modifiedAt, forKey: "modifiedAt")
        try eventObject.setValue(JSONEncoder().encode(event), forKey: "payload")
        eventObject.setValue(babyObject, forKey: "baby")
        let photo = BabyPhoto(babyID: baby.id, capturedAt: Date(), addedBy: "parent", pixelWidth: 1, pixelHeight: 1)
        let measurement = ChildMeasurement(babyID: baby.id, type: .height, value: 52.5)
        if modelName == "MalyshV4" {
            let photoObject = NSEntityDescription.insertNewObject(forEntityName: "PhotoRecord", into: old.viewContext)
            photoObject.setValue(photo.id, forKey: "id")
            photoObject.setValue(baby.id, forKey: "babyID")
            photoObject.setValue(photo.capturedAt, forKey: "capturedAt")
            try photoObject.setValue(JSONEncoder().encode(photo), forKey: "payload")
            photoObject.setValue(Data([42]), forKey: "imageData")
            photoObject.setValue(babyObject, forKey: "baby")
            let measureObject = NSEntityDescription.insertNewObject(
                forEntityName: "MeasurementRecord", into: old.viewContext
            )
            measureObject.setValue(measurement.id, forKey: "id")
            measureObject.setValue(baby.id, forKey: "babyID")
            measureObject.setValue(measurement.measuredAt, forKey: "measuredAt")
            measureObject.setValue(measurement.modifiedAt, forKey: "modifiedAt")
            try measureObject.setValue(JSONEncoder().encode(measurement), forKey: "payload")
            measureObject.setValue(babyObject, forKey: "baby")
        }
        try old.viewContext.save()
        old.viewContext.reset()
        for store in old.persistentStoreCoordinator
            .persistentStores
        {
            try old.persistentStoreCoordinator.remove(store)
        }

        let current = Persistence(directory: directory)
        try await current.load()
        XCTAssertEqual(try current.babies(), [baby])
        XCTAssertEqual(try current.events(babyID: baby.id), [event])
        let migratedBaby = try XCTUnwrap(current.babyObject(id: baby.id))
        XCTAssertEqual(
            migratedBaby.objectID.persistentStore,
            storeName == "private" ? current.privateStore : current.sharedStore
        )
        XCTAssertNil(migratedBaby.value(forKey: "birthMeasurementsCompleted"))
        let related = try XCTUnwrap(migratedBaby.value(forKey: "events") as? Set<NSManagedObject>)
        XCTAssertEqual(related.count, 1)
        XCTAssertEqual((related.first?.value(forKey: "schemaVersion") as? NSNumber)?.intValue, 1)
        var updated = event
        updated.volumeML = 150
        try current.saveEvent(updated)
        XCTAssertEqual(try current.events(babyID: baby.id), [updated])
        if modelName == "MalyshV4" {
            XCTAssertEqual(try current.photos(babyID: baby.id), [photo])
            XCTAssertEqual(try current.photoData(id: photo.id), Data([42]))
            XCTAssertEqual(try current.measurements(babyID: baby.id), [measurement])
        }
    }

    func testMeasurementsSurviveDiskReopenWithMetadataAndOrder() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let baby = Baby(name: "Диск")
        let date = Date().addingTimeInterval(-100)
        let first = ChildMeasurement(babyID: baby.id, type: .weight, measuredAt: date,
                                     value: 3500.5, createdAt: date, modifiedAt: date, note: "Заметка")
        let second = ChildMeasurement(babyID: baby.id, type: .headCircumference,
                                      measuredAt: date.addingTimeInterval(10), value: 35)
        let initial = Persistence(directory: directory)
        try await initial.load()
        try initial.saveBaby(baby)
        try initial.saveMeasurement(first)
        try initial.saveMeasurement(second)
        for store in initial.container.persistentStoreCoordinator.persistentStores {
            try initial.container.persistentStoreCoordinator.remove(store)
        }
        let reopened = Persistence(directory: directory)
        try await reopened.load()
        XCTAssertEqual(try reopened.measurements(babyID: baby.id), [second, first])
        let root = try XCTUnwrap(reopened.babyObject(id: baby.id))
        XCTAssertEqual((root.value(forKey: "measurements") as? Set<NSManagedObject>)?.count, 2)
    }

    func testBirthMeasurementUsesSharedStoreAndCompletionSurvivesPayloadReplacementAndDeletion() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory)
        try await persistence.load()
        let date = Calendar.current.startOfDay(for: Date())
        let baby = Baby(name: "Общий", birthDate: date, birthDateConfirmed: true)
        let context = persistence.container.viewContext
        let root = NSEntityDescription.insertNewObject(forEntityName: "BabyRecord", into: context)
        try context.assign(root, to: XCTUnwrap(persistence.sharedStore))
        root.setValue(baby.id, forKey: "id")
        root.setValue(baby.name, forKey: "name")
        root.setValue(baby.birthDate, forKey: "birthDate")
        try root.setValue(JSONEncoder().encode(baby), forKey: "payload")
        try context.save()
        let measurement = ChildMeasurement(babyID: baby.id, type: .height, measuredAt: date, value: 52)
        try persistence.saveChildProfile(baby, initialMeasurements: [measurement])
        let records = try XCTUnwrap(root.value(forKey: "measurements") as? Set<NSManagedObject>)
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?.objectID.persistentStore, persistence.sharedStore)
        XCTAssertEqual(try persistence.measurements(babyID: baby.id), [measurement])

        // Simulate an older app's incoming profile payload, which has no completion field.
        var renamed = baby
        renamed.name = "Имя второго родителя"
        root.setValue(renamed.name, forKey: "name")
        try root.setValue(JSONEncoder().encode(renamed), forKey: "payload")
        try context.save()
        var edited = measurement
        edited.value = 53
        try persistence.saveMeasurement(edited)
        XCTAssertEqual(try persistence.measurements(babyID: baby.id), [edited])
        try persistence.deleteMeasurement(id: measurement.id)
        for store in persistence.container.persistentStoreCoordinator.persistentStores {
            try persistence.container.persistentStoreCoordinator.remove(store)
        }
        let reopened = Persistence(directory: directory)
        try await reopened.load()
        let reloaded = try XCTUnwrap(reopened.babies().first)
        XCTAssertEqual(reloaded.name, renamed.name)
        XCTAssertTrue(reloaded.birthMeasurementsCompleted)
        XCTAssertTrue(try reopened.measurements(babyID: baby.id).isEmpty)
    }

    func testBirthMeasurementsRollBackProfileAndMeasurementsOnStoreSaveFailure() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory)
        try await persistence.load()
        let date = Calendar.current.startOfDay(for: Date())
        let original = Baby(name: "До сохранения")
        try persistence.saveBaby(original)
        let updated = Baby(id: original.id, name: "После сохранения", birthDate: date, birthDateConfirmed: true)
        let measurements = [
            ChildMeasurement(babyID: original.id, type: .height, measuredAt: date, value: 52),
            ChildMeasurement(babyID: original.id, type: .weight, measuredAt: date, value: 3500),
        ]
        let store = try XCTUnwrap(persistence.privateStore)
        store.isReadOnly = true
        XCTAssertThrowsError(try persistence.saveChildProfile(updated, initialMeasurements: measurements))
        store.isReadOnly = false
        XCTAssertEqual(try persistence.babies(), [original])
        XCTAssertTrue(try persistence.measurements(babyID: original.id).isEmpty)
        XCTAssertFalse(persistence.container.viewContext.hasChanges)

        try persistence.saveChildProfile(updated, initialMeasurements: measurements)
        XCTAssertTrue(try XCTUnwrap(persistence.babies().first).birthMeasurementsCompleted)
        XCTAssertEqual(try Set(persistence.measurements(babyID: original.id).map(\.id)), Set(measurements.map(\.id)))
    }

    func testDiskReloadUpdateDeleteAndRelationship() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let baby = Baby(name: "Тест")
        let original = CareEvent(
            babyID: baby.id, kind: .diaper, diaperType: .mixed,
            stoolDetails: .init(color: .mustard, consistency: .loose, containsBlood: true)
        )
        do {
            let persistence = Persistence(directory: directory)
            try await persistence.load()
            try persistence.saveBaby(baby)
            try persistence.saveEvent(original)
            let root = try XCTUnwrap(persistence.babyObject(id: baby.id))
            let related = try XCTUnwrap(root.value(forKey: "events") as? Set<NSManagedObject>)
            XCTAssertEqual(related.count, 1)
            XCTAssertEqual(related.first?.objectID.persistentStore, root.objectID.persistentStore)
            for store in persistence.container.persistentStoreCoordinator.persistentStores {
                try persistence.container.persistentStoreCoordinator.remove(store)
            }
        }
        let reloaded = Persistence(directory: directory)
        try await reloaded.load()
        XCTAssertEqual(try reloaded.babies(), [baby])
        let stored = try reloaded.events(babyID: baby.id)
        XCTAssertEqual(stored, [original])
        let mixed = DailyStatistics(events: stored, day: original.start)
        XCTAssertEqual(mixed.wetDiapers, 1)
        XCTAssertEqual(mixed.dirtyDiapers, 1)

        var changed = original
        changed.diaperType = .wet
        XCTAssertNil(changed.stoolDetails)
        try reloaded.saveEvent(changed)
        let updated = try reloaded.events(babyID: baby.id)
        XCTAssertEqual(updated, [changed])
        let wet = DailyStatistics(events: updated, day: original.start)
        XCTAssertEqual(wet.wetDiapers, 1)
        XCTAssertEqual(wet.dirtyDiapers, 0)
        try reloaded.deleteEvent(id: changed.id)
        XCTAssertTrue(try reloaded.events(babyID: baby.id).isEmpty)
        XCTAssertEqual(try reloaded.babies(), [baby])
    }

    // SO: A newer value must not break payload decoding; an older writer has no
    // way to retain a field its Codable model does not know about.
    func testStoolDetailsPayloadCompatibilityAcrossClientVersions() throws {
        struct LegacyDiaperPayload: Codable {
            let id: UUID
            let babyID: UUID
            let start: Date
            let createdAt: Date
            let modifiedAt: Date
            let kind: EventKind
            let side: BreastSide
            let leftSeconds: TimeInterval
            let rightSeconds: TimeInterval
            let volumeML: Int
            let bottleType: BottleType
            let diaperType: DiaperType
            let note: String
        }

        let date = Date(timeIntervalSince1970: 1_704_067_200)
        let legacy = LegacyDiaperPayload(
            id: UUID(), babyID: UUID(), start: date, createdAt: date, modifiedAt: date,
            kind: .diaper, side: .left, leftSeconds: 0, rightSeconds: 0,
            volumeML: 60, bottleType: .formula, diaperType: .mixed, note: "Заметка"
        )
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let oldJSON = try encoder.encode(legacy)
        let oldEvent = try decoder.decode(CareEvent.self, from: oldJSON)
        XCTAssertNil(oldEvent.stoolDetails)

        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: oldJSON) as? [String: Any])
        payload["stoolDetails"] = ["color": "future-color", "consistency": "future-consistency", "containsBlood": false]
        let futureJSON = try JSONSerialization.data(withJSONObject: payload)
        let futureEvent = try decoder.decode(CareEvent.self, from: futureJSON)
        XCTAssertEqual(futureEvent.stoolDetails, .init(
            color: .unknown("future-color"), consistency: .unknown("future-consistency"), containsBlood: false
        ))
        XCTAssertEqual(try decoder.decode(CareEvent.self, from: encoder.encode(futureEvent)), futureEvent)

        let readByOldClient = try decoder.decode(LegacyDiaperPayload.self, from: futureJSON)
        let rewrittenByOldClient = try encoder.encode(readByOldClient)
        XCTAssertEqual(try decoder.decode(CareEvent.self, from: rewrittenByOldClient), oldEvent)

        // FR: the reminder exclusion is stored only while set, under its wire key and only on a
        // feed: an unflagged payload gains no key, another kind ignores the flag, and an old
        // reader still decodes the record, but drops the flag on rewrite.
        func keys(_ data: Data) throws -> Set<String> {
            try Set(XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any]).keys)
        }

        let bottle = CareEvent(babyID: UUID(), kind: .bottle, start: date)
        let bottleJSON = try encoder.encode(bottle)
        XCTAssertFalse(bottle.excludedFromReminders)
        var snack = bottle
        snack.excludedFromReminders = true
        let snackJSON = try encoder.encode(snack)
        XCTAssertEqual(try decoder.decode(CareEvent.self, from: snackJSON), snack)
        XCTAssertTrue(try keys(snackJSON).contains("excludedFromReminders"))

        snack.excludedFromReminders = false
        let clearedJSON = try encoder.encode(snack)
        XCTAssertEqual(try decoder.decode(CareEvent.self, from: clearedJSON), bottle)
        XCTAssertEqual(try keys(clearedJSON), try keys(bottleJSON))

        var explicitFalse = try XCTUnwrap(JSONSerialization.jsonObject(with: bottleJSON) as? [String: Any])
        explicitFalse["excludedFromReminders"] = false
        let explicitFalseJSON = try JSONSerialization.data(withJSONObject: explicitFalse)
        XCTAssertEqual(try decoder.decode(CareEvent.self, from: explicitFalseJSON), bottle)

        // The flag belongs to feeds only: a diaper ignores it in memory and on the wire.
        var diaper = oldEvent
        diaper.excludedFromReminders = true
        XCTAssertEqual(diaper, oldEvent)
        var flaggedDiaper = try XCTUnwrap(JSONSerialization.jsonObject(with: oldJSON) as? [String: Any])
        flaggedDiaper["excludedFromReminders"] = true
        let flaggedDiaperJSON = try JSONSerialization.data(withJSONObject: flaggedDiaper)
        let decodedDiaper = try decoder.decode(CareEvent.self, from: flaggedDiaperJSON)
        XCTAssertEqual(decodedDiaper, oldEvent)
        XCTAssertFalse(try keys(encoder.encode(decodedDiaper)).contains("excludedFromReminders"))

        let snackReadByOldClient = try encoder.encode(decoder.decode(LegacyDiaperPayload.self, from: snackJSON))
        XCTAssertEqual(try decoder.decode(CareEvent.self, from: snackReadByOldClient), bottle)
    }

    func testEncodingFailureRollsBackInsertedAndUpdatedObjects() async throws {
        let persistence = Persistence(inMemory: true)
        try await persistence.load()
        let baby = Baby(name: "Тест")
        try persistence.saveBaby(baby)
        let original = CareEvent(babyID: baby.id, kind: .breast)
        try persistence.saveEvent(original)
        var invalid = original
        invalid.leftSeconds = .nan
        XCTAssertThrowsError(try persistence.saveEvent(invalid))
        XCTAssertEqual(try persistence.events(babyID: baby.id), [original])
        invalid.id = UUID()
        XCTAssertThrowsError(try persistence.saveEvent(invalid))
        XCTAssertEqual(try persistence.events(babyID: baby.id), [original])
        XCTAssertFalse(persistence.container.viewContext.hasChanges)
    }

    // P: indexed scalars must follow the payload through the whole timer lifecycle.
    func testEventScalarsMatchPayloadAcrossTimerLifecycle() async throws {
        let persistence = Persistence(inMemory: true)
        try await persistence.load()
        let baby = Baby(name: "Скаляры")
        try persistence.saveBaby(baby)
        let start = Date().addingTimeInterval(-3600)

        var breast = CareEvent(babyID: baby.id, kind: .breast, start: start)
        try persistence.saveEvent(breast)
        let activeScalars = try rawScalars(id: breast.id, in: persistence)
        XCTAssertEqual(activeScalars.kind, "breast")
        XCTAssertNil(activeScalars.endAt)
        XCTAssertEqual(try Set(persistence.activeEvents(babyID: baby.id).map(\.id)), [breast.id])
        XCTAssertTrue(try persistence.hasActiveEvent(babyID: baby.id, kind: .breast))

        breast.switchSide(at: start.addingTimeInterval(60))
        try persistence.saveEvent(breast)
        XCTAssertNil(try rawScalars(id: breast.id, in: persistence).endAt)

        var sleep = CareEvent(babyID: baby.id, kind: .sleep, start: start)
        try persistence.saveEvent(sleep)
        XCTAssertEqual(try rawScalars(id: sleep.id, in: persistence).kind, "sleep")
        XCTAssertNil(try rawScalars(id: sleep.id, in: persistence).endAt)
        XCTAssertTrue(try persistence.hasActiveEvent(babyID: baby.id, kind: .sleep))
        XCTAssertEqual(try Set(persistence.activeEvents(babyID: baby.id).map(\.id)), [breast.id, sleep.id])

        breast.finish(at: start.addingTimeInterval(120))
        try persistence.saveEvent(breast)
        XCTAssertEqual(try rawScalars(id: breast.id, in: persistence).endAt, breast.end)

        var rescheduled = breast
        rescheduled.end = start.addingTimeInterval(180)
        try persistence.saveEvent(rescheduled)
        XCTAssertEqual(try rawScalars(id: breast.id, in: persistence).endAt, rescheduled.end)

        sleep.finish(at: start.addingTimeInterval(90))
        try persistence.saveEvent(sleep)
        XCTAssertEqual(try rawScalars(id: sleep.id, in: persistence).endAt, sleep.end)
        XCTAssertTrue(try persistence.activeEvents(babyID: baby.id).isEmpty)
        XCTAssertFalse(try persistence.hasActiveEvent(babyID: baby.id, kind: .breast))

        // Point events, including a legacy payload without `end`, end at their start.
        let bottle = CareEvent(babyID: baby.id, kind: .bottle, start: start, volumeML: 90)
        try persistence.saveEvent(bottle)
        let bottleScalars = try rawScalars(id: bottle.id, in: persistence)
        XCTAssertEqual(bottleScalars.kind, "bottle")
        XCTAssertEqual(bottleScalars.endAt, bottle.start)

        var movedBottle = bottle
        movedBottle.start = start.addingTimeInterval(-240)
        try persistence.saveEvent(movedBottle)
        XCTAssertEqual(try rawScalars(id: bottle.id, in: persistence).endAt, movedBottle.start)

        // A legacy point event with a non-nil end still projects to its start.
        let legacyBottle = CareEvent(babyID: baby.id, kind: .bottle, start: start,
                                     end: start.addingTimeInterval(300), volumeML: 90)
        try persistence.saveEvent(legacyBottle)
        XCTAssertEqual(try rawScalars(id: legacyBottle.id, in: persistence).endAt, legacyBottle.start)

        let diaper = CareEvent(babyID: baby.id, kind: .diaper, start: start, end: start)
        try persistence.saveEvent(diaper)
        let diaperScalars = try rawScalars(id: diaper.id, in: persistence)
        XCTAssertEqual(diaperScalars.kind, "diaper")
        XCTAssertEqual(diaperScalars.endAt, diaper.start)
        XCTAssertTrue(try persistence.activeEvents(babyID: baby.id).isEmpty)

        // An old client rewrites only the payload of the finished breast: the
        // stale scalars hide the reactivated timer from the indexed query.
        var activeAgain = rescheduled
        activeAgain.end = nil
        let context = persistence.container.viewContext
        let request = NSFetchRequest<NSManagedObject>(entityName: "EventRecord")
        request.predicate = NSPredicate(format: "id == %@", rescheduled.id as NSUUID)
        let row = try XCTUnwrap(context.fetch(request).first)
        try row.setValue(JSONEncoder().encode(activeAgain), forKey: "payload")
        try context.save()
        XCTAssertEqual(try rawScalars(id: rescheduled.id, in: persistence).endAt, rescheduled.end)
        XCTAssertFalse(try persistence.hasActiveEvent(babyID: baby.id, kind: .breast))

        // The reader reports the mismatch; the repair pass restores the index.
        let reader = try XCTUnwrap(persistence.diaryReader)
        let snapshot = try await reader.bootstrap()
        XCTAssertTrue(snapshot.scalarRepairIDs.contains(rescheduled.id))
        let repairedRows = try await persistence.reconcileEventScalars(ids: snapshot.scalarRepairIDs)
        XCTAssertEqual(repairedRows, 1)
        XCTAssertNil(try rawScalars(id: rescheduled.id, in: persistence).endAt)
        XCTAssertTrue(try persistence.hasActiveEvent(babyID: baby.id, kind: .breast))
    }

    // P: V5 rows migrate payload-only, the AppStore-triggered backfill indexes
    // them, mixed versions fall back, and read-only shared rows stay payload-only.
    func testLightweightMigrationFromV5BackfillsEventScalarIndex() async throws {
        try await verifyScalarBackfillMigration()
        try await verifyReadOnlySharedMigrationSkipsBackfill()
    }

    // P: the indexed lookup must not decode payloads of unrelated events.
    func testActiveTimerLookupIgnoresUnrelatedCorruptPayload() async throws {
        let persistence = Persistence(inMemory: true)
        try await persistence.load()
        let baby = Baby(name: "Индекс")
        try persistence.saveBaby(baby)
        let start = Date().addingTimeInterval(-3600)
        let breast = CareEvent(babyID: baby.id, kind: .breast, start: start)
        try persistence.saveEvent(breast)
        var bottles: [CareEvent] = []
        for index in 0 ..< 20 {
            let date = start.addingTimeInterval(TimeInterval(-index * 60))
            let bottle = CareEvent(babyID: baby.id, kind: .bottle, start: date, end: date, volumeML: 60)
            bottles.append(bottle)
            try persistence.saveEvent(bottle)
        }
        let context = persistence.container.viewContext
        let request = NSFetchRequest<NSManagedObject>(entityName: "EventRecord")
        request.predicate = NSPredicate(format: "id == %@", bottles[0].id as NSUUID)
        let row = try XCTUnwrap(context.fetch(request).first)
        row.setValue(Data("not JSON".utf8), forKey: "payload")
        try context.save()

        XCTAssertTrue(try persistence.hasActiveEvent(babyID: baby.id, kind: .breast))
        XCTAssertEqual(try persistence.activeEvents(babyID: baby.id).map(\.id), [breast.id])
    }

    private func verifyScalarBackfillMigration() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let baby = Baby(name: "До обновления")
        let start = Date().addingTimeInterval(-600)
        let active = CareEvent(babyID: baby.id, kind: .breast, start: start)
        let finishedAt = start.addingTimeInterval(-300)
        let finished = CareEvent(babyID: baby.id, kind: .bottle, start: finishedAt, end: finishedAt, volumeML: 120)
        try insertV5Rows(baby: baby, events: [active, finished], storeName: "private", directory: directory)

        let current = Persistence(directory: directory)
        try await current.load()
        XCTAssertEqual(try current.babies(), [baby])
        XCTAssertEqual(try Set(current.events(babyID: baby.id).map(\.id)), Set([active.id, finished.id]))
        XCTAssertEqual(try current.babyObject(id: baby.id)?.objectID.persistentStore, current.privateStore)
        // Lightweight migration leaves legacy rows payload-only before any backfill.
        XCTAssertNil(try rawScalars(id: active.id, in: current).kind)
        XCTAssertNil(try rawScalars(id: finished.id, in: current).endAt)
        // The unindexed fallback still finds the active timer without scanning other diaries.
        XCTAssertEqual(try current.activeEvents(babyID: baby.id).map(\.id), [active.id])

        // The AppStore schedules the background pass after load; it indexes both legacy rows.
        let store = AppStore(persistence: current)
        await store.load(checkCloudAccount: false)
        await store.flushEventScalarBackfill()
        let activeScalars = try rawScalars(id: active.id, in: current)
        XCTAssertEqual(activeScalars.kind, "breast")
        XCTAssertNil(activeScalars.endAt)
        let finishedScalars = try rawScalars(id: finished.id, in: current)
        XCTAssertEqual(finishedScalars.kind, "bottle")
        XCTAssertEqual(finishedScalars.endAt, finished.start)
        // The payload stays the source of truth and decodes unchanged after indexing.
        XCTAssertEqual(try Set(current.events(babyID: baby.id).map(\.id)), Set([active.id, finished.id]))
        XCTAssertEqual(try current.activeEvents(babyID: baby.id).map(\.id), [active.id])
        let directRows = try await current.backfillEventScalars()
        XCTAssertEqual(directRows, 0)

        // A late payload-only row from an old app version is served by the fallback, then indexed.
        let late = CareEvent(babyID: baby.id, kind: .sleep, start: start.addingTimeInterval(-60))
        let babyObject = try XCTUnwrap(current.babyObject(id: baby.id))
        let context = current.container.viewContext
        let row = NSEntityDescription.insertNewObject(forEntityName: "EventRecord", into: context)
        try context.assign(row, to: XCTUnwrap(babyObject.objectID.persistentStore))
        row.setValue(late.id, forKey: "id")
        row.setValue(late.babyID, forKey: "babyID")
        row.setValue(late.start, forKey: "start")
        row.setValue(late.modifiedAt, forKey: "modifiedAt")
        try row.setValue(JSONEncoder().encode(late), forKey: "payload")
        row.setValue(babyObject, forKey: "baby")
        try context.save()
        XCTAssertEqual(try Set(current.activeEvents(babyID: baby.id).map(\.id)), Set([active.id, late.id]))
        let lateRows = try await current.backfillEventScalars()
        XCTAssertEqual(lateRows, 1)
        let lateScalars = try rawScalars(id: late.id, in: current)
        XCTAssertEqual(lateScalars.kind, "sleep")
        XCTAssertNil(lateScalars.endAt)
        let finalRows = try await current.backfillEventScalars()
        XCTAssertEqual(finalRows, 0)
    }

    /// A cached shared diary without iCloud is read-only for the app: the pass
    /// must skip its rows instead of writing an export CloudKit would reject.
    private func verifyReadOnlySharedMigrationSkipsBackfill() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let baby = Baby(name: "Общий до обновления")
        let active = CareEvent(babyID: baby.id, kind: .breast, start: Date().addingTimeInterval(-600))
        try insertV5Rows(baby: baby, events: [active], storeName: "shared", directory: directory)

        let current = Persistence(directory: directory)
        try await current.load()
        XCTAssertEqual(try current.babies(), [baby])
        XCTAssertEqual(try current.events(babyID: baby.id), [active])
        XCTAssertEqual(try current.babyObject(id: baby.id)?.objectID.persistentStore, current.sharedStore)
        XCTAssertNil(try rawScalars(id: active.id, in: current).kind)

        let skippedRows = try await current.backfillEventScalars()
        XCTAssertEqual(skippedRows, 0)
        XCTAssertNil(try rawScalars(id: active.id, in: current).kind)
        // The payload-only fallback still serves the active timer of the read-only diary.
        XCTAssertEqual(try current.activeEvents(babyID: baby.id).map(\.id), [active.id])
        // The predicate-level exclusion keeps re-runs no-ops instead of growing per-run lists.
        let rerunRows = try await current.backfillEventScalars()
        XCTAssertEqual(rerunRows, 0)
        XCTAssertEqual(try current.activeEvents(babyID: baby.id).map(\.id), [active.id])
    }

    private func insertV5Rows(baby: Baby, events: [CareEvent], storeName: String, directory: URL) throws {
        let modelDirectory = try XCTUnwrap(Bundle.main.url(forResource: "Malysh", withExtension: "momd"))
        let oldModel =
            try XCTUnwrap(NSManagedObjectModel(contentsOf: modelDirectory.appendingPathComponent("MalyshV5.mom")))
        let old = NSPersistentContainer(name: "Malysh", managedObjectModel: oldModel)
        let description = NSPersistentStoreDescription(url: directory
            .appendingPathComponent("Malysh-\(storeName).sqlite"))
        description.shouldAddStoreAsynchronously = false
        old.persistentStoreDescriptions = [description]
        old.loadPersistentStores { _, error in XCTAssertNil(error) }
        let babyObject = NSEntityDescription.insertNewObject(forEntityName: "BabyRecord", into: old.viewContext)
        babyObject.setValue(baby.id, forKey: "id")
        babyObject.setValue(baby.name, forKey: "name")
        babyObject.setValue(baby.birthDate, forKey: "birthDate")
        try babyObject.setValue(JSONEncoder().encode(baby), forKey: "payload")
        for event in events {
            let eventObject = NSEntityDescription.insertNewObject(forEntityName: "EventRecord", into: old.viewContext)
            eventObject.setValue(event.id, forKey: "id")
            eventObject.setValue(event.babyID, forKey: "babyID")
            eventObject.setValue(event.start, forKey: "start")
            eventObject.setValue(event.modifiedAt, forKey: "modifiedAt")
            try eventObject.setValue(JSONEncoder().encode(event), forKey: "payload")
            eventObject.setValue(babyObject, forKey: "baby")
        }
        try old.viewContext.save()
        old.viewContext.reset()
        for store in old.persistentStoreCoordinator
            .persistentStores
        {
            try old.persistentStoreCoordinator.remove(store)
        }
    }

    private func rawScalars(id: UUID, in persistence: Persistence) throws -> (kind: String?, endAt: Date?) {
        let request = NSFetchRequest<NSManagedObject>(entityName: "EventRecord")
        request.predicate = NSPredicate(format: "id == %@", id as NSUUID)
        // Read committed store state: the view context does not refresh a row it
        // inserted itself after another context updates that row.
        let context = persistence.container.newBackgroundContext()
        return try context.performAndWait {
            let row = try context.fetch(request).first
            return (kind: row?.value(forKey: "kind") as? String, endAt: row?.value(forKey: "endAt") as? Date)
        }
    }
}
