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
        // AppStore.load exercises DiaryReader author recovery during bootstrap.
        await store.load(checkCloudAccount: false)

        XCTAssertTrue(store.ready)
        XCTAssertTrue(persistence.cloudEnabled)
        try store.selectAndReload(baby.id)
        XCTAssertEqual(Set(store.events.map(\.id)), [legacy.id, secondLegacy.id, authored.id])
        XCTAssertTrue(store.events.filter { $0.id != authored.id }.allSatisfy { $0.createdBy == nil })
        XCTAssertEqual(store.events.first { $0.id == authored.id }?.createdBy, author)

        let reader = try XCTUnwrap(persistence.diaryReader)
        let drain = try await reader.drain()
        XCTAssertTrue(drain.upserts.isEmpty)
        let lookups = await reader.authorRecoveryLookups()
        XCTAssertEqual(lookups.idBatches, 1)
        XCTAssertEqual(lookups.candidateIDs, 2)
        XCTAssertEqual(lookups.recordBatches, 0)
    }
}
