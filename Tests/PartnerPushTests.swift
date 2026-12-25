import CloudKit
@testable import Malysh
import UserNotifications
import XCTest

@MainActor
final class PartnerPushTests: XCTestCase {
    // PR/DR: a lost registration acknowledgement must not turn a later
    // unregister into deletion of a newer device registration.
    func testFencedRegistrationBookSurvivesLostAcknowledgementAndOldCleanup() throws {
        let diaryID = UUID().uuidString.lowercased()
        let diary = PartnerPushDiary(id: diaryID, shareRecordName: "share", zoneName: "zone",
                                     ownerRecordName: "owner", isOwner: true)
        let preferences = PartnerPushWorker.Preferences(deviceToken: nil, pushToStartToken: nil, kinds: [])
        var book = PartnerPushWorker.RegistrationBook()
        let first = try book.prepareFenced(diary: diary, roster: nil, preferences: preferences, now: 100,
                                           registrationID: UUID())
        let bytes = try JSONEncoder().encode(book)
        var reopened = try JSONDecoder().decode(PartnerPushWorker.RegistrationBook.self, from: bytes)
        XCTAssertEqual(reopened.pendingFenced?[diaryID], first)
        XCTAssertThrowsError(try reopened.exactRegistration(for: diaryID))
        try reopened.confirmFenced(first)
        XCTAssertEqual(try reopened.exactRegistration(for: diaryID), first.registration)
        let oldCleanup = PartnerPushWorker.FencedUnregister(registration: first.registration, operationID: UUID())
        var uncertain = try JSONDecoder().decode(
            PartnerPushWorker.RegistrationBook.self, from: JSONEncoder().encode(reopened)
        )
        let uncertainAttempt = try uncertain.prepareFenced(
            diary: diary, roster: nil, preferences: preferences, now: 100, registrationID: UUID()
        )
        var fence = try uncertain.preparePendingFence(diaryID: diaryID, operationID: UUID())
        XCTAssertThrowsError(try uncertain.confirmFenced(uncertainAttempt))
        fence = try uncertain.beginPendingUnregister(fence)
        uncertain = try JSONDecoder().decode(
            PartnerPushWorker.RegistrationBook.self, from: JSONEncoder().encode(uncertain)
        )
        XCTAssertEqual(uncertain.pendingFence?[diaryID], fence)
        try uncertain.completePendingFence(fence, removedActive: false)
        XCTAssertEqual(try uncertain.exactRegistration(for: diaryID), first.registration)
        _ = try uncertain.prepareFenced(diary: diary, roster: nil, preferences: preferences, now: 100,
                                        registrationID: UUID())
        let secondPending = try uncertain.preparePendingFence(diaryID: diaryID, operationID: UUID())
        let secondFence = try uncertain.beginPendingUnregister(secondPending)
        try uncertain.completePendingFence(secondFence, removedActive: true)
        XCTAssertNil(try uncertain.exactRegistration(for: diaryID))

        let next = try reopened.prepareFenced(diary: diary, roster: nil, preferences: preferences, now: 100,
                                              registrationID: UUID())
        XCTAssertGreaterThan(next.registration.revision, first.registration.revision)
        XCTAssertThrowsError(try reopened.completeExactUnregister(oldCleanup))
        XCTAssertThrowsError(try reopened.confirmFenced(first))
        try reopened.confirmFenced(next)
        XCTAssertThrowsError(try reopened.completeExactUnregister(oldCleanup))
        XCTAssertEqual(try reopened.exactRegistration(for: diaryID), next.registration)
        XCTAssertThrowsError(try reopened.prepareRetirement(operationID: UUID()))
        let unregister = try reopened.prepareExactUnregister(next.registration, operationID: UUID())
        let wire = try XCTUnwrap(JSONSerialization.jsonObject(
            with: JSONEncoder().encode(PartnerPushWorker.ExactUnregisterPayload(unregister))
        ) as? [String: Any])
        XCTAssertEqual(Set(wire.keys), ["diary", "revision", "registrationID", "operationID"])
        XCTAssertEqual(wire["registrationID"] as? String, next.registration.registrationID.uuidString.lowercased())
        XCTAssertEqual(wire["operationID"] as? String, unregister.operationID.uuidString.lowercased())
        let persisted = try JSONEncoder().encode(reopened)
        reopened = try JSONDecoder().decode(PartnerPushWorker.RegistrationBook.self, from: persisted)
        XCTAssertEqual(try reopened.prepareExactUnregister(next.registration, operationID: UUID()), unregister)
        try reopened.completeExactUnregister(unregister)
        XCTAssertNoThrow(try reopened.completeExactUnregister(unregister))
        XCTAssertNil(try reopened.exactRegistration(for: diaryID))
        let retirement = try reopened.prepareRetirement(operationID: UUID())
        reopened = try JSONDecoder().decode(
            PartnerPushWorker.RegistrationBook.self, from: JSONEncoder().encode(reopened)
        )
        XCTAssertEqual(try reopened.prepareRetirement(operationID: UUID()), retirement)
        // Retirement can suspend on the network; do not erase an operation
        // recorded while it was awaiting the server acknowledgement.
        reopened.pendingUnregister = [diaryID: unregister]
        XCTAssertFalse(reopened.hasNoRegistrationsOrOperations)
        XCTAssertThrowsError(try reopened.completeRetirement(operationID: retirement))
        reopened.pendingUnregister = nil
        try reopened.completeRetirement(operationID: retirement)
        XCTAssertThrowsError(try reopened.prepareFenced(
            diary: diary, roster: nil, preferences: preferences, now: 102, registrationID: UUID()
        ))
    }

    // PR/DR: the actual worker resumes the same operation after a lost ACK,
    // whether the pending registration reached the relay or not.
    func testWorkerRecoversUnconfirmedRegistrationAfterLostResponse() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let configuration = try PartnerPushConfiguration(
            endpoint: XCTUnwrap(URL(string: "https://example.invalid")), environment: "sandbox"
        )
        let identity = PartnerPushIdentity(account: "owner", id: UUID().uuidString.lowercased(), secret: "test")
        let diaryID = UUID().uuidString.lowercased()
        let diary = PartnerPushDiary(id: diaryID, shareRecordName: "share", zoneName: "zone",
                                     ownerRecordName: "owner", isOwner: true)
        let preferences = PartnerPushWorker.Preferences(deviceToken: nil, pushToStartToken: nil, kinds: [])

        for accepted in [false, true] {
            let file = directory.appendingPathComponent(accepted ? "accepted.json" : "absent.json")
            var initial = PartnerPushWorker.RegistrationBook()
            let previous = try initial.prepareFenced(
                diary: diary, roster: nil, preferences: preferences, now: 100, registrationID: UUID()
            )
            try initial.confirmFenced(previous)
            let pending = try initial.prepareFenced(
                diary: diary, roster: nil, preferences: preferences, now: 101, registrationID: UUID()
            )
            try JSONEncoder().encode(initial).write(to: file)
            let probe = PendingRegistrationProbe(
                accepted: accepted,
                registrationID: pending.registration.registrationID
            )
            let sender: PartnerPushWorker.ExactSender = { route, _, payload in
                try await probe.send(route, payload: payload)
            }
            let worker = PartnerPushWorker.forTesting(configuration: configuration)
            do {
                try await worker.settlePendingRegistrationForTesting(
                    diaryID: diaryID, identity: identity, file: file, sender: sender
                )
                XCTFail("The synthetic relay loses the first acknowledgement")
            } catch PartnerPushError.unavailable {}
            let interrupted = try JSONDecoder().decode(
                PartnerPushWorker.RegistrationBook.self,
                from: Data(contentsOf: file)
            )
            XCTAssertEqual(interrupted.pendingFence?[diaryID]?.phase, accepted ? .unregistering : .fencing)

            let restarted = PartnerPushWorker.forTesting(configuration: configuration)
            try await restarted.settlePendingRegistrationForTesting(
                diaryID: diaryID, identity: identity, file: file, sender: sender
            )
            let recovered = try JSONDecoder().decode(
                PartnerPushWorker.RegistrationBook.self,
                from: Data(contentsOf: file)
            )
            XCTAssertNil(recovered.pendingFenced?[diaryID])
            XCTAssertNil(recovered.pendingFence?[diaryID])
            XCTAssertEqual(try recovered.exactRegistration(for: diaryID), accepted ? nil : previous.registration)
            let requests = await probe.requests
            XCTAssertEqual(Set(requests.map(\.operationID)).count, 1)
            XCTAssertEqual(requests.map(\.route), accepted
                ? ["/v2/devices/fence", "/v2/devices/unregister", "/v2/devices/unregister"]
                : ["/v2/devices/fence", "/v2/devices/fence"])
        }
    }

    func testAckQueuePersistsFirstObservationAndIsolatesRetryByDiaryAndInstallation() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let queue = PartnerPushAckQueue(directory: directory)
        let writer = PartnerPushAckQueue(directory: directory)
        let scope = try XCTUnwrap(queue.bind(key: "first installation"))
        let firstDiary = UUID()
        let secondDiary = UUID()
        let eventID = UUID()
        let deliveryID = UUID()
        let original = try XCTUnwrap(PartnerPushAck(eventID: eventID, diaryID: firstDiary, stage: .nse,
                                                    transition: .created, observedAt: Date().addingTimeInterval(-10),
                                                    deliveryID: deliveryID))
        let replay = try XCTUnwrap(PartnerPushAck(eventID: eventID, diaryID: firstDiary, stage: .nse,
                                                  transition: .created, deliveryID: deliveryID))
        writer.enqueue(original, in: scope)
        queue.enqueue(replay, in: scope)
        for index in 0 ..< 17 {
            let ack = try XCTUnwrap(PartnerPushAck(eventID: UUID(), diaryID: index < 16 ? firstDiary : secondDiary,
                                                   stage: .nse, transition: .created, deliveryID: UUID()))
            writer.enqueue(ack, in: scope)
        }
        let reopened = PartnerPushAckQueue(directory: directory)
        let entries = reopened.pending(in: scope)
        XCTAssertEqual(entries.count, 18)
        XCTAssertEqual(entries.first?.1.ack, original)
        XCTAssertEqual(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)

        var sizes: [Int] = []
        await PartnerPushAcknowledgements.sendBatches(entries, queue: reopened) { batch in
            XCTAssertEqual(Set(batch.map(\.diaryID)).count, 1)
            sizes.append(batch.count)
            if batch.first?.diaryID == secondDiary.uuidString.lowercased() {
                throw PartnerPushError.rejected(503)
            }
        }
        XCTAssertEqual(sizes.sorted(), [1, 1, 16])
        writer.enqueue(replay, in: scope)
        let retry = queue.pending(in: scope)
        XCTAssertEqual(retry.map(\.1.ack.diaryID), [secondDiary.uuidString.lowercased()])
        let replacement = try XCTUnwrap(queue.bind(key: "new environment"))
        queue.enqueue(replay, in: replacement)
        XCTAssertTrue(queue.pending(in: replacement).isEmpty)
        XCTAssertNotEqual(queue.bind(key: scope.key)?.generation, scope.generation)

        await PartnerPushAcknowledgements.sendBatches(retry, queue: queue) { _ in
            throw PartnerPushError.rejected(404)
        }
        XCTAssertTrue(reopened.pending(in: scope).isEmpty)
        _ = queue.pending(in: replacement, now: Date().addingTimeInterval(86400))
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .contains { $0.hasSuffix(".ack") })
    }

    /// A legacy relay with the route but without the reason field rejects the
    /// whole batch; the flush retries it once without reasons so receipts survive.
    func testSendBatchesRetriesReasonBatchWithoutReasonsOnLegacyRejection() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let queue = PartnerPushAckQueue(directory: directory)
        let scope = try XCTUnwrap(queue.bind(key: "legacy relay"))
        let ack = try XCTUnwrap(PartnerPushAck(eventID: UUID(), diaryID: UUID(), stage: .activityDismissed,
                                               transition: .ended, activityID: "system-activity", reason: .external))
        queue.enqueue(ack, in: scope)
        let entries = queue.pending(in: scope)
        XCTAssertEqual(entries.count, 1)

        var attempts: [[PartnerPushAck]] = []
        await PartnerPushAcknowledgements.sendBatches(entries, queue: queue) { batch in
            attempts.append(batch)
            if attempts.count == 1 {
                throw PartnerPushError.rejected(400)
            }
        }
        XCTAssertEqual(attempts.count, 2)
        XCTAssertEqual(attempts[0], entries.map(\.1.ack))
        var expectedRetry = entries.map(\.1.ack)
        for index in expectedRetry.indices {
            expectedRetry[index].reason = nil
        }
        XCTAssertEqual(attempts[1], expectedRetry)
        XCTAssertTrue(queue.pending(in: scope).isEmpty)
    }

    func testAckPOSTUsesInstallationAuthorizationAndSafeMetadataOnly() throws {
        let diaryID = UUID()
        let eventID = UUID()
        let deliveryID = UUID()
        var info = [
            "partnerEventID": eventID.uuidString, "partnerDiaryID": diaryID.uuidString,
            "partnerTransition": "ended", "partnerEventKind": "sleep", "title": "private",
        ]
        XCTAssertNil(PartnerPushDelivery.payload(info)?.acknowledgement(.appForeground))
        info["partnerDeliveryID"] = deliveryID.uuidString
        let date = Date()
        let alert = try XCTUnwrap(PartnerPushDelivery.payload(info)?.acknowledgement(.appForeground, at: date))
        let ended = try XCTUnwrap(PartnerPushAck(eventID: eventID, diaryID: diaryID, stage: .activityEnded,
                                                 transition: .ended, observedAt: date, activityID: "system-activity",
                                                 reason: .external))
        let version = try XCTUnwrap(PartnerPushTransport.appVersion)
        for invalid in ["", "1.", "1.2.3.4", "1.2 beta", "１.2", "12345678901"] {
            XCTAssertNil(PartnerPushTransport.safeVersion(invalid))
        }
        let endpoint = try XCTUnwrap(URL(string: "https://relay.example"))
        let transport = PartnerPushTransport(configuration: .init(endpoint: endpoint, environment: "sandbox"),
                                             container: CKContainer.default())
        let identity = PartnerPushIdentity(account: "private-account", id: UUID().uuidString.lowercased(),
                                           secret: "installation-secret")
        let acks = try JSONSerialization.jsonObject(with: JSONEncoder().encode([alert, ended]))
        let request = try transport.postRequest(
            "/v1/acks",
            identity: identity,
            body: ["appVersion": version, "acks": acks]
        )
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.query(), "route=/v1/acks")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Malysh-Authorization"), "Bearer installation-secret")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Malysh-App-Version"), version)

        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["appVersion", "acks", "environment", "installationID"])
        let rows = try XCTUnwrap(body["acks"] as? [[String: Any]])
        XCTAssertEqual(rows[0]["observedAt"] as? Int64, PartnerPushAck.milliseconds(date))
        XCTAssertEqual(rows[0]["eventID"] as? String, eventID.uuidString.lowercased())
        XCTAssertEqual(rows[0]["diaryID"] as? String, diaryID.uuidString.lowercased())
        XCTAssertEqual(rows[0]["deliveryID"] as? String, deliveryID.uuidString.lowercased())
        XCTAssertNil(rows[0]["activityID"])
        XCTAssertNil(rows[0]["reason"])
        XCTAssertEqual(rows[1]["stage"] as? String, "activity_ended")
        XCTAssertEqual(rows[1]["reason"] as? String, "external")
        XCTAssertNil(rows[1]["deliveryID"])

        // Old JSON without the field still decodes, and a reason stays
        // lifecycle-only: other stages reject it even when they are valid.
        let decoded = try JSONDecoder().decode(PartnerPushAck.self, from: JSONEncoder().encode(alert))
        XCTAssertNil(decoded.reason)
        XCTAssertNil(PartnerPushAck(eventID: eventID, diaryID: diaryID, stage: .activityStale,
                                    transition: .updated, observedAt: date, activityID: "system-activity",
                                    reason: .external))
        XCTAssertNil(PartnerPushAck(eventID: eventID, diaryID: diaryID, stage: .nse,
                                    transition: .created, observedAt: date, deliveryID: deliveryID,
                                    reason: .finished))
    }

    func testOutboxPersistsOneMutationIdentityWithoutSavingDiaryContent() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let outbox = PartnerPushOutbox(directory: directory)
        let date = Date()
        let event = CareEvent(babyID: UUID(), kind: .breast, start: date, note: "Private note")
        let diary = PartnerPushDiary(id: event.babyID.uuidString.lowercased(), shareRecordName: "share",
                                     zoneName: "zone", ownerRecordName: "_owner", isOwner: true)
        let created = try XCTUnwrap(PartnerPushMutation(event: event, previous: nil, date: date, actorRole: .mother))
        let author = PartnerPushOutbox.transactionAuthor(nil, mutationID: created.mutationID)
        let entry = PartnerPushOutbox.Entry(diaryID: event.babyID, diary: diary, account: "_owner",
                                            mutation: created, transactionAuthor: author)
        let prepared = try XCTUnwrap(outbox.prepare(entry))
        XCTAssertTrue(outbox.entries().isEmpty)
        XCTAssertEqual(outbox.pendingCommits().first?.1.transactionAuthor, author)
        outbox.promote(prepared)
        outbox.promote(prepared)

        let reopened = PartnerPushOutbox(directory: directory)
        let entries = reopened.entries()
        XCTAssertEqual(entries.count, 1)
        let (url, saved) = try XCTUnwrap(entries.first)
        XCTAssertEqual(saved.mutation.mutationID, created.mutationID)
        XCTAssertEqual(saved.mutation.occurredAt, created.occurredAt)
        XCTAssertEqual(saved.mutation.eventID, event.id.uuidString.lowercased())
        XCTAssertEqual(saved.mutation.transition, .created)
        XCTAssertEqual(saved.mutation.actorRole, .mother)
        XCTAssertEqual(saved.diary, diary)
        XCTAssertEqual(saved.account, "_owner")
        let json = try XCTUnwrap(String(data: Data(contentsOf: url), encoding: .utf8))
        XCTAssertTrue(json.contains("\"actorRole\":\"mother\""))
        XCTAssertFalse(json.contains("Private note"))
        XCTAssertFalse(json.contains("volumeML"))
        // A mutation without a role omits the key, so paths and relay builds
        // that do not know actorRole keep accepting the payload.
        let anonymous = try XCTUnwrap(PartnerPushMutation(event: event, previous: nil, date: date))
        XCTAssertNil(anonymous.actorRole)
        let anonymousJSON = try XCTUnwrap(String(bytes: JSONEncoder().encode(anonymous), encoding: .utf8))
        XCTAssertFalse(anonymousJSON.contains("actorRole"))
        XCTAssertNil(try JSONDecoder().decode(PartnerPushMutation.self, from: Data(anonymousJSON.utf8)).actorRole)
        reopened.remove(url)
        XCTAssertTrue(outbox.entries().isEmpty)
    }

    func testRosterBuilderCacheAndOrdering() throws {
        let diary = PartnerPushDiary(id: UUID().uuidString.lowercased(), shareRecordName: "share",
                                     zoneName: "zone", ownerRecordName: "_owner", isOwner: true)
        defer { UserDefaults.standard.removeObject(forKey: PartnerPushRosterBuilder.cacheKey(for: diary)) }
        // A duplicate record name keeps one entry; the owner permission is forced.
        let participants = [(recordName: "_owner", permission: "readWrite"),
                            (recordName: "_guest", permission: "readOnly"),
                            (recordName: "_guest", permission: "readWrite")]
        let roster = try XCTUnwrap(PartnerPushRosterBuilder.build(
            diary: diary, ownerRecordName: "_owner", participants: participants, sourceModifiedAt: 1000
        ))
        XCTAssertEqual(roster.participants, [
            .init(recordName: "_guest", permission: "readWrite"),
            .init(recordName: "_owner", permission: "owner"),
        ])
        XCTAssertEqual(roster.version, 1)
        XCTAssertEqual(roster.issuedAt, 1000)
        XCTAssertNil(roster.revoked)

        // Unchanged content reuses the cached roster, keeping publications stable.
        let again = PartnerPushRosterBuilder.build(
            diary: diary, ownerRecordName: "_owner", participants: participants, sourceModifiedAt: 2000
        )
        XCTAssertEqual(again, roster)

        // A share older than the cached snapshot is stale and must not publish.
        XCTAssertNil(PartnerPushRosterBuilder.build(
            diary: diary, ownerRecordName: "_owner",
            participants: [(recordName: "_owner", permission: "readWrite"),
                           (recordName: "_guest", permission: "readOnly")],
            sourceModifiedAt: 500
        ))

        // Stopping sharing publishes a revoked owner-only tombstone.
        let tombstone = try XCTUnwrap(PartnerPushRosterBuilder.ownerOnly(
            diary: diary, sourceModifiedAt: 1000
        ))
        XCTAssertEqual(tombstone.participants, [.init(recordName: "_owner", permission: "owner")])
        XCTAssertEqual(tombstone.issuedAt, 1001)
        XCTAssertEqual(tombstone.revoked, true)

        // A repeat revocation reuses the cached tombstone.
        XCTAssertEqual(PartnerPushRosterBuilder.ownerOnly(diary: diary, sourceModifiedAt: 1000), tombstone)

        // A full roster at or below the tombstone's source cannot clear it...
        XCTAssertNil(PartnerPushRosterBuilder.build(
            diary: diary, ownerRecordName: "_owner", participants: participants, sourceModifiedAt: 1000
        ))
        // ...only a strictly newer share snapshot does, above the tombstone.
        let reshared = try XCTUnwrap(PartnerPushRosterBuilder.build(
            diary: diary, ownerRecordName: "_owner", participants: participants, sourceModifiedAt: 1500
        ))
        XCTAssertNil(reshared.revoked)
        XCTAssertEqual(reshared.issuedAt, 1500)

        // A tombstone built from a share older than the cached full roster
        // still fences at the cached source: a later full roster between the
        // two values cannot clear it.
        let staleTombstone = try XCTUnwrap(PartnerPushRosterBuilder.ownerOnly(
            diary: diary, sourceModifiedAt: 1200
        ))
        XCTAssertEqual(staleTombstone.revoked, true)
        XCTAssertEqual(staleTombstone.issuedAt, 1501)
        XCTAssertNil(PartnerPushRosterBuilder.build(
            diary: diary, ownerRecordName: "_owner", participants: participants, sourceModifiedAt: 1400
        ))
        // The same diary UUID can appear in another share. The old share's
        // tombstone must not suppress the new family's roster.
        let otherShare = PartnerPushDiary(id: diary.id, shareRecordName: "other-share", zoneName: "other-zone",
                                          ownerRecordName: diary.ownerRecordName, isOwner: true)
        defer { UserDefaults.standard.removeObject(forKey: PartnerPushRosterBuilder.cacheKey(for: otherShare)) }
        let independent = try XCTUnwrap(PartnerPushRosterBuilder.build(
            diary: otherShare, ownerRecordName: "_owner", participants: participants, sourceModifiedAt: 500
        ))
        XCTAssertEqual(independent.issuedAt, 500)

        // A changed roster bumps the sequence even without a tombstone, so
        // an equal-timestamp upload cannot replace the stored participants.
        let cleared = try XCTUnwrap(PartnerPushRosterBuilder.build(
            diary: diary, ownerRecordName: "_owner", participants: participants, sourceModifiedAt: 1501
        ))
        XCTAssertEqual(cleared.issuedAt, 1502)
        let bumped = try XCTUnwrap(PartnerPushRosterBuilder.build(
            diary: diary, ownerRecordName: "_owner",
            participants: [(recordName: "_owner", permission: "readWrite"),
                           (recordName: "_guest", permission: "readOnly")],
            sourceModifiedAt: 1502
        ))
        XCTAssertEqual(bumped.issuedAt, 1503)
    }

    func testRegistrationPayloadEncodesTheRosterForTheWire() throws {
        let diary = PartnerPushDiary(id: UUID().uuidString.lowercased(), shareRecordName: "share",
                                     zoneName: "zone", ownerRecordName: "_owner", isOwner: true)
        defer { UserDefaults.standard.removeObject(forKey: PartnerPushRosterBuilder.cacheKey(for: diary)) }
        let roster = try XCTUnwrap(PartnerPushRosterBuilder.ownerOnly(diary: diary))
        let payload = PartnerPushWorker.RegistrationPayload(
            preferences: .init(deviceToken: nil, pushToStartToken: nil, kinds: []),
            revision: 1, roster: roster
        )
        let json = try XCTUnwrap(String(data: JSONEncoder().encode(payload), encoding: .utf8))
        for key in ["\"roster\"", "\"recordName\"", "\"revoked\""] {
            XCTAssertTrue(json.contains(key), "payload JSON is missing \(key): \(json)")
        }
        XCTAssertFalse(json.contains("localizedAlertsV1"), "default registration must omit the new flag")
        XCTAssertFalse(json.contains("alertLanguage"), "legacy registration must not send an app language")
        XCTAssertFalse(json.contains("registrationID"), "legacy registration must omit the v2 generation")
        let registrationID = UUID()
        let fenced = PartnerPushWorker.RegistrationPayload(
            preferences: .init(deviceToken: nil, pushToStartToken: nil, kinds: []),
            revision: 2, roster: nil, registrationID: registrationID
        )
        let fencedWire = try XCTUnwrap(JSONSerialization
            .jsonObject(with: JSONEncoder().encode(fenced)) as? [String: Any])
        XCTAssertEqual(fencedWire["registrationID"] as? String, registrationID.uuidString.lowercased())

        XCTAssertEqual(AppLocalizationIdentity.partnerAlertLanguage(for: nil), "ru")
        XCTAssertEqual(AppLocalizationIdentity.partnerAlertLanguage(for: "fr"), "ru")
        for (localization, language) in [("ru", "ru"), ("kk", "kk-Cyrl"), ("en-US", "en-US")] {
            let appLanguage = AppLocalizationIdentity.partnerAlertLanguage(for: localization)
            XCTAssertEqual(appLanguage, language)
            let localized = PartnerPushWorker.RegistrationPayload(
                preferences: .init(
                    deviceToken: nil,
                    pushToStartToken: nil,
                    kinds: [.sleep],
                    alertLanguage: appLanguage
                ),
                revision: 2, roster: nil, localizedAlertsV1: true
            )
            let localizedJSON = try XCTUnwrap(String(data: JSONEncoder().encode(localized), encoding: .utf8))
            XCTAssertTrue(localizedJSON.contains("\"localizedAlertsV1\":true"), localizedJSON)
            XCTAssertTrue(localizedJSON.contains("\"alertLanguage\":\"\(language)\""), localizedJSON)
        }
    }

    func testRelayMembershipResolvesHiddenCurrentParticipantIdentity() {
        let owner = FamilyMember.relayRecordNames(
            isOwner: true, ownerRecordName: CKCurrentUserDefaultName,
            currentParticipantRecordName: CKCurrentUserDefaultName, currentUserRecordName: "owner-record"
        )
        XCTAssertEqual(owner?.owner, "owner-record")
        XCTAssertEqual(owner?.account, "owner-record")

        let guest = FamilyMember.relayRecordNames(
            isOwner: false, ownerRecordName: "owner-record",
            currentParticipantRecordName: CKCurrentUserDefaultName, currentUserRecordName: "guest-record"
        )
        XCTAssertEqual(guest?.owner, "owner-record")
        XCTAssertEqual(guest?.account, "guest-record")

        // The confirmed identity never stands in for another participant.
        XCTAssertNil(FamilyMember.relayRecordNames(
            isOwner: false, ownerRecordName: CKCurrentUserDefaultName,
            currentParticipantRecordName: CKCurrentUserDefaultName, currentUserRecordName: "guest-record"
        ))
        XCTAssertNil(FamilyMember.relayRecordNames(
            isOwner: true, ownerRecordName: CKCurrentUserDefaultName,
            currentParticipantRecordName: CKCurrentUserDefaultName, currentUserRecordName: nil
        ))
        XCTAssertEqual(FamilyMember.relayRecordNames(
            isOwner: false, ownerRecordName: "owner-record",
            currentParticipantRecordName: "guest-record", currentUserRecordName: "stale-record"
        )?.account, "guest-record")
    }

    func testPartnerPushIdentityDecodesWithoutStoredRelayEndpoint() throws {
        let legacy = Data(#"{"account":"owner-record","id":"10000000-0000-4000-8000-000000000001","secret":"secret"}"#
            .utf8)
        let identity = try JSONDecoder().decode(PartnerPushIdentity.self, from: legacy)
        XCTAssertEqual(identity.account, "owner-record")
        XCTAssertNil(identity.endpoint)
        XCTAssertNil(identity.environment)

        let current = PartnerPushIdentity(
            account: "owner-record", id: identity.id, secret: identity.secret,
            endpoint: URL(string: "https://functions.yandexcloud.net/function?tag=live"),
            environment: "production"
        )
        let decoded = try JSONDecoder().decode(
            PartnerPushIdentity.self, from: JSONEncoder().encode(current)
        )
        XCTAssertEqual(decoded.endpoint, current.endpoint)
        XCTAssertEqual(decoded.environment, "production")
    }

    func testPreparedMutationCanBeProvenAfterLocalCommitThroughHistory() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory)
        try await persistence.load()
        let baby = Baby(name: "Малыш")
        _ = try persistence.saveBaby(baby)
        let event = CareEvent(babyID: baby.id, kind: .sleep)
        let committed = PartnerPushOutbox.transactionAuthor("Malysh.watch.receipt", mutationID: "committed")
        let uncommitted = PartnerPushOutbox.transactionAuthor(nil, mutationID: "uncommitted")
        try persistence.saveEvent(event, transactionAuthor: committed)
        let reader = try XCTUnwrap(persistence.diaryReader)
        let proven = try await reader.committedPartnerTransactions([committed, uncommitted])
        XCTAssertEqual(proven, [committed])
    }

    func testTimerChangesOnlyPublishWhenRemoteStateChanges() throws {
        let start = Date()
        let initial = CareEvent(babyID: UUID(), kind: .breast, start: start)
        var changed = initial
        changed.note = "Updated"
        XCTAssertNil(PartnerPushMutation(event: changed, previous: initial))
        var moved = initial
        moved.start = start.addingTimeInterval(-300)
        let shifted = try XCTUnwrap(PartnerPushMutation(event: moved, previous: initial))
        XCTAssertEqual(shifted.transition, .updated)
        XCTAssertEqual(shifted.start, Int64(moved.start.timeIntervalSince1970 * 1000))
        let movedSideStart = try XCTUnwrap(moved.sideStartedAt)
        XCTAssertEqual(shifted.sideStartedAt, Int64(movedSideStart.timeIntervalSince1970 * 1000))
        changed.side = .right
        let updated = try XCTUnwrap(PartnerPushMutation(event: changed, previous: initial))
        XCTAssertEqual(updated.transition, .updated)
        XCTAssertEqual(updated.side, .right)
        changed.end = start.addingTimeInterval(30)
        let ended = try XCTUnwrap(PartnerPushMutation(event: changed, previous: initial))
        XCTAssertEqual(ended.transition, .ended)
        XCTAssertNotNil(ended.end)
        XCTAssertEqual(PartnerPushMutation(event: changed, previous: nil)?.transition, .ended)
        XCTAssertNil(PartnerPushMutation(event: changed, previous: changed))
        let deleted = try XCTUnwrap(PartnerPushMutation(event: initial, previous: nil, deleting: true))
        XCTAssertEqual(deleted.transition, .ended)
        XCTAssertEqual(deleted.deleted, true)
        XCTAssertNotNil(deleted.end)
        XCTAssertNil(PartnerPushMutation(event: changed, previous: nil, deleting: true))
        let bottle = CareEvent(babyID: initial.babyID, kind: .bottle, start: start, end: start)
        let recorded = try XCTUnwrap(PartnerPushMutation(event: bottle, previous: nil))
        XCTAssertEqual(recorded.transition, .created)
        XCTAssertNil(recorded.end)
        XCTAssertNil(recorded.side)
    }

    func testPartnerPushMutationCarriesBottleAndDiaperDetails() throws {
        let date = Date(timeIntervalSince1970: 1_767_000_000)
        let babyID = UUID()

        let bottle = CareEvent(babyID: babyID, kind: .bottle, start: date, volumeML: 120, bottleType: .expressed)
        let bottleMutation = try XCTUnwrap(
            PartnerPushMutation(event: bottle, previous: nil, date: date, actorRole: .mother)
        )
        XCTAssertEqual(bottleMutation.bottleType, .expressed)
        XCTAssertEqual(bottleMutation.volumeML, 120)
        XCTAssertNil(bottleMutation.diaperType)
        let bottleJSON = try XCTUnwrap(String(data: JSONEncoder().encode(bottleMutation), encoding: .utf8))
        XCTAssertTrue(bottleJSON.contains("\"bottleType\":\"expressed\""))
        XCTAssertTrue(bottleJSON.contains("\"volumeML\":120"))
        XCTAssertFalse(bottleJSON.contains("diaperType"))
        let decodedBottle = try JSONDecoder().decode(PartnerPushMutation.self, from: Data(bottleJSON.utf8))
        XCTAssertEqual(decodedBottle.bottleType, .expressed)
        XCTAssertEqual(decodedBottle.volumeML, 120)

        let diaper = CareEvent(babyID: babyID, kind: .diaper, start: date, diaperType: .mixed,
                               stoolDetails: StoolDetails(containsBlood: true))
        let diaperMutation = try XCTUnwrap(PartnerPushMutation(event: diaper, previous: nil, date: date))
        XCTAssertEqual(diaperMutation.diaperType, .mixed)
        XCTAssertNil(diaperMutation.bottleType)
        XCTAssertNil(diaperMutation.volumeML)
        let diaperJSON = try XCTUnwrap(String(data: JSONEncoder().encode(diaperMutation), encoding: .utf8))
        XCTAssertTrue(diaperJSON.contains("\"diaperType\":\"mixed\""))
        XCTAssertFalse(diaperJSON.contains("\"stoolDetails\""))
        XCTAssertFalse(diaperJSON.contains("bottleType"))
        XCTAssertFalse(diaperJSON.contains("volumeML"))

        // A finished breast carries its accumulated per-side durations and no
        // current side start; an active one carries the side start, and only
        // breast ever carries these fields.
        var breast = CareEvent(babyID: babyID, kind: .breast, start: date)
        breast.switchSide(at: date.addingTimeInterval(120))
        breast.finish(at: date.addingTimeInterval(300))
        let endedMutation = try XCTUnwrap(PartnerPushMutation(event: breast, previous: nil, date: date))
        XCTAssertEqual(endedMutation.leftSeconds, 120)
        XCTAssertEqual(endedMutation.rightSeconds, 180)
        XCTAssertNil(endedMutation.sideStartedAt)
        let endedJSON = try XCTUnwrap(String(data: JSONEncoder().encode(endedMutation), encoding: .utf8))
        XCTAssertTrue(endedJSON.contains("\"leftSeconds\":120"))
        XCTAssertTrue(endedJSON.contains("\"rightSeconds\":180"))
        XCTAssertFalse(endedJSON.contains("sideStartedAt"))
        let decodedEnded = try JSONDecoder().decode(PartnerPushMutation.self, from: Data(endedJSON.utf8))
        XCTAssertEqual(decodedEnded.leftSeconds, 120)
        XCTAssertEqual(decodedEnded.rightSeconds, 180)

        let activeMutation = try XCTUnwrap(PartnerPushMutation(
            event: CareEvent(babyID: babyID, kind: .breast, start: date), previous: nil, date: date
        ))
        XCTAssertEqual(activeMutation.sideStartedAt, 1_767_000_000_000)
        XCTAssertEqual(activeMutation.leftSeconds, 0)
        XCTAssertNil(bottleMutation.leftSeconds)
        XCTAssertNil(bottleMutation.sideStartedAt)

        // A feed excluded from reminders carries its flag; other feeds and events omit the key,
        // so relay builds that do not know it keep accepting the payload.
        var snack = bottle
        snack.excludedFromReminders = true
        let snackMutation = try XCTUnwrap(PartnerPushMutation(event: snack, previous: nil, date: date))
        let snackJSON = try XCTUnwrap(String(data: JSONEncoder().encode(snackMutation), encoding: .utf8))
        XCTAssertTrue(snackJSON.contains("\"excludedFromReminders\":true"))
        let decodedSnack = try JSONDecoder().decode(PartnerPushMutation.self, from: Data(snackJSON.utf8))
        XCTAssertEqual(decodedSnack.excludedFromReminders, true)
        XCTAssertFalse(bottleJSON.contains("excludedFromReminders"))
        XCTAssertFalse(endedJSON.contains("excludedFromReminders"))
    }

    func testPendingPushCacheRejectsOutOfOrderCreated() {
        let eventID = UUID()
        let diaryID = UUID()
        let start: Int64 = 1_767_000_000_000
        let end = start + 3_600_000

        func pending(end: Int64?, occurredAt: Int64) -> PartnerPendingEvent {
            PartnerPendingEvent(eventID: eventID, diaryID: diaryID, kind: "sleep", start: start, end: end,
                                occurredAt: occurredAt, receivedAt: Date())
        }

        let created = pending(end: nil, occurredAt: start)
        let ended = pending(end: end, occurredAt: end)
        // A newer ended push replaces the cached created state...
        XCTAssertTrue(PartnerPendingEventStore.shouldReplace(existing: created, with: ended))
        // ...and an out-of-order created push never rolls the ended state back
        // or resets its receivedAt.
        XCTAssertFalse(PartnerPendingEventStore.shouldReplace(existing: ended, with: created))

        // Equal revisions: the terminal state supersedes the active one...
        let endedSameRevision = pending(end: end, occurredAt: start)
        XCTAssertTrue(PartnerPendingEventStore.shouldReplace(existing: created, with: endedSameRevision))
        // ...while equal active or equal ended states stay idempotent.
        let activeSameRevision = pending(end: nil, occurredAt: start)
        XCTAssertFalse(PartnerPendingEventStore.shouldReplace(existing: created, with: activeSameRevision))
        XCTAssertFalse(PartnerPendingEventStore.shouldReplace(existing: ended, with: endedSameRevision))

        // The store reports the same verdict, so a marker written only on an
        // accepted upsert never follows a stale push back to the active state.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertTrue(PartnerPendingEventStore.upsert(ended, directory: directory))
        XCTAssertFalse(PartnerPendingEventStore.upsert(created, directory: directory))
        XCTAssertEqual(PartnerPendingEventStore.all(directory: directory).first?.end, end)
    }

    // PR: a canonical import supersedes the pending revision instead of deleting
    // it — only a strictly newer push re-caches the row, while a replayed
    // older/equal revision stays ignored; a deletion tombstone blocks everything.
    func testPendingPushCacheSupersedeAcceptsOnlyNewerRevisions() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let eventID = UUID()
        let start: Int64 = 1_767_000_000_000
        let end = start + 3_600_000
        func pending(end: Int64?, occurredAt: Int64) -> PartnerPendingEvent {
            PartnerPendingEvent(eventID: eventID, diaryID: UUID(), kind: "sleep", start: start, end: end,
                                occurredAt: occurredAt, receivedAt: Date())
        }
        let created = pending(end: nil, occurredAt: start)

        // The canonical row imports while the timer is still active: the body
        // is retired, the id stays cacheable for a newer revision only.
        XCTAssertTrue(PartnerPendingEventStore.upsert(created, directory: directory))
        PartnerPendingEventStore.supersede(eventID: eventID, occurredAt: created.occurredAt, directory: directory)
        XCTAssertTrue(PartnerPendingEventStore.all(directory: directory).isEmpty)
        XCTAssertFalse(PartnerPendingEventStore.upsert(pending(end: nil, occurredAt: start - 1), directory: directory))
        XCTAssertFalse(PartnerPendingEventStore.upsert(created, directory: directory))
        XCTAssertTrue(PartnerPendingEventStore.all(directory: directory).isEmpty)

        // The marker expires with the retention window like a tombstone, so a
        // late replayed revision is cacheable again.
        let marker = directory.appendingPathComponent("Superseded", isDirectory: true)
            .appendingPathComponent("partner.\(eventID.uuidString)")
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-PartnerPendingEventStore.maxAge - 60)],
            ofItemAtPath: marker.path
        )
        XCTAssertTrue(PartnerPendingEventStore.upsert(created, directory: directory))
        XCTAssertEqual(PartnerPendingEventStore.all(directory: directory).map(\.eventID), [eventID])

        // The canonical import supersedes the replayed row again, and the later
        // ending push — strictly newer — re-caches the row and clears the
        // marker, so the overlay can show the end before its own import.
        PartnerPendingEventStore.supersede(eventID: eventID, occurredAt: created.occurredAt, directory: directory)
        let ended = pending(end: end, occurredAt: end)
        XCTAssertTrue(PartnerPendingEventStore.upsert(ended, directory: directory))
        XCTAssertEqual(PartnerPendingEventStore.all(directory: directory).map(\.eventID), [eventID])
        XCTAssertEqual(PartnerPendingEventStore.all(directory: directory).first?.end, end)

        // The app read the cache before that ending push landed: a supersede
        // for the older start revision keeps the newer body and writes no
        // marker — the canonical row replaced only the revision it saw.
        PartnerPendingEventStore.supersede(eventID: eventID, occurredAt: created.occurredAt, directory: directory)
        XCTAssertEqual(PartnerPendingEventStore.all(directory: directory).map(\.eventID), [eventID])
        XCTAssertEqual(PartnerPendingEventStore.all(directory: directory).first?.end, end)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))

        // The other interleaving: the marker write lands after the newer body —
        // the extension's upsert had already passed its marker check. all()
        // keeps the newer body and clears the stale marker, so later pushes
        // still cache and a tombstone still blocks.
        try FileManager.default.createDirectory(
            at: marker.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data(String(created.occurredAt).utf8).write(to: marker)
        XCTAssertEqual(PartnerPendingEventStore.all(directory: directory).map(\.eventID), [eventID])
        XCTAssertEqual(PartnerPendingEventStore.all(directory: directory).first?.end, end)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertTrue(PartnerPendingEventStore.upsert(pending(end: end, occurredAt: end + 1), directory: directory))
        XCTAssertEqual(PartnerPendingEventStore.all(directory: directory).first?.occurredAt, end + 1)

        // A confirmed deletion still blocks every revision.
        PartnerPendingEventStore.confirmDeleted(eventID: eventID, directory: directory)
        XCTAssertTrue(PartnerPendingEventStore.all(directory: directory).isEmpty)
        XCTAssertFalse(PartnerPendingEventStore.upsert(pending(end: nil, occurredAt: end + 1), directory: directory))
        XCTAssertTrue(PartnerPendingEventStore.all(directory: directory).isEmpty)
    }

    // PR: body-only removal keeps the id cacheable, while a tombstone blocks a
    // restart or a replayed push from resurrecting the row until it expires;
    // the upsert result tells the caller which of the two happened.
    func testPendingPushCacheTombstoneBlocksResurrectUntilExpiry() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let eventID = UUID()
        let event = PartnerPendingEvent(eventID: eventID, diaryID: UUID(), kind: "sleep",
                                        start: 1_767_000_000_000, occurredAt: 1_767_000_000_000)

        // Body-only removal: the id stays cacheable, a replayed push re-caches.
        XCTAssertTrue(PartnerPendingEventStore.upsert(event, directory: directory))
        XCTAssertEqual(PartnerPendingEventStore.all(directory: directory).map(\.eventID), [eventID])
        PartnerPendingEventStore.remove(eventID: eventID, directory: directory)
        XCTAssertTrue(PartnerPendingEventStore.upsert(event, directory: directory))
        XCTAssertEqual(PartnerPendingEventStore.all(directory: directory).map(\.eventID), [eventID])

        // Confirmed deletion: the body is gone and no replayed push returns it.
        PartnerPendingEventStore.confirmDeleted(eventID: eventID, directory: directory)
        XCTAssertTrue(PartnerPendingEventStore.all(directory: directory).isEmpty)
        XCTAssertFalse(PartnerPendingEventStore.upsert(event, directory: directory))
        XCTAssertTrue(PartnerPendingEventStore.all(directory: directory).isEmpty)

        // The tombstone expires with the retention window, restoring caching.
        let tombstone = directory.appendingPathComponent("Deleted", isDirectory: true)
            .appendingPathComponent("partner.\(eventID.uuidString)")
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-PartnerPendingEventStore.maxAge - 60)],
            ofItemAtPath: tombstone.path
        )
        _ = PartnerPendingEventStore.all(directory: directory)
        XCTAssertTrue(PartnerPendingEventStore.upsert(event, directory: directory))
        XCTAssertEqual(PartnerPendingEventStore.all(directory: directory).map(\.eventID), [eventID])
    }

    // PR: removing a diary drops its pending bodies while other diaries stay cached.
    func testPendingPushCacheRemoveAllDropsOnlyItsDiary() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let diaryID = UUID()
        func event(in diary: UUID) -> PartnerPendingEvent {
            PartnerPendingEvent(eventID: UUID(), diaryID: diary, kind: "sleep",
                                start: 1_767_000_000_000, occurredAt: 1_767_000_000_000)
        }
        let kept = event(in: UUID())
        PartnerPendingEventStore.upsert(event(in: diaryID), directory: directory)
        PartnerPendingEventStore.upsert(kept, directory: directory)
        PartnerPendingEventStore.upsert(event(in: diaryID), directory: directory)

        PartnerPendingEventStore.removeAll(diaryID: diaryID, directory: directory)
        XCTAssertEqual(PartnerPendingEventStore.all(directory: directory).map(\.eventID), [kept.eventID])
    }

    func testRemoteAlertRoutesToTheDiaryAndSharesFallbackIdentifier() {
        let diaryID = UUID()
        let event = CareEvent(babyID: diaryID, kind: .sleep)
        let content = UNMutableNotificationContent()
        content.userInfo = [
            "partnerDiaryID": diaryID.uuidString.lowercased(),
            "partnerEventID": event.id.uuidString.lowercased(),
            "partnerTransition": "created",
            "partnerEventKind": "sleep",
        ]
        let request = UNNotificationRequest(identifier: "apns-delivery-id", content: content, trigger: nil)
        XCTAssertEqual(
            PartnerEventNotification.route(from: request),
            .init(.activity, babyID: diaryID, eventID: event.id)
        )
        XCTAssertEqual(PartnerPushDelivery.payload(content.userInfo)?.kind, EventKind.sleep.rawValue)
        content.userInfo.removeValue(forKey: "partnerEventKind")
        XCTAssertNil(PartnerPushDelivery.payload(content.userInfo)?.kind)
        let change = PartnerEventChange(event: event, transition: .created, role: .parent)
        XCTAssertEqual(PartnerPushDelivery.identifier(eventID: event.id, transition: "created"), change.identifier)
        content.userInfo["partnerTransition"] = "updated"
        let invalid = UNNotificationRequest(identifier: request.identifier, content: content, trigger: nil)
        XCTAssertNil(PartnerEventNotification.route(from: invalid))
    }

    func testPendingPushEventDecodesAndMapsToCareEvent() throws {
        let diaryID = UUID()
        let eventID = UUID()
        let start: Int64 = 1_767_000_000_000

        // A relay push carries the full event before CloudKit imports its row.
        let userInfo: [AnyHashable: Any] = [
            "partnerEvent": [
                "eventID": eventID.uuidString,
                "diaryID": diaryID.uuidString,
                "kind": "bottle",
                "start": start,
                "volumeML": 120,
                "bottleType": "expressed",
                "occurredAt": start + 60000,
            ] as [String: Any],
        ]
        let bottle = try XCTUnwrap(PartnerPendingEvent.fromPush(userInfo)?.careEvent())
        XCTAssertEqual(bottle.id, eventID)
        XCTAssertEqual(bottle.babyID, diaryID)
        XCTAssertEqual(bottle.kind, .bottle)
        XCTAssertEqual(bottle.volumeML, 120)
        XCTAssertEqual(bottle.bottleType, .expressed)
        // A point event ends at its start even without a pushed end.
        XCTAssertEqual(bottle.end, bottle.start)

        let sleepID = UUID()
        let end: Int64 = start + 3_600_000
        let sleepUserInfo: [AnyHashable: Any] = [
            "partnerEvent": [
                "eventID": sleepID.uuidString,
                "diaryID": diaryID.uuidString,
                "kind": "sleep",
                "start": start,
                "end": end,
                "occurredAt": end,
            ] as [String: Any],
        ]
        let sleep = try XCTUnwrap(PartnerPendingEvent.fromPush(sleepUserInfo)?.careEvent())
        XCTAssertEqual(sleep.kind, .sleep)
        XCTAssertEqual(sleep.end, Date(timeIntervalSince1970: Double(end) / 1000))

        // APNs bridges the nested payload as NSDictionary or as an
        // AnyHashable-keyed dictionary instead of [String: Any].
        let bridgedPayload: [AnyHashable: Any] = [
            "eventID": sleepID.uuidString,
            "diaryID": diaryID.uuidString,
            "kind": "sleep",
            "start": start,
            "end": end,
            "occurredAt": end,
        ]
        let bridgedUserInfo: [AnyHashable: Any] = ["partnerEvent": bridgedPayload]
        XCTAssertEqual(PartnerPendingEvent.fromPush(bridgedUserInfo)?.careEvent()?.end, sleep.end)

        let nsdPayload = NSDictionary(dictionary: [
            "eventID": eventID.uuidString,
            "diaryID": diaryID.uuidString,
            "kind": "bottle",
            "start": start,
            "volumeML": 120,
            "bottleType": "expressed",
            "occurredAt": start + 60000,
        ])
        let nsdUserInfo: [AnyHashable: Any] = ["partnerEvent": nsdPayload]
        let nsdBottle = try XCTUnwrap(PartnerPendingEvent.fromPush(nsdUserInfo)?.careEvent())
        XCTAssertEqual(nsdBottle.bottleType, .expressed)
        XCTAssertEqual(nsdBottle.volumeML, 120)

        // A finished breast push carries the accumulated per-side durations, so
        // the pending row shows them before the CloudKit import; an active one
        // uses the pushed side start, and a legacy push falls back to the start.
        let fedUserInfo: [AnyHashable: Any] = [
            "partnerEvent": [
                "eventID": UUID().uuidString,
                "diaryID": diaryID.uuidString,
                "kind": "breast",
                "start": start,
                "end": end,
                "occurredAt": end,
                "leftSeconds": 240,
                "rightSeconds": 121.5,
            ] as [String: Any],
        ]
        let fed = try XCTUnwrap(PartnerPendingEvent.fromPush(fedUserInfo)?.careEvent())
        XCTAssertEqual(fed.breastDurations().left, 240)
        XCTAssertEqual(fed.breastDurations().right, 121.5)
        XCTAssertNil(fed.sideStartedAt)

        let activeUserInfo: [AnyHashable: Any] = [
            "partnerEvent": [
                "eventID": UUID().uuidString,
                "diaryID": diaryID.uuidString,
                "kind": "breast",
                "start": start,
                "occurredAt": start + 60000,
                "sideStartedAt": start + 30000,
            ] as [String: Any],
        ]
        let active = try XCTUnwrap(PartnerPendingEvent.fromPush(activeUserInfo)?.careEvent())
        let sideStart = Date(timeIntervalSince1970: Double(start + 30000) / 1000)
        XCTAssertEqual(active.sideStartedAt, sideStart)
        XCTAssertEqual(active.leftSeconds, 0)
        XCTAssertEqual(active.breastDurations(now: sideStart.addingTimeInterval(60)).left, 60)

        // A legacy active push without sideStartedAt falls back to the start.
        let legacyUserInfo: [AnyHashable: Any] = [
            "partnerEvent": [
                "eventID": UUID().uuidString,
                "diaryID": diaryID.uuidString,
                "kind": "breast",
                "start": start,
                "occurredAt": start + 60000,
            ] as [String: Any],
        ]
        let legacy = try XCTUnwrap(PartnerPendingEvent.fromPush(legacyUserInfo)?.careEvent())
        XCTAssertEqual(legacy.sideStartedAt, Date(timeIntervalSince1970: Double(start) / 1000))

        // A legacy push without the quantitative details stays withheld: the
        // overlay never fabricates a 60 ml formula feed or a wet diaper.
        let legacyBottleUserInfo: [AnyHashable: Any] = [
            "partnerEvent": [
                "eventID": UUID().uuidString,
                "diaryID": diaryID.uuidString,
                "kind": "bottle",
                "start": start,
                "occurredAt": start + 60000,
            ] as [String: Any],
        ]
        XCTAssertNil(PartnerPendingEvent.fromPush(legacyBottleUserInfo)?.careEvent())

        let legacyDiaperUserInfo: [AnyHashable: Any] = [
            "partnerEvent": [
                "eventID": UUID().uuidString,
                "diaryID": diaryID.uuidString,
                "kind": "diaper",
                "start": start,
                "occurredAt": start + 60000,
            ] as [String: Any],
        ]
        XCTAssertNil(PartnerPendingEvent.fromPush(legacyDiaperUserInfo)?.careEvent())

        // The same payloads with details still map.
        let diaperUserInfo: [AnyHashable: Any] = [
            "partnerEvent": [
                "eventID": UUID().uuidString,
                "diaryID": diaryID.uuidString,
                "kind": "diaper",
                "start": start,
                "diaperType": "dirty",
                "occurredAt": start + 60000,
            ] as [String: Any],
        ]
        let diaper = try XCTUnwrap(PartnerPendingEvent.fromPush(diaperUserInfo)?.careEvent())
        XCTAssertEqual(diaper.kind, .diaper)
        XCTAssertEqual(diaper.diaperType, .dirty)

        // A snack excluded from reminders carries its flag through the push and the shared
        // cache, so the overlay never anchors the interval to it; pushes without the key stay eligible.
        let snackUserInfo: [AnyHashable: Any] = [
            "partnerEvent": [
                "eventID": UUID().uuidString,
                "diaryID": diaryID.uuidString,
                "kind": "bottle",
                "start": start,
                "volumeML": 30,
                "bottleType": "formula",
                "occurredAt": start + 60000,
                "excludedFromReminders": true,
            ] as [String: Any],
        ]
        let pushedSnack = try XCTUnwrap(PartnerPendingEvent.fromPush(snackUserInfo))
        XCTAssertTrue(try XCTUnwrap(pushedSnack.careEvent()).excludedFromReminders)
        XCTAssertFalse(bottle.excludedFromReminders)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertTrue(PartnerPendingEventStore.upsert(pushedSnack, directory: directory))
        let cachedSnack = try XCTUnwrap(PartnerPendingEventStore.all(directory: directory).first)
        XCTAssertTrue(try XCTUnwrap(cachedSnack.careEvent()).excludedFromReminders)
    }

    /// The account-change decision closes only provable cards: a verified
    /// different account closes a card bound elsewhere, an unknown binding is
    /// never evidence of a change, a sign-out closes every armed card, and a
    /// repeated signal keeps the original per-card binding. Matrix row PR: the
    /// lifecycle ack carries `account_changed` from the relay allowlist, and
    /// the first recorded cause wins over the generic remote dismissal.
    func testAccountChangeExpectationClosesOnlyCardsProvableFromAnotherAccount() {
        let armed = PartnerAccountChangeExpectation(
            activityIDs: ["old-bound", "same-bound", "unknown-card"],
            activityAccounts: [
                "old-bound": "old-record",
                "same-bound": "current-record",
            ]
        )

        // A verified account closes only the cards provably bound elsewhere.
        XCTAssertEqual(armed.cardsToClose(after: .verified(account: "current-record")), ["old-bound"])
        // When the verified account matches every binding, nothing closes.
        let uniform = PartnerAccountChangeExpectation(
            activityIDs: ["a", "b"], activityAccounts: ["a": "record", "b": "record"]
        )
        XCTAssertTrue(uniform.cardsToClose(after: .verified(account: "record")).isEmpty)

        // A confirmed sign-out closes every armed card, including the one
        // whose account could not be proven.
        XCTAssertEqual(armed.cardsToClose(after: .signedOut),
                       ["old-bound", "same-bound", "unknown-card"])

        // Without a captured binding a verified check closes nothing.
        let unbound = PartnerAccountChangeExpectation(activityIDs: ["unknown"], activityAccounts: [:])
        XCTAssertTrue(unbound.cardsToClose(after: .verified(account: "any-record")).isEmpty)
        XCTAssertEqual(unbound.cardsToClose(after: .signedOut), ["unknown"])

        // A repeated signal re-arms without losing the original IDs and
        // bindings; only new cards adopt fresh bindings.
        let repeated = armed.merging(PartnerAccountChangeExpectation(
            activityIDs: ["old-bound", "new-card"],
            activityAccounts: [
                "old-bound": "re-read-account",
                "new-card": "fresh-binding",
            ]
        ))
        XCTAssertEqual(repeated.activityIDs, ["old-bound", "same-bound", "unknown-card", "new-card"])
        XCTAssertEqual(repeated.activityAccounts, [
            "old-bound": "old-record",
            "same-bound": "current-record",
            "new-card": "fresh-binding",
        ])

        // The relay allowlist accepts the raw value, and the dismissal ack is
        // well-formed with it.
        XCTAssertEqual(PartnerPushAckReason.accountChanged.rawValue, "account_changed")
        let ack = PartnerPushAck(eventID: UUID(), diaryID: UUID(), stage: .activityDismissed,
                                 transition: .ended, activityID: "system-activity", reason: .accountChanged)
        XCTAssertNotNil(ack)

        // The client records `account_changed` before the coordinator ends the
        // same card with the generic remote dismissal; the first cause wins.
        PartnerActivityCloseCauses.record(.accountChanged, for: "old-bound")
        PartnerActivityCloseCauses.record(.remoteDismissed, for: "old-bound")
        XCTAssertEqual(PartnerActivityCloseCauses.reason(for: "old-bound"), .accountChanged)
        PartnerActivityCloseCauses.remove("old-bound")
        XCTAssertNil(PartnerActivityCloseCauses.reason(for: "old-bound"))
    }

    /// A scoped observation never leaves its installation: the record gate
    /// admits it only while the installation still belongs to that account,
    /// and the scope's key and generation pin the rest of the flush path to
    /// the same installation. Ack files never carry a CloudKit record name.
    /// Matrix row PR: observations do not transfer between accounts after a
    /// confirmed switch.
    func testAccountChangeAckScopeGateAdmitsOnlyItsOwnInstallation() throws {
        XCTAssertTrue(PartnerPushAcknowledgements.accepts(accountScope: nil, installationAccount: "new-record"))
        XCTAssertTrue(PartnerPushAcknowledgements.accepts(accountScope: "old-record",
                                                          installationAccount: "old-record"))
        XCTAssertFalse(PartnerPushAcknowledgements.accepts(accountScope: "old-record",
                                                           installationAccount: "new-record"))
        XCTAssertFalse(PartnerPushAcknowledgements.accepts(accountScope: "old-record", installationAccount: nil))

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let queue = PartnerPushAckQueue(directory: directory)
        let scope = try XCTUnwrap(queue.bind(key: "old installation"))
        let ack = try XCTUnwrap(PartnerPushAck(eventID: UUID(), diaryID: UUID(), stage: .activityDismissed,
                                               transition: .ended, activityID: "old-card",
                                               reason: .accountChanged))
        queue.enqueue(ack, in: scope)
        let file = try XCTUnwrap(queue.pending(in: scope).first?.0)
        let contents = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(contents.contains("old-record"))
        XCTAssertNotNil(try JSONDecoder().decode(PartnerPushAckQueue.Entry.self, from: Data(contentsOf: file)))
    }
}

private actor PendingRegistrationProbe {
    struct Request: Sendable {
        let route: String
        let operationID: String
    }

    private let accepted: Bool
    private let registrationID: String
    private var lostAcknowledgement = false
    private var unregistered = false
    private(set) var requests: [Request] = []

    init(accepted: Bool, registrationID: UUID) {
        self.accepted = accepted
        self.registrationID = registrationID.uuidString.lowercased()
    }

    func send(_ route: String, payload: PartnerPushWorker.ExactUnregisterPayload) throws {
        guard payload.registrationID == registrationID else { throw PartnerPushError.unavailable }
        requests.append(Request(route: route, operationID: payload.operationID))
        if route == "/v2/devices/fence", accepted, !unregistered {
            throw PartnerPushError.rejected(409)
        }
        if route == "/v2/devices/unregister" {
            unregistered = true
        }
        if !lostAcknowledgement {
            lostAcknowledgement = true
            throw PartnerPushError.unavailable
        }
    }
}
