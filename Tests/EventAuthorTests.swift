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
            FamilyMember(id: "owner", name: "Никита", role: "Папа", status: "В семье", isCurrentUser: false),
            FamilyMember(id: "user-mother", name: "Юлия", role: "Мама", status: "В семье", isCurrentUser: true),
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
            FamilyMember(id: "owner", name: "Никита", role: "Папа", status: "В семье", isCurrentUser: false),
            FamilyMember(id: "user-mother-record", name: "Юлия", role: "Мама", status: "В семье",
                         isCurrentUser: true),
        ], ownerRecordName: "owner-record")
        XCTAssertEqual(FamilySnapshot.recoveredEventAuthor(
            creatorRecordName: CKCurrentUserDefaultName, zoneOwnerName: "zone-owner",
            family: identityFamily, profiles: profiles, currentUserRecordName: "mother-record"
        ), EventAuthor(id: "user-mother-record", nameSnapshot: "Юлия"))
        let ownerFamily = FamilySnapshot(isOwner: true, members: [
            FamilyMember(id: "owner", name: "Никита", role: "Папа", status: "В семье", isCurrentUser: true),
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
            let local = Persistence(directory: directory)
            try await local.load()
            try local.saveBaby(baby)
            try local.saveEvent(legacy)
            try local.saveEvent(secondLegacy)
            try local.saveEvent(authored)
            try local.saveBaby(personalBaby)
            try local.saveEvent(personalEvent)
        }

        // Reopen the SQLite stores through the cloud-enabled app path, before any export.
        let persistence = Persistence(directory: directory, cloudEnabled: true) { description in
            description.cloudKitContainerOptions = nil
        }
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
        // A: without a confirmed iCloud account the offline launch must not run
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
        var upserts = await reader.recoverOrigins()
        XCTAssertTrue(upserts.isEmpty)
        lookups = await reader.authorRecoveryLookups()
        XCTAssertEqual(lookups.idBatches, 1)
        XCTAssertEqual(lookups.candidateIDs, 2)
        XCTAssertEqual(lookups.recordBatches, 0)
        upserts = await reader.recoverOrigins()
        XCTAssertTrue(upserts.isEmpty)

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
}
