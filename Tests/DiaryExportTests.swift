import CoreData
import CryptoKit
@testable import Malysh
import XCTest

@MainActor
final class DiaryExportTests: XCTestCase {
    func testSharedExportRechecksAccessAfterBackgroundRead() async throws {
        let persistence = Persistence(inMemory: true)
        try await persistence.load()
        let baby = Baby(name: "Общий дневник")
        let context = persistence.container.viewContext
        let root = NSEntityDescription.insertNewObject(forEntityName: "BabyRecord", into: context)
        try context.assign(root, to: XCTUnwrap(persistence.sharedStore))
        root.setValue(baby.id, forKey: "id")
        root.setValue(baby.name, forKey: "name")
        root.setValue(baby.birthDate, forKey: "birthDate")
        try root.setValue(JSONEncoder().encode(baby), forKey: "payload")
        try context.save()

        var checks = 0
        persistence.sharedAccessOverride = { _ in
            checks += 1
            return checks == 1 ? .readOnly : .unavailable
        }
        do {
            _ = try await persistence.exportDiary(id: baby.id)
            XCTFail("A revoked diary must not be delivered after the background read")
        } catch {
            XCTAssertGreaterThanOrEqual(checks, 2)
        }
    }

    func testSelectedDiaryExportContainsOfflineDataWithoutCloudIdentityOrPhotos() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory, cloudEnabled: true) { $0.cloudKitContainerOptions = nil }
        // Ownership and the shared permission are verified for this session; no
        // CloudKit author identity or network is needed to serialize the data.
        persistence.storeAccountProvider = { "test-account" }
        persistence.sharedAccessOverride = { _ in .readWrite }
        try await persistence.load()

        let date = Date(timeIntervalSince1970: 1_704_067_200.125)
        let cloudID = "user-cloud-identity"
        let other = Baby(name: "Личный")
        try persistence.saveBaby(other)
        try persistence.saveEvent(CareEvent(babyID: other.id, kind: .diaper, start: date, note: "Личная запись"))

        let photoID = UUID()
        var baby = Baby(name: "Общий", birthDate: date, birthDateConfirmed: true, pinnedPhotoID: photoID)
        baby.birthDay = try CivilDay(date: date, timeZone: XCTUnwrap(TimeZone(secondsFromGMT: -3600)))
        let context = persistence.container.viewContext
        let root = NSEntityDescription.insertNewObject(forEntityName: "BabyRecord", into: context)
        try context.assign(root, to: XCTUnwrap(persistence.sharedStore))
        root.setValue(baby.id, forKey: "id")
        root.setValue(true, forKey: "birthMeasurementsCompleted")
        try root.setValue(JSONEncoder().encode(baby), forKey: "payload")
        try context.save()
        XCTAssertThrowsError(try persistence.replaceableDiaryObjectID(baby.id))

        try persistence.savePhoto(
            BabyPhoto(id: photoID, babyID: baby.id, capturedAt: date, addedBy: cloudID, pixelWidth: 1, pixelHeight: 1),
            imageData: Data([1]), thumbnailData: Data([2])
        )
        let stoolDetails = StoolDetails(color: .mustard, consistency: .loose, containsBlood: true, containsMucus: false)
        for (index, kind) in EventKind.allCases.enumerated() {
            let start = date.addingTimeInterval(Double(index))
            let end = kind == .breast ? nil : start.addingTimeInterval(30)
            let author = kind == .breast ? EventAuthor(id: cloudID, nameSnapshot: "Имя в момент записи") : nil
            try persistence.saveEvent(CareEvent(
                babyID: baby.id, kind: kind, start: start, end: end, side: .right,
                volumeML: 90, bottleType: .expressed, diaperType: .mixed,
                stoolDetails: kind == .diaper ? stoolDetails : nil, note: "Заметка", createdBy: author,
                excludedFromReminders: kind == .bottle
            ))
        }
        for type in MeasurementType.allCases {
            try persistence.saveMeasurement(ChildMeasurement(
                babyID: baby.id, type: type, measuredAt: date, value: type == .weight ? 3600 : 49.25,
                note: "Примечание к измерению"
            ))
        }

        // A record with the same diary ID in the wrong store must be excluded before decoding.
        let foreignRecord = NSEntityDescription.insertNewObject(forEntityName: "EventRecord", into: context)
        try context.assign(foreignRecord, to: XCTUnwrap(persistence.privateStore))
        foreignRecord.setValue(baby.id, forKey: "babyID")
        try context.save()

        try await persistence.switchCloud(to: false)
        XCTAssertEqual(try persistence.photos(babyID: baby.id).map(\.id), [photoID])

        let snapshot = try await persistence.readDiarySnapshot(id: baby.id)
        XCTAssertEqual(snapshot.baby.id, baby.id)
        XCTAssertTrue(snapshot.baby.birthMeasurementsCompleted)
        XCTAssertEqual(snapshot.events.map(\.kind), EventKind.allCases)
        XCTAssertTrue(snapshot.events.allSatisfy { $0.babyID == baby.id })
        XCTAssertEqual(snapshot.measurements.count, MeasurementType.allCases.count)
        XCTAssertTrue(snapshot.measurements.allSatisfy { $0.babyID == baby.id })

        let document = try await persistence.exportDiary(id: baby.id)
        let archive = try XCTUnwrap(JSONSerialization.jsonObject(with: document.data) as? [String: Any])
        XCTAssertEqual(archive["schemaVersion"] as? Int, 1)
        let profile = try XCTUnwrap(archive["profile"] as? [String: Any])
        XCTAssertEqual(profile["id"] as? String, baby.id.uuidString)
        XCTAssertEqual(profile["birthDate"] as? String, "2023-12-31")
        XCTAssertEqual(profile["birthMeasurementsCompleted"] as? Bool, true)

        let events = try XCTUnwrap(archive["events"] as? [[String: Any]])
        XCTAssertEqual(events.compactMap { $0["kind"] as? String }, EventKind.allCases.map(\.rawValue))
        let breast = try XCTUnwrap(events.first)
        XCTAssertEqual(breast["start"] as? String, "2024-01-01T00:00:00.125Z")
        XCTAssertEqual(breast["side"] as? String, "right")
        XCTAssertNil(breast["end"])
        XCTAssertEqual(breast["note"] as? String, "Заметка")
        XCTAssertEqual((breast["createdBy"] as? [String: String])?["name"], "Имя в момент записи")
        XCTAssertEqual(events[1]["volumeML"] as? Int, 90)
        XCTAssertEqual(events[1]["bottleType"] as? String, "expressed")
        // E: only a feed excluded from reminders carries the optional flag; schemaVersion stays 1.
        XCTAssertEqual(events[1]["excludedFromReminders"] as? Bool, true)
        XCTAssertNil(events[0]["excludedFromReminders"])
        XCTAssertNil(events[2]["excludedFromReminders"])
        XCTAssertEqual(events[2]["diaperType"] as? String, "mixed")
        let exportedStool = try XCTUnwrap(events[2]["stoolDetails"])
        let stoolJSON = try JSONSerialization.data(withJSONObject: exportedStool)
        XCTAssertEqual(try JSONDecoder().decode(StoolDetails.self, from: stoolJSON), stoolDetails)
        XCTAssertNil(events[1]["stoolDetails"])
        XCTAssertNil(events[3]["createdBy"])
        XCTAssertNotNil(events[3]["end"])

        let measurements = try XCTUnwrap(archive["measurements"] as? [[String: Any]])
        XCTAssertEqual(measurements.count, MeasurementType.allCases.count)
        for measurement in measurements {
            let isWeight = measurement["type"] as? String == MeasurementType.weight.rawValue
            XCTAssertEqual(measurement["unit"] as? String, isWeight ? "g" : "cm")
            XCTAssertEqual(measurement["value"] as? Double, isWeight ? 3600 : 49.25)
            XCTAssertEqual(measurement["note"] as? String, "Примечание к измерению")
        }
        let json = try XCTUnwrap(String(bytes: document.data, encoding: .utf8))
        for excluded in [cloudID, other.id.uuidString, photoID.uuidString, "Личная запись"] {
            XCTAssertFalse(json.contains(excluded))
        }
        XCTAssertNil(archive["photos"])

        let otherDocument = try await persistence.exportDiary(id: other.id)
        let otherArchive = try XCTUnwrap(JSONSerialization.jsonObject(with: otherDocument.data) as? [String: Any])
        let otherProfile = try XCTUnwrap(otherArchive["profile"] as? [String: Any])
        XCTAssertEqual(otherProfile["id"] as? String, other.id.uuidString)
        XCTAssertNil(otherProfile["birthDate"])
        XCTAssertEqual((otherArchive["events"] as? [[String: Any]])?.first?["note"] as? String, "Личная запись")
    }

    // E: importing the same archive twice must not overwrite or mix records with another diary.
    // DP: the interruption journal preserves the exact copy and map without
    // persisting the Health payload or its backup key.
    func testPairedRecoveryJournalKeepsIntentAcrossRelaunch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = UUID()
        var baby = Baby(name: "Копия")
        baby.birthMeasurementsCompleted = true
        let event = CareEvent(babyID: baby.id, kind: .diaper)
        let sourceHealthID = UUID()
        let copiedHealthID = UUID()
        let health = HealthRecord(id: copiedHealthID, babyID: baby.id,
                                  body: .facility(MedicalFacility(name: "Частная клиника")))
        let pair = HealthBackup.PairedSources(sourceID: source, diary: DiarySnapshot(
            baby: baby, events: [event], measurements: []
        ), health: [health], healthIdentifiers: [sourceHealthID: copiedHealthID])
        let diaryData = Data("diary-fixture".utf8)
        let healthData = Data("encrypted-health-fixture".utf8)
        let initial = try PairedRecoveryJournal(pair: pair, ownership: .local,
                                                diaryData: diaryData, healthData: healthData)
        let store = PairedRecoveryJournalStore(directory: directory)
        let otherStore = PairedRecoveryJournalStore(directory: directory)
        let attempts = await withTaskGroup(of: Bool.self, returning: [Bool].self) { group in
            for candidate in [store, otherStore] {
                group.addTask {
                    do {
                        try await candidate.create(initial)
                        return true
                    } catch {
                        return false
                    }
                }
            }
            var outcomes: [Bool] = []
            for await outcome in group {
                outcomes.append(outcome)
            }
            return outcomes
        }
        XCTAssertEqual(attempts.filter(\.self).count, 1)
        do {
            try await store.create(initial)
            XCTFail("An unfinished recovery cannot be replaced")
        } catch {}
        let bytes = try Data(contentsOf: directory.appendingPathComponent("pending.json"))
        let serialized = try XCTUnwrap(String(data: bytes, encoding: .utf8))
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertNil(fields["health"])
        XCTAssertNil(fields["key"])
        XCTAssertFalse(serialized.contains("Частная клиника"))
        XCTAssertFalse(serialized.contains("encrypted-health-fixture"))
        let firstLoad = try await store.load()
        var journal = try XCTUnwrap(firstLoad)
        XCTAssertTrue(journal.matches(diaryData: diaryData, healthData: healthData))
        XCTAssertFalse(journal.matches(diaryData: diaryData, healthData: Data()))
        XCTAssertTrue(journal.belongs(to: .local))
        XCTAssertFalse(journal.belongs(to: .cloud(account: "another-account")))
        XCTAssertThrowsError(try journal.markHealthCommitted())
        try journal.markDiaryCommitted()
        try await store.save(journal)
        let reloaded = try await PairedRecoveryJournalStore(directory: directory).load()
        journal = try XCTUnwrap(reloaded)
        XCTAssertEqual(journal.diary, pair.diary)
        XCTAssertEqual(journal.healthIdentifiers, pair.healthIdentifiers)
        do {
            try await store.save(initial)
            XCTFail("A restart must not rewind the saved phase")
        } catch {}
        do {
            try await store.removeCompleted(journal)
            XCTFail("An incomplete recovery must not be removed")
        } catch {}
        try journal.markHealthCommitted()
        try await store.save(journal)
        try await store.removeCompleted(journal)
        let completed = try await store.load()
        XCTAssertNil(completed)

        // DP: a stale confirmation cannot discard a later intent, and a
        // second operation cannot take the lease while one is active.
        try await store.create(initial)
        let loadedCandidate = try await store.discardCandidate()
        let oldCandidate = try XCTUnwrap(loadedCandidate)
        let lease = try PairedRecoveryJournalStore.acquireLease()
        defer { PairedRecoveryJournalStore.releaseLease(lease) }
        XCTAssertThrowsError(try PairedRecoveryJournalStore.acquireLease())
        XCTAssertThrowsError(try PairedRecoveryJournalStore.discard(oldCandidate, directory: directory, lease: UUID()))
        try PairedRecoveryJournalStore.discard(oldCandidate, directory: directory, lease: lease)
        let next = try PairedRecoveryJournal(
            pair: pair,
            ownership: .local,
            diaryData: diaryData,
            healthData: healthData
        )
        try await otherStore.create(next)
        XCTAssertThrowsError(try PairedRecoveryJournalStore.discard(oldCandidate, directory: directory, lease: lease))
        let retained = try await store.load()
        XCTAssertEqual(retained?.id, next.id)
    }

    // DP: failures on either side of the two commits resume the same private
    // copy without duplicating its diary or Health records.
    func testPairedRecoveryResumesAfterEachStoreCommit() async throws {
        try await exercisePairedRecoveryAfterHealthCommit(deleteVisit: false)
    }

    // DP: after the Health transaction the user may delete the visit before
    // the separate diary journal advances. A retry must not resurrect it.
    func testPairedRecoveryDoesNotResurrectDeletedHealthAfterInterruptedCommit() async throws {
        try await exercisePairedRecoveryAfterHealthCommit(deleteVisit: true)
    }

    // DP: if the receipt was cleaned after the completed phase became durable,
    // a crash before removing the journal still must not apply Health again.
    func testPairedRecoveryCompletedPhaseSurvivesReceiptCleanup() async throws {
        try await exercisePairedRecoveryAfterHealthCommit(deleteVisit: true, cleanReceipt: true)
    }

    private func exercisePairedRecoveryAfterHealthCommit(deleteVisit: Bool, cleanReceipt: Bool = false) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let diaryDirectory = directory.appendingPathComponent("Diary")
        let healthDirectory = directory.appendingPathComponent("Health")
        let persistence = Persistence(directory: diaryDirectory)
        let health = HealthStore(testing: false, directory: healthDirectory)
        let app = AppStore(persistence: persistence, healthStore: health, milestonesEnabled: false)
        await app.load(checkCloudAccount: false)
        try app.createFirstDiary(name: "Исходный", birthDate: nil)
        let original = try XCTUnwrap(app.baby)
        let event = CareEvent(babyID: original.id, kind: .diaper, note: "Исходная запись")
        try app.save(event)
        let originalEvents = try persistence.events(babyID: original.id)
        let diaryData = try await persistence.exportDiary(id: original.id).data
        let visit = HealthRecord(babyID: original.id, body: .visit(MedicalVisit(title: "Приём", start: .now)))
        let backup = HealthBackup()
        let healthExport = try await backup.makeExport(babyID: original.id, records: [visit])
        let proposal = try await app.preparePairedRecovery(
            diaryData: diaryData, healthData: healthExport.data, key: healthExport.key
        )
        XCTAssertFalse(persistence.hasPendingPairedRecovery)
        app.afterPairedDiaryWrite = { throw CocoaError(.userCancelled) }
        do {
            try await app.startPairedRecovery(proposal, diaryData: diaryData,
                                              healthData: healthExport.data, key: healthExport.key)
            XCTFail("Simulated interruption after diary commit must stop the operation")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .userCancelled)
        }
        let journalStore = PairedRecoveryJournalStore(directory: persistence.pairedRecoveryDirectory)
        let first = try await journalStore.load()
        XCTAssertEqual(first?.phase, .prepared)
        XCTAssertEqual(try Set(persistence.babies().map(\.id)), [original.id, proposal.diary.baby.id])
        try await persistence.closeStoresForTesting()
        try await health.closeForTesting()

        let secondPersistence = Persistence(directory: diaryDirectory)
        let secondHealth = HealthStore(testing: false, directory: healthDirectory)
        let second = AppStore(persistence: secondPersistence, healthStore: secondHealth, milestonesEnabled: false)
        await second.load(checkCloudAccount: false)
        let checked = try await second.preparePendingPairedRecovery(
            diaryData: diaryData, healthData: healthExport.data, key: healthExport.key
        )
        XCTAssertEqual(checked.id, proposal.id)
        do {
            _ = try await second.preparePendingPairedRecovery(
                diaryData: diaryData, healthData: Data(), key: healthExport.key
            )
            XCTFail("Different files must not resume an existing recovery")
        } catch PairedRecoveryError.differentFiles {}
        second.setHealthProAccess(.revoked)
        do {
            try await second.resumePairedRecovery(diaryData: diaryData, healthData: healthExport.data,
                                                  key: healthExport.key)
            XCTFail("Health entitlement revocation must stop recovery")
        } catch AppStore.ActivityActionFailure.unavailable {}
        let afterDenied = try await journalStore.load()
        XCTAssertEqual(afterDenied?.phase, .prepared)
        second.setHealthProAccess(.free)
        second.afterPairedHealthWrite = { throw CocoaError(.userCancelled) }
        do {
            try await second.resumePairedRecovery(diaryData: diaryData, healthData: healthExport.data,
                                                  key: healthExport.key)
            XCTFail("Simulated interruption after Health commit must leave the journal")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .userCancelled)
        }
        let afterHealth = try await journalStore.load()
        XCTAssertEqual(afterHealth?.phase, .diaryCommitted)
        let restoredHealth = secondHealth.records
        XCTAssertEqual(restoredHealth.count, 1)
        XCTAssertNotEqual(restoredHealth.first?.id, visit.id)
        if cleanReceipt {
            var completedHealth = try XCTUnwrap(afterHealth)
            try completedHealth.markHealthCommitted()
            try await journalStore.save(completedHealth)
            let receipt = try completedHealth.healthReceipt()
            try await secondHealth.clearRecoveryReceipt(receipt)
            try second.save(CareEvent(babyID: proposal.diary.baby.id, kind: .diaper, note: "После восстановления"))
        }
        if deleteVisit {
            let deleted = try XCTUnwrap(restoredHealth.first)
            try await secondHealth.delete(deleted)
        }
        try await secondPersistence.closeStoresForTesting()
        try await secondHealth.closeForTesting()

        let thirdPersistence = Persistence(directory: diaryDirectory)
        let thirdHealth = HealthStore(testing: false, directory: healthDirectory)
        let third = AppStore(persistence: thirdPersistence, healthStore: thirdHealth, milestonesEnabled: false)
        await third.load(checkCloudAccount: false)
        try await third.resumePairedRecovery(diaryData: diaryData, healthData: healthExport.data, key: healthExport.key)
        let completed = try await journalStore.load()
        XCTAssertNil(completed)
        XCTAssertEqual(try Set(thirdPersistence.babies().map(\.id)), [original.id, proposal.diary.baby.id])
        XCTAssertEqual(try thirdPersistence.events(babyID: original.id), originalEvents)
        if cleanReceipt {
            let changedEvents = try thirdPersistence.events(babyID: proposal.diary.baby.id)
            XCTAssertTrue(changedEvents.contains { $0.note == "После восстановления" })
        }
        if deleteVisit {
            XCTAssertTrue(thirdHealth.records.isEmpty, "Retry must not resurrect the removed visit")
        } else {
            XCTAssertEqual(thirdHealth.records, restoredHealth)
        }
        try await thirdPersistence.closeStoresForTesting()
        try await thirdHealth.closeForTesting()
    }

    /// DP / E: an interrupted pair reserves only its own diary; an unrelated
    /// ordinary JSON import remains usable and cannot replace the reserved copy.
    func testIndependentDiaryImportWhilePairedRecoveryIsPending() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory.appendingPathComponent("Diary"))
        let health = HealthStore(testing: false, directory: directory.appendingPathComponent("Health"))
        let app = AppStore(persistence: persistence, healthStore: health, milestonesEnabled: false)
        await app.load(checkCloudAccount: false)
        try app.createFirstDiary(name: "Исходный", birthDate: nil)
        let original = try XCTUnwrap(app.baby)
        let diaryData = try await persistence.exportDiary(id: original.id).data
        let backup = try await HealthBackup().makeExport(babyID: original.id, records: [])
        let proposal = try await app.preparePairedRecovery(
            diaryData: diaryData, healthData: backup.data, key: backup.key
        )
        app.afterPairedDiaryWrite = { throw CocoaError(.userCancelled) }
        do {
            try await app.startPairedRecovery(proposal, diaryData: diaryData, healthData: backup.data, key: backup.key)
            XCTFail("Expected an interruption after the diary commit")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .userCancelled)
        }
        XCTAssertTrue(persistence.hasPendingPairedRecovery)
        XCTAssertFalse(app.canChangeCloudMode)
        XCTAssertTrue(app.canImportDiary)
        let reservedOffered = await app.canOfferDiaryReplacement(proposal.diary.baby.id)
        let originalOffered = await app.canOfferDiaryReplacement(original.id)
        XCTAssertFalse(reservedOffered)
        XCTAssertTrue(originalOffered)
        let separate = try DiarySnapshot.importedCopy(from: diaryData)
        // A queued post-import cleanup may start while we await its predecessor.
        // Never replace a live task: its defer would clear the simulated lease.
        try await app.waitForPairedReceiptCleanup()
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        let (waiting, started) = AsyncStream<Void>.makeStream()
        app.beforePairedReceiptCleanupWait = { started.yield(()) }
        app.pairedReceiptCleanupTask = Task {
            for await _ in stream {
                break
            }
            app.pairedReceiptCleanupTask = nil
        }
        let importing = Task {
            defer { started.finish() }
            try await app.importDiary(separate)
        }
        var iterator = waiting.makeAsyncIterator()
        let didWait = await iterator.next() != nil
        XCTAssertTrue(didWait, "Import must wait for the receipt cleanup lease")
        started.finish()
        app.beforePairedReceiptCleanupWait = nil
        XCTAssertTrue(app.canImportDiary, "Background cleanup must not disable an independent import")
        continuation.yield(())
        continuation.finish()
        try await importing.value
        XCTAssertNotNil(try persistence.baby(id: separate.baby.id))
        try app.selectAndReload(original.id)
        let replacement = try DiarySnapshot.importedCopy(from: diaryData)
        // E/DP: a confirmed replacement cannot follow an identical UUID to
        // another private root while waiting for the Health receipt lease.
        try await app.waitForPairedReceiptCleanup()
        let previous = try XCTUnwrap(persistence.babyObject(id: original.id))
        app.beforePairedReceiptCleanupWait = {
            app.beforePairedReceiptCleanupWait = nil
            let context = persistence.container.viewContext
            context.delete(previous)
            do {
                try context.save()
                try persistence.saveBaby(original)
            } catch {
                XCTFail("Could not replace the root: \(error)")
            }
        }
        app.pairedReceiptCleanupTask = Task { app.pairedReceiptCleanupTask = nil }
        do {
            try await app.importDiary(replacement, replacing: original.id)
            XCTFail("Old confirmation replaced a new physical root")
        } catch Persistence.Failure.diaryChanged {}
        XCTAssertNotEqual(try persistence.replaceableDiaryObjectID(original.id), previous.objectID)
        XCTAssertNil(try persistence.baby(id: replacement.baby.id))
        try await app.importDiary(replacement, replacing: original.id)
        XCTAssertNotNil(try persistence.baby(id: replacement.baby.id))
        try app.selectAndReload(proposal.diary.baby.id)
        let blocked = try DiarySnapshot.importedCopy(from: diaryData)
        do {
            try await app.importDiary(blocked, replacing: proposal.diary.baby.id)
            XCTFail("The diary reserved by recovery cannot be replaced")
        } catch PairedRecoveryError.diaryChanged {}
        XCTAssertNotNil(try persistence.baby(id: proposal.diary.baby.id))
        XCTAssertNil(try persistence.baby(id: blocked.baby.id))
        XCTAssertTrue(persistence.hasPendingPairedRecovery)
        try await app.waitForPairedReceiptCleanup()
        let (pause, release) = AsyncStream<Void>.makeStream()
        let (waitingForCleanup, waitStarted) = AsyncStream<Void>.makeStream()
        app.beforePairedReceiptCleanupWait = { waitStarted.yield(()) }
        app.pairedReceiptCleanupTask = Task {
            for await _ in pause {
                break
            }
            app.pairedReceiptCleanupTask = nil
        }
        let staleImport = Task {
            defer { waitStarted.finish() }
            try await app.importDiary(DiarySnapshot.importedCopy(from: diaryData))
        }
        var staleIterator = waitingForCleanup.makeAsyncIterator()
        let staleDidWait = await staleIterator.next() != nil
        XCTAssertTrue(staleDidWait, "The store must change while import is waiting")
        waitStarted.finish()
        app.beforePairedReceiptCleanupWait = nil
        try await persistence.closeStoresForTesting()
        release.yield(())
        release.finish()
        do {
            try await staleImport.value
            XCTFail("An import cannot continue after the store generation changes")
        } catch Persistence.Failure.diaryChanged {}
        try await health.closeForTesting()
    }

    /// DP / HE-S: orphan cleanup must neither race a live operation nor treat a
    /// damaged journal as absent, and must leave medical records untouched.
    func testOrphanedPairedReceiptCleanupRequiresAbsentJournalAndLease() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let healthDirectory = directory.appendingPathComponent("Health")
        let persistence = Persistence(directory: directory.appendingPathComponent("Diary"))
        let health = HealthStore(testing: false, directory: healthDirectory)
        let app = AppStore(persistence: persistence, healthStore: health, milestonesEnabled: false)
        await app.load(checkCloudAccount: false)
        try app.createFirstDiary(name: "Исходный", birthDate: nil)
        let original = try XCTUnwrap(app.baby)
        let diaryData = try await persistence.exportDiary(id: original.id).data
        let visit = HealthRecord(babyID: original.id, body: .visit(MedicalVisit(title: "Visit", start: .now)))
        let backup = try await HealthBackup().makeExport(babyID: original.id, records: [visit])
        let proposal = try await app.preparePairedRecovery(
            diaryData: diaryData, healthData: backup.data, key: backup.key
        )
        app.afterPairedHealthWrite = { throw CocoaError(.userCancelled) }
        do {
            try await app.startPairedRecovery(proposal, diaryData: diaryData, healthData: backup.data, key: backup.key)
            XCTFail("Expected an interruption after Health commit")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .userCancelled)
        }
        let store = PairedRecoveryJournalStore(directory: persistence.pairedRecoveryDirectory)
        let loadedJournal = try await store.load()
        let journal = try XCTUnwrap(loadedJournal)
        let receipt = try journal.healthReceipt()
        let saved = try XCTUnwrap(health.records.first)
        await app.cleanupOrphanedPairedReceipt()
        XCTAssertEqual(health.records, [saved])
        try await health.delete(saved)
        let storage = HealthStorage(inMemory: false, testing: false, directory: healthDirectory)
        let access = HealthAccess(babyID: proposal.diary.baby.id, scope: "local", localMode: true)
        let whilePending = try await storage.write(.pairedRestore([saved], receipt), access: access)
        XCTAssertTrue(whilePending.isEmpty)

        let loadedCandidate = try await store.discardCandidate()
        let candidate = try XCTUnwrap(loadedCandidate)
        let lease = try PairedRecoveryJournalStore.acquireLease()
        defer { PairedRecoveryJournalStore.releaseLease(lease) }
        try PairedRecoveryJournalStore.discard(candidate, directory: persistence.pairedRecoveryDirectory, lease: lease)
        await app.cleanupOrphanedPairedReceipt()
        let whileLeased = try await storage.write(.pairedRestore([saved], receipt), access: access)
        XCTAssertTrue(whileLeased.isEmpty)
        PairedRecoveryJournalStore.releaseLease(lease)
        let file = persistence.pairedRecoveryDirectory.appendingPathComponent("pending.json")
        try Data("not a journal".utf8).write(to: file)
        await app.cleanupOrphanedPairedReceipt()
        let whileDamaged = try await storage.write(.pairedRestore([saved], receipt), access: access)
        XCTAssertTrue(whileDamaged.isEmpty)
        try FileManager.default.removeItem(at: file)
        await app.cleanupOrphanedPairedReceipt()
        let afterCleanup = try await storage.write(.pairedRestore([saved], receipt), access: access)
        XCTAssertEqual(afterCleanup.count, 1, "Only the orphan receipt should have been removed")
        try await storage.closeForTesting()
        try await persistence.closeStoresForTesting()
        try await health.closeForTesting()
    }

    // DP: abandoning an interrupted restore preserves committed data, needs
    // neither source files nor the Health entitlement, and releases the gate.
    func testAbandonPairedRecoveryKeepsPartialCopyAndRequiresCurrentOwner() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory.appendingPathComponent("Diary"))
        let health = HealthStore(testing: false, directory: directory.appendingPathComponent("Health"))
        let app = AppStore(persistence: persistence, healthStore: health, milestonesEnabled: false)
        await app.load(checkCloudAccount: false)
        try app.createFirstDiary(name: "Исходный", birthDate: nil)
        let original = try XCTUnwrap(app.baby)
        let diaryData = try await persistence.exportDiary(id: original.id).data
        let backup = try await HealthBackup().makeExport(babyID: original.id, records: [])
        let proposal = try await app.preparePairedRecovery(
            diaryData: diaryData, healthData: backup.data, key: backup.key
        )
        app.afterPairedDiaryWrite = { throw CocoaError(.userCancelled) }
        do {
            try await app.startPairedRecovery(proposal, diaryData: diaryData, healthData: backup.data, key: backup.key)
            XCTFail("Expected an interruption")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .userCancelled)
        }
        let pending = try await app.preparePairedRecoveryDiscard()
        let wrongGeneration = PairedRecoveryDiscard(candidate: pending.candidate, generation: UUID())
        do {
            try await app.discardPairedRecovery(wrongGeneration)
            XCTFail("An unproved store generation must not discard the intent")
        } catch PairedRecoveryError.differentOwner {}
        let lease = try PairedRecoveryJournalStore.acquireLease()
        defer { PairedRecoveryJournalStore.releaseLease(lease) }
        do {
            try await app.discardPairedRecovery(pending)
            XCTFail("An active operation must not be interrupted")
        } catch PairedRecoveryError.existingOperation {}
        PairedRecoveryJournalStore.releaseLease(lease)
        XCTAssertTrue(persistence.hasPendingPairedRecovery)
        app.setHealthProAccess(.revoked)
        try await app.discardPairedRecovery(pending)
        XCTAssertFalse(persistence.hasPendingPairedRecovery)
        XCTAssertTrue(app.canChangeCloudMode)
        XCTAssertNotNil(try persistence.baby(id: original.id))
        XCTAssertNotNil(try persistence.baby(id: proposal.diary.baby.id))

        app.setHealthProAccess(.free)
        let next = try await app.preparePairedRecovery(diaryData: diaryData, healthData: backup.data, key: backup.key)
        XCTAssertNotEqual(next.diary.baby.id, proposal.diary.baby.id)
        let foreignPair = try await HealthBackup().pairedSources(
            diaryData: diaryData, healthData: backup.data, key: backup.key
        )
        let foreign = try PairedRecoveryJournal(
            pair: foreignPair, ownership: .cloud(account: "other-account"),
            diaryData: diaryData, healthData: backup.data
        )
        let journalStore = PairedRecoveryJournalStore(directory: persistence.pairedRecoveryDirectory)
        try await app.waitForPairedReceiptCleanup()
        let foreignLease = try PairedRecoveryJournalStore.acquireLease()
        try await journalStore.create(foreign)
        PairedRecoveryJournalStore.releaseLease(foreignLease)
        do {
            try await app.discardPairedRecovery(pending)
            XCTFail("The old confirmation cannot remove the new intent")
        } catch PairedRecoveryError.differentOperation {}
        do {
            _ = try await app.preparePairedRecoveryDiscard()
            XCTFail("A different owner cannot discard this intent")
        } catch PairedRecoveryError.differentOwner {}
        let independent = try DiarySnapshot.importedCopy(from: diaryData)
        try await app.importDiary(independent)
        XCTAssertNotNil(try persistence.baby(id: independent.baby.id))
        let retained = try await journalStore.load()
        XCTAssertEqual(retained?.id, foreign.id)
        try await persistence.closeStoresForTesting()
        try await health.closeForTesting()
    }

    // DP: recovery is also available before the first diary exists.
    func testPairedRecoveryIntoEmptyPersonalStore() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = Baby(name: "Исходный")
        let source = Persistence(directory: directory.appendingPathComponent("Source"))
        try await source.load()
        try source.saveBaby(original)
        let diaryData = try await source.exportDiary(id: original.id).data
        try await source.closeStoresForTesting()
        let visit = HealthRecord(babyID: original.id, body: .visit(MedicalVisit(title: "Приём", start: .now)))
        let healthBackup = try await HealthBackup().makeExport(babyID: original.id, records: [visit])

        let persistence = Persistence(directory: directory.appendingPathComponent("Destination"))
        let health = HealthStore(testing: false, directory: directory.appendingPathComponent("Health"))
        let app = AppStore(persistence: persistence, healthStore: health, milestonesEnabled: false)
        await app.load(checkCloudAccount: false)
        XCTAssertTrue(app.visibleBabies.isEmpty)
        let proposal = try await app.preparePairedRecovery(
            diaryData: diaryData, healthData: healthBackup.data, key: healthBackup.key
        )
        try await app.startPairedRecovery(
            proposal, diaryData: diaryData, healthData: healthBackup.data, key: healthBackup.key
        )
        XCTAssertEqual(app.visibleBabies.map(\.id), [proposal.diary.baby.id])
        XCTAssertNotEqual(proposal.diary.baby.id, original.id)
        XCTAssertEqual(health.records.count, 1)
        XCTAssertNotEqual(health.records.first?.id, visit.id)
        XCTAssertFalse(persistence.hasPendingPairedRecovery)
        try await persistence.closeStoresForTesting()
        try await health.closeForTesting()
    }

    func testImportOfExportedDiaryCreatesIndependentVisibleCopies() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let start = Date(timeIntervalSince1970: 1_704_067_200.125)
        let end = start.addingTimeInterval(1800)
        let birthDate = Date(timeIntervalSince1970: 1_703_980_800) // 2023-12-31 00:00 UTC
        let birthDay = try CivilDay(date: birthDate, timeZone: XCTUnwrap(TimeZone(secondsFromGMT: -3600)))
        var baby = Baby(name: "Исходный дневник", birthDate: birthDate, birthDateConfirmed: true)
        baby.birthDay = birthDay
        let event = CareEvent(babyID: baby.id, kind: .sleep, start: start, end: end, note: "Дневной сон")
        // E: a feed excluded from reminders keeps its flag through the archive, so a restored
        // backup does not start counting the snack again.
        var snack = CareEvent(babyID: baby.id, kind: .bottle, start: end, volumeML: 30, note: "Перекус")
        snack.excludedFromReminders = true
        let measurement = ChildMeasurement(babyID: baby.id, type: .weight, measuredAt: start,
                                           value: 3600, note: "Утренний замер")
        let first: DiarySnapshot
        let second: DiarySnapshot
        do {
            let persistence = Persistence(directory: directory)
            try await persistence.load()
            try persistence.saveBaby(baby)
            try persistence.saveEvent(event)
            try persistence.saveEvent(snack)
            try persistence.saveMeasurement(measurement)

            let store = AppStore(persistence: persistence)
            await store.load(checkCloudAccount: false)
            let document = try await persistence.exportDiary(id: baby.id)
            let archive = try XCTUnwrap(JSONSerialization.jsonObject(with: document.data) as? [String: Any])
            var unknownVersion = archive
            unknownVersion["schemaVersion"] = 2
            let unsupported = try JSONSerialization.data(withJSONObject: unknownVersion)
            XCTAssertThrowsError(
                try DiarySnapshot.importedCopy(from: unsupported),
                "An unknown schema version must prevent import."
            )

            let pairedPreview = try DiarySnapshot.importedCopyWithSource(from: document.data)
            XCTAssertEqual(pairedPreview.sourceID, baby.id)
            XCTAssertNotEqual(pairedPreview.snapshot.baby.id, pairedPreview.sourceID)
            let health = HealthBackup()
            let healthRecord = HealthRecord(babyID: baby.id, body: .facility(MedicalFacility(name: "Клиника")))
            let healthExport = try await health.makeExport(babyID: baby.id, records: [healthRecord])
            let healthURL = directory.appendingPathComponent("health-fixture")
            try healthExport.data.write(to: healthURL)
            let selectedHealth = try await health.readEncryptedFile(healthURL)
            let pair = try await health.pairedSources(diaryData: document.data, healthData: selectedHealth,
                                                      key: healthExport.key)
            XCTAssertEqual(pair.sourceID, baby.id)
            XCTAssertEqual(pair.health.count, 1)
            XCTAssertEqual(pair.health[0].babyID, pair.diary.baby.id)
            XCTAssertNotEqual(pair.health[0].id, healthRecord.id)
            XCTAssertEqual(pair.health[0].body, healthRecord.body)
            XCTAssertNotEqual(pair.diary.baby.id, baby.id)
            // DP: a civil birthday without a saved time zone remains the same
            // archive when the device changes time zone before resuming.
            var beforeTravel = pair.diary.baby
            beforeTravel.birthDate = beforeTravel.birthDate.addingTimeInterval(-20 * 3600)
            let travelPair = HealthBackup.PairedSources(
                sourceID: pair.sourceID,
                diary: DiarySnapshot(
                    baby: beforeTravel,
                    events: pair.diary.events,
                    measurements: pair.diary.measurements
                ),
                health: pair.health, healthIdentifiers: pair.healthIdentifiers
            )
            let travelJournal = try PairedRecoveryJournal(
                pair: travelPair, ownership: .local, diaryData: document.data, healthData: selectedHealth
            )
            let parsedAfterTravel = try DiarySnapshot.importedCopyWithSource(from: document.data)
            XCTAssertNotEqual(parsedAfterTravel.snapshot.baby.birthDate, travelJournal.diary.baby.birthDate)
            XCTAssertEqual(parsedAfterTravel.snapshot.baby.birthDay, travelJournal.diary.baby.birthDay)
            let afterTravel = try await health.recoveryRecords(
                journal: travelJournal, diaryData: document.data, healthData: selectedHealth, key: healthExport.key
            )
            XCTAssertEqual(afterTravel.count, 1)
            // The date line can also make the previously accepted birthday
            // fall on tomorrow locally. A fresh ordinary import still rejects it.
            let tomorrow = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: Date()))
            let futureDay = CivilDay(date: tomorrow)
            var futureArchive = archive
            var futureProfile = try XCTUnwrap(futureArchive["profile"] as? [String: Any])
            futureProfile["birthDate"] = String(
                format: "%04d-%02d-%02d",
                futureDay.year,
                futureDay.month,
                futureDay.day
            )
            futureArchive["profile"] = futureProfile
            let futureData = try JSONSerialization.data(withJSONObject: futureArchive)
            XCTAssertThrowsError(try DiarySnapshot.importedCopy(from: futureData))
            var futureBaby = pair.diary.baby
            futureBaby.birthDay = futureDay
            futureBaby.birthDate = tomorrow
            let futurePair = HealthBackup.PairedSources(
                sourceID: pair.sourceID,
                diary: DiarySnapshot(
                    baby: futureBaby,
                    events: pair.diary.events,
                    measurements: pair.diary.measurements
                ),
                health: pair.health, healthIdentifiers: pair.healthIdentifiers
            )
            let futureJournal = try PairedRecoveryJournal(
                pair: futurePair, ownership: .local, diaryData: futureData, healthData: selectedHealth
            )
            let afterDateLine = try await health.recoveryRecords(
                journal: futureJournal, diaryData: futureData, healthData: selectedHealth, key: healthExport.key
            )
            XCTAssertEqual(afterDateLine.count, 1)
            // An already validated local clock time can fall in the spring
            // DST gap of the device's new zone.
            var gapArchive = archive
            var gapProfile = try XCTUnwrap(gapArchive["profile"] as? [String: Any])
            gapProfile["birthDate"] = "2024-03-10"
            gapProfile["birthTime"] = ["hour": 2, "minute": 30]
            gapArchive["profile"] = gapProfile
            let gapData = try JSONSerialization.data(withJSONObject: gapArchive)
            let losAngeles = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
            let gapDay = CivilDay(date: Date(timeIntervalSince1970: 1_710_028_800), timeZone: .gmt)
            XCTAssertThrowsError(try DiarySnapshot.importedCopyWithSource(from: gapData, localTimeZone: losAngeles))
            let afterDST = try DiarySnapshot.importedCopyWithSource(
                from: gapData, previouslyValidatedBirthDay: gapDay, localTimeZone: losAngeles
            )
            XCTAssertEqual(afterDST.snapshot.baby.birthDay, gapDay)
            XCTAssertEqual(afterDST.snapshot.baby.birthTime?.hour, 2)
            XCTAssertEqual(afterDST.snapshot.baby.birthTime?.minute, 30)
            var alteredBaby = pair.diary.baby
            alteredBaby.name = "Другой дневник"
            let alteredPair = HealthBackup.PairedSources(
                sourceID: pair.sourceID,
                diary: DiarySnapshot(
                    baby: alteredBaby,
                    events: pair.diary.events,
                    measurements: pair.diary.measurements
                ),
                health: pair.health, healthIdentifiers: pair.healthIdentifiers
            )
            let alteredJournal = try PairedRecoveryJournal(
                pair: alteredPair, ownership: .local, diaryData: document.data, healthData: selectedHealth
            )
            do {
                _ = try await health.recoveryRecords(journal: alteredJournal, diaryData: document.data,
                                                     healthData: selectedHealth, key: healthExport.key)
                XCTFail("A journal must not redirect the copy to different diary content")
            } catch PairedRecoveryError.invalidJournal {}
            let wrongExport = try await health.makeExport(babyID: UUID(), records: [])
            try wrongExport.data.write(to: healthURL)
            do {
                _ = try await health.pairedSources(diaryData: document.data, healthURL: healthURL,
                                                   key: wrongExport.key)
                XCTFail("Files for different children must not start a paired recovery")
            } catch {}
            XCTAssertEqual(try persistence.babies().map(\.id), [baby.id])
            first = pair.diary
            try await store.importDiary(first)
            XCTAssertEqual(store.selectedID, first.baby.id)
            second = try DiarySnapshot.importedCopy(from: document.data)
            try await store.importDiary(second)
            XCTAssertEqual(store.selectedID, second.baby.id)
        }

        let reopened = Persistence(directory: directory)
        let reopenedStore = AppStore(persistence: reopened)
        await reopenedStore.load(checkCloudAccount: false)
        XCTAssertEqual(Set(reopenedStore.visibleBabies.map(\.id)), Set([baby.id, first.baby.id, second.baby.id]))
        XCTAssertEqual(Set([baby.id, first.baby.id, second.baby.id]).count, 3)
        var eventIDs: Set<UUID> = [event.id, snack.id]
        var measurementIDs: Set<UUID> = [measurement.id]
        for copy in [first, second] {
            try reopenedStore.selectAndReload(copy.baby.id)
            XCTAssertEqual(reopenedStore.selectedID, copy.baby.id)
            // The archive lists events oldest first; the projection shows the newest first.
            XCTAssertEqual(reopenedStore.events, copy.events.sorted { $0.start > $1.start })
            XCTAssertEqual(reopenedStore.measurements, copy.measurements)

            let importedBaby = try XCTUnwrap(reopened.baby(id: copy.baby.id))
            XCTAssertEqual(importedBaby.name, baby.name)
            XCTAssertTrue(importedBaby.birthDateConfirmed)
            XCTAssertEqual(importedBaby.birthDay, birthDay)
            XCTAssertEqual(try reopened.events(babyID: copy.baby.id), copy.events)
            XCTAssertEqual(try reopened.measurements(babyID: copy.baby.id), copy.measurements)
            XCTAssertEqual(copy.events.count, 2)
            XCTAssertEqual(copy.measurements.count, 1)
            let importedEvent = try XCTUnwrap(copy.events.first { $0.kind == .sleep })
            XCTAssertEqual(copy.events.first { $0.kind == .bottle }?.excludedFromReminders, true)
            let importedMeasurement = try XCTUnwrap(copy.measurements.first)
            XCTAssertTrue(eventIDs.insert(importedEvent.id).inserted)
            XCTAssertTrue(measurementIDs.insert(importedMeasurement.id).inserted)
            XCTAssertEqual(importedEvent.babyID, copy.baby.id)
            XCTAssertEqual(importedEvent.kind, event.kind)
            XCTAssertEqual(importedEvent.start, start)
            XCTAssertEqual(importedEvent.end, end)
            XCTAssertEqual(importedEvent.note, event.note)
            XCTAssertEqual(importedMeasurement.babyID, copy.baby.id)
            XCTAssertEqual(importedMeasurement.type, measurement.type)
            XCTAssertEqual(importedMeasurement.measuredAt, start)
            XCTAssertEqual(importedMeasurement.value, measurement.value)
            XCTAssertEqual(importedMeasurement.note, measurement.note)
        }

        try reopenedStore.selectAndReload(baby.id)
        XCTAssertEqual(reopenedStore.events, [snack, event])
        XCTAssertEqual(reopenedStore.measurements, [measurement])
    }

    // E: replacement must never mix another diary's data or lose the current diary's photos on failure.
    func testReplaceSelectedDiaryPreservesPhotosAndRollsBackOnWriteFailure() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory)
        try await persistence.load()
        let date = Date(timeIntervalSince1970: 1_704_067_200)
        let source = Baby(name: "Из файла")
        let photoID = UUID()
        let target = Baby(name: "Заменяемый", pinnedPhotoID: photoID)
        let photo = BabyPhoto(id: photoID, babyID: target.id, capturedAt: date, addedBy: "owner",
                              pixelWidth: 1, pixelHeight: 1, caption: "Сохранить", isFavorite: true)
        let image = Data([1, 2])
        let thumbnail = Data([3])
        let oldTimer = CareEvent(babyID: target.id, kind: .sleep, start: date)
        let newTimer = CareEvent(babyID: source.id, kind: .sleep, start: date.addingTimeInterval(60))
        let oldMeasurement = ChildMeasurement(babyID: target.id, type: .weight, measuredAt: date, value: 3000)
        let newMeasurement = ChildMeasurement(babyID: source.id, type: .weight, measuredAt: date, value: 4000)
        for baby in [source, target] {
            try persistence.saveBaby(baby)
        }
        for timer in [oldTimer, newTimer] {
            try persistence.saveEvent(timer)
        }
        for measurement in [oldMeasurement, newMeasurement] {
            try persistence.saveMeasurement(measurement)
        }
        try persistence.savePhoto(photo, imageData: image, thumbnailData: thumbnail)
        let journalURL = directory.appendingPathComponent("journal.json")
        let hash = SHA256.hash(data: image).map { String(format: "%02x", $0) }.joined()
        let oldKey = target.id.uuidString + ":" + hash
        let originalJournal = try JSONSerialization.data(withJSONObject: [
            "pending": [], "assets": [:], "imports": [oldKey: photoID.uuidString], "autoSaveReceived": false,
        ])
        try originalJournal.write(to: journalURL)
        let gallery = PhotoGalleryStore(persistence: persistence, directory: directory)
        let archive = try await persistence.exportDiary(id: source.id)
        let imported = try DiarySnapshot.importedCopy(from: archive.data)
        let store = AppStore(persistence: persistence, photoGallery: gallery)
        XCTAssertTrue(store.photoGallery === gallery)
        await store.load(checkCloudAccount: false)
        try store.selectAndReload(source.id)
        do {
            try await store.importDiary(imported, replacing: target.id)
            XCTFail("Confirmation for a diary that is no longer selected must not replace it.")
        } catch Persistence.Failure.diaryChanged {}

        try store.selectAndReload(target.id)
        XCTAssertTrue(store.canReplaceSelectedDiary)
        let interrupted = await gallery.withExclusiveAccess {
            let replacement = Task { try await store.importDiary(imported, replacing: target.id) }
            for _ in 0 ..< 1000 where store.replacingDiaryID == nil {
                await Task.yield()
            }
            XCTAssertEqual(store.replacingDiaryID, target.id)
            XCTAssertEqual(store.selectedID, target.id)
            XCTAssertFalse(store.canReplaceSelectedDiary)
            let oldToken = persistence.authorBackfillAccountToken
            persistence.clearCurrentUserIdentity()
            XCTAssertNotEqual(persistence.authorBackfillAccountToken, oldToken)
            return replacement
        }
        do {
            try await interrupted.value
            XCTFail("An account change while waiting for the gallery must invalidate replacement.")
        } catch Persistence.Failure.diaryChanged {}
        XCTAssertEqual(store.selectedID, target.id)
        XCTAssertNotNil(try persistence.baby(id: target.id))
        XCTAssertNil(try persistence.baby(id: imported.baby.id))

        var invalidMeasurement = try XCTUnwrap(imported.measurements.first)
        invalidMeasurement.value = .infinity
        let invalid = DiarySnapshot(baby: imported.baby, events: imported.events, measurements: [invalidMeasurement])
        do {
            try await store.importDiary(invalid, replacing: target.id)
            XCTFail("Encoding failure after staging the photo move must roll back the replacement.")
        } catch is EncodingError {
            XCTAssertEqual(store.selectedID, target.id)
            XCTAssertEqual(try persistence.baby(id: target.id)?.pinnedPhotoID, photoID)
            XCTAssertEqual(try persistence.photos(babyID: target.id), [photo])
            XCTAssertEqual(try persistence.events(babyID: target.id), [oldTimer])
            XCTAssertEqual(try persistence.measurements(babyID: target.id), [oldMeasurement])
            XCTAssertNil(try persistence.baby(id: imported.baby.id))
            XCTAssertEqual(try Data(contentsOf: journalURL), originalJournal)
        }

        try await assertHealthPreventsDiaryReplacement(store: store, snapshot: imported, target: target.id)
        try await store.importDiary(imported, replacing: target.id)
        let movedJournal = try JSONDecoder().decode(PhotoImportJournal.self, from: Data(contentsOf: journalURL))
        XCTAssertEqual(movedJournal.imports, [imported.baby.id.uuidString + ":" + hash: photoID])
        XCTAssertEqual(store.selectedID, imported.baby.id)
        XCTAssertEqual(store.baby?.name, source.name)
        XCTAssertEqual(store.baby?.pinnedPhotoID, photoID)
        XCTAssertEqual(store.active, imported.events)
        XCTAssertNil(store.eventsByID[oldTimer.id])
        XCTAssertEqual(store.measurements, imported.measurements)
        XCTAssertEqual(Set(store.visibleBabies.map(\.id)), Set([source.id, imported.baby.id]))

        let reopened = Persistence(directory: directory)
        try await reopened.load()
        XCTAssertNil(try reopened.baby(id: target.id))
        XCTAssertTrue(try reopened.events(babyID: target.id).isEmpty)
        XCTAssertTrue(try reopened.measurements(babyID: target.id).isEmpty)
        XCTAssertTrue(try reopened.photos(babyID: target.id).isEmpty)
        XCTAssertEqual(try reopened.events(babyID: source.id), [newTimer])
        XCTAssertEqual(try reopened.measurements(babyID: source.id), [newMeasurement])
        var movedPhoto = photo
        movedPhoto.babyID = imported.baby.id
        XCTAssertEqual(try reopened.photos(babyID: imported.baby.id), [movedPhoto])
        XCTAssertEqual(try reopened.photoData(id: photoID), image)
        XCTAssertEqual(try reopened.photoData(id: photoID, thumbnail: true), thumbnail)

        // On relaunch after a failed journal write, the disk still has the old key.
        try originalJournal.write(to: journalURL, options: .atomic)
        let reopenedGallery = PhotoGalleryStore(persistence: reopened, directory: directory)
        await reopenedGallery.importPhoto(data: image, assetIdentifier: nil, babyID: imported.baby.id)
        XCTAssertNil(reopenedGallery.errorMessage)
        XCTAssertEqual(try reopened.photos(babyID: imported.baby.id), [movedPhoto])

        // DR / RE: a retained ambiguous Health marker counts as occupied even
        // without HealthRow data, so replacement cannot erase a foreign profile.
        try await store.health.preserveAmbiguousDiary(imported.baby.id)
        do {
            try await store.importDiary(imported, replacing: imported.baby.id)
            XCTFail("A retained draft or sync checkpoint must block replacement")
        } catch AppStore.DiaryReplacementFailure.containsHealthRecords {}
        XCTAssertNotNil(try persistence.baby(id: imported.baby.id))
    }

    private struct PhotoImportJournal: Decodable {
        let imports: [String: UUID]
    }

    // E: replacing a diary changes its UUID; stored Health data must not be orphaned, even after revocation.
    private func assertHealthPreventsDiaryReplacement(
        store: AppStore,
        snapshot: DiarySnapshot,
        target: UUID
    ) async throws {
        let health = store.health
        await health.waitForLoad()
        let record = HealthRecord(babyID: target, body: .visit(MedicalVisit(title: "Визит", start: Date())))
        try await health.create([record], epoch: health.epoch)
        for access in [MalyshPro.Access.free, .revoked] {
            store.setHealthProAccess(access)
            do {
                try await store.importDiary(snapshot, replacing: target)
                XCTFail("Replacement must not orphan Health records with access \(access).")
            } catch AppStore.DiaryReplacementFailure.containsHealthRecords {}
            XCTAssertEqual(store.selectedID, target)
            XCTAssertNotNil(try store.persistence.baby(id: target))
            XCTAssertNil(try store.persistence.baby(id: snapshot.baby.id))
        }

        store.setHealthProAccess(.free)
        await health.waitForLoad()
        let saved = try XCTUnwrap(health.records.first)
        XCTAssertEqual(saved.id, record.id)
        try await health.delete(saved)
    }

    // E: ongoing timers must survive export, import and restart without changing the original timers.
    func testImportPreservesConcurrentTimersAndFinishesOnlyTheCopy() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let baby = Baby(name: "Дневник с таймерами")
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: "widgetCommands.\(baby.id.uuidString)") }
        let start = Date(timeIntervalSince1970: 1_704_067_200.125)
        let concurrentSleepStart = start.addingTimeInterval(5)
        let breastStart = start.addingTimeInterval(10)
        let switchTime = breastStart.addingTimeInterval(30)
        let finishTime = switchTime.addingTimeInterval(45)
        let copy: DiarySnapshot
        let originalTimers: [CareEvent]
        do {
            let persistence = Persistence(directory: directory)
            try await persistence.load()
            try persistence.saveBaby(baby)
            let store = AppStore(persistence: persistence)
            await store.load(checkCloudAccount: false)
            try store.recordWidgetAction(.startSleep, babyID: baby.id, commandID: UUID(), at: start)
            try store.recordWidgetAction(.startBreastLeft, babyID: baby.id, commandID: UUID(), at: breastStart)
            let breast = try XCTUnwrap(store.active.first { $0.kind == .breast })
            try store.switchSide(eventID: breast.id, babyID: baby.id, to: .right, at: switchTime)
            // Model the persisted result of two parents starting sleep while offline.
            try store.save(CareEvent(babyID: baby.id, kind: .sleep, start: concurrentSleepStart))
            originalTimers = store.active

            let document = try await persistence.exportDiary(id: baby.id)
            copy = try DiarySnapshot.importedCopy(from: document.data)
            XCTAssertEqual(copy.activeTimerKinds, [.sleep, .breast])
            XCTAssertEqual(copy.events.filter { $0.kind == .sleep }.count, 2)

            var archive = try XCTUnwrap(JSONSerialization.jsonObject(with: document.data) as? [String: Any])
            let events = try XCTUnwrap(archive["events"] as? [[String: Any]])
            let duplicate = try XCTUnwrap(events.first { $0["kind"] as? String == EventKind.sleep.rawValue })
            archive["events"] = events + [duplicate]
            let duplicateID = try JSONSerialization.data(withJSONObject: archive)
            XCTAssertThrowsError(try DiarySnapshot.importedCopy(from: duplicateID), "Duplicate event UUID.")

            var invalidEvents = events
            let breastIndex = try XCTUnwrap(events.firstIndex { $0["kind"] as? String == EventKind.breast.rawValue })
            let exportedStart = try XCTUnwrap(events[breastIndex]["start"] as? String)
            invalidEvents[breastIndex]["sideStartedAt"] = exportedStart
            archive["events"] = invalidEvents
            let invalidSideStart = try JSONSerialization.data(withJSONObject: archive)
            XCTAssertThrowsError(
                try DiarySnapshot.importedCopy(from: invalidSideStart),
                "A breast timer with accumulated time cannot have its current side start at the session start."
            )

            try await store.importDiary(copy)
        }

        let reopened = Persistence(directory: directory)
        let store = AppStore(persistence: reopened)
        await store.load(checkCloudAccount: false)
        try store.selectAndReload(copy.baby.id)
        XCTAssertEqual(Set(store.active.map(\.id)), Set(copy.events.map(\.id)))
        let sleep = try XCTUnwrap(store.active.first { $0.kind == .sleep && $0.start == start })
        let concurrentSleep = try XCTUnwrap(store.active
            .first { $0.kind == .sleep && $0.start == concurrentSleepStart })
        let breast = try XCTUnwrap(store.active.first { $0.kind == .breast })
        XCTAssertEqual(breast.start, breastStart)
        XCTAssertEqual(breast.side, .right)
        XCTAssertEqual(breast.sideStartedAt, switchTime)
        XCTAssertEqual(breast.leftSeconds, 30)
        XCTAssertEqual(breast.rightSeconds, 0)

        try store.finish(eventID: sleep.id, babyID: copy.baby.id, at: finishTime)
        XCTAssertEqual(try reopened.event(id: sleep.id, babyID: copy.baby.id)?.end, finishTime)
        XCTAssertTrue(store.active.contains(concurrentSleep))
        XCTAssertEqual(try reopened.event(id: concurrentSleep.id, babyID: copy.baby.id), concurrentSleep)

        for timer in [concurrentSleep, breast] {
            try store.finish(eventID: timer.id, babyID: copy.baby.id, at: finishTime)
            XCTAssertEqual(try reopened.event(id: timer.id, babyID: copy.baby.id)?.end, finishTime)
        }
        XCTAssertTrue(store.active.isEmpty)
        XCTAssertEqual(store.eventsByID[breast.id]?.leftSeconds, 30)
        XCTAssertEqual(store.eventsByID[breast.id]?.rightSeconds, 45)
        try store.selectAndReload(baby.id)
        XCTAssertEqual(store.active, originalTimers)
    }

    // E/UI: a preview authorizes only the request it was read for; diary removal stops delivery.
    func testStalePreviewCannotAuthorizeExportOrContinueAfterAccessLoss() async throws {
        let persistence = Persistence(inMemory: true)
        try await persistence.load()
        let baby = Baby(name: "Дневник")
        let other = Baby(name: "Другой дневник")
        try persistence.saveBaby(baby)
        try persistence.saveBaby(other)
        let now = Date()
        try persistence.saveEvent(CareEvent(babyID: baby.id, kind: .diaper, start: now, diaperType: .wet))
        let store = AppStore(persistence: persistence)
        await store.load(checkCloudAccount: false)
        let generation = persistence.generation
        let accessRevision = store.autoExportAccessRevision
        let today = try DiaryExportPeriod.today.resolve(now: now, calendar: .current)
        let yesterday = try DiaryExportPeriod.yesterday.resolve(now: now, calendar: .current)
        let target = try XCTUnwrap(store.exportTarget(for: baby.id))
        XCTAssertEqual(target.generation, generation)

        let request = DiaryPeriodExportView.Request(
            diaryID: baby.id, generation: generation, range: today, retry: 0, accessRevision: accessRevision
        )
        let summary = try await persistence.previewCompactDiary(id: baby.id, range: today, asOf: now)
        let preview = DiaryPeriodExportView.Preview(request: request, summary: summary)
        XCTAssertEqual(preview.summary?.eventCount, 1)
        XCTAssertTrue(request.allowsDelivery(from: preview, isDelivering: false))
        XCTAssertFalse(request.allowsDelivery(from: preview, isDelivering: true))
        XCTAssertFalse(request.allowsDelivery(
            from: DiaryPeriodExportView.Preview(request: request, summary: nil), isDelivering: false
        ))

        let staleRequests = [
            DiaryPeriodExportView.Request(
                diaryID: baby.id, generation: generation, range: yesterday,
                retry: 0, accessRevision: accessRevision
            ),
            DiaryPeriodExportView.Request(
                diaryID: other.id, generation: generation, range: today,
                retry: 0, accessRevision: accessRevision
            ),
            DiaryPeriodExportView.Request(
                diaryID: baby.id, generation: UUID(), range: today,
                retry: 0, accessRevision: accessRevision
            ),
            DiaryPeriodExportView.Request(
                diaryID: baby.id, generation: generation, range: today,
                retry: 0, accessRevision: UUID()
            ),
        ]
        for stale in staleRequests {
            XCTAssertFalse(stale.allowsDelivery(from: preview, isDelivering: false))
            XCTAssertFalse(stale.isCurrent(request))
        }
        XCTAssertTrue(request.isCurrent(request))

        try await store.removeDiaries(.all)
        XCTAssertNil(store.baby)
        XCTAssertNil(store.exportTarget(for: baby.id))
    }

    // E/UI: revoking Pro while an export is being prepared invalidates the captured request
    // before save or share can be presented; the stale preview cannot start another delivery.
    func testProRevocationDuringExportPreparationStopsDelivery() async throws {
        let persistence = Persistence(inMemory: true)
        try await persistence.load()
        let baby = Baby(name: "Дневник")
        try persistence.saveBaby(baby)
        let now = Date()
        try persistence.saveEvent(CareEvent(babyID: baby.id, kind: .diaper, start: now, diaperType: .wet))
        let store = AppStore(persistence: persistence)
        await store.load(checkCloudAccount: false)
        let target = try XCTUnwrap(store.exportTarget(for: baby.id))
        var selection = DiaryExportPeriodSelection()
        selection.period = .today

        for delivery in [DiaryPeriodExportModel.Delivery.save, .share] {
            var access = MalyshPro.Access.purchased
            var resume: CheckedContinuation<Void, Never>?
            let reachedSessionAccess = expectation(
                description: "Export waits for the final Pro access check (\(delivery))"
            )
            let model = DiaryPeriodExportModel(
                store: store, target: target, selection: selection,
                proAccess: { access },
                sessionAccess: {
                    await withCheckedContinuation {
                        resume = $0
                        reachedSessionAccess.fulfill()
                    }
                    return access
                }
            )
            model.now = now
            let request = try XCTUnwrap(model.request)
            await model.loadPreview(request)
            XCTAssertEqual(model.preview?.summary?.eventCount, 1)
            XCTAssertTrue(model.canDeliver(model.request))
            model.beginExport(delivery)
            let job = try XCTUnwrap(model.exportJob)
            let export = Task { await model.export(job) }

            await fulfillment(of: [reachedSessionAccess], timeout: 5)
            access = .revoked
            XCTAssertNil(model.request)
            resume?.resume()
            await export.value
            resume = nil

            XCTAssertNil(model.exportJob)
            XCTAssertNil(model.document)
            XCTAssertFalse(model.showsExporter)
            XCTAssertNil(model.sharedFile)

            for next in [DiaryPeriodExportModel.Delivery.save, .share] {
                model.beginExport(next)
                XCTAssertNil(model.exportJob)
            }
            XCTAssertNil(model.document)
            XCTAssertFalse(model.showsExporter)
            XCTAssertNil(model.sharedFile)
        }
    }

    func testCorruptSelectedDiaryFailsInsteadOfProducingPartialExport() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory)
        try await persistence.load()
        let baby = Baby(name: "Профиль")
        try persistence.saveBaby(baby)

        let context = persistence.container.viewContext
        let record = NSEntityDescription.insertNewObject(forEntityName: "EventRecord", into: context)
        try context.assign(record, to: XCTUnwrap(persistence.privateStore))
        record.setValue(baby.id, forKey: "babyID")
        try context.save()

        do {
            _ = try await persistence.exportDiary(id: baby.id)
            XCTFail("Corrupt data must fail the entire export.")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .coderReadCorrupt)
        }

        do {
            _ = try await persistence.readDiarySnapshot(id: baby.id)
            XCTFail("Corrupt data must fail the PDF snapshot.")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .coderReadCorrupt)
        }

        context.delete(record)
        try context.save()
        let snapshot = try await persistence.readDiarySnapshot(id: baby.id)
        XCTAssertTrue(snapshot.events.isEmpty)
        XCTAssertTrue(snapshot.measurements.isEmpty)
        let emptyDiary = try await persistence.exportDiary(id: baby.id)
        let archive = try XCTUnwrap(JSONSerialization.jsonObject(with: emptyDiary.data) as? [String: Any])
        XCTAssertEqual((archive["events"] as? [Any])?.count, 0)
        XCTAssertEqual((archive["measurements"] as? [Any])?.count, 0)
    }
}
