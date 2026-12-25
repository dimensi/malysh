import CloudKit
import CoreData
import CryptoKit
@testable import Malysh
import XCTest

@MainActor
final class PersistenceTests: XCTestCase {
    // DR: a retry of a completed local deletion must not erase a new root
    // that happens to reuse the old diary UUID.
    func testLocalDeletionTargetDoesNotFollowRecreatedDiaryID() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory)
        try await persistence.load()
        let original = Baby(name: "Исходный")
        try persistence.saveBaby(original)
        let target = try persistence.localDeletionTarget(id: original.id)
        XCTAssertEqual(try persistence.observeLocalDeletionTarget(target), .sameTargetPresent)
        try persistence.removeLocalDeletionTarget(target)
        XCTAssertEqual(try persistence.observeLocalDeletionTarget(target), .targetAbsent)

        var replacement = original
        replacement.name = "Новая запись"
        try persistence.saveBaby(replacement)
        XCTAssertThrowsError(try persistence.observeLocalDeletionTarget(target))
        XCTAssertThrowsError(try persistence.removeLocalDeletionTarget(target))
        XCTAssertEqual(try persistence.baby(id: replacement.id)?.name, replacement.name)
        try await persistence.closeStoresForTesting()
    }

    // DR: unshared roots in the common cloud zone are deleted individually;
    // a retry cannot follow a replacement with the same domain UUID.
    func testCloudPrivateRootDeletionLeavesOtherRootsAndRejectsReplacement() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        persistence.storeAccountProvider = { "account-A" }
        try await persistence.load()
        let original = Baby(name: "Первый")
        let other = Baby(name: "Другой")
        try persistence.saveBaby(original)
        try persistence.saveBaby(other)
        try await persistence.switchCloud(to: true)
        let cloudID = CKRecord.ID(
            recordName: original.id.uuidString,
            zoneID: CKRecordZone.ID(zoneName: "com.apple.coredata.cloudkit.zone", ownerName: CKCurrentUserDefaultName)
        )
        let otherCloudID = CKRecord.ID(recordName: other.id.uuidString, zoneID: cloudID.zoneID)
        let firstPage = try Persistence.mergeCloudRootPage([], changed: [cloudID], deleted: [])
        let secondPage = try Persistence.mergeCloudRootPage(firstPage, changed: [otherCloudID], deleted: [cloudID])
        XCTAssertEqual(secondPage, [otherCloudID])
        XCTAssertThrowsError(try Persistence.mergeCloudRootPage(secondPage, changed: [cloudID], deleted: [cloudID]))
        var remotePresent = true
        persistence.cloudDeletionRecordIDOverride = { _ in nil }
        do {
            _ = try await persistence.cloudDeletionTarget(id: original.id, invited: false)
            XCTFail("An unexported root cannot authorize cloud deletion")
        } catch Persistence.Failure.diarySyncPending {}
        persistence.cloudDeletionRecordIDOverride = { _ in cloudID }
        persistence.cloudDeletionRecordExistsOverride = { _ in throw HealthSyncError.denied }
        do {
            _ = try await persistence.cloudDeletionTarget(id: original.id, invited: false)
            XCTFail("Denied access cannot be treated as a missing root")
        } catch HealthSyncError.denied {}
        XCTAssertEqual(try persistence.baby(id: original.id)?.name, original.name)
        persistence.cloudDeletionRecordExistsOverride = { recordID in
            XCTAssertEqual(recordID, cloudID)
            return remotePresent
        }
        let (target, membership) = try await persistence.cloudDeletionTarget(id: original.id, invited: false)
        XCTAssertNil(membership)
        XCTAssertEqual(target.scope, .privateCloudRoot)
        XCTAssertEqual(try persistence.observeCloudPrivateRootDeletionTarget(target), .sameTargetPresent)
        XCTAssertTrue(try persistence.cloudDeletionOriginalRootExists(target))
        try persistence.removeCloudPrivateRootDeletionTarget(target)
        XCTAssertEqual(try persistence.observeCloudPrivateRootDeletionTarget(target), .targetAbsent)
        XCTAssertFalse(try persistence.cloudDeletionOriginalRootExists(target))
        let beforeCloudExport = try await persistence.observeCloudPrivateRootRemote(target)
        XCTAssertTrue(beforeCloudExport)
        remotePresent = false
        let afterCloudExport = try await persistence.observeCloudPrivateRootRemote(target)
        XCTAssertFalse(afterCloudExport)
        XCTAssertEqual(try persistence.baby(id: other.id)?.name, other.name)
        var replacement = original
        replacement.name = "Новый"
        try persistence.saveBaby(replacement)
        XCTAssertEqual(try persistence.observeCloudPrivateRootDeletionTarget(target), .targetAbsent)
        XCTAssertFalse(try persistence.cloudDeletionOriginalRootExists(target))
        XCTAssertTrue(try persistence.cloudDeletionHasReplacement(target))
        XCTAssertThrowsError(try persistence.removeCloudPrivateRootDeletionTarget(target))
        XCTAssertEqual(try persistence.baby(id: original.id)?.name, replacement.name)
        remotePresent = true
        let (replacementTarget, _) = try await persistence.cloudDeletionTarget(id: replacement.id, invited: false)
        let context = persistence.container.viewContext
        let orphan = NSEntityDescription.insertNewObject(forEntityName: "EventRecord", into: context)
        try context.assign(orphan, to: XCTUnwrap(persistence.privateStore))
        orphan.setValue(replacement.id, forKey: "babyID")
        orphan.setValue(UUID(), forKey: "id")
        try context.save()
        XCTAssertThrowsError(try persistence.removeCloudPrivateRootDeletionTarget(replacementTarget))
        XCTAssertEqual(try persistence.baby(id: replacement.id)?.name, replacement.name)
        XCTAssertFalse(orphan.isDeleted)
        // DA/DR: the account changed during the native read, before the
        // notification. Its reply cannot confirm absence or leave A usable.
        persistence.cloudDeletionRecordExistsOverride = { _ in
            persistence.storeAccountProvider = { "account-B" }
            return false
        }
        do {
            _ = try await persistence.observeCloudPrivateRootRemote(replacementTarget)
            XCTFail("The second account cannot acknowledge deletion in the first")
        } catch Persistence.Failure.accountUnavailable {}
        XCTAssertTrue(persistence.isStoreAccessSuspended)
        try await persistence.closeStoresForTesting()
    }

    func testUnknownStoreOwnershipDoesNotOpenExistingSQLite() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // The model and the two filenames are unchanged from main c03c81f.
        // Create the pair directly, without running the new ownership writer.
        let model = Persistence(directory: directory).container.managedObjectModel
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        let options: [AnyHashable: Any] = [
            NSPersistentHistoryTrackingKey: true,
            NSPersistentStoreRemoteChangeNotificationPostOptionKey: true,
        ]
        let stores = try DiaryStoreOwnership.databaseNames.map {
            try coordinator.addPersistentStore(
                ofType: NSSQLiteStoreType, configurationName: nil,
                at: directory.appendingPathComponent($0), options: options
            )
        }
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        let baby = Baby(name: "Сохранённые данные")
        let row = NSEntityDescription.insertNewObject(forEntityName: "BabyRecord", into: context)
        try context.assign(row, to: stores[0])
        row.setValue(baby.id, forKey: "id")
        row.setValue(baby.name, forKey: "name")
        row.setValue(baby.birthDate, forKey: "birthDate")
        try row.setValue(JSONEncoder().encode(baby), forKey: "payload")
        try context.save()
        context.reset()
        for store in stores {
            try coordinator.remove(store)
        }
        let proof = directory.appendingPathComponent("DiaryStoreAccess.json")
        XCTAssertFalse(FileManager.default.fileExists(atPath: proof.path))
        let privateURL = directory.appendingPathComponent("Malysh-private.sqlite")
        let before = try DiaryStoreOwnership.databaseNames.map {
            try Data(contentsOf: directory.appendingPathComponent($0))
        }
        for (cloudEnabled, account) in [(false, "account-A"), (true, "account-A"), (true, "account-B")] {
            let reopened = Persistence(directory: directory, cloudEnabled: cloudEnabled) {
                $0.cloudKitContainerOptions = nil
            }
            reopened.storeAccountProvider = { account }
            do {
                try await reopened.load()
                XCTFail("An existing store with unknown ownership must not be opened")
                try await reopened.closeStoresForTesting()
            } catch {
                XCTAssertFalse(reopened.isLoaded)
                XCTAssertTrue(reopened.container.persistentStoreCoordinator.persistentStores.isEmpty)
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: proof.path))
            XCTAssertEqual(try DiaryStoreOwnership.databaseNames.map {
                try Data(contentsOf: directory.appendingPathComponent($0))
            }, before)
        }
        // Only the test fixture, not the application, opens the isolated source.
        let oldStore = try coordinator.addPersistentStore(
            ofType: NSSQLiteStoreType, configurationName: nil, at: privateURL, options: options
        )
        let rows = try context.fetch(NSFetchRequest<NSManagedObject>(entityName: "BabyRecord"))
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(
            try JSONDecoder().decode(Baby.self, from: XCTUnwrap(rows.first?.value(forKey: "payload") as? Data)),
            baby
        )
        context.reset()
        try coordinator.remove(oldStore)
        let recoveryOnly = directory.appendingPathComponent("recovery-only")
        try FileManager.default.createDirectory(
            at: recoveryOnly.appendingPathComponent(PairedRecoveryJournalStore.directoryName),
            withIntermediateDirectories: true
        )
        XCTAssertThrowsError(try DiaryStoreOwnership.readOrCreate(in: recoveryOnly, initial: .local))
    }

    func testMissingStoreOfBoundPairIsNotRecreatedAsAnEmptyDiary() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let initial = Persistence(directory: directory)
        try await initial.load()
        try initial.saveBaby(Baby(name: "Сохранённый дневник"))
        for store in initial.container.persistentStoreCoordinator.persistentStores {
            try initial.container.persistentStoreCoordinator.remove(store)
        }
        let missing = directory.appendingPathComponent("Malysh-shared.sqlite")
        try FileManager.default.removeItem(at: missing)
        let reopened = Persistence(directory: directory)
        do {
            try await reopened.load()
            XCTFail("A missing store in an established pair must not be silently recreated")
            for store in reopened.container.persistentStoreCoordinator.persistentStores {
                try reopened.container.persistentStoreCoordinator.remove(store)
            }
        } catch {
            XCTAssertFalse(reopened.isLoaded)
            XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
            XCTAssertTrue(FileManager.default.fileExists(
                atPath: directory.appendingPathComponent("Malysh-private.sqlite").path
            ))
        }
    }

    // DA: an interruption during the first proven creation must be recoverable,
    // unlike a missing half of an already committed pair.
    func testInterruptedFirstLocalStoreCreationCanResumeOffline() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let initial = try DiaryStoreOwnership.readOrCreate(in: directory, initial: .local)
        XCTAssertTrue(initial.initializing)
        let prepared = Persistence(directory: directory)
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: prepared.container.managedObjectModel)
        let privateStore = try coordinator.addPersistentStore(
            ofType: NSSQLiteStoreType, configurationName: nil,
            at: directory.appendingPathComponent("Malysh-private.sqlite"), options: nil
        )
        try coordinator.remove(privateStore)
        let resumed = Persistence(directory: directory)
        resumed.storeAccountProvider = { throw Persistence.Failure.accountUnavailable }
        try await resumed.load()
        XCTAssertTrue(resumed.isLoaded)
        XCTAssertTrue(try resumed.babies().isEmpty)
        let proof = try JSONDecoder().decode(
            DiaryStoreOwnership.self,
            from: Data(contentsOf: directory.appendingPathComponent(DiaryStoreOwnership.filename))
        )
        XCTAssertFalse(proof.initializing)
        XCTAssertEqual(proof.scope, .local)
        try await resumed.closeStoresForTesting()
        let reopened = Persistence(directory: directory)
        reopened.storeAccountProvider = { throw Persistence.Failure.accountUnavailable }
        try await reopened.load()
        XCTAssertTrue(try reopened.babies().isEmpty)
        try await reopened.closeStoresForTesting()
    }

    func testAccountBoundStoreIsNotOpenedForAnotherAccount() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let initial = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        initial.storeAccountProvider = { "account-A" }
        try await initial.load()
        let baby = Baby(name: "Владелец A")
        try initial.saveBaby(baby)
        try await initial.switchCloud(to: true)
        let proofURL = directory.appendingPathComponent(DiaryStoreOwnership.filename)
        let proofBeforeRecovery = try Data(contentsOf: proofURL)
        let recovery = directory.appendingPathComponent(PairedRecoveryJournalStore.directoryName)
        try FileManager.default.createDirectory(at: recovery, withIntermediateDirectories: true)
        try Data("unfinished".utf8).write(to: recovery.appendingPathComponent("pending.json"))
        try initial.recordCloudRequest(false)
        XCTAssertEqual(try Data(contentsOf: proofURL), proofBeforeRecovery)
        try FileManager.default.removeItem(at: recovery)
        try await initial.switchCloud(to: false)
        initial.storeAccountProvider = { throw Persistence.Failure.accountUnavailable }
        do {
            try await initial.switchCloud(to: true)
            XCTFail("Cached A cannot authorize a fresh mirroring connection")
        } catch Persistence.Failure.accountUnavailable {}
        XCTAssertFalse(initial.cloudEnabled)
        XCTAssertEqual(try initial.babies(), [baby])
        initial.storeAccountProvider = { "account-B" }
        do {
            try await initial.switchCloud(to: true)
            XCTFail("Account B cannot attach A before CKAccountChanged")
        } catch Persistence.Failure.accountUnavailable {}
        XCTAssertFalse(initial.isLoaded)
        await initial.waitForAccountInvalidation()

        let other = Persistence(directory: directory, cloudEnabled: true) { $0.cloudKitContainerOptions = nil }
        let otherContainer = other.container
        other.storeAccountProvider = { "account-B" }
        do {
            try await other.load()
            XCTFail("Account B must not open account A's store")
            for store in other.container.persistentStoreCoordinator.persistentStores {
                try other.container.persistentStoreCoordinator.remove(store)
            }
        } catch {
            XCTAssertFalse(other.isLoaded)
            XCTAssertTrue(otherContainer.persistentStoreCoordinator.persistentStores.isEmpty)
        }

        let offline = Persistence(directory: directory)
        let offlineContainer = offline.container
        offline.storeAccountProvider = { throw Persistence.Failure.accountUnavailable }
        do {
            try await offline.load()
            XCTFail("An account-bound store must not become local merely because identity is unavailable")
            for store in offline.container.persistentStoreCoordinator.persistentStores {
                try offline.container.persistentStoreCoordinator.remove(store)
            }
        } catch {
            XCTAssertFalse(offline.isLoaded)
            XCTAssertTrue(offlineContainer.persistentStoreCoordinator.persistentStores.isEmpty)
        }

        let original = Persistence(directory: directory, cloudEnabled: true) { $0.cloudKitContainerOptions = nil }
        original.storeAccountProvider = { "account-A" }
        try await original.load()
        XCTAssertEqual(try original.babies(), [baby])
        original.storeAccountProvider = { throw Persistence.Failure.accountUnavailable }
        try await original.switchCloud(to: false)
        XCTAssertEqual(try original.babies(), [baby], "A verified session must remain usable without the network")
        XCTAssertFalse(original.rememberCurrentUserRecordName("account-B"))
        XCTAssertFalse(original.isLoaded, "A newly verified different account must immediately suspend the old store")
        for store in original.container.persistentStoreCoordinator.persistentStores {
            try original.container.persistentStoreCoordinator.remove(store)
        }
    }

    func testAccountChangeDuringIdentityResolutionCannotAttachStores() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory, cloudEnabled: true) { $0.cloudKitContainerOptions = nil }
        let entered = expectation(description: "identity request started")
        var identityReply: CheckedContinuation<String, Error>?
        persistence.storeAccountProvider = {
            try await withCheckedThrowingContinuation { continuation in
                identityReply = continuation
                entered.fulfill()
            }
        }
        let opening = Task { try await persistence.load() }
        await fulfillment(of: [entered], timeout: 5)
        persistence.handleAccountChanged()
        try XCTUnwrap(identityReply).resume(returning: "account-A")
        do {
            try await opening.value
            XCTFail("An identity reply from before the account change must not attach stores")
        } catch {
            XCTAssertFalse(persistence.isLoaded)
            XCTAssertTrue(persistence.container.persistentStoreCoordinator.persistentStores.isEmpty)
        }
    }

    func testAccountChangeDetachesBeforeRejectedSwitch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let initial = Persistence(directory: directory)
        try await initial.load()
        let baby = Baby(name: "Исходный локальный")
        try initial.saveBaby(baby)
        try await initial.closeStoresForTesting()
        let persistence = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        persistence.storeAccountProvider = { "account-A" }
        var preflight = false
        persistence.beforeCloudPairCommit = { candidate in
            preflight = true
            XCTAssertTrue(candidate.container.persistentStoreDescriptions.allSatisfy {
                $0.cloudKitContainerOptions == nil
            })
        }
        try await persistence.switchCloud(to: true)
        XCTAssertTrue(preflight, "A switch before load must still preflight and commit local ownership")
        XCTAssertEqual(try persistence.babies(), [baby])
        let oldContainer = persistence.container
        let proof = directory.appendingPathComponent(DiaryStoreOwnership.filename)
        let beforeChange = try Data(contentsOf: proof)
        // A confirmed sign-out invalidates ownership even without a notification.
        persistence.clearCurrentUserIdentity()
        XCTAssertThrowsError(try persistence.recordCloudRequest(false))
        XCTAssertEqual(try Data(contentsOf: proof), beforeChange)
        persistence.storeAccountProvider = { "account-B" }
        do {
            try await persistence.switchCloud(to: true, reopen: true)
            XCTFail("B must not reopen A's stores")
        } catch {}
        await persistence.waitForAccountInvalidation()
        XCTAssertFalse(persistence.isLoaded)
        XCTAssertTrue(oldContainer.persistentStoreCoordinator.persistentStores.isEmpty)
    }

    func testLocalToCloudCandidateDoesNotReplaceSourceBeforeCommit() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        // Leave CloudKit configured here. Preflight itself must remove it.
        let original = Persistence(directory: directory)
        original.storeAccountProvider = { "account-A" }
        try await original.load()
        let baby = Baby(name: "Локальный")
        let candidateOnly = Baby(name: "Только кандидат")
        try original.saveBaby(baby)
        try await assertRecoveryBlocksOwnershipChange(original, directory: directory, baby: baby)
        let candidates = directory.appendingPathComponent(DiaryStoreOwnership.candidatesDirectory)
        try Data("not a directory".utf8).write(to: candidates)
        do {
            try await original.switchCloud(to: true)
            XCTFail("Candidate preparation failure must not replace the local stores")
        } catch {}
        XCTAssertEqual(try original.babies(), [baby])
        XCTAssertFalse(original.cloudEnabled)
        try FileManager.default.removeItem(at: candidates)
        try await assertUnprovenCandidateBlocksSwitch(original, candidates: candidates, baby: baby)
        original.beforeCloudPairCommit = { candidate in
            XCTAssertTrue(candidate.container.persistentStoreDescriptions.allSatisfy {
                $0.cloudKitContainerOptions == nil
            }, "Preflight must not start CloudKit mirroring")
            let coordinator = candidate.container.persistentStoreCoordinator
            let privateStore = try XCTUnwrap(coordinator.persistentStores.first {
                $0.url?.lastPathComponent == "Malysh-private.sqlite"
            })
            let context = candidate.container.viewContext
            let row = NSEntityDescription.insertNewObject(forEntityName: "BabyRecord", into: context)
            try context.assign(row, to: privateStore)
            row.setValue(candidateOnly.id, forKey: "id")
            row.setValue(candidateOnly.name, forKey: "name")
            row.setValue(candidateOnly.birthDate, forKey: "birthDate")
            try row.setValue(JSONEncoder().encode(candidateOnly), forKey: "payload")
            try context.save()
            throw CocoaError(.userCancelled)
        }
        do {
            try await original.switchCloud(to: true)
            XCTFail("The interrupted candidate must not be adopted")
        } catch {}
        XCTAssertEqual(try original.babies(), [baby])
        let event = CareEvent(babyID: baby.id, kind: .bottle, volumeML: 90)
        try original.saveEvent(event)
        try await original.closeStoresForTesting()

        let offline = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        offline.storeAccountProvider = { throw Persistence.Failure.accountUnavailable }
        try await offline.load()
        XCTAssertEqual(try offline.babies(), [baby])
        XCTAssertEqual(try offline.events(babyID: baby.id), [event])
        offline.storeAccountProvider = { "account-A" }
        try await offline.switchCloud(to: true)
        XCTAssertEqual(try offline.babies(), [baby])
        XCTAssertEqual(try offline.events(babyID: baby.id), [event])
        XCTAssertTrue(offline.container.persistentStoreCoordinator.persistentStores.allSatisfy {
            $0.url?.path.contains(DiaryStoreOwnership.candidatesDirectory) == true
        })
        let model = offline.container.managedObjectModel
        try await offline.closeStoresForTesting()

        // Core Data can truncate an SQLite store rather than unlink it. Verify
        // the old pair contains no diary rows, not just whether files exist.
        let oldCoordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        for name in DiaryStoreOwnership.databaseNames {
            _ = try oldCoordinator.addPersistentStore(
                ofType: NSSQLiteStoreType, configurationName: nil,
                at: directory.appendingPathComponent(name), options: nil
            )
        }
        let oldContext = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        oldContext.persistentStoreCoordinator = oldCoordinator
        for entity in ["BabyRecord", "EventRecord"] {
            XCTAssertEqual(try oldContext.count(for: NSFetchRequest<NSFetchRequestResult>(entityName: entity)), 0)
        }
        oldContext.reset()
        for store in oldCoordinator.persistentStores {
            try oldCoordinator.remove(store)
        }

        let reopened = Persistence(directory: directory, cloudEnabled: true) { $0.cloudKitContainerOptions = nil }
        reopened.storeAccountProvider = { "account-A" }
        try await reopened.load()
        XCTAssertEqual(try reopened.babies(), [baby])
        XCTAssertEqual(try reopened.events(babyID: baby.id), [event])
        try await reopened.closeStoresForTesting()
        // Losing the selection proof must not make a committed candidate look
        // like a fresh installation, even after the old source was discarded.
        for name in DiaryStoreOwnership.databaseNames {
            for suffix in ["", "-wal", "-shm"] {
                let source = directory.appendingPathComponent(name + suffix)
                if FileManager.default.fileExists(atPath: source.path) {
                    try FileManager.default.removeItem(at: source)
                }
            }
        }
        try FileManager.default.removeItem(at: directory.appendingPathComponent(DiaryStoreOwnership.filename))
        let unproven = Persistence(directory: directory)
        do {
            try await unproven.load()
            XCTFail("A surviving candidate without a proof is not an empty local diary")
            for store in unproven.container.persistentStoreCoordinator.persistentStores {
                try unproven.container.persistentStoreCoordinator.remove(store)
            }
        } catch {
            XCTAssertFalse(unproven.isLoaded)
            let pairDirectories = try FileManager.default.contentsOfDirectory(atPath: candidates.path)
            XCTAssertEqual(pairDirectories.count, 1)
        }
    }

    // DA/P: a committed source change after one physical copy must not be
    // mistaken for a change already included in both candidate stores.
    func testSourceWriteBetweenStoreCopiesDoesNotCommitOrEraseNewData() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        persistence.storeAccountProvider = { "account-A" }
        try await persistence.load()
        let original = Baby(name: "До копирования пары")
        let concurrent = Baby(name: "Между копиями")
        try persistence.saveBaby(original)
        let model = persistence.container.managedObjectModel
        var wroteSource = false
        persistence.afterFirstStoreCopy = {
            try Self.writeDetachedBaby(concurrent, directory: directory, model: model)
            wroteSource = true
        }
        do {
            try await persistence.switchCloud(to: true)
            XCTFail("A write between physical copies must prevent commit")
        } catch {}
        XCTAssertTrue(wroteSource)
        try await assertLocalSourceSurvives(persistence, directory: directory, babies: [original, concurrent])
    }

    func testSourceWriteDuringCloudPreflightDoesNotCommitOrEraseNewData() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        persistence.storeAccountProvider = { "account-A" }
        try await persistence.load()
        let original = Baby(name: "До проверки")
        let concurrent = Baby(name: "Во время проверки")
        try persistence.saveBaby(original)
        var wroteSource = false
        persistence.beforeCloudPairCommit = { candidate in
            try Self.writeDetachedBaby(concurrent, directory: directory, model: candidate.container.managedObjectModel)
            wroteSource = true
        }
        do {
            try await persistence.switchCloud(to: true)
            XCTFail("A write during preflight must prevent commit")
        } catch {}
        XCTAssertTrue(wroteSource)
        try await assertLocalSourceSurvives(persistence, directory: directory, babies: [original, concurrent])
    }

    func testSourceWriteDuringFinalAccountCheckDoesNotCommitOrEraseNewData() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        try await persistence.load()
        let original = Baby(name: "Исходный")
        let concurrent = Baby(name: "Во время проверки аккаунта")
        try persistence.saveBaby(original)
        let model = persistence.container.managedObjectModel
        var calls = 0
        persistence.storeAccountProvider = {
            calls += 1
            if calls == 2 {
                try Self.writeDetachedBaby(concurrent, directory: directory, model: model)
            }
            return "account-A"
        }
        do {
            try await persistence.switchCloud(to: true)
            XCTFail("A write during the last account check must prevent commit")
        } catch {}
        XCTAssertEqual(calls, 2)
        try await assertLocalSourceSurvives(persistence, directory: directory, babies: [original, concurrent])
    }

    private nonisolated static func writeDetachedBaby(
        _ baby: Baby, directory: URL, model: NSManagedObjectModel
    ) throws {
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        let store = try coordinator.addPersistentStore(
            ofType: NSSQLiteStoreType, configurationName: nil,
            at: directory.appendingPathComponent("Malysh-private.sqlite"),
            options: [NSPersistentHistoryTrackingKey: true]
        )
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        try context.performAndWait {
            let row = NSEntityDescription.insertNewObject(forEntityName: "BabyRecord", into: context)
            try context.assign(row, to: store)
            row.setValue(baby.id, forKey: "id")
            row.setValue(baby.name, forKey: "name")
            row.setValue(baby.birthDate, forKey: "birthDate")
            try row.setValue(JSONEncoder().encode(baby), forKey: "payload")
            try context.save()
            context.reset()
        }
        try coordinator.remove(store)
    }

    private func assertLocalSourceSurvives(
        _ persistence: Persistence, directory: URL, babies: [Baby]
    ) async throws {
        let expected = Set(babies.map(\.id))
        XCTAssertTrue(persistence.isLoaded)
        XCTAssertFalse(persistence.cloudEnabled)
        XCTAssertEqual(try Set(persistence.babies().map(\.id)), expected)
        let proof = try JSONDecoder().decode(
            DiaryStoreOwnership.self,
            from: Data(contentsOf: directory.appendingPathComponent(DiaryStoreOwnership.filename))
        )
        XCTAssertEqual(proof.scope, .local)
        try await persistence.closeStoresForTesting()
        let offline = Persistence(directory: directory)
        offline.storeAccountProvider = { throw Persistence.Failure.accountUnavailable }
        try await offline.load()
        XCTAssertEqual(try Set(offline.babies().map(\.id)), expected)
        try await offline.closeStoresForTesting()
        let retry = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        retry.storeAccountProvider = { "account-A" }
        try await retry.load()
        try await retry.switchCloud(to: true)
        XCTAssertTrue(retry.cloudEnabled)
        XCTAssertEqual(try Set(retry.babies().map(\.id)), expected)
        try await retry.closeStoresForTesting()
    }

    // P/P1/DA: pending changes and external binary data must survive a
    // normal local-to-cloud switch and reopening without the old support path.
    func testLocalToCloudPreservesPendingSaveAndExternalPhoto() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        persistence.storeAccountProvider = { "account-A" }
        try await persistence.load()
        let baby = Baby(name: "Фотография")
        try persistence.saveBaby(baby)
        let photo = BabyPhoto(babyID: baby.id, capturedAt: Date(), addedBy: "owner", pixelWidth: 100, pixelHeight: 100)
        let image = Data(repeating: 42, count: 2_000_000)
        let thumbnail = Data(repeating: 17, count: 400_000)
        try persistence.savePhoto(photo, imageData: image, thumbnailData: thumbnail)
        let support = directory.appendingPathComponent(".Malysh-private_SUPPORT", isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: support.path), "Fixture must exercise external BLOBs")

        let pending = Baby(name: "Несохранённая запись")
        let context = persistence.container.viewContext
        let row = NSEntityDescription.insertNewObject(forEntityName: "BabyRecord", into: context)
        try context.assign(row, to: XCTUnwrap(persistence.privateStore))
        row.setValue(pending.id, forKey: "id")
        row.setValue(pending.name, forKey: "name")
        row.setValue(pending.birthDate, forKey: "birthDate")
        try row.setValue(JSONEncoder().encode(pending), forKey: "payload")
        XCTAssertTrue(context.hasChanges)

        try await persistence.switchCloud(to: true)
        XCTAssertEqual(try Set(persistence.babies().map(\.id)), [baby.id, pending.id])
        XCTAssertEqual(try persistence.photoData(id: photo.id), image)
        XCTAssertEqual(try persistence.photoData(id: photo.id, thumbnail: true), thumbnail)
        XCTAssertFalse(FileManager.default.fileExists(atPath: support.path))
        try await persistence.closeStoresForTesting()

        let reopened = Persistence(directory: directory, cloudEnabled: true) { $0.cloudKitContainerOptions = nil }
        reopened.storeAccountProvider = { "account-A" }
        try await reopened.load()
        XCTAssertEqual(try Set(reopened.babies().map(\.id)), [baby.id, pending.id])
        XCTAssertEqual(try reopened.photoData(id: photo.id), image)
        XCTAssertEqual(try reopened.photoData(id: photo.id, thumbnail: true), thumbnail)
        try await reopened.closeStoresForTesting()
    }

    // DA/P1: a changed external BLOB after move is not the verified source.
    func testChangedExternalBlobAfterMoveIsNotMarkedOrDeleted() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        persistence.storeAccountProvider = { "account-A" }
        try await persistence.load()
        let baby = Baby(name: "Защищённое фото")
        try persistence.saveBaby(baby)
        let photo = BabyPhoto(babyID: baby.id, capturedAt: Date(), addedBy: "owner", pixelWidth: 10, pixelHeight: 10)
        try persistence.savePhoto(photo, imageData: Data(repeating: 42, count: 2_000_000), thumbnailData: Data([1]))
        let replacement = Data(repeating: 99, count: 2_000_000)
        var changedURL: URL?
        persistence.afterSourceQuarantineMoves = { quarantine in
            let external = quarantine.appendingPathComponent(".Malysh-private_SUPPORT/_EXTERNAL_DATA")
            let names = try FileManager.default.contentsOfDirectory(atPath: external.path)
            let url = try external.appendingPathComponent(XCTUnwrap(names.first))
            try replacement.write(to: url)
            changedURL = url
        }
        do {
            try await persistence.switchCloud(to: true)
            XCTFail("A changed quarantined BLOB must not be marked or erased")
        } catch {}
        XCTAssertFalse(persistence.isLoaded)
        let proofURL = directory.appendingPathComponent(DiaryStoreOwnership.filename)
        let proof = try JSONDecoder().decode(DiaryStoreOwnership.self, from: Data(contentsOf: proofURL))
        XCTAssertEqual(proof.scope, .cloud)
        XCTAssertNotEqual(proof.sourceQuarantined, true)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(changedURL)), replacement)
    }

    // DA/P1: an unproven support file cannot be discarded just because the
    // source tree stayed unchanged during copying.
    func testUncopiedSupportFilePreventsSourceCleanup() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        persistence.storeAccountProvider = { "account-A" }
        try await persistence.load()
        let baby = Baby(name: "Фото с неизвестным файлом")
        try persistence.saveBaby(baby)
        let photo = BabyPhoto(babyID: baby.id, capturedAt: Date(), addedBy: "owner", pixelWidth: 10, pixelHeight: 10)
        try persistence.savePhoto(photo, imageData: Data(repeating: 42, count: 2_000_000), thumbnailData: Data([1]))
        let support = directory.appendingPathComponent(".Malysh-private_SUPPORT")
        let unknown = support.appendingPathComponent("unknown-file")
        let data = Data("unproven data".utf8)
        try data.write(to: unknown)
        var reachedPreflight = false
        persistence.beforeCloudPairCommit = { _ in
            let candidates = directory.appendingPathComponent(DiaryStoreOwnership.candidatesDirectory)
            let name = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: candidates.path).first)
            let copied = candidates.appendingPathComponent(name)
                .appendingPathComponent(".Malysh-private_SUPPORT/unknown-file")
            if FileManager.default.fileExists(atPath: copied.path) {
                try FileManager.default.removeItem(at: copied)
            }
            reachedPreflight = true
        }
        do {
            try await persistence.switchCloud(to: true)
            XCTFail("An uncopied support file must prevent source cleanup")
        } catch {}
        XCTAssertTrue(reachedPreflight)
        XCTAssertEqual(try Data(contentsOf: unknown), data)
        XCTAssertFalse(persistence.cloudEnabled)
        XCTAssertEqual(try persistence.photoData(id: photo.id), Data(repeating: 42, count: 2_000_000))
        try await persistence.closeStoresForTesting()
    }

    // DA: a later installation may have written to the old paths. Those files
    // are not proved to be the inactive source of the previous switch.
    func testReopeningCloudPairDoesNotDestroyUnprovenOldPaths() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        original.storeAccountProvider = { "account-A" }
        try await original.load()
        try original.saveBaby(Baby(name: "Исходный"))
        try await original.switchCloud(to: true)
        let model = original.container.managedObjectModel
        try await original.closeStoresForTesting()

        // Simulate the previous version opening its original private path after
        // the switch, without assuming that a backup exists.
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        let oldURL = directory.appendingPathComponent("Malysh-private.sqlite")
        let oldStore = try coordinator.addPersistentStore(
            ofType: NSSQLiteStoreType, configurationName: nil, at: oldURL, options: nil
        )
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        let baby = Baby(name: "Данные прежней установки")
        let row = NSEntityDescription.insertNewObject(forEntityName: "BabyRecord", into: context)
        try context.assign(row, to: oldStore)
        row.setValue(baby.id, forKey: "id")
        row.setValue(baby.name, forKey: "name")
        row.setValue(baby.birthDate, forKey: "birthDate")
        try row.setValue(JSONEncoder().encode(baby), forKey: "payload")
        try context.save()
        context.reset()
        try coordinator.remove(oldStore)
        let before = try Data(contentsOf: oldURL)

        let reopened = Persistence(directory: directory, cloudEnabled: true) { $0.cloudKitContainerOptions = nil }
        reopened.storeAccountProvider = { "account-A" }
        do {
            try await reopened.load()
            try await reopened.closeStoresForTesting()
        } catch {
            // A safe refusal to open is also acceptable.
        }
        XCTAssertEqual(try Data(contentsOf: oldURL), before)
    }

    func testCommittedCleanupResumesOnlyForUnchangedSource() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        original.storeAccountProvider = { "account-A" }
        try await original.load()
        let baby = Baby(name: "Сохранённый источник")
        try original.saveBaby(baby)
        let model = original.container.managedObjectModel
        try await original.closeStoresForTesting()
        let backup = directory.appendingPathComponent("test-source", isDirectory: true)
        try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        for name in DiaryStoreOwnership.databaseNames {
            try coordinator.replacePersistentStore(at: backup.appendingPathComponent(name),
                                                   withPersistentStoreFrom: directory.appendingPathComponent(name),
                                                   type: .sqlite)
        }
        try await original.load()
        try await original.switchCloud(to: true)
        try await original.closeStoresForTesting()

        // Recreate the exact files left by a crash after the commit but before
        // cleanup, then persist the fingerprints recorded at that boundary.
        for name in DiaryStoreOwnership.databaseNames {
            try coordinator.replacePersistentStore(at: directory.appendingPathComponent(name),
                                                   withPersistentStoreFrom: backup.appendingPathComponent(name),
                                                   type: .sqlite)
        }
        let wal = directory.appendingPathComponent(DiaryStoreOwnership.databaseNames[0] + "-wal")
        if FileManager.default.fileExists(atPath: wal.path) {
            XCTAssertEqual(try Data(contentsOf: wal).count, 0)
            try FileManager.default.removeItem(at: wal)
        }
        var fingerprints: [String: String] = [:]
        for name in DiaryStoreOwnership.databaseNames {
            for suffix in ["", "-wal", "-shm"] {
                let key = name + suffix
                let url = directory.appendingPathComponent(key)
                if FileManager.default.fileExists(atPath: url.path) {
                    fingerprints[key] = try SHA256.hash(data: Data(contentsOf: url))
                        .map { String(format: "%02x", $0) }.joined()
                } else {
                    fingerprints[key] = "absent"
                }
            }
            let key = "." + String(name.dropLast(".sqlite".count)) + "_SUPPORT"
            let url = directory.appendingPathComponent(key)
            if FileManager.default.fileExists(atPath: url.path) {
                let paths = try FileManager.default.subpathsOfDirectory(atPath: url.path).sorted()
                var manifest = ""
                for path in paths {
                    var isDirectory: ObjCBool = false
                    XCTAssertTrue(FileManager.default.fileExists(atPath: url.appendingPathComponent(path).path,
                                                                 isDirectory: &isDirectory))
                    XCTAssertTrue(isDirectory.boolValue, "The fixture must contain no external files")
                    fingerprints[key + "/" + path] = "directory"
                    manifest += "\(path.utf8.count):\(path):directory\n"
                }
                fingerprints[key] = "directory:" + SHA256.hash(data: Data(manifest.utf8))
                    .map { String(format: "%02x", $0) }.joined()
            } else {
                fingerprints[key] = "absent"
            }
        }
        let proof = directory.appendingPathComponent(DiaryStoreOwnership.filename)
        let owner = try JSONDecoder().decode(DiaryStoreOwnership.self, from: Data(contentsOf: proof))
        try owner.withSourceDigests(fingerprints).write(in: directory)
        let privateSource = directory.appendingPathComponent(DiaryStoreOwnership.databaseNames[0])
        let quarantine = owner.storeDirectory(in: directory).appendingPathComponent("CommittedSource")
        try FileManager.default.createDirectory(at: quarantine, withIntermediateDirectories: true)
        let movedPrivate = quarantine.appendingPathComponent(DiaryStoreOwnership.databaseNames[0])
        let privateBytes = try Data(contentsOf: privateSource)
        try FileManager.default.moveItem(at: privateSource, to: movedPrivate)
        XCTAssertEqual(fingerprints[wal.lastPathComponent], "absent")
        let unexpectedWAL = Data("unproven transaction".utf8)
        try unexpectedWAL.write(to: wal)
        let blockedWAL = Persistence(directory: directory, cloudEnabled: true) { $0.cloudKitContainerOptions = nil }
        blockedWAL.storeAccountProvider = { "account-A" }
        do {
            try await blockedWAL.load()
            XCTFail("A new WAL must prevent moving either store")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: movedPrivate), privateBytes)
        XCTAssertEqual(try Data(contentsOf: wal), unexpectedWAL)
        try FileManager.default.removeItem(at: wal)

        let source = directory.appendingPathComponent(DiaryStoreOwnership.databaseNames[1])
        let bytes = try Data(contentsOf: source)
        var changed = bytes
        changed.append(0x42)
        try changed.write(to: source)
        let blocked = Persistence(directory: directory, cloudEnabled: true) { $0.cloudKitContainerOptions = nil }
        blocked.storeAccountProvider = { "account-A" }
        do {
            try await blocked.load()
            XCTFail("Changed source must not be cleaned up")
        } catch {}
        XCTAssertFalse(blocked.isLoaded)
        XCTAssertEqual(try Data(contentsOf: source), changed)
        XCTAssertEqual(try Data(contentsOf: movedPrivate), privateBytes,
                       "The quarantined first store must survive when the second differs")

        try bytes.write(to: source)
        let retry = Persistence(directory: directory, cloudEnabled: true) { $0.cloudKitContainerOptions = nil }
        retry.storeAccountProvider = { "account-A" }
        try await retry.load()
        XCTAssertEqual(try retry.babies(), [baby])
        let completed = try Data(contentsOf: directory.appendingPathComponent(DiaryStoreOwnership.filename))
        XCTAssertNil(try JSONDecoder().decode(DiaryStoreOwnership.self, from: completed).sourceDigests)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        try await retry.closeStoresForTesting()
    }

    func testCommittedCleanupResumesAfterPartialRemoval() async throws {
        for interruption in [1, 2] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let original = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
            original.storeAccountProvider = { "account-A" }
            try await original.load()
            let baby = Baby(name: "Дневник после прерывания")
            try original.saveBaby(baby)
            var removed = 0
            original.afterQuarantinedFileRemoved = {
                removed += 1
                if interruption == 1, removed == 1 {
                    throw CocoaError(.userCancelled)
                }
            }
            original.beforeCleanupProofCleared = {
                if interruption == 2 {
                    throw CocoaError(.userCancelled)
                }
            }
            do {
                try await original.switchCloud(to: true)
                XCTFail("Expected interruption during committed cleanup")
            } catch {}
            XCTAssertFalse(original.isLoaded)
            let proofURL = directory.appendingPathComponent(DiaryStoreOwnership.filename)
            let committed = try JSONDecoder().decode(DiaryStoreOwnership.self, from: Data(contentsOf: proofURL))
            XCTAssertEqual(committed.scope, .cloud)
            XCTAssertEqual(committed.sourceQuarantined, true)

            if interruption == 1 {
                let remaining = committed.storeDirectory(in: directory)
                    .appendingPathComponent("CommittedSource/Malysh-shared.sqlite")
                let saved = try Data(contentsOf: remaining)
                var changed = saved
                changed.append(0x42)
                try changed.write(to: remaining)
                let blocked = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
                blocked.storeAccountProvider = { "account-A" }
                do {
                    try await blocked.load()
                    XCTFail("A changed quarantined file must not be erased on retry")
                } catch {}
                XCTAssertEqual(try Data(contentsOf: remaining), changed)
                try saved.write(to: remaining)
            }

            // A later installation's file at the old path isn't quarantine.
            let oldPath = directory.appendingPathComponent("Malysh-private.sqlite")
            let laterData = Data("new unproven file".utf8)
            try laterData.write(to: oldPath)
            let retry = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
            retry.storeAccountProvider = { "account-A" }
            try await retry.load()
            XCTAssertTrue(retry.cloudEnabled, "Committed cloud request must survive a crash")
            XCTAssertEqual(try retry.babies(), [baby])
            let completed = try JSONDecoder().decode(DiaryStoreOwnership.self, from: Data(contentsOf: proofURL))
            XCTAssertNil(completed.sourceDigests)
            XCTAssertNil(completed.sourceQuarantined)
            XCTAssertEqual(try Data(contentsOf: oldPath), laterData)
            try await retry.closeStoresForTesting()
        }
    }

    // DA: legacy cleanup proofs cannot establish copy provenance. Preserve
    // all remaining source files without making the selected pair unavailable.
    func testLegacyCleanupProofPreservesSourceAndOpensCommittedPair() async throws {
        for marked in [false, true] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let original = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
            original.storeAccountProvider = { "account-A" }
            try await original.load()
            let baby = Baby(name: "Дневник с прежним proof")
            try original.saveBaby(baby)
            original.afterSourceQuarantineMoves = { _ in throw CocoaError(.userCancelled) }
            do {
                try await original.switchCloud(to: true)
                XCTFail("Expected interrupted cleanup")
            } catch {}
            let proofURL = directory.appendingPathComponent(DiaryStoreOwnership.filename)
            let committed = try JSONDecoder().decode(DiaryStoreOwnership.self, from: Data(contentsOf: proofURL))
            let digests = try XCTUnwrap(committed.sourceDigests).filter { !$0.key.hasSuffix("_SUPPORT") }
            var legacy = committed.withSourceDigests(digests)
            if marked {
                legacy = legacy.withSourceQuarantined()
            }
            try legacy.write(in: directory)
            let quarantine = committed.storeDirectory(in: directory).appendingPathComponent("CommittedSource")
            let source = quarantine.appendingPathComponent("Malysh-private.sqlite")
            let bytes = try Data(contentsOf: source)
            let unknown = quarantine.appendingPathComponent(".Malysh-private_SUPPORT/unknown-file")
            try FileManager.default.createDirectory(
                at: unknown.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let unknownData = Data("unproven".utf8)
            try unknownData.write(to: unknown)
            let reopened = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
            reopened.storeAccountProvider = { "account-A" }
            try await reopened.load()
            XCTAssertEqual(try reopened.babies(), [baby])
            XCTAssertEqual(try Data(contentsOf: source), bytes)
            XCTAssertEqual(try Data(contentsOf: unknown), unknownData)
            let retained = try JSONDecoder().decode(DiaryStoreOwnership.self, from: Data(contentsOf: proofURL))
            XCTAssertNotNil(retained.sourceDigests)
            try await reopened.closeStoresForTesting()
        }
    }

    func testChangedQuarantinedWALPreservesBothWALAndDatabase() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        persistence.storeAccountProvider = { "account-A" }
        try await persistence.load()
        try persistence.saveBaby(Baby(name: "До прерывания"))
        persistence.afterSourceQuarantineMarked = { throw CocoaError(.userCancelled) }
        do {
            try await persistence.switchCloud(to: true)
            XCTFail("Expected interrupted cleanup")
        } catch {}
        let proofURL = directory.appendingPathComponent(DiaryStoreOwnership.filename)
        let proof = try JSONDecoder().decode(DiaryStoreOwnership.self, from: Data(contentsOf: proofURL))
        XCTAssertEqual(proof.sourceQuarantined, true)
        let quarantine = proof.storeDirectory(in: directory).appendingPathComponent("CommittedSource")
        let db = quarantine.appendingPathComponent("Malysh-private.sqlite")
        let wal = quarantine.appendingPathComponent("Malysh-private.sqlite-wal")
        let dbBytes = try Data(contentsOf: db)
        let oldWAL = try? Data(contentsOf: wal)
        let changed = Data("unproven WAL".utf8)
        try changed.write(to: wal)
        let reopened = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        reopened.storeAccountProvider = { "account-A" }
        do {
            try await reopened.load()
            XCTFail("Changed WAL must block cleanup")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: db), dbBytes)
        XCTAssertEqual(try Data(contentsOf: wal), changed)
        if let oldWAL {
            try oldWAL.write(to: wal)
        } else {
            try FileManager.default.removeItem(at: wal)
        }
        // A regular file ending in _SUPPORT is not a directory. Simulate an
        // earlier verified proof for it at the already-marked boundary.
        let support = ".Malysh-private_SUPPORT"
        let notes = quarantine.appendingPathComponent(support + "/notes_SUPPORT")
        let notesData = Data("retained notes".utf8)
        try notesData.write(to: notes)
        var digests = try XCTUnwrap(proof.sourceDigests)
        XCTAssertNotEqual(digests[support], "absent")
        digests[support + "/notes_SUPPORT"] = SHA256.hash(data: notesData)
            .map { String(format: "%02x", $0) }.joined()
        try proof.withSourceDigests(digests).withSourceQuarantined().write(in: directory)
        let retry = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        retry.storeAccountProvider = { "account-A" }
        try await retry.load()
        XCTAssertNil(retry.confirmedStoreOwnership?.sourceDigests)
        XCTAssertFalse(FileManager.default.fileExists(atPath: notes.path))
        try await retry.closeStoresForTesting()
    }

    func testCleanupResumesAfterPartialExternalBlobRemoval() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        persistence.storeAccountProvider = { "account-A" }
        try await persistence.load()
        let baby = Baby(name: "Фото после прерывания")
        try persistence.saveBaby(baby)
        let photo = BabyPhoto(babyID: baby.id, capturedAt: Date(), addedBy: "owner", pixelWidth: 10, pixelHeight: 10)
        let image = Data(repeating: 42, count: 2_000_000)
        let thumbnail = Data(repeating: 17, count: 400_000)
        try persistence.savePhoto(photo, imageData: image, thumbnailData: thumbnail)
        let external = directory.appendingPathComponent(".Malysh-private_SUPPORT/_EXTERNAL_DATA")
        let count = try FileManager.default.contentsOfDirectory(atPath: external.path).count
        XCTAssertGreaterThanOrEqual(count, 2)
        var interrupted = false
        persistence.afterQuarantinedFileRemoved = {
            let proof = try JSONDecoder().decode(
                DiaryStoreOwnership.self,
                from: Data(contentsOf: directory.appendingPathComponent(DiaryStoreOwnership.filename))
            )
            let moved = proof.storeDirectory(in: directory)
                .appendingPathComponent("CommittedSource/.Malysh-private_SUPPORT/_EXTERNAL_DATA")
            guard let remaining = try? FileManager.default.contentsOfDirectory(atPath: moved.path).count,
                  remaining > 0, remaining < count else { return }
            interrupted = true
            throw CocoaError(.userCancelled)
        }
        do {
            try await persistence.switchCloud(to: true)
            XCTFail("Expected interruption during external file cleanup")
        } catch {}
        XCTAssertTrue(interrupted)
        let reopened = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        reopened.storeAccountProvider = { "account-A" }
        try await reopened.load()
        XCTAssertEqual(try reopened.photoData(id: photo.id), image)
        XCTAssertEqual(try reopened.photoData(id: photo.id, thumbnail: true), thumbnail)
        XCTAssertNil(reopened.confirmedStoreOwnership?.sourceDigests)
        try await reopened.closeStoresForTesting()
    }

    func testAccountChangeDuringCommittedCleanupSuspendsPair() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        persistence.storeAccountProvider = { "account-A" }
        try await persistence.load()
        let baby = Baby(name: "Данные A")
        try persistence.saveBaby(baby)
        var invalidated = false
        persistence.afterQuarantinedFileRemoved = {
            guard !invalidated else { return }
            invalidated = true
            persistence.handleAccountChanged()
        }
        do {
            try await persistence.switchCloud(to: true)
            XCTFail("An account change during cleanup must not report a successful switch")
        } catch {}
        await persistence.waitForAccountInvalidation()
        XCTAssertTrue(invalidated)
        XCTAssertFalse(persistence.isLoaded)
        let other = Persistence(directory: directory, cloudEnabled: true) { $0.cloudKitContainerOptions = nil }
        other.storeAccountProvider = { "account-B" }
        do {
            try await other.load()
            XCTFail("B must not open the committed pair of A")
        } catch {}
        let original = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        original.storeAccountProvider = { "account-A" }
        try await original.load()
        XCTAssertEqual(try original.babies(), [baby])
        try await original.closeStoresForTesting()
    }

    private func assertRecoveryBlocksOwnershipChange(
        _ persistence: Persistence, directory: URL, baby: Baby
    ) async throws {
        let recovery = directory.appendingPathComponent(PairedRecoveryJournalStore.directoryName)
        try FileManager.default.createDirectory(at: recovery, withIntermediateDirectories: true)
        try Data("unfinished".utf8).write(to: recovery.appendingPathComponent("pending.json"))
        do {
            try await persistence.switchCloud(to: true)
            XCTFail("A pending paired recovery must not be rebound to another ownership scope")
        } catch {}
        XCTAssertTrue(persistence.hasPendingPairedRecovery)
        XCTAssertEqual(try persistence.babies(), [baby])
        try FileManager.default.removeItem(at: recovery)
    }

    private func assertUnprovenCandidateBlocksSwitch(
        _ persistence: Persistence, candidates: URL, baby: Baby
    ) async throws {
        let unprovenCandidate = candidates.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: unprovenCandidate, withIntermediateDirectories: true)
        let orphan = unprovenCandidate.appendingPathComponent("Malysh-private.sqlite")
        let orphanData = Data("unproven candidate".utf8)
        try orphanData.write(to: orphan)
        do {
            try await persistence.switchCloud(to: true)
            XCTFail("An unproven candidate must not become a forgotten second copy")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: orphan), orphanData)
        XCTAssertEqual(try persistence.babies(), [baby])
        try FileManager.default.removeItem(at: unprovenCandidate)
    }

    func testSharedWritesRequireCurrentPermissionAtStorageBoundary() async throws {
        let persistence = Persistence(inMemory: true)
        try await persistence.load()
        let baby = Baby(name: "Общий")
        let context = persistence.container.viewContext
        let root = NSEntityDescription.insertNewObject(forEntityName: "BabyRecord", into: context)
        try context.assign(root, to: XCTUnwrap(persistence.sharedStore))
        root.setValue(baby.id, forKey: "id")
        root.setValue(baby.name, forKey: "name")
        root.setValue(baby.birthDate, forKey: "birthDate")
        try root.setValue(JSONEncoder().encode(baby), forKey: "payload")
        try context.save()

        var access: DiaryAccessDecision = .readOnly
        persistence.sharedAccessOverride = { _ in access }
        let event = CareEvent(babyID: baby.id, kind: .bottle, volumeML: 80)
        XCTAssertThrowsError(try persistence.saveEvent(event))
        XCTAssertTrue(try persistence.events(babyID: baby.id).isEmpty)
        access = .readWrite
        try persistence.saveEvent(event)
        access = .resolving
        XCTAssertThrowsError(try persistence.deleteEvent(id: event.id))
        XCTAssertThrowsError(try persistence.events(babyID: baby.id))
        access = .readWrite
        XCTAssertEqual(try persistence.events(babyID: baby.id), [event])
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
        persistence.storeAccountProvider = { "test-account" }
        persistence.sharedAccessOverride = { _ in .readWrite }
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

        // DA/P2: persisted photo targets must survive a change of mirroring
        // preference, but must not follow a different physical store pair.
        var cloudOwner: DiaryStoreOwnership?
        for enabled in [true, false, true, false] {
            try await persistence.switchCloud(to: enabled)
            let owner = try XCTUnwrap(persistence.confirmedStoreOwnership)
            if let cloudOwner {
                XCTAssertEqual(owner, cloudOwner)
            } else {
                XCTAssertNotNil(owner.pairID)
                XCTAssertNotEqual(owner, .local)
                cloudOwner = owner
            }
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
            "Malysh-private.sqlite", "Malysh-private.sqlite", "Malysh-private.sqlite",
            "Malysh-shared.sqlite", "Malysh-shared.sqlite", "Malysh-shared.sqlite",
        ])
    }

    /// P/PR: one account-change delivery hands the confirmed record name to
    /// the observer before the identity caches clear, so the pending
    /// partner-card decision can compare the previous account with the next
    /// verified one instead of arming blind.
    func testAccountChangedDeliveryPassesPreviousIdentityToObserver() {
        let persistence = Persistence(inMemory: true)
        persistence.rememberCurrentUserRecordName("old-record")
        XCTAssertEqual(persistence.currentUserRecordName, "old-record")
        var delivered: String?
        persistence.cloudAccountDidChange = { delivered = $0 }
        persistence.handleAccountChanged()
        XCTAssertEqual(delivered, "old-record")
        XCTAssertNil(persistence.currentUserRecordName)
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
        persistence.storeAccountProvider = { "test-account" }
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
        for store in persistence.container.persistentStoreCoordinator.persistentStores {
            try persistence.container.persistentStoreCoordinator.remove(store)
        }
        // A persisted invitation can request cloud again after a failed switch.
        let offline = Persistence(directory: directory, cloudEnabled: true)
        offline.storeAccountProvider = { throw Persistence.Failure.accountUnavailable }
        try await offline.load()
        XCTAssertFalse(offline.cloudEnabled)
        XCTAssertEqual(try offline.events(babyID: baby.id), [event])
    }

    func testNoAccountIsDistinctFromUnconfirmedAccount() async throws {
        for noAccount in [true, false] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let persistence = Persistence(directory: directory)
            try await persistence.load()
            let baby = Baby(name: "Данные без сети")
            try persistence.saveBaby(baby)
            persistence.storeAccountProvider = {
                if noAccount {
                    throw Persistence.Failure.noAccount
                }
                throw CocoaError(.fileReadUnknown)
            }
            do {
                try await persistence.switchCloud(to: true)
                XCTFail("Unconfirmed identity must not enable mirroring")
            } catch {
                if noAccount {
                    guard case Persistence.Failure.noAccount = error else { return XCTFail("Expected noAccount") }
                } else {
                    guard case Persistence.Failure.accountUnavailable = error else {
                        return XCTFail("A transient failure must not be reported as sign-out")
                    }
                }
            }
            XCTAssertFalse(persistence.cloudEnabled)
            XCTAssertEqual(try persistence.babies(), [baby])
            try await persistence.closeStoresForTesting()
        }
    }

    func testMirrorFailureAfterCommitKeepsAccountBoundPair() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var cloudPass = 0
        let persistence = Persistence(directory: directory) { description in
            guard description.cloudKitContainerOptions != nil else { return }
            if description.url?.lastPathComponent == "Malysh-private.sqlite" {
                cloudPass += 1
            }
            description.cloudKitContainerOptions = nil
            if cloudPass == 2, description.url?.lastPathComponent == "Malysh-shared.sqlite" {
                description.url = directory
            }
        }
        persistence.storeAccountProvider = { "account-A" }
        try await persistence.load()
        let baby = Baby(name: "Данные после фиксации")
        try persistence.saveBaby(baby)
        do {
            try await persistence.switchCloud(to: true)
            XCTFail("Mirroring must fail after the successful preflight")
        } catch {}
        XCTAssertTrue(persistence.isLoaded)
        XCTAssertFalse(persistence.cloudEnabled)
        XCTAssertNotNil(persistence.cloudStartupError)
        XCTAssertEqual(persistence.confirmedStoreOwnership?.scope, .cloud)
        XCTAssertEqual(persistence.confirmedStoreOwnership?.account, "account-A")
        XCTAssertNotNil(persistence.confirmedStoreOwnership?.pairID)
        XCTAssertEqual(try persistence.babies(), [baby])
        let event = CareEvent(babyID: baby.id, kind: .bottle, volumeML: 60)
        try persistence.saveEvent(event)
        try await persistence.closeStoresForTesting()

        let reopened = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        reopened.storeAccountProvider = { "account-A" }
        try await reopened.load()
        XCTAssertEqual(try reopened.events(babyID: baby.id), [event])
        XCTAssertEqual(reopened.confirmedStoreOwnership?.scope, .cloud)
        try await reopened.closeStoresForTesting()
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
        persistence.storeAccountProvider = { "test-account" }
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

        try createEmptyCompanionStore(in: directory, existingStore: storeName)
        // This fixture tests Core Data migration after ownership was independently proven.
        try DiaryStoreOwnership.local.write(in: directory)
        let current = Persistence(directory: directory)
        current.sharedAccessOverride = { _ in .readWrite }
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
        persistence.sharedAccessOverride = { _ in .readWrite }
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
        reopened.sharedAccessOverride = { _ in .readWrite }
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
        try createEmptyCompanionStore(in: directory, existingStore: "private")
        try DiaryStoreOwnership.local.write(in: directory)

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
        try createEmptyCompanionStore(in: directory, existingStore: "shared")
        try DiaryStoreOwnership.local.write(in: directory)

        let current = Persistence(directory: directory)
        current.sharedAccessOverride = { _ in .readOnly }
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

/// Synthetic migration fixtures start with one old-version store; the other
/// member of the already-proven pair is an empty current-version store.
@MainActor
func createEmptyCompanionStore(in directory: URL, existingStore: String) throws {
    let modelURL = try XCTUnwrap(Bundle.main.url(forResource: "Malysh", withExtension: "momd"))
    let model = try XCTUnwrap(NSManagedObjectModel(contentsOf: modelURL))
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
    let companion = existingStore == "private" ? "shared" : "private"
    let url = directory.appendingPathComponent("Malysh-\(companion).sqlite")
    let store = try coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil,
                                                   at: url, options: nil)
    try coordinator.remove(store)
}
