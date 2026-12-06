import CoreData
@testable import Malysh
import XCTest

@MainActor
final class AppStoreTests: XCTestCase {
    private func insertSharedBaby(_ baby: Baby, persistence: Persistence) throws {
        let context = persistence.container.viewContext
        let object = NSEntityDescription.insertNewObject(forEntityName: "BabyRecord", into: context)
        try context.assign(object, to: XCTUnwrap(persistence.sharedStore))
        object.setValue(baby.id, forKey: "id")
        object.setValue(baby.name, forKey: "name")
        object.setValue(baby.birthDate, forKey: "birthDate")
        try object.setValue(JSONEncoder().encode(baby), forKey: "payload")
        try context.save()
    }

    func testFirstDiaryCreationIsExplicitAndKeepsItsIdentityAcrossRelaunch() async throws {
        let today = Date()
        for birthday in [nil, today] {
            let persistence = Persistence(inMemory: true)
            let store = AppStore(persistence: persistence)
            XCTAssertEqual(store.launchState, .loading)
            await store.load()
            try store.reload()
            XCTAssertEqual(store.launchState, .welcome)
            XCTAssertTrue(try persistence.babies().isEmpty)
            XCTAssertThrowsError(try store.createFirstDiary(name: "", birthDate: today.addingTimeInterval(172_800)))

            try store.createFirstDiary(name: "  Малыш  ", birthDate: birthday)
            let created = try XCTUnwrap(store.baby)
            XCTAssertEqual(store.launchState, .diary)
            XCTAssertEqual(created.name, "Малыш")
            XCTAssertEqual(created.birthDateConfirmed, birthday != nil)
            XCTAssertEqual(created.birthDay, birthday.map { CivilDay(date: $0) })
            XCTAssertEqual(store.inviteSuggestionID, created.id)
            XCTAssertTrue(store.measurements.isEmpty)

            try store.createFirstDiary(name: "Повторное нажатие", birthDate: nil)
            try insertSharedBaby(Baby(name: "Другой дневник"), persistence: persistence)
            let reopened = AppStore(persistence: persistence)
            await reopened.load()
            XCTAssertEqual(reopened.launchState, .diary)
            XCTAssertEqual(reopened.baby?.id, created.id)
            XCTAssertTrue(reopened.visibleBabies.contains { $0.id == created.id })
            XCTAssertTrue(reopened.redundantBabies.isEmpty)
            XCTAssertEqual(try persistence.babies().count, 2)
        }
    }

    func testDelayedSharedDiaryArrivalAndRelaunchDoNotSeedPrivateStore() async throws {
        let persistence = Persistence(inMemory: true)
        let store = AppStore(persistence: persistence)
        await store.load()
        try store.reload()
        XCTAssertNil(store.baby)
        XCTAssertThrowsError(try store.recordWidgetAction(.wetDiaper, babyID: UUID(), commandID: UUID()))
        XCTAssertTrue(try persistence.babies().isEmpty)

        // Simulate delayed rows in the shared Core Data store; no CloudKit call.
        let shared = Baby(name: "Семейный малыш")
        try insertSharedBaby(shared, persistence: persistence)
        try store.reload()
        XCTAssertEqual(store.launchState, .diary)
        XCTAssertTrue(store.isSharedDiary)
        XCTAssertEqual(store.baby?.id, shared.id)
        XCTAssertEqual(try persistence.babies(), [shared])

        let relaunched = AppStore(persistence: persistence)
        await relaunched.load()
        XCTAssertEqual(relaunched.launchState, .diary)
        XCTAssertEqual(relaunched.baby?.id, shared.id)
        XCTAssertEqual(try persistence.babies(), [shared])
    }

    func testDiaryDeletionAndResetRemoveContentsWithoutReseeding() async throws {
        let persistence = Persistence(inMemory: true)
        let store = AppStore(persistence: persistence)
        try await persistence.load()
        try persistence.saveBaby(Baby(name: "Малыш"))
        await store.load()
        let starter = try XCTUnwrap(store.baby)
        let named = Baby(name: "Тестовый")
        try persistence.saveBaby(named)
        let event = CareEvent(babyID: starter.id, kind: .diaper, end: Date(), diaperType: .wet)
        try persistence.saveEvent(event)
        let photo = BabyPhoto(babyID: named.id, capturedAt: Date(), addedBy: "owner", pixelWidth: 20, pixelHeight: 30)
        try persistence.savePhoto(photo, imageData: Data([1]), thumbnailData: Data([2]))
        let measurement = ChildMeasurement(babyID: named.id, type: .weight, measuredAt: Date(), value: 4)
        try persistence.saveMeasurement(measurement)
        try store.reload()
        store.select(named.id)

        try await store.removeDiaries(.one(named.id, invited: false))
        XCTAssertEqual(store.selectedID, starter.id)
        XCTAssertEqual(store.events.map(\.id), [event.id])
        XCTAssertNil(try persistence.photoData(id: photo.id))
        XCTAssertTrue(try persistence.measurements(babyID: named.id).isEmpty)

        try await store.removeDiaries(.all)
        XCTAssertNil(store.baby)
        XCTAssertTrue(try persistence.babies().isEmpty)
        let relaunched = AppStore(persistence: persistence)
        await relaunched.load()
        XCTAssertEqual(relaunched.launchState, .welcome)
        XCTAssertTrue(try persistence.babies().isEmpty)
        XCTAssertTrue(try persistence.events(babyID: starter.id).isEmpty)
        XCTAssertTrue(store.events.isEmpty)

        try store.createFirstDiary(name: "Новый дневник", birthDate: nil)
        let replacement = try XCTUnwrap(store.baby)
        // L/W: a failed diary switch must not show the old diary under a different child.
        store.diaper(.wet)
        let eventsBeforeFailure = store.events
        let preferenceBeforeFailure = UserDefaults.standard.string(forKey: "selectedBaby")
        for persistentStore in persistence.container.persistentStoreCoordinator.persistentStores {
            try persistence.container.persistentStoreCoordinator.remove(persistentStore)
        }
        XCTAssertThrowsError(try store.selectAndReload(UUID()))
        XCTAssertEqual(store.selectedID, replacement.id)
        XCTAssertEqual(store.baby?.id, replacement.id)
        XCTAssertEqual(store.events, eventsBeforeFailure)
        XCTAssertEqual(UserDefaults.standard.string(forKey: "selectedBaby"), preferenceBeforeFailure)
    }

    func testObservationPreferencesSurviveReloadAndStayWithTheirDiary() async throws {
        let suite = "CareObservationTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let persistence = Persistence(inMemory: true)
        let store = AppStore(persistence: persistence, careObservationDefaults: defaults)
        await store.load()
        try store.createFirstDiary(name: "Первый дневник", birthDate: nil)
        let first = try XCTUnwrap(store.baby)
        let second = Baby(name: "Второй дневник")
        try persistence.saveBaby(second)

        store.setCareObservationsEnabled(true)
        store.setCareObservationCoverage(.all, for: .breast)
        let calendar = store.careObservationCalendar
        let today = calendar.startOfDay(for: Date())
        var yesterdayEvent: CareEvent?
        for offset in 1 ... 16 {
            let day = try XCTUnwrap(calendar.date(byAdding: .day, value: -offset, to: today))
            let lastHour = offset <= 2 ? 12 : (offset == 3 ? 11 : 10)
            for hour in 7 ... lastHour {
                let start = try XCTUnwrap(calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day))
                let event = CareEvent(babyID: first.id, kind: .breast, start: start, end: start.addingTimeInterval(300))
                try persistence.saveEvent(event)
                if offset == 1 {
                    yesterdayEvent = event
                }
            }
        }
        // The import/reload path picks up changes made directly in Core Data.
        try store.reload()
        let observation = try XCTUnwrap(store.careObservationSnapshot.active.first)
        let yesterday = CivilDay(date: observation.lastDay, timeZone: calendar.timeZone)
        store.setCareObservationMissing(true, day: yesterday, category: .breast)
        XCTAssertTrue(store.careObservationSnapshot.active.isEmpty)
        try store.selectAndReload(second.id)
        XCTAssertFalse(store.careObservationPreferences.isEnabled)
        XCTAssertTrue(store.careObservationSnapshot.active.isEmpty)

        let reopened = AppStore(persistence: persistence, careObservationDefaults: defaults)
        await reopened.load()
        try reopened.selectAndReload(first.id)
        XCTAssertTrue(reopened.careObservationPreferences.isEnabled)
        XCTAssertTrue(reopened.careObservationPreferences.isMissing(yesterday, category: .breast))
        XCTAssertTrue(reopened.careObservationSnapshot.active.isEmpty)
        reopened.setCareObservationMissing(false, day: yesterday, category: .breast)
        XCTAssertEqual(reopened.careObservationSnapshot.active.first?.id, observation.id)
        try reopened.delete(XCTUnwrap(yesterdayEvent))
        XCTAssertTrue(reopened.careObservationSnapshot.active.isEmpty)

        try reopened.save(XCTUnwrap(yesterdayEvent))
        try reopened.hideCareObservation(XCTUnwrap(reopened.careObservationSnapshot.active.first))
        let backfill = try XCTUnwrap(calendar.date(byAdding: .day, value: -3, to: today)).addingTimeInterval(7200)
        try reopened.save(CareEvent(
            babyID: first.id,
            kind: .breast,
            start: backfill,
            end: backfill.addingTimeInterval(300)
        ))
        let backfilled = CareObservationDetector.evaluate(events: reopened.events, babyID: first.id, now: Date(),
                                                          calendar: calendar)
        XCTAssertNotEqual(try XCTUnwrap(backfilled.observations.first).id, observation.id)
        XCTAssertTrue(reopened.careObservationSnapshot.active.isEmpty)

        try await reopened.removeDiaries(.one(first.id, invited: false))
        try persistence.saveBaby(first)
        try reopened.selectAndReload(first.id)
        XCTAssertFalse(reopened.careObservationPreferences.isEnabled)
    }

    func testOfflineResetAndRemovalPreserveInvitedDiaryAndOwnedData() async throws {
        let persistence = Persistence(inMemory: true)
        let store = AppStore(persistence: persistence)
        await store.load()
        let owned = Baby(name: "Личный")
        try persistence.saveBaby(owned)
        let invited = Baby(name: "Семейный")
        try insertSharedBaby(invited, persistence: persistence)
        let event = CareEvent(babyID: invited.id, kind: .diaper, end: Date(), diaperType: .wet)
        try persistence.saveEvent(event)
        try store.reload()

        for removal in [AppStore.DiaryRemoval.one(invited.id, invited: false), .one(invited.id, invited: true), .all] {
            do {
                try await store.removeDiaries(removal)
                XCTFail("Удаление чужого дневника без iCloud должно быть заблокировано")
            } catch is Persistence.Failure {}
        }
        XCTAssertEqual(Set(store.babies.map(\.id)), [owned.id, invited.id])
        XCTAssertEqual(try persistence.events(babyID: invited.id).map(\.id), [event.id])
    }

    func testSharedDiaryHidesRedundantDefaultWithoutDeletingRecordsUntilConfirmedAndRestoresAfterLeaving() async throws {
        let previous = UserDefaults.standard.object(forKey: "selectedBaby")
        defer { UserDefaults.standard.set(previous, forKey: "selectedBaby") }
        let persistence = Persistence(inMemory: true)
        let store = AppStore(persistence: persistence)
        try await persistence.load()
        try persistence.saveBaby(Baby(name: "Малыш"))
        await store.load()
        let local = try XCTUnwrap(store.baby)
        store.diaper(.mixed)
        let originalEvents = try persistence.events(babyID: local.id)
        XCTAssertEqual(originalEvents.count, 1)
        let emptyLegacy = Baby(name: "Малыш")
        try persistence.saveBaby(emptyLegacy)
        let namedLocal = Baby(name: "Личный малыш")
        try persistence.saveBaby(namedLocal)
        let shared = Baby(name: "Семейный малыш")
        try insertSharedBaby(shared, persistence: persistence)
        try store.reload()
        XCTAssertEqual(Set(store.visibleBabies.map(\.id)), [namedLocal.id, shared.id])
        XCTAssertEqual(Set(store.redundantBabies.map(\.id)), [local.id, emptyLegacy.id])
        XCTAssertEqual(try persistence.events(babyID: local.id), originalEvents)
        XCTAssertEqual(store.selectedID, shared.id)
        XCTAssertTrue(store.isSharedDiary)
        XCTAssertEqual(try persistence.events(babyID: local.id), originalEvents)
        XCTAssertEqual(try Set(persistence.babies().map(\.id)), [local.id, emptyLegacy.id, namedLocal.id, shared.id])

        let relaunched = AppStore(persistence: persistence)
        await relaunched.load()
        XCTAssertEqual(relaunched.selectedID, shared.id)
        XCTAssertEqual(Set(relaunched.redundantBabies.map(\.id)), [local.id, emptyLegacy.id])
        XCTAssertEqual(relaunched.visibleBabies.count, 2)
        relaunched.select(namedLocal.id)
        XCTAssertEqual(relaunched.selectedID, namedLocal.id)

        let object = try XCTUnwrap(persistence.babyObject(id: shared.id))
        persistence.container.viewContext.delete(object)
        try persistence.container.viewContext.save()
        try relaunched.reload()
        XCTAssertTrue(relaunched.redundantBabies.isEmpty)
        XCTAssertEqual(Set(relaunched.visibleBabies.map(\.id)), [local.id, emptyLegacy.id, namedLocal.id])
        XCTAssertEqual(try persistence.events(babyID: local.id), originalEvents)
        XCTAssertEqual(try Set(persistence.babies().map(\.id)), [local.id, emptyLegacy.id, namedLocal.id])
    }

    func testConfirmedRedundantDiaryRemovalDeletesOnlyPrivateStarterAndItsEvents() async throws {
        let persistence = Persistence(inMemory: true)
        let store = AppStore(persistence: persistence)
        try await persistence.load()
        try persistence.saveBaby(Baby(name: "Малыш"))
        await store.load()
        let redundant = try XCTUnwrap(store.baby)
        store.diaper(.mixed)
        let named = Baby(name: "Личный малыш")
        try persistence.saveBaby(named)
        let namedEvent = CareEvent(babyID: named.id, kind: .bottle, volumeML: 90)
        try persistence.saveEvent(namedEvent)
        let shared = Baby(name: "Андрей")
        try insertSharedBaby(shared, persistence: persistence)
        let sharedEvent = CareEvent(babyID: shared.id, kind: .diaper)
        try persistence.saveEvent(sharedEvent)
        try store.reload()
        XCTAssertEqual(store.redundantBabies, [redundant])
        XCTAssertEqual(try store.redundantEventCount, 1)
        XCTAssertEqual(try persistence.events(babyID: redundant.id).count, 1)

        try store.removeRedundantDiaries()

        XCTAssertTrue(store.redundantBabies.isEmpty)
        XCTAssertEqual(try store.redundantEventCount, 0)
        XCTAssertNil(try persistence.babyObject(id: redundant.id))
        XCTAssertTrue(try persistence.events(babyID: redundant.id).isEmpty)
        XCTAssertEqual(try persistence.events(babyID: shared.id), [sharedEvent])
        XCTAssertEqual(try persistence.events(babyID: named.id), [namedEvent])
        XCTAssertEqual(try Set(persistence.babies().map(\.id)), [shared.id, named.id])
        try store.removeRedundantDiaries()
        XCTAssertEqual(try persistence.events(babyID: shared.id), [sharedEvent])
    }

    func testSharedImportKeepsCustomizedStarter() async throws {
        enum Customization: CaseIterable { case birthday, measurement, parentProfile }
        for customization in Customization.allCases {
            let persistence = Persistence(inMemory: true)
            let store = AppStore(persistence: persistence)
            try await persistence.load()
            try persistence.saveBaby(Baby(name: "Малыш"))
            await store.load()
            var starter = try XCTUnwrap(store.baby)
            switch customization {
            case .birthday:
                starter.birthDateConfirmed = true
                try persistence.saveBaby(starter)
            case .measurement:
                try persistence.saveMeasurement(ChildMeasurement(babyID: starter.id, type: .height, value: 50))
            case .parentProfile:
                try store.saveFamilyProfile(babyID: starter.id, memberID: "owner", name: "Никита", role: .father)
            }
            try insertSharedBaby(Baby(name: "Общий"), persistence: persistence)
            try store.reload()
            XCTAssertNotNil(try persistence.babyObject(id: starter.id))
            XCTAssertTrue(store.visibleBabies.contains { $0.id == starter.id })
            XCTAssertTrue(store.redundantBabies.isEmpty)
        }
    }

    func testBirthMeasurementsSaveAnyKnownSubsetAndRejectStaleReplay() async throws {
        let inputs: [[MeasurementType: Double]] = [
            [.weight: 3500],
            [.weight: 3500, .height: 52.5],
            [.weight: 3500, .height: 52.5, .headCircumference: 35],
        ]
        for values in inputs {
            let persistence = Persistence(inMemory: true)
            let store = AppStore(persistence: persistence)
            await store.load()
            try store.createFirstDiary(name: "Малыш", birthDate: nil)
            let original = try XCTUnwrap(store.baby)
            let birthDate = Date(timeIntervalSinceNow: -86400)
            let calendar = Calendar.current
            let morning = try XCTUnwrap(calendar.date(bySettingHour: 7, minute: 23, second: 0, of: birthDate))
            let birthTime = values.count > 1 ? CivilTime(date: morning) : nil
            try store.updateChildProfile(
                babyID: original.id, name: original.name, birthDate: birthDate,
                birthDateConfirmed: true, birthTime: birthTime, replacing: original, birthMeasurements: values
            )
            let saved = try XCTUnwrap(store.baby)
            XCTAssertTrue(saved.birthMeasurementsCompleted)
            XCTAssertEqual(saved.birthTime, birthTime)
            let measurements = store.measurements
            XCTAssertEqual(measurements.count, values.count)
            for measurement in measurements {
                XCTAssertEqual(measurement.value, values[measurement.type])
                XCTAssertEqual(measurement.measuredAt, birthTime == nil ? calendar.startOfDay(for: birthDate) : morning)
            }

            XCTAssertThrowsError(try store.updateChildProfile(
                babyID: saved.id, name: saved.name, birthDate: birthDate,
                birthDateConfirmed: true, birthTime: birthTime, replacing: saved, birthMeasurements: values
            )) { XCTAssertEqual($0 as? ChildProfileError, .conflict) }
            try store.updateChildProfile(
                babyID: saved.id, name: "Новое имя", birthDate: birthDate.addingTimeInterval(-86400),
                birthDateConfirmed: true, replacing: saved
            )
            XCTAssertTrue(try XCTUnwrap(store.baby).birthMeasurementsCompleted)
            XCTAssertNil(store.baby?.birthTime)
            XCTAssertEqual(store.measurements, measurements)
        }
    }

    func testBirthMeasurementsNeedConfirmationAndCanBeSkippedWithoutBirthDate() async throws {
        let persistence = Persistence(inMemory: true)
        let store = AppStore(persistence: persistence)
        await store.load()
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let original = try XCTUnwrap(store.baby)
        XCTAssertThrowsError(try store.updateChildProfile(
            babyID: original.id, name: "Новое имя", birthDate: original.birthDate,
            birthDateConfirmed: false, replacing: original, birthMeasurements: [.weight: 3500]
        )) { XCTAssertEqual($0 as? ChildProfileError, .missingConfirmedBirthday) }
        XCTAssertEqual(try persistence.babies(), [original])

        try store.updateChildProfile(
            babyID: original.id, name: "Новое имя", birthDate: original.birthDate,
            birthDateConfirmed: false, replacing: original
        )
        let saved = try XCTUnwrap(store.baby)
        XCTAssertEqual(saved.name, "Новое имя")
        XCTAssertFalse(saved.birthMeasurementsCompleted)
        XCTAssertTrue(store.measurements.isEmpty)

        try store.updateChildProfile(
            babyID: saved.id, name: saved.name, birthDate: saved.birthDate,
            birthDateConfirmed: false, replacing: saved, skipBirthMeasurements: true
        )
        let relaunched = AppStore(persistence: persistence)
        await relaunched.load()
        XCTAssertTrue(try XCTUnwrap(relaunched.baby).birthMeasurementsCompleted)
        XCTAssertFalse(try XCTUnwrap(relaunched.baby).birthDateConfirmed)
        XCTAssertTrue(relaunched.measurements.isEmpty)
    }

    func testDuplicateTimerIsRejectedAndFinishedTimersPersist() async throws {
        let persistence = Persistence(inMemory: true)
        let store = AppStore(persistence: persistence)
        await store.load()
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        store.start(.sleep)
        let sleep = try XCTUnwrap(store.active.first)
        store.start(.sleep)
        XCTAssertEqual(store.events.count, 1)
        XCTAssertNotNil(store.errorMessage)
        store.finish(sleep)
        XCTAssertTrue(store.active.isEmpty)
        XCTAssertNotNil(store.events.first?.end)

        store.start(.breast)
        let breast = try XCTUnwrap(store.active.first)
        XCTAssertEqual(breast.side, .left)
        store.switchSide(breast)
        let switched = try XCTUnwrap(store.active.first)
        XCTAssertEqual(switched.id, breast.id)
        XCTAssertEqual(switched.side, .right)
        store.finish(switched)
        XCTAssertTrue(store.active.isEmpty)
        try store.reload()
        XCTAssertEqual(store.events.count, 2)
        XCTAssertTrue(store.events.allSatisfy { $0.end != nil })
    }
}
