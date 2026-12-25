import CloudKit
import CoreData
@testable import Malysh
import XCTest

@MainActor
final class EventAuthorTests: XCTestCase {
    private func insertSharedBaby(_ baby: Baby, into persistence: Persistence) throws {
        let context = persistence.container.viewContext
        let object = NSEntityDescription.insertNewObject(forEntityName: "BabyRecord", into: context)
        try context.assign(object, to: XCTUnwrap(persistence.sharedStore))
        object.setValue(baby.id, forKey: "id")
        object.setValue(baby.name, forKey: "name")
        object.setValue(baby.birthDate, forKey: "birthDate")
        try object.setValue(JSONEncoder().encode(baby), forKey: "payload")
        try context.save()
    }

    private func addPayloadKey(
        _ key: String, value: String, eventID: UUID, persistence: Persistence
    ) throws {
        let context = persistence.container.viewContext
        let request = NSFetchRequest<NSManagedObject>(entityName: "EventRecord")
        request.predicate = NSPredicate(format: "id == %@", eventID as NSUUID)
        let row = try XCTUnwrap(context.fetch(request).first)
        let data = try XCTUnwrap(row.value(forKey: "payload") as? Data)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object[key] = value
        let payloadData = try JSONSerialization.data(withJSONObject: object)
        row.setValue(payloadData, forKey: "payload")
        try context.save()
    }

    private func payloadValue(
        _ key: String, eventID: UUID, persistence: Persistence
    ) throws -> Any? {
        let context = persistence.container.viewContext
        let request = NSFetchRequest<NSManagedObject>(entityName: "EventRecord")
        request.predicate = NSPredicate(format: "id == %@", eventID as NSUUID)
        let row = try XCTUnwrap(context.fetch(request).first)
        let data = try XCTUnwrap(row.value(forKey: "payload") as? Data)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return object[key]
    }

    private func close(_ persistence: Persistence) throws {
        persistence.container.viewContext.reset()
        for store in persistence.container.persistentStoreCoordinator.persistentStores {
            try persistence.container.persistentStoreCoordinator.remove(store)
        }
    }

    func testEditingPreservesCreatorAndLegacyNilButRecordsKnownEditor() async throws {
        let persistence = Persistence(inMemory: true)
        let store = AppStore(persistence: persistence)
        await store.load()
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let baby = try XCTUnwrap(store.baby)
        try store.saveFamilyProfile(babyID: baby.id, memberID: "owner", name: " Никита ", role: .father)
        let created = Date().addingTimeInterval(-3600)
        let creator = EventAuthor(id: "user-other", nameSnapshot: "Юлия", role: .mother)
        for originalCreator in [nil, creator] {
            let original = CareEvent(babyID: baby.id, kind: .diaper, start: created,
                                     createdAt: created, createdBy: originalCreator)
            try persistence.saveEvent(original)
            var edit = original
            edit.note = "Edited"
            edit.createdAt = Date()
            edit.createdBy = EventAuthor(id: "forged-creator")
            try store.save(edit)
            let saved = try XCTUnwrap(persistence.events(babyID: baby.id).first { $0.id == original.id })
            XCTAssertEqual(saved.createdBy, originalCreator)
            XCTAssertEqual(saved.createdAt, created)
            XCTAssertEqual(saved.lastEditedBy, EventAuthor(id: "owner", nameSnapshot: "Никита", role: .father))
            // A: the indexed editor lookup preserves the displayed author.
            let selected = try XCTUnwrap(store.selectedEvent(id: original.id))
            XCTAssertEqual(selected.createdBy, originalCreator)
            if originalCreator == nil {
                XCTAssertNil(store.eventAuthorLabel(for: saved))
            }
        }
    }

    func testUnknownSharedActorRemainsUnknownAndDoesNotUseSelectedPrivateOwner() async throws {
        let persistence = Persistence(inMemory: true)
        // A: writing is allowed even though the participant's name is unknown.
        persistence.sharedAccessOverride = { _ in .readWrite }
        let store = AppStore(persistence: persistence)
        await store.load()
        let local = Baby(
            name: "Личный дневник",
            parentProfiles: ["owner": ParentProfile(name: "Никита", role: .father)]
        )
        try persistence.saveBaby(local)
        let shared = Baby(name: "Андрей")
        try insertSharedBaby(shared, into: persistence)
        try await store.refresh()
        store.select(shared.id)
        XCTAssertNil(store.localParent)
        XCTAssertThrowsError(try store.saveFamilyProfile(
            babyID: shared.id, memberID: "owner", name: "Никита", role: .father
        ))
        store.select(local.id)
        XCTAssertNil(try persistence.currentEventAuthor(babyID: shared.id))
        try store.save(CareEvent(babyID: shared.id, kind: .diaper))
        let saved = try XCTUnwrap(persistence.events(babyID: shared.id).first)
        XCTAssertNil(saved.createdBy)
        XCTAssertNil(store.eventAuthorLabel(for: saved))
        XCTAssertEqual(store.authorLabel(for: nil, babyID: shared.id), "Автор не указан")
        XCTAssertEqual(store.selectedID, local.id)

        // A: the author appears only after the CloudKit identity is confirmed.
        persistence.rememberCurrentUserRecordName("guest-record")
        var familyShared = shared
        familyShared.parentProfiles["user-guest-record"] = ParentProfile(name: "Юля", role: .mother)
        try persistence.saveBaby(familyShared)
        try await store.refresh()
        store.select(shared.id)
        let own = CareEvent(babyID: shared.id, kind: .diaper)
        try store.save(own)
        let savedOwn = try XCTUnwrap(persistence.events(babyID: shared.id).first { $0.id == own.id })
        XCTAssertEqual(
            savedOwn.createdBy,
            EventAuthor(id: "user-guest-record", nameSnapshot: "Юля", role: .mother)
        )
        XCTAssertEqual(store.eventAuthorLabel(for: savedOwn), "Юля · Мама")
    }

    func testMissingAuthorUsesCloudCreatorAndNeverTheCurrentParticipant() {
        let family = FamilySnapshot(isOwner: false, members: [
            FamilyMember(id: "owner", name: "Никита", role: "Папа", acceptance: .accepted, isCurrentUser: false),
            FamilyMember(id: "user-mother", name: "Юлия", role: "Мама", acceptance: .accepted, isCurrentUser: true),
        ], ownerRecordName: "owner-record")
        let profiles = ["owner": ParentProfile(name: "Никита", role: .father)]
        let cases: [(String?, EventAuthor?)] = [
            ("owner-record", EventAuthor(id: "owner", nameSnapshot: "Никита", role: .father)),
            ("zone-owner", EventAuthor(id: "owner", nameSnapshot: "Никита", role: .father)),
            ("mother", EventAuthor(id: "user-mother", nameSnapshot: "Юлия")),
            ("unknown", nil),
            (CKCurrentUserDefaultName, nil),
            (nil, nil),
        ]
        for (creator, expected) in cases {
            XCTAssertEqual(FamilySnapshot.recoveredEventAuthor(
                creatorRecordName: creator, zoneOwnerName: "zone-owner", family: family, profiles: profiles
            ), expected)
        }

        // The current participant's share can hide their record name behind the
        // default owner placeholder; a confirmed identity restores their signature.
        let identityFamily = FamilySnapshot(isOwner: false, members: [
            FamilyMember(id: "owner", name: "Никита", role: "Папа", acceptance: .accepted, isCurrentUser: false),
            FamilyMember(id: "user-mother-record", name: "Юлия", role: "Мама", acceptance: .accepted,
                         isCurrentUser: true),
        ], ownerRecordName: "owner-record")
        XCTAssertEqual(FamilySnapshot.recoveredEventAuthor(
            creatorRecordName: CKCurrentUserDefaultName, zoneOwnerName: "zone-owner",
            family: identityFamily, profiles: profiles, currentUserRecordName: "mother-record"
        ), EventAuthor(id: "user-mother-record", nameSnapshot: "Юлия"))
        let ownerFamily = FamilySnapshot(isOwner: true, members: [
            FamilyMember(id: "owner", name: "Никита", role: "Папа", acceptance: .accepted, isCurrentUser: true),
        ], ownerRecordName: "owner-record")
        XCTAssertEqual(FamilySnapshot.recoveredEventAuthor(
            creatorRecordName: CKCurrentUserDefaultName, zoneOwnerName: "zone-owner",
            family: ownerFamily, profiles: profiles, currentUserRecordName: "owner-record"
        ), EventAuthor(id: "owner", nameSnapshot: "Никита", role: .father))
        XCTAssertNil(FamilySnapshot.recoveredEventAuthor(
            creatorRecordName: CKCurrentUserDefaultName, zoneOwnerName: "zone-owner",
            family: identityFamily, profiles: profiles
        ))
        XCTAssertNil(FamilySnapshot.recoveredEventAuthor(
            creatorRecordName: CKCurrentUserDefaultName, zoneOwnerName: "zone-owner",
            family: identityFamily, profiles: profiles, currentUserRecordName: "stale-record"
        ))

        // Only the current participant may use the confirmed record name.
        let current = FamilyMember.identity(
            recordName: CKCurrentUserDefaultName, isOwner: false, isCurrentUser: true,
            currentUserRecordName: "mother-record", pendingIndex: 1
        )
        XCTAssertEqual(current.id, "user-mother-record")
        XCTAssertTrue(current.canEdit)
        let pending = FamilyMember.identity(
            recordName: CKCurrentUserDefaultName, isOwner: false, isCurrentUser: true,
            currentUserRecordName: nil, pendingIndex: 1
        )
        XCTAssertEqual(pending.id, "pending-1")
        XCTAssertFalse(pending.canEdit)
        let other = FamilyMember.identity(
            recordName: CKCurrentUserDefaultName, isOwner: false, isCurrentUser: false,
            currentUserRecordName: "mother-record", pendingIndex: 2
        )
        XCTAssertEqual(other.id, "pending-2")
        XCTAssertFalse(other.canEdit)
    }

    func testProvenSharedActorCacheSurvivesReopenAndClearsWithoutAffectingOtherDiary() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let shared = Baby(
            name: "Андрей",
            parentProfiles: ["user-guest-record": ParentProfile(name: "Юля", role: .mother)]
        )
        let first = Persistence(directory: directory)
        try await first.load()
        try insertSharedBaby(shared, into: first)
        // A: keep the confirmed identity durable before the stores close.
        try CurrentUserIdentityCache(directory: directory, inMemory: false).remember("guest-record")
        try close(first)

        let reopened = Persistence(directory: directory)
        try await reopened.load()
        XCTAssertEqual(reopened.currentUserRecordName, "guest-record")
        XCTAssertEqual(try reopened.currentEventAuthor(babyID: shared.id),
                       EventAuthor(id: "user-guest-record", nameSnapshot: "Юля", role: .mother))

        // A: a new confirmed identity replaces the stored one.
        reopened.rememberCurrentUserRecordName("guest-record-2")
        XCTAssertEqual(reopened.currentUserRecordName, "guest-record-2")
        XCTAssertEqual(try CurrentUserIdentityCache(directory: directory, inMemory: false).recordName(),
                       "guest-record-2")
        XCTAssertEqual(try reopened.currentEventAuthor(babyID: shared.id)?.id, "user-guest-record-2")

        // A: clearing removes the identity; the author stays unknown without it.
        try reopened.clearEventAuthorCache()
        reopened.clearCurrentUserIdentity()
        XCTAssertNil(reopened.currentUserRecordName)
        XCTAssertNil(try CurrentUserIdentityCache(directory: directory, inMemory: false).recordName())
        XCTAssertNil(try reopened.currentEventAuthor(babyID: shared.id))
    }

    func testCloudDiaryLoadsLocalEventsBeforeCloudRecordIDsExist() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let baby = Baby(name: "Малыш", parentProfiles: ["owner": ParentProfile(name: "Никита", role: .father)])
        let legacy = CareEvent(babyID: baby.id, kind: .diaper)
        let secondLegacy = CareEvent(babyID: baby.id, kind: .diaper)
        let author = EventAuthor(id: "owner", nameSnapshot: "Никита", role: .father)
        let authored = CareEvent(babyID: baby.id, kind: .diaper, createdBy: author)
        let personalBaby = Baby(name: "Личный дневник")
        let personalEvent = CareEvent(babyID: personalBaby.id, kind: .diaper)
        do {
            let local = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
            local.storeAccountProvider = { "test-account" }
            try await local.load()
            try local.saveBaby(baby)
            try local.saveEvent(legacy)
            try local.saveEvent(secondLegacy)
            try local.saveEvent(authored)
            try local.saveBaby(personalBaby)
            try local.saveEvent(personalEvent)
            try await local.switchCloud(to: true)
            try await local.closeStoresForTesting()
        }

        // Reopen the SQLite stores through the cloud-enabled app path, before any export.
        let persistence = Persistence(directory: directory, cloudEnabled: true) { description in
            description.cloudKitContainerOptions = nil
        }
        persistence.storeAccountProvider = { "test-account" }
        let store = AppStore(persistence: persistence)
        // AppStore.load exercises the cloud-enabled bootstrap with author recovery off.
        await store.load(checkCloudAccount: false)
        // Let the scheduled refresh drain settle so later lookup counts are deterministic.
        await store.flushScheduledRefresh()

        XCTAssertTrue(store.ready)
        XCTAssertTrue(persistence.cloudEnabled)
        try store.selectAndReload(baby.id)
        XCTAssertEqual(Set(store.events.map(\.id)), [legacy.id, secondLegacy.id, authored.id])
        XCTAssertTrue(store.events.filter { $0.id != authored.id }.allSatisfy { $0.createdBy == nil })
        XCTAssertEqual(store.events.first { $0.id == authored.id }?.createdBy, author)

        let reader = try XCTUnwrap(persistence.diaryReader)
        // A: opening a verified pair does not itself enable author recovery or run
        // any `record(for:)` lookup, so the reader queue never blocks on CloudKit.
        var lookups = await reader.authorRecoveryLookups()
        XCTAssertEqual(lookups.idBatches, 0)
        let drain = try await reader.drain()
        XCTAssertTrue(drain.upserts.isEmpty)
        lookups = await reader.authorRecoveryLookups()
        XCTAssertEqual(lookups.idBatches, 0)

        // The background pass after a confirmed account performs the lookups itself
        // and returns only changed records; local rows have no CloudKit record IDs.
        await reader.setAuthorRecoveryEnabled(true)
        var recovery = await reader.recoverOrigins()
        XCTAssertTrue(recovery.changed.isEmpty)
        lookups = await reader.authorRecoveryLookups()
        XCTAssertEqual(lookups.idBatches, 1)
        XCTAssertEqual(lookups.candidateIDs, 2)
        XCTAssertEqual(lookups.recordLookups, 2)
        XCTAssertEqual(lookups.recordBatches, 0)
        recovery = await reader.recoverOrigins()
        XCTAssertTrue(recovery.changed.isEmpty)

        // Merging keeps the current projection: an edit saved during the CloudKit
        // await survives, deleted or already signed events are skipped, and a
        // reused UUID (different createdAt) cannot resurrect the old payload.
        let mergeOrigin = DiaryRecord.EventOrigin(creator: "user-guest-record", zoneOwner: "zone-owner")
        var editedLegacy = legacy
        editedLegacy.note = "Поправка"
        XCTAssertEqual(
            AppStore.mergeRecoveredOrigins([.event(legacy, origin: mergeOrigin)], into: [legacy.id: editedLegacy]),
            [.event(editedLegacy, origin: mergeOrigin)]
        )
        var signedCurrent = legacy
        signedCurrent.createdBy = author
        XCTAssertTrue(AppStore.mergeRecoveredOrigins(
            [.event(legacy, origin: mergeOrigin)], into: [legacy.id: signedCurrent]
        ).isEmpty)
        XCTAssertTrue(AppStore.mergeRecoveredOrigins(
            [.event(secondLegacy, origin: mergeOrigin)], into: [legacy.id: editedLegacy]
        ).isEmpty)
        var recreatedLegacy = legacy
        recreatedLegacy.createdAt = legacy.createdAt.addingTimeInterval(-60)
        XCTAssertTrue(AppStore.mergeRecoveredOrigins(
            [.event(legacy, origin: mergeOrigin)], into: [legacy.id: recreatedLegacy]
        ).isEmpty)
    }

    // A/H: a confirmed legacy author is persisted once, without touching the
    // event metadata. A concurrent edit wins, and the local write is never a
    // partner notification candidate. After relaunch the signed event is no
    // longer a recovery candidate.
    func testLegacyAuthorBackfillWritesOnceAndPreservesMetadataAndEdits() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory, cloudEnabled: true) {
            $0.cloudKitContainerOptions = nil
        }
        persistence.storeAccountProvider = { "test-account" }
        try await persistence.load()
        let baby = Baby(name: "Малыш",
                        parentProfiles: ["owner": ParentProfile(name: "Никита", role: .father)])
        try persistence.saveBaby(baby)
        let author = EventAuthor(id: "owner", nameSnapshot: "Никита", role: .father)
        let partner = EventAuthor(id: "user-other", nameSnapshot: "Юля", role: .mother)
        let createdAt = Date().addingTimeInterval(-7200)
        let legacy = CareEvent(
            babyID: baby.id, kind: .sleep,
            start: createdAt.addingTimeInterval(60),
            end: createdAt.addingTimeInterval(3600),
            createdAt: createdAt, modifiedAt: createdAt.addingTimeInterval(600),
            note: "Старая запись",
            lastEditedBy: partner, endedBy: partner
        )
        let alreadySigned = CareEvent(babyID: baby.id, kind: .diaper, createdBy: partner)
        let edited = CareEvent(babyID: baby.id, kind: .bottle, note: "Исходно")
        try persistence.saveEvent(legacy)
        try persistence.saveEvent(alreadySigned)
        try persistence.saveEvent(edited)
        // A future/unknown JSON key must survive the backfill patch.
        try addPayloadKey("futureField", value: "keep", eventID: legacy.id, persistence: persistence)
        let reader = try XCTUnwrap(persistence.diaryReader)
        _ = try await reader.bootstrap()

        let family = FamilySnapshot(isOwner: true, members: [
            .init(id: "owner", name: "Никита", role: "Папа", acceptance: .accepted,
                  isCurrentUser: true, isOwner: true),
        ], ownerRecordName: "owner-record")
        let families: [UUID: FamilySnapshot?] = [baby.id: family]
        let origin = DiaryRecord.EventOrigin(creator: "owner-record", zoneOwner: "owner-record")
        let plan = EventAuthorBackfill.plan(
            candidates: [.init(event: legacy, origin: origin)],
            babies: [baby.id: baby],
            families: families,
            currentUserRecordName: nil
        )
        XCTAssertTrue(plan.attempts.isEmpty)
        XCTAssertEqual(plan.requests.map(\.author), [author])

        let written = await persistence.backfillEventAuthors(plan.requests)
        XCTAssertEqual(written.count, 1)
        persistence.container.viewContext.reset()
        var expected = legacy
        expected.createdBy = author
        XCTAssertEqual(AppStore.mergeBackfilledAuthors(written, into: [legacy.id: legacy]), [.event(expected)])
        XCTAssertTrue(AppStore.mergeBackfilledAuthors(written, into: [legacy.id: alreadySigned]).isEmpty)
        XCTAssertEqual(try persistence.event(id: legacy.id, babyID: baby.id), expected)
        XCTAssertEqual(try payloadValue("futureField", eventID: legacy.id, persistence: persistence) as? String, "keep")
        XCTAssertNotNil(try payloadValue("createdBy", eventID: legacy.id, persistence: persistence))
        XCTAssertEqual(try persistence.event(id: legacy.id, babyID: baby.id)?.createdAt, legacy.createdAt)
        XCTAssertEqual(try persistence.event(id: legacy.id, babyID: baby.id)?.modifiedAt, legacy.modifiedAt)
        XCTAssertEqual(try persistence.event(id: legacy.id, babyID: baby.id)?.lastEditedBy, partner)
        XCTAssertEqual(try persistence.event(id: legacy.id, babyID: baby.id)?.endedBy, partner)

        // Replaying the stale unsigned snapshot after a successful write is a no-op.
        let replay = await persistence.backfillEventAuthors(plan.requests)
        XCTAssertTrue(replay.isEmpty)
        XCTAssertEqual(try persistence.event(id: legacy.id, babyID: baby.id), expected)

        // A persisted creator is authoritative and is never overwritten.
        let overwrite = await persistence.backfillEventAuthors(
            [.init(event: alreadySigned, author: author)]
        )
        XCTAssertTrue(overwrite.isEmpty)
        XCTAssertEqual(try persistence.event(id: alreadySigned.id, babyID: baby.id)?.createdBy, partner)

        // A concurrent edit after the recovery snapshot wins over the backfill.
        let expectedEdit = edited
        var concurrentEdit = edited
        concurrentEdit.note = "Правка второго родителя"
        concurrentEdit.modifiedAt = edited.modifiedAt.addingTimeInterval(120)
        try persistence.saveEvent(concurrentEdit)
        let conflict = await persistence.backfillEventAuthors(
            [.init(event: expectedEdit, author: author)]
        )
        XCTAssertTrue(conflict.isEmpty)
        let storedEdit = try XCTUnwrap(persistence.event(id: edited.id, babyID: baby.id))
        XCTAssertEqual(storedEdit, concurrentEdit)
        XCTAssertNil(storedEdit.createdBy)

        // The backfill transaction is local and cannot trigger a partner notification.
        let delta = try await reader.drain()
        XCTAssertTrue(delta.importedEventIDs.isEmpty)
        XCTAssertTrue(delta.partnerEventCandidates.isEmpty)
        XCTAssertTrue(delta.upserts.contains(.event(expected)))

        try close(persistence)
        let reopened = Persistence(directory: directory, cloudEnabled: true) {
            $0.cloudKitContainerOptions = nil
        }
        reopened.storeAccountProvider = { "test-account" }
        try await reopened.load()
        XCTAssertEqual(try reopened.event(id: legacy.id, babyID: baby.id), expected)
        let reopenedReader = try XCTUnwrap(reopened.diaryReader)
        _ = try await reopenedReader.bootstrap()
        await reopenedReader.setAuthorRecoveryEnabled(true)
        let recovery = await reopenedReader.recoverOrigins()
        XCTAssertTrue(recovery.changed.isEmpty)
        XCTAssertEqual(Set(recovery.candidates.map(\.event.id)), Set([edited.id]))
        let lookups = await reopenedReader.authorRecoveryLookups()
        XCTAssertEqual(lookups.recordBatches, 0)
    }

    // A/H: an unconfirmed or absent CloudKit origin is not written into the
    // payload. The per-event attempt is remembered with its version so the next
    // launch and the later recovery pass do not repeat the CloudKit lookup.
    func testUnconfirmedLegacyAuthorIsNotWrittenAndAttemptIsCached() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory, cloudEnabled: true) {
            $0.cloudKitContainerOptions = nil
        }
        persistence.storeAccountProvider = { "old-record" }
        try await persistence.load()
        let baby = Baby(name: "Малыш",
                        parentProfiles: ["owner": ParentProfile(name: "Никита", role: .father)])
        try persistence.saveBaby(baby)
        let unresolved = CareEvent(babyID: baby.id, kind: .diaper)
        let noRecord = CareEvent(babyID: baby.id, kind: .bottle)
        try persistence.saveEvent(unresolved)
        try persistence.saveEvent(noRecord)
        let reader = try XCTUnwrap(persistence.diaryReader)
        _ = try await reader.bootstrap()

        let family = FamilySnapshot(isOwner: true, members: [
            .init(id: "owner", name: "Никита", role: "Папа", acceptance: .accepted,
                  isCurrentUser: true, isOwner: true),
        ], ownerRecordName: "owner-record")
        let families: [UUID: FamilySnapshot?] = [baby.id: family]
        let origin = DiaryRecord.EventOrigin(creator: "stranger-record", zoneOwner: "zone-owner")
        let plan = EventAuthorBackfill.plan(
            candidates: [.init(event: unresolved, origin: origin), .init(event: noRecord, origin: nil)],
            babies: [baby.id: baby],
            families: families,
            currentUserRecordName: nil
        )
        XCTAssertTrue(plan.requests.isEmpty)
        XCTAssertEqual(plan.attempts.count, 2)
        XCTAssertEqual(plan.attempts.first { $0.eventID == unresolved.id }?.origin, origin)
        XCTAssertNil(plan.attempts.first { $0.eventID == noRecord.id }?.origin)

        persistence.rememberAuthorBackfillAttempts(plan.attempts)
        XCTAssertNil(try persistence.event(id: unresolved.id, babyID: baby.id)?.createdBy)
        XCTAssertNil(try persistence.event(id: noRecord.id, babyID: baby.id)?.createdBy)

        // The cached origin answers without `record(for:)`; the nil-origin entry
        // is not a candidate at all. Both count as cache hits, none as a record call.
        await reader.setAuthorBackfillAttempts(persistence.authorBackfillAttempts())
        await reader.setAuthorRecoveryEnabled(true)
        let recovery = await reader.recoverOrigins()
        XCTAssertEqual(recovery.candidates.map(\.event.id), [unresolved.id])
        XCTAssertEqual(recovery.candidates.first?.origin, origin)
        var lookups = await reader.authorRecoveryLookups()
        XCTAssertEqual(lookups.cacheHits, 2)
        XCTAssertEqual(lookups.recordLookups, 0)
        XCTAssertEqual(lookups.recordBatches, 0)

        // The negative cache itself survives a relaunch and keeps skipping the lookup.
        try close(persistence)
        let reopened = Persistence(directory: directory, cloudEnabled: true) {
            $0.cloudKitContainerOptions = nil
        }
        reopened.storeAccountProvider = { "old-record" }
        try await reopened.load()
        XCTAssertEqual(Set(reopened.authorBackfillAttempts().keys), Set([unresolved.id, noRecord.id]))
        XCTAssertNil(try reopened.event(id: unresolved.id, babyID: baby.id)?.createdBy)
        let reopenedReader = try XCTUnwrap(reopened.diaryReader)
        _ = try await reopenedReader.bootstrap()
        await reopenedReader.setAuthorBackfillAttempts(reopened.authorBackfillAttempts())
        await reopenedReader.setAuthorRecoveryEnabled(true)
        let relaunched = await reopenedReader.recoverOrigins()
        XCTAssertEqual(relaunched.candidates.map(\.event.id), [unresolved.id])
        lookups = await reopenedReader.authorRecoveryLookups()
        XCTAssertEqual(lookups.cacheHits, 2)
        XCTAssertEqual(lookups.recordLookups, 0)
        XCTAssertEqual(lookups.recordBatches, 0)

        // A confirmed identity change clears the local outcomes without relying
        // on the in-process `.CKAccountChanged` notification (cold account switch).
        reopened.rememberCurrentUserRecordName("old-record")
        reopened.rememberAuthorBackfillAttempts(plan.attempts)
        XCTAssertEqual(Set(reopened.authorBackfillAttempts().keys), Set([unresolved.id, noRecord.id]))
        XCTAssertFalse(reopened.rememberCurrentUserRecordName("new-record"))
        XCTAssertFalse(reopened.isLoaded)
        XCTAssertTrue(reopened.authorBackfillAttempts().isEmpty)

        // Clearing the identity also clears them. A successful CloudKit export
        // drops only the remembered "no record" outcomes so those can be retried.
        try await reopened.load()
        reopened.rememberAuthorBackfillAttempts(plan.attempts)
        reopened.clearCurrentUserIdentity()
        XCTAssertTrue(reopened.authorBackfillAttempts().isEmpty)
        try await reopened.load()
        reopened.rememberAuthorBackfillAttempts(plan.attempts)
        reopened.removeAuthorBackfillMissingOrigins()
        XCTAssertEqual(Set(reopened.authorBackfillAttempts().keys), Set([unresolved.id]))
        reopened.rememberAuthorBackfillAttempts(plan.attempts)
        XCTAssertEqual(Set(reopened.authorBackfillAttempts().keys), Set([unresolved.id, noRecord.id]))
        try reopened.deleteBabyAndEvents(ids: [baby.id])
        XCTAssertTrue(reopened.authorBackfillAttempts().isEmpty)
    }
}
