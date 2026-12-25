import Foundation
@testable import Malysh
import XCTest

@MainActor
final class DiaryDeletionJournalTests: XCTestCase {
    /// DR / RE: local cleanup must preserve an unverifiable profile after a
    /// restart, yet still finish the journal with a partial result.
    func testLocalPartialResultRetainsCapturedAutoExportIdentity() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let uri = try XCTUnwrap(URL(string: "x-coredata://test/BabyRecord/original"))
        let revision = UUID()
        let target = DiaryDeletionJournal.Target(
            diaryID: UUID(), scope: .local, rootURI: uri, autoExportScope: "verified",
            autoExportRevision: revision, localHealthScopes: ["local"], localHealthCleanup: .pending
        )
        let store = DiaryDeletionJournalStore(directory: directory)
        var journal = try DiaryDeletionJournal(identity: nil, fullReset: true, targets: [target])
        try store.create(journal)
        var next = journal
        try next.begin(target.id, actor: nil)
        try store.save(next, expecting: journal)
        journal = next
        try next.resolve(target.id, observation: .targetAbsent, actor: nil)
        try store.save(next, expecting: journal)
        journal = next
        try next.preserveReplacementLocalData(target.id, actor: nil)
        try store.save(next, expecting: journal)
        let restored = try XCTUnwrap(store.load())
        XCTAssertEqual(restored.targets[0].autoExportScope, "verified")
        XCTAssertEqual(restored.targets[0].autoExportRevision, revision)
        XCTAssertEqual(restored.targets[0].localHealthCleanup, .notApplied)
        XCTAssertTrue(restored.isComplete)
        try store.removeCompleted(restored)
        XCTAssertNil(try store.load())
    }

    // DR: a partial reset survives a restart without applying A's effects to B
    // or blindly repeating an operation whose response was lost.
    func testPartialResetPersistsExactTargetsAndRequiresOutcomeVerification() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let actor = DiaryDeletionJournal.Identity(account: "account-A", container: "container", environment: "dev")
        let other = DiaryDeletionJournal.Identity(account: "account-B", container: "container", environment: "dev")
        let installationID = UUID()
        let keyFingerprint = String(repeating: "a", count: 64)
        let endpoint = try XCTUnwrap(URL(string: "https://example.invalid"))
        let registration = DiaryDeletionJournal.RelayRegistration(
            installationID: installationID, registrationID: UUID(), revision: 12, operationID: UUID(),
            endpoint: endpoint
        )
        let secondRegistration = DiaryDeletionJournal.RelayRegistration(
            installationID: installationID, registrationID: UUID(), revision: 13, operationID: UUID(),
            endpoint: endpoint
        )
        let firstID = UUID()
        let secondID = UUID()
        let firstDiary = PartnerPushDiary(id: firstID.uuidString, shareRecordName: "share-A", zoneName: "zone-A",
                                          ownerRecordName: actor.account, isOwner: true)
        let secondDiary = PartnerPushDiary(id: secondID.uuidString, shareRecordName: "share-B", zoneName: "zone-B",
                                           ownerRecordName: actor.account, isOwner: true)
        let first = DiaryDeletionJournal.Target(diaryID: firstID, scope: .privateCloud, zoneName: "zone-A",
                                                zoneOwner: "owner", shareRecordName: "share-A", shareChangeTag: "tag-A",
                                                externalDiary: firstDiary, relayRegistration: registration,
                                                rosterIssuedAt: 1_700_000_000_000, rosterEndpoint: endpoint,
                                                healthChannel: "channel-A", healthEndpoint: endpoint,
                                                healthVersion: 7, healthKeySuffix: "", healthMode: .present,
                                                healthRevision: 0, healthKeyFingerprint: keyFingerprint,
                                                relay: .pending, roster: .pending,
                                                health: .pending, healthFinal: .pending, healthKeyCleanup: .pending)
        let second = DiaryDeletionJournal.Target(diaryID: secondID, scope: .privateCloud, zoneName: "zone-B",
                                                 zoneOwner: "owner", shareRecordName: "share-B",
                                                 shareChangeTag: "tag-B",
                                                 externalDiary: secondDiary, relayRegistration: secondRegistration,
                                                 rosterIssuedAt: 1_700_000_000_001, rosterEndpoint: endpoint,
                                                 healthChannel: "channel-B", healthEndpoint: endpoint,
                                                 healthVersion: 0, healthMode: .accessOnly, healthRevision: 0,
                                                 healthKeyMissing: true, healthRiskAccepted: true,
                                                 relay: .pending, roster: .pending, health: .pending,
                                                 healthFinal: .pending)
        let missingWithoutConsent = DiaryDeletionJournal.Target(
            diaryID: UUID(), scope: .privateCloud, zoneName: "zone-C", zoneOwner: "owner",
            healthChannel: "channel-C", healthEndpoint: endpoint, healthKeyMissing: true, health: .pending
        )
        XCTAssertThrowsError(try DiaryDeletionJournal(identity: actor, targets: [missingWithoutConsent]))
        let wrongFamily = DiaryDeletionJournal.Target(
            diaryID: secondID, scope: .privateCloud, zoneName: "zone-B", zoneOwner: "owner",
            shareRecordName: "share-B", shareChangeTag: "tag-B", externalDiary: firstDiary,
            relayRegistration: registration, relay: .pending
        )
        XCTAssertThrowsError(try DiaryDeletionJournal(identity: actor, targets: [wrongFamily]))
        let wrongHealthAccount = DiaryDeletionJournal.Target(
            diaryID: secondID, scope: .privateCloud, zoneName: "zone-B", zoneOwner: "owner",
            shareRecordName: "share-B", shareChangeTag: "tag-B", externalDiary: secondDiary,
            localHealthScopes: ["account:account-B"], localHealthCleanup: .pending
        )
        XCTAssertThrowsError(try DiaryDeletionJournal(identity: actor, targets: [wrongHealthAccount]))
        let absent = DiaryDeletionJournal.Target(
            diaryID: firstID, scope: .privateCloud, zoneName: "zone-A", zoneOwner: "owner",
            shareRecordName: "share-A", shareChangeTag: "tag-A", externalDiary: firstDiary, healthChannel: "channel-A",
            healthEndpoint: endpoint, healthVersion: 0, healthKeySuffix: "", healthMode: .absent,
            healthRevision: 0, healthKeyFingerprint: keyFingerprint, health: .pending, healthFinal: .pending,
            healthKeyCleanup: .pending
        )
        XCTAssertNoThrow(try DiaryDeletionJournal(identity: actor, targets: [absent]))
        let invalidPresent = DiaryDeletionJournal.Target(
            diaryID: firstID, scope: .privateCloud, zoneName: "zone-A", zoneOwner: "owner",
            shareRecordName: "share-A", shareChangeTag: "tag-A", externalDiary: firstDiary, healthChannel: "channel-A",
            healthEndpoint: endpoint, healthVersion: 0, healthKeySuffix: "", healthMode: .present,
            healthRevision: 0, healthKeyFingerprint: keyFingerprint, health: .pending, healthFinal: .pending,
            healthKeyCleanup: .pending
        )
        XCTAssertThrowsError(try DiaryDeletionJournal(identity: actor, targets: [invalidPresent]))
        let initial = try DiaryDeletionJournal(identity: actor, targets: [first, second])
        var cancelledBeforeBarrier = initial
        XCTAssertThrowsError(try cancelledBeforeBarrier.cancelUnstarted(
            second.id,
            observation: .targetAbsent,
            actor: actor
        ))
        try cancelledBeforeBarrier.cancelUnstarted(second.id, observation: .sameTargetPresent, actor: actor)
        XCTAssertEqual(cancelledBeforeBarrier.targets[1].phase, .cancelled)
        XCTAssertTrue(cancelledBeforeBarrier.targets[1].isComplete)
        XCTAssertThrowsError(try cancelledBeforeBarrier.begin(second.id, actor: actor))
        let store = DiaryDeletionJournalStore(directory: directory)
        try store.create(initial)
        XCTAssertThrowsError(try store.create(initial))

        // A second task can finish network work while holding an older
        // snapshot. It must not erase the in-flight fence for another target.
        var stale = initial
        var concurrent = initial
        XCTAssertThrowsError(try concurrent.begin(second.id, actor: actor))
        try concurrent.beginHealth(second.id, actor: actor)
        try store.save(concurrent, expecting: initial)
        try stale.beginHealth(first.id, actor: actor)
        XCTAssertThrowsError(try store.save(stale, expecting: initial)) { error in
            guard case DiaryDeletionJournalError.staleOperation = error else {
                return XCTFail("Expected a stale snapshot error, got \(error)")
            }
        }
        XCTAssertEqual(try store.load()?.targets[1].health, .inFlight)
        let inFlight = concurrent
        try concurrent.resolveHealth(second.id, observation: .installed, actor: actor)
        try store.save(concurrent, expecting: inFlight)

        var journal = try XCTUnwrap(store.load())
        var persisted = journal
        func save(_ next: DiaryDeletionJournal) throws {
            try store.save(next, expecting: persisted)
            persisted = next
        }
        XCTAssertThrowsError(try journal.begin(first.id, actor: other))
        // A share must remain available until its Health copy is handled.
        XCTAssertThrowsError(try journal.begin(first.id, actor: actor))
        try journal.beginHealth(first.id, actor: actor)
        try save(journal)
        journal = try XCTUnwrap(store.load())
        XCTAssertEqual(journal.targets[0].health, .inFlight)
        XCTAssertThrowsError(try journal.begin(first.id, actor: actor))
        try journal.resolveHealth(first.id, observation: .notApplied, actor: actor)
        try save(journal)
        try journal.beginHealth(first.id, actor: actor)
        try save(journal)
        try journal.resolveHealth(first.id, observation: .installed, actor: actor)
        try save(journal)
        try journal.begin(first.id, actor: actor)
        try save(journal)

        // Relaunch after an indeterminate response. The pending target cannot
        // be retried until its original zone has been checked.
        journal = try XCTUnwrap(DiaryDeletionJournalStore(directory: directory).load())
        XCTAssertEqual(journal.targets[0].phase, .inFlight)
        XCTAssertEqual(journal.targets[1].phase, .prepared)
        XCTAssertThrowsError(try journal.begin(first.id, actor: actor))
        XCTAssertThrowsError(try journal.completeRelay(first.id, actor: actor, outcome: .completed))
        XCTAssertThrowsError(try journal.completeRelay(first.id, actor: actor, outcome: .expired))
        XCTAssertThrowsError(try journal.completeRoster(first.id, actor: actor))
        try journal.resolve(first.id, observation: .targetAbsent, actor: actor)
        try save(journal)
        var fenced = journal
        try fenced.completeRelay(first.id, actor: actor, outcome: .fenced)
        XCTAssertEqual(fenced.targets[0].relay, .fenced)
        XCTAssertEqual(fenced.targets[0].registrationOutcome, .fenced)
        XCTAssertThrowsError(try fenced.completeRelay(first.id, actor: actor, outcome: .completed))
        try journal.completeRelay(first.id, actor: actor, outcome: .completed)
        try save(journal)
        try journal.completeRoster(first.id, actor: actor)
        try save(journal)
        XCTAssertFalse(journal.targets[0].isComplete, "The durable Health fence still needs finalization")
        try journal.beginHealthFinal(first.id, actor: actor)
        try save(journal)
        try journal.completeHealthFinal(first.id, actor: actor)
        try save(journal)
        XCTAssertFalse(journal.targets[0].isComplete, "The operation-scoped key still needs cleanup")
        try journal.completeHealthKeyCleanup(first.id, actor: actor)
        try save(journal)
        XCTAssertEqual(journal.targets[1].relay, .pending)
        XCTAssertEqual(journal.targets[1].roster, .pending)
        XCTAssertEqual(journal.targets[1].health, .completed)
        XCTAssertThrowsError(try store.save(initial, expecting: persisted))
        XCTAssertThrowsError(try store.removeCompleted(journal))

        // Consent alone never authorizes a purge: the separate access-only
        // barrier must have been durably confirmed first.
        XCTAssertThrowsError(try journal.beginHealth(second.id, actor: actor))
        try journal.begin(second.id, actor: actor)
        try save(journal)
        journal = try XCTUnwrap(store.load())
        try journal.resolve(second.id, observation: .sameTargetPresent, actor: actor)
        try save(journal)
        XCTAssertEqual(journal.targets[1].phase, .inFlight,
                       "A still-visible zone cannot prove an earlier purge has stopped")
        try journal.resolve(second.id, observation: .definitivelyNotApplied, actor: actor)
        try save(journal)
        XCTAssertEqual(journal.targets[1].phase, .prepared)
        XCTAssertFalse(journal.isComplete)

        // A proven failed purge can undo only the same Health fence; an
        // unknown or absent zone must never trigger rollback.
        var cancelled = try DiaryDeletionJournal(identity: actor, targets: [first])
        try cancelled.beginHealth(first.id, actor: actor)
        try cancelled.resolveHealth(first.id, observation: .installed, actor: actor)
        XCTAssertThrowsError(try cancelled.beginCancellation(first.id, observation: .targetAbsent, actor: actor))
        try cancelled.beginCancellation(first.id, observation: .sameTargetPresent, actor: actor)
        XCTAssertThrowsError(try cancelled.begin(first.id, actor: actor))
        try cancelled.completeCancellation(first.id, actor: actor)
        XCTAssertEqual(cancelled.targets[0].phase, .cancelled)
        XCTAssertFalse(cancelled.isComplete)
        try cancelled.completeHealthKeyCleanup(first.id, actor: actor)
        XCTAssertTrue(cancelled.isComplete)

        var rejected = try DiaryDeletionJournal(identity: actor, targets: [first])
        try rejected.beginHealth(first.id, actor: actor)
        XCTAssertThrowsError(try rejected.abandonRejectedHealth(
            first.id, barrier: .installed, target: .sameTargetPresent, actor: actor
        ))
        XCTAssertThrowsError(try rejected.abandonRejectedHealth(
            first.id, barrier: .notApplied, target: .targetAbsent, actor: actor
        ))
        try rejected.abandonRejectedHealth(first.id, barrier: .notApplied, target: .sameTargetPresent, actor: actor)
        XCTAssertEqual(rejected.targets[0].health, .notApplied)
        XCTAssertFalse(rejected.isComplete)
        try rejected.completeHealthKeyCleanup(first.id, actor: actor)
        XCTAssertTrue(rejected.isComplete)
    }
}
