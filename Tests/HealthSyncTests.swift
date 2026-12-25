import CloudKit
import Foundation
@testable import Malysh
import os
import XCTest

#if DEBUG
    @MainActor
    final class HealthSyncTests: XCTestCase {
        private let key = Data(repeating: 1, count: 32)
        private let wrongKey = Data(repeating: 2, count: 32)

        // HE-SYNC: only a matching build identity and explicitly approved endpoint can enable network sync.
        func testConfigurationIsolatesDevAndReleaseEndpoints() {
            struct ConfigurationCase {
                let bundle: String
                let container: String
                let group: String
                let environment: String
                let endpoint: String
                let allowed: Bool
                let relayEndpoint: String?

                init(_ bundle: String, _ container: String, _ group: String, _ environment: String,
                     _ endpoint: String, allowed: Bool = false, relayEndpoint: String? = nil)
                {
                    self.bundle = bundle
                    self.container = container
                    self.group = group
                    self.environment = environment
                    self.endpoint = endpoint
                    self.allowed = allowed
                    self.relayEndpoint = relayEndpoint
                }
            }

            let release = "dev.dimensi.malysh"
            let dev = "\(release).dev"
            let host = "https://functions.yandexcloud.net"
            let sandbox = "\(host)/d4e4pesmaf6ma8kh1oct"
            let relay = "\(host)/d4e0u3j5f753tl0i484t"
            let production = "\(host)/abcdefghijklmnop1234?tag=live"
            let cases: [ConfigurationCase] = [
                .init(dev, dev, dev, "sandbox", sandbox, allowed: true),
                .init(release, release, release, "production", production, allowed: true),
                .init(release, release, release, "production", production, allowed: true, relayEndpoint: relay),
                .init(release, release, release, "production", production, relayEndpoint: production),
                .init(release, release, release, "production", production,
                      relayEndpoint: "\(host)/abcdefghijklmnop1234?tag=stable"),
                .init(release, release, release, "production", production,
                      relayEndpoint: "\(host)/%61bcdefghijklmnop1234?tag=stable"),
                .init(release, release, release, "production", ""),
                .init(release, release, release, "", ""),
                .init(release, release, release, "", production),
                .init(dev, dev, dev, "production", production),
                .init(release, release, release, "sandbox", sandbox),
                .init(dev, release, dev, "sandbox", sandbox),
                .init(dev, dev, release, "sandbox", sandbox),
                .init(release, dev, release, "production", production),
                .init(release, release, dev, "production", production),
                .init(dev, dev, dev, "sandbox", production),
                .init(dev, dev, dev, "sandbox", "\(sandbox)?tag=live"),
                .init(release, release, release, "production", sandbox),
                .init(release, release, release, "production", "\(sandbox)?tag=live"),
                .init(release, release, release, "production", "\(relay)?tag=live"),
                .init(release, release, release, "production", "\(relay)?tag=stable"),
                .init(release, release, release, "production", "\(host)/abcdefghijklmnop1234"),
                .init(release, release, release, "production", "\(host)/Abcdefghijklmnop1234?tag=live"),
                .init(release, release, release, "production", "\(production)&tag=stable"),
                .init(release, release, release, "production", "\(production)#fragment"),
                .init(release, release, release, "production", "https://example.com/abcdefghijklmnop1234?tag=live"),
            ]

            for item in cases {
                let configuration = HealthSyncConfiguration.resolve(
                    bundleID: item.bundle, container: "iCloud.\(item.container)", appGroup: "group.\(item.group)",
                    environment: item.environment, endpoint: item.endpoint, relayEndpoint: item.relayEndpoint
                )
                let context = String(describing: item)
                XCTAssertEqual(configuration?.endpoint.absoluteString, item.allowed ? item.endpoint : nil, context)
                XCTAssertEqual(configuration?.environment, item.allowed ? item.environment : nil, context)
            }
        }

        // HE-SYNC: a one-record edit and one delete must not upload the full diary.
        func testPatchSizeAndRecoveryAcrossConflictingWriters() async throws {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [HealthRelayProtocol.self]
            let session = URLSession(configuration: configuration)
            let smallID = UUID()
            let largeID = UUID()
            defer {
                session.invalidateAndCancel()
                HealthRelayProtocol.remove(smallID)
                HealthRelayProtocol.remove(largeID)
            }

            let endpoint = try XCTUnwrap(URL(string: "https://health-sync.invalid/v1/health"))
            let small = transport(diary: smallID, endpoint: endpoint, session: session)
            let large = transport(diary: largeID, endpoint: endpoint, session: session)
            try await seedAndEdit(small, records: records(diary: smallID, count: 3))
            let base = records(diary: largeID, count: 1000)
            let edited = try await seedAndEdit(large, records: base)

            let smallPatch = try XCTUnwrap(HealthRelayProtocol.patchSize(smallID, version: 2))
            let largePatch = try XCTUnwrap(HealthRelayProtocol.patchSize(largeID, version: 2))
            let largeReset = try XCTUnwrap(HealthRelayProtocol.patchSize(largeID, version: 1))
            XCTAssertEqual(smallPatch, largePatch)
            XCTAssertLessThan(largePatch * 100, largeReset)

            let merged = try await mergeAndRetry(large, base: base, edited: edited)
            try await assertPull(large, since: 0, reaches: 3, records: merged)
            await assertError(.code) {
                _ = try await large.exchange(action: "pull", version: 0, key: self.wrongKey)
            }
            await assertError(.code) {
                _ = try await large.exchange(action: "head", version: 0, key: self.wrongKey)
            }
            // HE-SYNC: both environments preserve access failures instead of reporting a rejected family code.
            let failures: [(HealthRelayProtocol.Fault, HealthSyncError)] = [
                (.reject(403, nil, check: "cloud_access"), .denied),
                (.reject(401, "share_denied", check: "cloud_access"), .denied),
                (.reject(403, "share_denied"), .shareDenied),
                (.reject(403, "share_denied", check: "unknown"), .shareDenied),
                (.reject(503, "share_unavailable", check: "cloud_access"), .shareUnavailable),
                (.reject(403, "membership"), .membership),
                (.reject(403, "permission"), .permission),
                (.reject(403, "roster_expired"), .rosterExpired),
                (.reject(403, "revoked"), .revoked),
                (.reject(403, "identity_denied"), .identityDenied),
                (.reject(503, "identity_unavailable"), .identityUnavailable),
                (.reject(503, "storage"), .storage),
            ] + HealthShareCheck.allCases.map {
                (.reject(403, "share_denied", check: $0.rawValue), .shareCheckDenied($0))
            }
            for (fault, error) in failures {
                HealthRelayProtocol.simulate(largeID, fault: fault)
                await assertError(error) {
                    _ = try await large.exchange(action: "pull", version: 0, key: self.key)
                }
            }
            let production = transport(diary: largeID, endpoint: endpoint, session: session, environment: "production")
            for (fault, error) in failures {
                HealthRelayProtocol.simulate(largeID, fault: fault)
                await assertError(error) {
                    _ = try await production.exchange(action: "pull", version: 0, key: self.key)
                }
            }
            HealthRelayProtocol.simulate(largeID, fault: .ignoreCapability)
            await assertError(.damaged) {
                _ = try await large.exchange(action: "pull", version: 0, key: self.wrongKey)
            }
            HealthRelayProtocol.simulate(largeID, fault: .skipVersion(2))
            await assertError(.damaged) {
                _ = try await large.exchange(action: "pull", version: 1, key: self.key, base: base)
            }
            let head = try await large.exchange(action: "head", version: 0, key: key)
            XCTAssertEqual(head.version, 3)
            XCTAssertFalse(head.missing)
            XCTAssertNil(head.records)
            let inspected = try await large.exchange(action: "inspect", version: 0, key: key)
            XCTAssertEqual(inspected.version, head.version)
            XCTAssertFalse(inspected.missing)
            XCTAssertNil(inspected.records)
            XCTAssertEqual(inspected.deletionRevision, 0)
            await assertError(.code) {
                _ = try await large.exchange(action: "inspect", version: 0, key: self.wrongKey)
            }
            await assertError(.stale) {
                _ = try await large.exchange(action: "erase", version: head.version - 1, key: self.key)
            }
            let erased = try await large.exchange(action: "erase", version: head.version, key: key)
            XCTAssertEqual(erased.version, 4)
            let missing = try await large.exchange(action: "head", version: 0, key: key)
            XCTAssertTrue(missing.missing)
            let missingInspection = try await large.exchange(action: "inspect", version: 0, key: key)
            XCTAssertTrue(missingInspection.missing)
            XCTAssertEqual(missingInspection.version, erased.version)
            XCTAssertEqual(missingInspection.deletionRevision, 0)

            try await assertConflictAfterLostAcknowledgement(endpoint: endpoint, session: session)
        }

        // HE-OV-S: course and dose records travel through the encrypted patch like any other record.
        func testPatchRoundTripsOptionalCourseAndDoseRecords() throws {
            let diary = UUID()
            let reference = PartnerPushDiary(id: diary.uuidString.lowercased(), shareRecordName: "health-sync-share",
                                             zoneName: "health-sync-zone", ownerRecordName: "_health-sync-owner",
                                             isOwner: true)
            let membership = PartnerPushMembership(diary: reference, account: "_health-sync-owner", roster: nil)
            let configuration = try PartnerPushConfiguration(
                endpoint: XCTUnwrap(URL(string: "https://health-sync.invalid/v1/health")), environment: "sandbox"
            )
            let context = HealthSyncContext(
                membership: membership, configuration: configuration, container: .default()
            )
            let date = CivilDay(date: Date(timeIntervalSince1970: 1_704_067_200), timeZone: .gmt)
            var shot = HealthFact(title: "Ротавирус", kind: .vaccine, day: date)
            shot.vaccineDose = HealthVaccineDose(
                direction: .rotavirus, productID: "rota-v-aid", schemeID: "fixture", ordinal: 1, rulesVersion: 1
            )
            let visit = HealthRecord(babyID: diary, visitInstanceID: UUID(),
                                     body: .visit(MedicalVisit(title: "Visit", start: Date())))
            let records = [
                HealthRecord(babyID: diary, body: .vaccinationCourse(.init(direction: .rotavirus, enabled: true))),
                HealthRecord(babyID: diary, body: .fact(shot)),
                visit,
            ]
            let blob = try HealthSyncCrypto.seal(HealthSyncPatch(records: records, base: [], reset: true), key: key,
                                                 context: context, version: 1, reset: true)
            let decoded = try HealthSyncCrypto.open(blob, key: key, context: context, version: 1, reset: true)
            XCTAssertEqual(decoded.upserts, records)
            XCTAssertTrue(decoded.deletes.isEmpty)
            struct LegacyRecord: Codable {
                let id: UUID
                let babyID: UUID
                let revision: UUID
                let createdAt: Date
                let modifiedAt: Date
                let author: String?
                let body: HealthBody
            }
            let legacy = try JSONDecoder().decode(LegacyRecord.self, from: JSONEncoder().encode(visit))
            let rewritten = try JSONDecoder().decode(HealthRecord.self, from: JSONEncoder().encode(legacy))
            XCTAssertEqual(rewritten.id, visit.id)
            XCTAssertNil(rewritten.visitInstanceID)
        }

        // HE-SYNC: check membership even between pull pages; losing access must stop the next POST.
        func testFreshMembershipGatesEveryPost() async throws {
            for environment in ["sandbox", "production"] {
                try await assertFreshMembershipGatesEveryPost(environment: environment)
            }
        }

        private func assertFreshMembershipGatesEveryPost(environment: String) async throws {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [HealthRelayProtocol.self]
            let session = URLSession(configuration: configuration)
            let diary = UUID()
            defer {
                session.invalidateAndCancel()
                HealthRelayProtocol.remove(diary)
            }

            let endpoint = try XCTUnwrap(URL(string: "https://health-sync.invalid"))
            let ownerName = "_health-sync-owner"
            let owner = transport(diary: diary, endpoint: endpoint, session: session, environment: environment)
            try await seedAndEdit(owner, records: records(diary: diary, count: 3))
            let roster = try XCTUnwrap(HealthRelayProtocol.lastRoster(diary))
            XCTAssertEqual(roster.diaryID, diary.uuidString.lowercased())
            XCTAssertEqual(roster.ownerRecordName, ownerName)

            let guest = PartnerPushDiary(id: diary.uuidString.lowercased(), shareRecordName: "health-sync-share",
                                         zoneName: "health-sync-zone", ownerRecordName: ownerName, isOwner: false)
            let checks = OSAllocatedUnfairLock(initialState: 0)
            let reader = transport(reference: guest, account: "_reader", token: "reader-token",
                                   endpoint: endpoint, session: session, environment: environment, freshMembership: {
                                       let count = checks.withLock {
                                           $0 += 1
                                           return $0
                                       }
                                       if count == 3 {
                                           throw HealthSyncError.shareDenied
                                       }
                                       return HealthSyncMembership(canWrite: false, roster: nil)
                                   })
            let posts = HealthRelayProtocol.postCount(diary)
            await assertError(.permission) {
                _ = try await reader.exchange(action: "push", version: 2, key: self.key, records: [])
            }
            XCTAssertEqual(HealthRelayProtocol.postCount(diary), posts)

            HealthRelayProtocol.simulate(diary, fault: .paginate)
            await assertError(.shareDenied) {
                _ = try await reader.exchange(action: "pull", version: 0, key: self.key)
            }
            XCTAssertEqual(checks.withLock { $0 }, 3)
            XCTAssertEqual(HealthRelayProtocol.postCount(diary), posts + 1)
            XCTAssertNil(HealthRelayProtocol.lastRoster(diary))

            try await owner.updateAccess(key: key, revoke: false)
            XCTAssertEqual(HealthRelayProtocol.lastRoster(diary), roster)
            await assertError(.permission) {
                try await reader.updateAccess(key: self.key, revoke: true)
            }
            XCTAssertEqual(checks.withLock { $0 }, 3)

            let ownerChecks = OSAllocatedUnfairLock(initialState: 0)
            let stoppedSharing = transport(
                reference: owner.context.membership.diary, account: ownerName, token: "owner-token",
                endpoint: endpoint, session: session, environment: environment,
                freshMembership: { throw HealthSyncError.shareMissing },
                verifyAccount: { ownerChecks.withLock { $0 += 1 } }
            )
            await assertError(.shareMissing) {
                try await stoppedSharing.updateAccess(key: self.key, revoke: false)
            }
            // The read-only owner inspection gets the revision before the
            // fresh native share check; no roster publication was sent.
            XCTAssertEqual(HealthRelayProtocol.postCount(diary), posts + 3)
            try await stoppedSharing.updateAccess(key: key, revoke: true)
            XCTAssertEqual(ownerChecks.withLock { $0 }, 2)
            XCTAssertEqual(HealthRelayProtocol.postCount(diary), posts + 4)
            XCTAssertNil(HealthRelayProtocol.lastRoster(diary))
            let ownerCopy = try await stoppedSharing.exchange(action: "pull", version: 0, key: key)
            XCTAssertEqual(ownerCopy.version, 2)
            XCTAssertFalse(ownerCopy.missing)
        }

        // HE-SYNC: a lost push acknowledgement must not hide a subsequent edit/delete conflict.
        private func assertConflictAfterLostAcknowledgement(endpoint: URL, session: URLSession) async throws {
            let diary = UUID()
            defer { HealthRelayProtocol.remove(diary) }
            let deviceA = transport(diary: diary, endpoint: endpoint, session: session)
            let deviceB = transport(diary: diary, endpoint: endpoint, session: session)
            let initial = try await deviceA.exchange(action: "push", version: 0, key: key, records: [])
            XCTAssertEqual(initial.version, 1)

            let original = records(diary: diary, count: 1)[0]
            let pending = HealthSyncPending(version: 2, expected: [original], records: [original])
            HealthRelayProtocol.simulate(diary, fault: .losePushAcknowledgement)
            await assertError(.network) {
                _ = try await deviceA.exchange(action: "push", version: 1, key: self.key, records: [original])
            }
            let local: [HealthRecord] = []
            let accepted = try await deviceB.exchange(action: "pull", version: 1, key: key)
            XCTAssertEqual(accepted.version, 2)
            let acceptedRecords = try XCTUnwrap(accepted.records)
            XCTAssertEqual(acceptedRecords, [original])
            let edited = edit(original, title: "Edited on B")
            let pushed = try await deviceB.exchange(
                action: "push", version: accepted.version, key: key, records: [edited], base: acceptedRecords
            )
            XCTAssertEqual(pushed.version, 3)

            let fresh = try await deviceA.exchange(action: "pull", version: 1, key: key,
                                                   replayVersion: pending.version)
            XCTAssertEqual(fresh.replayed, pending.records)
            let remote = try XCTUnwrap(fresh.records)
            XCTAssertEqual(remote, [edited])
            XCTAssertNil(try HealthSyncMerge.records(base: [], local: local, remote: remote,
                                                     pending: .accepted(pending)))
            XCTAssertEqual(try HealthSyncMerge.records(
                base: [], local: local, remote: remote, useLocal: true, pending: .accepted(pending)
            ), [])
            XCTAssertEqual(try HealthSyncMerge.records(
                base: [], local: local, remote: remote, useLocal: false, pending: .accepted(pending)
            ), [edited])
            XCTAssertNil(try HealthSyncMerge.records(
                base: [], local: [original], remote: [], pending: .unobserved(pending)
            ), "A reset that skips the pending revision cannot distinguish an unpublished insert from a later delete")
            XCTAssertNil(try HealthSyncMerge.records(
                base: [original], local: [original], remote: [], resetRecords: []
            ), "A replacement copy must not silently erase the only remaining copy of the record")
            XCTAssertEqual(try HealthSyncMerge.records(
                base: [original], local: [original], remote: [], useLocal: true, resetRecords: []
            ), [original])
            XCTAssertEqual(try HealthSyncMerge.records(
                base: [original], local: [original], remote: [], resetRecords: [original]
            ), [], "A deletion after the reset is observable and must not be resurrected")
        }

        // HE-SYNC: exercise the actual Go handler using its localhost test verifier and repository.
        func testLocalGoRelayAppliesPatchesAndEnforcesAccess() async throws {
            let marker = FileManager.default.temporaryDirectory.appendingPathComponent("malysh-health-stub")
            try XCTSkipUnless(
                ProcessInfo.processInfo.environment["MALYSH_HEALTH_STUB"] == "1"
                    || FileManager.default.fileExists(atPath: marker.path),
                "Start a fresh Go TestServeHealthStub and set MALYSH_HEALTH_STUB=1 or create tmp/malysh-health-stub"
            )

            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 5
            let session = URLSession(configuration: configuration)
            defer { session.invalidateAndCancel() }

            let endpoint = try XCTUnwrap(URL(string: "http://127.0.0.1:18765"))
            let diaryID = try XCTUnwrap(UUID(uuidString: "10000000-0000-0000-0000-000000000001"))
            let owner = stubTransport("owner", diary: diaryID, endpoint: endpoint, session: session)
            let writer = stubTransport("writer", diary: diaryID, endpoint: endpoint, session: session)
            let reader = stubTransport("reader", diary: diaryID, endpoint: endpoint, session: session)
            let ownerWithoutShare = stubTransport(
                "owner", diary: diaryID, endpoint: endpoint, session: session, shareMissing: true
            )
            let base = records(diary: diaryID, count: 3)
            await assertError(.rosterExpired) {
                _ = try await reader.exchange(action: "pull", version: 0, key: self.key)
            }
            let empty = try await owner.exchange(action: "pull", version: 0, key: key)
            XCTAssertTrue(empty.missing)
            XCTAssertEqual(empty.version, 0, "Start a fresh local Go stub for each run")
            let initialInspection = try await owner.exchange(action: "inspect", version: 0, key: key)
            XCTAssertTrue(initialInspection.missing)
            XCTAssertEqual(initialInspection.version, 0)
            XCTAssertEqual(initialInspection.deletionRevision, 0)

            let edited = try await seedAndEdit(owner, records: base)
            let merged = try await mergeAndRetry(writer, base: base, edited: edited)
            try await assertPull(reader, since: 0, reaches: 3, records: merged)
            let accessOnlyID = UUID()
            let beforeAccessOnly = try await owner.accessOnlyDeletionStatus(operationID: accessOnlyID, revision: 0)
            XCTAssertEqual(beforeAccessOnly.status, .notApplied)
            XCTAssertEqual(beforeAccessOnly.revision, 0)
            let staleAccess = UUID()
            let abandonedAccess = try await ownerWithoutShare.abandonDiaryDeletion(
                key: nil, operationID: staleAccess, mode: .accessOnly, version: 0, revision: 0
            )
            XCTAssertEqual(abandonedAccess, 0)
            await assertError(.stale) {
                _ = try await owner.prepareAccessOnlyDeletion(operationID: staleAccess, revision: 0)
            }
            let accessOnlyFence = try await owner.prepareAccessOnlyDeletion(operationID: accessOnlyID, revision: 0)
            XCTAssertEqual(accessOnlyFence, 1)
            let accessOnlyPending = try await ownerWithoutShare.accessOnlyDeletionStatus(
                operationID: accessOnlyID, revision: 0
            )
            XCTAssertEqual(accessOnlyPending.status, .pending)
            await assertError(.storage) {
                _ = try await reader.exchange(action: "pull", version: 0, key: self.key)
            }
            let accessOnlyCancelled = try await ownerWithoutShare.resolveAccessOnlyDeletion(
                operationID: accessOnlyID, commit: false
            )
            XCTAssertEqual(accessOnlyCancelled, 2)
            // A keyless fence cannot attest to the old roster. Cancellation
            // preserves the ciphertext, not an unverified guest grant.
            await assertError(.rosterExpired) {
                _ = try await reader.exchange(action: "pull", version: 0, key: self.key)
            }
            // The owner republishes before the lost ACK is recovered.
            try await assertPull(owner, since: 0, reaches: 3, records: merged)
            let receipt = try await ownerWithoutShare.accessOnlyDeletionStatus(operationID: accessOnlyID, revision: 0)
            XCTAssertEqual(receipt.status, .cancelled)
            let replay = try await ownerWithoutShare.resolveAccessOnlyDeletion(operationID: accessOnlyID, commit: false)
            XCTAssertEqual(replay, accessOnlyCancelled)
            try await assertPull(reader, since: 0, reaches: 3, records: merged)
            let inspection = try await owner.exchange(action: "inspect", version: 0, key: key)
            XCTAssertFalse(inspection.missing)
            XCTAssertEqual(inspection.version, 3)
            XCTAssertNil(inspection.records)
            XCTAssertEqual(inspection.deletionRevision, 2)
            await assertError(.code) {
                _ = try await owner.exchange(action: "inspect", version: 0, key: self.wrongKey)
            }
            await assertError(.permission) {
                _ = try await reader.exchange(action: "erase", version: 3, key: self.key)
            }
            await assertError(.code) {
                _ = try await writer.exchange(action: "pull", version: 0, key: self.wrongKey)
            }

            let operation = UUID()
            let capturedRevision = try XCTUnwrap(inspection.deletionRevision)
            let notApplied = try await owner.diaryDeletionStatus(
                key: key, operationID: operation, mode: .present, version: inspection.version,
                revision: capturedRevision
            )
            XCTAssertEqual(notApplied.status, .notApplied)
            let late = UUID()
            _ = try await ownerWithoutShare.abandonDiaryDeletion(
                key: key, operationID: late, mode: .present, version: inspection.version, revision: capturedRevision
            )
            let closed = try await ownerWithoutShare.diaryDeletionStatus(
                key: key, operationID: late, mode: .present, version: inspection.version, revision: capturedRevision
            )
            XCTAssertEqual(closed.status, .abandoned)
            await assertError(.stale) {
                _ = try await owner.prepareDiaryDeletion(
                    key: self.key, operationID: late, mode: .present, version: inspection.version,
                    revision: capturedRevision
                )
            }
            let fenced = try await owner.prepareDiaryDeletion(
                key: key, operationID: operation, mode: .present, version: inspection.version,
                revision: capturedRevision
            )
            XCTAssertEqual(fenced, capturedRevision + 1)
            let replayedFence = try await owner.prepareDiaryDeletion(
                key: key, operationID: operation, mode: .present, version: inspection.version,
                revision: capturedRevision
            )
            XCTAssertEqual(replayedFence, fenced)
            let pendingStatus = try await ownerWithoutShare.diaryDeletionStatus(
                key: key, operationID: operation, mode: .present, version: inspection.version,
                revision: capturedRevision
            )
            XCTAssertEqual(pendingStatus.status, .pending)
            await assertError(.shareMissing) {
                _ = try await ownerWithoutShare.prepareDiaryDeletion(
                    key: self.key, operationID: operation, mode: .present, version: inspection.version,
                    revision: capturedRevision
                )
            }
            await assertError(.storage) {
                _ = try await reader.exchange(action: "pull", version: 0, key: self.key)
            }
            let cancelledFence = try await owner.resolveDiaryDeletion(key: key, operationID: operation, commit: false)
            XCTAssertEqual(cancelledFence, fenced + 1)
            await assertError(.rosterExpired) {
                _ = try await reader.exchange(action: "pull", version: 0, key: self.key)
            }
            try await assertPull(owner, since: 0, reaches: 3, records: merged)
            let cancelledStatus = try await owner.diaryDeletionStatus(
                key: key, operationID: operation, mode: .present, version: inspection.version,
                revision: capturedRevision
            )
            XCTAssertEqual(cancelledStatus.status, .cancelled)
            let replayed = try await ownerWithoutShare.resolveDiaryDeletion(
                key: key, operationID: operation, commit: false
            )
            XCTAssertEqual(replayed, cancelledFence)
            try await assertPull(reader, since: 0, reaches: 3, records: merged)

            let erased = try await owner.exchange(action: "erase", version: 3, key: key)
            XCTAssertEqual(erased.version, 4)
            await assertError(.rosterExpired) {
                _ = try await reader.exchange(action: "pull", version: 3, key: self.key, base: merged)
            }
            let afterErase = try await owner.exchange(action: "pull", version: 3, key: key, base: merged)
            XCTAssertTrue(afterErase.missing)
            XCTAssertNil(afterErase.records)
            XCTAssertEqual(afterErase.version, erased.version)
            let emptyInspection = try await owner.exchange(action: "inspect", version: 0, key: key)
            let emptyRevision = try XCTUnwrap(emptyInspection.deletionRevision)
            let finalOperation = UUID()
            let emptyFence = try await owner.prepareDiaryDeletion(
                key: key, operationID: finalOperation, mode: .absent, version: emptyInspection.version,
                revision: emptyRevision
            )
            let finalRevision = try await owner.resolveDiaryDeletion(
                key: key,
                operationID: finalOperation,
                commit: true
            )
            XCTAssertEqual(finalRevision, emptyFence + 1)
            let replayedFinal = try await owner.resolveDiaryDeletion(
                key: key,
                operationID: finalOperation,
                commit: true
            )
            XCTAssertEqual(replayedFinal, finalRevision)
            let finalStatus = try await owner.diaryDeletionStatus(
                key: key, operationID: finalOperation, mode: .absent, version: emptyInspection.version,
                revision: emptyRevision
            )
            XCTAssertEqual(finalStatus.status, .committed)
            await assertError(.storage) {
                _ = try await reader.exchange(action: "pull", version: 0, key: self.key)
            }
        }

        private func transport(
            diary: UUID, endpoint: URL, session: URLSession, environment: String = "sandbox"
        ) -> HealthSyncTransport {
            let account = "_health-sync-owner"
            let reference = PartnerPushDiary(id: diary.uuidString.lowercased(), shareRecordName: "health-sync-share",
                                             zoneName: "health-sync-zone", ownerRecordName: account, isOwner: true)

            return transport(reference: reference, account: account, token: "health-sync-test-token",
                             endpoint: endpoint, session: session, environment: environment, freshMembership: {
                                 let roster = PartnerPushRoster(
                                     version: 1, diaryID: reference.id, ownerRecordName: account, issuedAt: 1000,
                                     participants: [.init(recordName: account, permission: "owner")], revoked: nil
                                 )
                                 return HealthSyncMembership(canWrite: true, roster: roster)
                             })
        }

        private func stubTransport(_ role: String, diary: UUID, endpoint: URL,
                                   session: URLSession, shareMissing: Bool = false) -> HealthSyncTransport
        {
            let reference = PartnerPushDiary(id: diary.uuidString.lowercased(), shareRecordName: "health-stub-share",
                                             zoneName: "health-stub-zone", ownerRecordName: "_health_stub_owner",
                                             isOwner: role == "owner")

            return transport(reference: reference, account: "_health_stub_\(role)", token: "health-stub-\(role)-token",
                             endpoint: endpoint, session: session, freshMembership: {
                                 if shareMissing {
                                     throw HealthSyncError.shareMissing
                                 }
                                 let roster = reference.isOwner ? PartnerPushRoster(
                                     version: 1, diaryID: reference.id, ownerRecordName: reference.ownerRecordName,
                                     issuedAt: 1000, participants: [
                                         .init(recordName: reference.ownerRecordName, permission: "owner"),
                                         .init(recordName: "_health_stub_writer", permission: "readWrite"),
                                         .init(recordName: "_health_stub_reader", permission: "readOnly"),
                                     ], revoked: nil
                                 ) : nil
                                 return HealthSyncMembership(canWrite: true, roster: roster)
                             }, verifyAccount: {})
        }

        private func transport(
            reference: PartnerPushDiary, account: String, token: String, endpoint: URL, session: URLSession,
            environment: String = "sandbox",
            freshMembership: @escaping @Sendable () async throws -> HealthSyncMembership = {
                HealthSyncMembership(canWrite: true, roster: nil)
            },
            verifyAccount: @escaping @Sendable () async throws -> Void = { throw HealthSyncError.identityDenied }
        ) -> HealthSyncTransport {
            let membership = PartnerPushMembership(diary: reference, account: account, roster: nil)
            let configuration = PartnerPushConfiguration(endpoint: endpoint, environment: environment)
            let context = HealthSyncContext(membership: membership, configuration: configuration, container: .default())

            return HealthSyncTransport(
                context: context, session: session, freshMembership: freshMembership, verifyAccount: verifyAccount
            ) { token }
        }

        private func records(diary: UUID, count: Int) -> [HealthRecord] {
            (0 ..< count).map { index in
                let plan = HealthPlanItem(key: "item-\(index)", title: "Original", kind: .exam)
                return HealthRecord(
                    babyID: diary,
                    createdAt: Date(timeIntervalSince1970: 1_800_000_000),
                    body: .plan(plan)
                )
            }
        }

        @discardableResult
        private func seedAndEdit(_ transport: HealthSyncTransport,
                                 records: [HealthRecord]) async throws -> [HealthRecord]
        {
            let initial = try await transport.exchange(action: "push", version: 0, key: key, records: records)
            XCTAssertEqual(initial.version, 1)

            let edited = [edit(records[0], title: "First device")] + records.dropFirst(2)
            let pushed = try await transport.exchange(
                action: "push",
                version: 1,
                key: key,
                records: edited,
                base: records
            )
            XCTAssertEqual(pushed.version, 2)
            try await assertPull(transport, since: 1, reaches: 2, base: records, records: edited)

            return edited
        }

        private func edit(_ record: HealthRecord, title: String) -> HealthRecord {
            guard case var .plan(plan) = record.body else {
                XCTFail("Expected a plan record")
                return record
            }
            plan.title = title
            var updated = record
            updated.body = .plan(plan)
            updated.modifiedAt = record.modifiedAt.addingTimeInterval(1)
            updated.revision = UUID()

            return updated
        }

        private func mergeAndRetry(
            _ transport: HealthSyncTransport, base: [HealthRecord], edited: [HealthRecord]
        ) async throws -> [HealthRecord] {
            let independentEdit = edit(base[2], title: "Second device")
            let local = Array(base.prefix(2)) + [independentEdit] + base.dropFirst(3)
            await assertError(.stale) {
                _ = try await transport.exchange(action: "push", version: 1, key: self.key, records: local, base: base)
            }

            let fresh = try await transport.exchange(action: "pull", version: 1, key: key, base: base)
            XCTAssertEqual(fresh.version, 2)
            let remote = try XCTUnwrap(fresh.records)
            let merged = try XCTUnwrap(HealthSyncMerge.records(base: base, local: local, remote: remote))
            let expected = [edited[0], independentEdit] + base.dropFirst(3)
            XCTAssertEqual(merged, HealthSyncMerge.ordered(expected))

            let pushed = try await transport.exchange(
                action: "push", version: fresh.version, key: key, records: merged, base: remote
            )
            XCTAssertEqual(pushed.version, 3)

            return expected
        }

        private func assertPull(
            _ transport: HealthSyncTransport, since: Int64, reaches: Int64, base: [HealthRecord] = [],
            records: [HealthRecord]
        ) async throws {
            let reply = try await transport.exchange(action: "pull", version: since, key: key, base: base)
            XCTAssertEqual(reply.version, reaches)
            XCTAssertFalse(reply.missing)
            XCTAssertEqual(try HealthSyncMerge.ordered(XCTUnwrap(reply.records)), HealthSyncMerge.ordered(records))
        }

        private func assertError(
            _ expected: HealthSyncError, operation: () async throws -> Void,
            file: StaticString = #filePath, line: UInt = #line
        ) async {
            do {
                try await operation()
                XCTFail("Expected \(expected)", file: file, line: line)
            } catch {
                XCTAssertEqual(error as? HealthSyncError, expected, file: file, line: line)
            }
        }
    }

    private final class HealthRelayProtocol: URLProtocol {
        enum Fault: Equatable, Sendable {
            case ignoreCapability
            case reject(Int, String?, check: String? = nil)
            case skipVersion(Int64)
            case losePushAcknowledgement
            case paginate
        }

        private struct Request: Decodable {
            let environment: String
            let diary: PartnerPushDiary
            let action: String
            let version: Int64
            let capability: String
            let newCapability: String?
            let blob: Data?
            let roster: PartnerPushRoster?
        }

        private struct Change: Encodable, Sendable {
            let version: Int64
            let blob: Data
            let reset: Bool
        }

        private struct Response: Encodable {
            let version: Int64
            let changes: [Change]?
            var more = false
            var deletionRevision: UInt64?
        }

        private struct Reply {
            let status: Int
            let body: Data
            let reason: String?
            let check: String?

            init(_ status: Int, body: Data = Data(), reason: String? = nil, check: String? = nil) {
                self.status = status
                self.body = body
                self.reason = reason
                self.check = check
            }
        }

        private struct Diary: Sendable {
            var capability: String?
            var changes: [Change] = []
            var fault: Fault?
            var erasedVersion: Int64 = 0
            var posts = 0
            var roster: PartnerPushRoster?
        }

        private static let diaries = OSAllocatedUnfairLock(initialState: [UUID: Diary]())

        static func patchSize(_ diary: UUID, version: Int64) -> Int? {
            diaries.withLock { $0[diary]?.changes.first { $0.version == version }?.blob.count }
        }

        static func postCount(_ diary: UUID) -> Int {
            diaries.withLock { $0[diary]?.posts ?? 0 }
        }

        static func lastRoster(_ diary: UUID) -> PartnerPushRoster? {
            diaries.withLock { $0[diary]?.roster }
        }

        static func remove(_ diary: UUID) {
            diaries.withLock { $0[diary] = nil }
        }

        static func simulate(_ diary: UUID, fault: Fault) {
            diaries.withLock { $0[diary]?.fault = fault }
        }

        override static func canInit(with request: URLRequest) -> Bool {
            request.url?.host == "health-sync.invalid"
        }

        override static func canonicalRequest(for request: URLRequest) -> URLRequest {
            request
        }

        override func startLoading() {
            do {
                let input = try JSONDecoder().decode(Request.self, from: body())
                guard let url = request.url else { throw URLError(.badURL) }
                let route = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first(where: { $0.name == "route" })?.value
                let expected = input.environment == "production" ? "/v2/health" : "/v1/health"
                guard route == expected else { throw URLError(.badURL) }
                let reply = try Self.respond(to: input)
                var headers = ["Content-Type": "application/json"]
                headers["X-Health-Error"] = reply.reason
                headers["X-Health-Check"] = reply.check
                guard let response = HTTPURLResponse(
                    url: url, statusCode: reply.status, httpVersion: nil, headerFields: headers
                ) else { throw URLError(.badServerResponse) }
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: reply.body)
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
            }
        }

        override func stopLoading() {}

        private func body() throws -> Data {
            if let data = request.httpBody {
                return data
            }
            guard let stream = request.httpBodyStream else { throw URLError(.badURL) }
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 16384)
            var data = Data()
            while true {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count == 0 {
                    return data
                }
                guard count > 0 else { throw stream.streamError ?? URLError(.cannotDecodeRawData) }
                data.append(contentsOf: buffer.prefix(count))
            }
        }

        private static func pull(_ request: Request, diary: Diary, head: Int64) throws -> Reply {
            let changes = diary.capability.map { _ in
                diary.changes.filter { $0.version > request.version && diary.fault != .skipVersion($0.version) }
            }
            if diary.fault == .paginate, let changes, changes.count > 1 {
                return try Reply(200, body: JSONEncoder().encode(
                    Response(version: head, changes: Array(changes.prefix(1)), more: true)
                ))
            }
            return try Reply(diary.capability == nil ? 404 : 200,
                             body: JSONEncoder().encode(Response(version: head, changes: changes)))
        }

        private static func erase(_ request: Request, head: Int64, diary: inout Diary?) throws -> Reply {
            guard request.version == head else { return Reply(409) }
            let next = head + 1
            diary = Diary(erasedVersion: next)
            return try Reply(200, body: JSONEncoder().encode(Response(version: next, changes: nil)))
        }

        private static func push(_ request: Request, head: Int64, diary: inout Diary) throws -> Reply {
            guard request.version == head else { return Reply(409) }
            guard let blob = request.blob else { return Reply(400) }
            let next = head + 1
            diary.capability = request.capability
            diary.changes.append(Change(version: next, blob: blob, reset: head == 0))
            if diary.fault == .losePushAcknowledgement {
                diary.fault = nil
                throw URLError(.networkConnectionLost)
            }
            return try Reply(200, body: JSONEncoder().encode(Response(version: next, changes: nil)))
        }

        private static func recordRoster(_ request: Request, diary: inout Diary) {
            if request.action != "inspect" {
                diary.roster = request.roster
            }
        }

        private static func read(_ request: Request, diary: Diary, head: Int64) throws -> Reply {
            if request.action == "pull" {
                return try pull(request, diary: diary, head: head)
            }
            guard request.diary.isOwner, request.version == 0, request.blob == nil,
                  request.newCapability == nil else { return Reply(403, reason: "permission") }
            return try Reply(diary.capability == nil ? 404 : 200,
                             body: JSONEncoder().encode(Response(version: head, changes: nil,
                                                                 deletionRevision: 0)))
        }

        private static func respond(to request: Request) throws -> Reply {
            guard let id = UUID(uuidString: request.diary.id) else { throw URLError(.badURL) }
            return try diaries.withLock { diaries in
                diaries[id, default: Diary()].posts += 1
                recordRoster(request, diary: &diaries[id, default: Diary()])
                let diary = diaries[id, default: Diary()]
                let head = diary.changes.last?.version ?? diary.erasedVersion
                if case let .reject(status, reason, check) = diary.fault {
                    return Reply(status, reason: reason, check: check)
                }
                if let capability = diary.capability, capability != request.capability,
                   diary.fault != .ignoreCapability
                {
                    return Reply(403, reason: "code")
                }
                switch request.action {
                case "push":
                    return try push(request, head: head, diary: &diaries[id, default: Diary()])
                case "pull", "inspect":
                    return try read(request, diary: diary, head: head)
                case "erase":
                    return try erase(request, head: head, diary: &diaries[id])
                case "roster", "revoke":
                    guard request.version == 0, request.blob == nil, request.newCapability == nil,
                          (request.roster != nil) == (request.action == "roster")
                    else { return Reply(400) }
                    return try Reply(request.action == "roster" ? 200 : 404,
                                     body: JSONEncoder().encode(Response(version: head, changes: nil)))
                default:
                    return Reply(400)
                }
            }
        }
    }
#endif
