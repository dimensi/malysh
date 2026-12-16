import CloudKit
import Foundation
@testable import Malysh
import XCTest

#if DEBUG
    @MainActor
    final class HealthSyncControllerTests: XCTestCase {
        // HE-SYNC: a participant cannot create the initial snapshot, and the owner cannot share an unconfirmed key.
        func testOnlyOwnerCanStartAndPartnerJoinsAfterServerAcknowledges() async throws {
            let baby = UUID()
            let endpoint = try XCTUnwrap(URL(string: "https://health-sync.invalid/v1/health"))
            let server = HealthSyncCASServer()
            let owner = makeClient(baby: baby, endpoint: endpoint, account: "owner", server: server, hasKey: false)
            defer { owner.stop() }
            let partner = makeClient(baby: baby, endpoint: endpoint, account: "partner", server: server, hasKey: false)
            defer { partner.stop() }
            let draft = HealthRecord(
                babyID: baby, body: .plan(HealthPlanItem(key: "plan", title: "Original", kind: .exam))
            )
            await owner.store.waitForLoad()
            try await owner.store.create([draft], epoch: owner.store.epoch)
            let saved = try XCTUnwrap(owner.store.records.first { $0.id == draft.id })
            try await waitForCheckpoint(partner, version: 0, records: [])

            XCTAssertFalse(owner.controller.connected)
            XCTAssertNil(owner.controller.code)
            partner.controller.start()
            XCTAssertFalse(partner.controller.busy)
            XCTAssertFalse(partner.controller.connected)
            let pullsBeforeStart = await server.pullCount
            let pushesBeforeStart = await server.pushVersions
            XCTAssertEqual(pullsBeforeStart, 0)
            XCTAssertEqual(pushesBeforeStart, [])

            let ack = AsyncStream<Void>.makeStream()
            defer { ack.continuation.finish() }
            await server.holdNextAck(until: ack.stream)
            owner.controller.start()
            try await until("owner sends the initial snapshot and waits for ACK") { await server.ackIsHeld }
            XCTAssertFalse(owner.controller.connected)
            XCTAssertNil(owner.controller.code)

            ack.continuation.finish()
            try await waitForCheckpoint(owner, version: 1, records: [saved])
            XCTAssertTrue(owner.controller.connected)
            let code = try XCTUnwrap(owner.controller.code)

            try await waitForCheckpoint(partner, version: 0, records: [])
            partner.controller.join(code)
            try await waitForCheckpoint(partner, version: 1, records: [saved])
            XCTAssertTrue(partner.controller.connected)
            XCTAssertNil(partner.controller.code)
            let pulls = await server.pullCount
            let pushes = await server.pushVersions
            XCTAssertEqual(pulls, 2)
            XCTAssertEqual(pushes, [0])
        }

        // HE-SYNC: local commits must finish even when the server has committed but not acknowledged a push.
        func testLocalEditsContinueWhilePushAckIsHeldAndSurviveItsLoss() async throws {
            let pair = try await makeClients(firstActive: true)
            defer { pair.stop() }
            try await until("initial sync records a successful time") {
                pair.first.controller.lastSuccessfulSync != nil
            }
            let lastSuccessfulSync = try XCTUnwrap(pair.first.controller.lastSuccessfulSync)
            let ack = AsyncStream<Void>.makeStream()
            defer { ack.continuation.finish() }
            await pair.server.holdNextAck(until: ack.stream, loseResponse: true)

            let edited = pair.original[0]
            let removed = pair.original[1]
            let added = HealthRecord(
                babyID: edited.babyID, body: .plan(HealthPlanItem(key: "added", title: "Added", kind: .exam))
            )
            try await pair.first.store.create([added], epoch: pair.first.store.epoch)
            let savedAddition = try XCTUnwrap(pair.first.store.records.first { $0.id == added.id })
            try await until("automatic push reaches the server and waits for ACK") {
                await pair.server.ackIsHeld
            }
            XCTAssertFalse(pair.first.controller.busy)
            XCTAssertEqual(pair.first.controller.lastSuccessfulSync, lastSuccessfulSync)
            let firstPushVersions = await pair.server.pushVersions
            XCTAssertEqual(firstPushVersions, [1])
            let pullsBeforeFirstPush = await pair.server.pullCount
            XCTAssertEqual(pullsBeforeFirstPush, 2, "A local edit with a known base must push without an extra pull")
            // B can delete the published addition before A receives its acknowledgement.
            pair.second.controller.retry()
            try await waitForCheckpoint(pair.second, version: 2, records: pair.original + [savedAddition])
            try await pair.second.store.delete(savedAddition)
            pair.second.controller.retry()
            try await waitForCheckpoint(pair.second, version: 3, records: pair.original)

            var localResult: Result<Void, Error>?
            let localWrite = Task {
                do {
                    try await pair.first.store.save([edit(edited, title: "Second edit")])
                    try await pair.first.store.delete(removed)
                    localResult = .success(())
                } catch {
                    localResult = .failure(error)
                }
            }
            defer { localWrite.cancel() }
            try await until("save and delete both return before ACK is released") { localResult != nil }
            try XCTUnwrap(localResult).get()
            let held = await pair.server.ackIsHeld
            XCTAssertTrue(held)
            let expected = pair.first.store.records.filter { $0.id != added.id }
            XCTAssertEqual(expected.count, 1)
            XCTAssertEqual(expected.first?.id, edited.id)
            XCTAssertEqual(expected.first?.body, try edit(edited, title: "Second edit").body)

            ack.continuation.finish()
            try await until("controller observes the lost response") {
                pair.first.controller.status == "Не удалось синхронизировать. Повторите позже."
            }
            XCTAssertEqual(pair.first.controller.lastSuccessfulSync, lastSuccessfulSync)
            await pair.server.advanceBeforeNextPush()
            pair.first.controller.retry()
            try await waitForCheckpoint(pair.first, version: 5, records: expected)

            // No retry or local write on the other client: activation alone must pull the newer revision.
            XCTAssertEqual(HealthSyncMerge.ordered(pair.second.store.records), pair.original)
            pair.second.controller.setActive(true)
            try await waitForCheckpoint(pair.second, version: 5, records: expected)
            let pushes = await pair.server.pushVersions
            XCTAssertEqual(pushes, [1, 2, 3, 4])
        }

        // HE-SYNC: two clients editing the same checkpoint must preserve both independent edits after CAS rejects one.
        func testConcurrentBaseEditsMergeAfterStalePush() async throws {
            let pair = try await makeClients()
            defer { pair.stop() }
            let firstRecord = pair.original[0]
            let secondRecord = pair.original[1]
            try await pair.first.store.save([edit(firstRecord, title: "First client")])
            try await pair.second.store.save([edit(secondRecord, title: "Second client")])
            let firstEdit = try XCTUnwrap(pair.first.store.records.first { $0.id == firstRecord.id })
            let secondEdit = try XCTUnwrap(pair.second.store.records.first { $0.id == secondRecord.id })

            pair.first.controller.retry()
            try await waitForCheckpoint(pair.first, version: 2, records: [firstEdit, secondRecord])
            pair.second.controller.retry()
            try await waitForCheckpoint(pair.second, version: 3, records: [firstEdit, secondEdit])
            let pushes = await pair.server.pushVersions
            XCTAssertEqual(pushes, [1, 1, 2], "Second client must try the old base and rebase after the CAS rejection")
            XCTAssertFalse(pair.second.controller.hasConflict)

            pair.first.controller.setActive(true)
            try await waitForCheckpoint(pair.first, version: 3, records: [firstEdit, secondEdit])
            pair.first.controller.setActive(false)

            // HE-SYNC: a permission downgrade still downloads changes without publishing or losing local edits.
            try await pair.first.store.save([edit(firstEdit, title: "Owner update")])
            let ownerUpdate = try XCTUnwrap(pair.first.store.records.first { $0.id == firstEdit.id })
            pair.first.controller.retry()
            try await waitForCheckpoint(pair.first, version: 4, records: [ownerUpdate, secondEdit])

            await pair.server.setReadOnly(account: "partner")
            try await pair.second.store.save([edit(secondEdit, title: "Unsent partner update")])
            let unsent = try XCTUnwrap(pair.second.store.records.first { $0.id == secondEdit.id })
            pair.second.controller.retry()
            try await waitForCheckpoint(pair.second, version: 4, records: [ownerUpdate, unsent],
                                        baseline: [ownerUpdate, secondEdit])
            XCTAssertEqual(pair.second.controller.status, "Синхронизация: только чтение")
            let rejectedPushes = await pair.server.pushVersions
            XCTAssertEqual(rejectedPushes, [1, 1, 2, 3, 3])

            await pair.server.setReadOnly(account: nil)
            pair.second.controller.retry()
            try await waitForCheckpoint(pair.second, version: 5, records: [ownerUpdate, unsent])

            await pair.server.rejectPartner(with: .rosterExpired)
            pair.second.controller.setActive(true)
            try await until("automatic refresh observes an expired roster without disconnecting") {
                pair.second.controller.status.contains("Попросите владельца")
            }
            XCTAssertTrue(pair.second.controller.connected)
            XCTAssertFalse(pair.second.controller.busy)

            await pair.server.rejectPartner(with: .revoked)
            pair.second.controller.retry()
            try await until("confirmed revocation disconnects the guest") {
                pair.second.controller.status == "Доступ к синхронизации здоровья отозван."
            }
            XCTAssertFalse(pair.second.controller.connected)
            XCTAssertEqual(HealthSyncMerge.ordered(pair.second.store.records),
                           HealthSyncMerge.ordered([ownerUpdate, unsent]))
            pair.second.controller.bind(store: pair.second.store, context: nil)
            pair.second.controller.bind(store: pair.second.store, context: pair.second.context)
            XCTAssertFalse(pair.second.controller.connected, "Confirmed revocation removes the persisted key")
        }

        private struct Client {
            let store: HealthStore
            let controller: HealthSyncController
            let context: HealthSyncContext

            @MainActor func stop() {
                controller.setActive(false)
                controller.bind(store: store, context: nil)
            }
        }

        private struct Clients {
            let first: Client
            let second: Client
            let server: HealthSyncCASServer
            let original: [HealthRecord]

            @MainActor func stop() {
                first.stop()
                second.stop()
            }
        }

        private func makeClients(firstActive: Bool = false) async throws -> Clients {
            let baby = UUID()
            let endpoint = try XCTUnwrap(URL(string: "https://health-sync.invalid/v1/health"))
            let records = HealthSyncMerge.ordered((0 ..< 2).map { index in
                HealthRecord(
                    babyID: baby,
                    body: .plan(HealthPlanItem(key: "plan-\(index)", title: "Original", kind: .exam))
                )
            })
            let server = HealthSyncCASServer(records: records)
            let first = makeClient(
                baby: baby,
                endpoint: endpoint,
                account: "owner",
                server: server,
                active: firstActive
            )
            let second = makeClient(baby: baby, endpoint: endpoint, account: "partner", server: server)
            let clients = Clients(first: first, second: second, server: server, original: records)
            do {
                try await waitForCheckpoint(first, version: 1, records: records)
                try await waitForCheckpoint(second, version: 1, records: records)
            } catch {
                clients.stop()
                throw error
            }

            return clients
        }

        private func makeClient(
            baby: UUID, endpoint: URL, account: String, server: HealthSyncCASServer, active: Bool = false,
            hasKey: Bool = true
        ) -> Client {
            let diary = PartnerPushDiary(id: baby.uuidString.lowercased(), shareRecordName: "health-sync-share",
                                         zoneName: "health-sync-zone", ownerRecordName: "owner",
                                         isOwner: account == "owner")
            let membership = PartnerPushMembership(diary: diary, account: account, roster: nil)
            let configuration = PartnerPushConfiguration(endpoint: endpoint, environment: "sandbox")
            let context = HealthSyncContext(membership: membership, configuration: configuration, container: .default())
            let key = Data(repeating: 1, count: 32)
            var storedKeys = hasKey ? [context.channel: key] : [:]
            let keys = HealthSyncController.Keys(
                load: { storedKeys[$0] }, save: { storedKeys[$1] = $0 }, remove: { storedKeys[$0] = nil },
                generate: { key }
            )
            let controller = HealthSyncController(
                exchange: { context, action, version, _, records, _, base, replayVersion in
                    try await server.exchange(
                        action: action, cursor: (version, replayVersion), records: records, base: base,
                        account: context.membership.account
                    )
                },
                keys: keys
            )
            let store = HealthStore(inMemory: true)
            store.bind(babyID: baby, scope: account)
            controller.setActive(active)
            controller.bind(store: store, context: context)

            return Client(store: store, controller: controller, context: context)
        }

        private func edit(_ record: HealthRecord, title: String) throws -> HealthRecord {
            guard case var .plan(plan) = record.body else { throw HealthSyncError.damaged }
            plan.title = title
            var edited = record
            edited.body = .plan(plan)

            return edited
        }

        private func waitForCheckpoint(
            _ client: Client, version: Int64, records: [HealthRecord], baseline: [HealthRecord]? = nil
        ) async throws {
            let expected = HealthSyncMerge.ordered(records)
            let expectedBaseline = baseline.map(HealthSyncMerge.ordered) ?? expected
            try await until("local checkpoint reaches revision \(version) with expected records") {
                guard client.store.isReady, !client.controller.busy,
                      HealthSyncMerge.ordered(client.store.records) == expected else { return false }
                let state = try await client.store.syncState(channel: client.context.channel, epoch: client.store.epoch)
                return state.version == version && state.pending == nil && HealthSyncMerge
                    .ordered(state.base) == expectedBaseline
            }
        }

        private func until(
            _ effect: String, file: StaticString = #filePath, line: UInt = #line, _ observed: () async throws -> Bool
        ) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while ContinuousClock.now < deadline {
                if try await observed() {
                    return
                }
                await Task.yield()
            }
            XCTFail("Timed out waiting for \(effect)", file: file, line: line)
            throw HealthSyncError.unavailable
        }
    }

    private actor HealthSyncCASServer {
        private var version: Int64
        private var records: [HealthRecord]?
        private var revisions: [Int64: [HealthRecord]] = [:]
        private var readOnlyAccount: String?
        private var partnerError: HealthSyncError?
        private var advanceBeforePush = false
        private var pendingAck: (release: AsyncStream<Void>, loseResponse: Bool)?
        private(set) var ackIsHeld = false
        private(set) var pushVersions: [Int64] = []
        private(set) var pullCount = 0

        init(records: [HealthRecord]? = nil) {
            version = records == nil ? 0 : 1
            self.records = records
            revisions[version] = records
        }

        func holdNextAck(until release: AsyncStream<Void>, loseResponse: Bool = false) {
            pendingAck = (release, loseResponse)
        }

        func setReadOnly(account: String?) {
            readOnlyAccount = account
        }

        func rejectPartner(with error: HealthSyncError) {
            partnerError = error
        }

        func advanceBeforeNextPush() {
            advanceBeforePush = true
        }

        func exchange(
            action: String, cursor: (version: Int64, replay: Int64?), records draft: [HealthRecord]?,
            base: [HealthRecord], account: String
        ) async throws -> HealthSyncReply {
            if account == "partner", let partnerError {
                throw partnerError
            }
            let requested = cursor.version
            if action == "head" {
                return HealthSyncReply(version: version, records: nil, missing: records == nil)
            }
            if action == "pull" {
                pullCount += 1
                return HealthSyncReply(
                    version: version,
                    records: requested == version ? nil : records,
                    missing: records == nil,
                    replayed: cursor.replay.flatMap { revisions[$0] }
                )
            }
            guard action == "push", let draft else { throw HealthSyncError.damaged }
            pushVersions.append(requested)
            guard account != readOnlyAccount else { throw HealthSyncError.permission }
            if advanceBeforePush {
                advanceBeforePush = false
                version += 1
                revisions[version] = records
            }
            guard requested == version else { throw HealthSyncError.stale }
            guard HealthSyncMerge.ordered(base) == (records ?? []) else { throw HealthSyncError.damaged }
            records = HealthSyncMerge.ordered(draft)
            version += 1
            let written = version
            revisions[written] = records
            if let ack = pendingAck {
                pendingAck = nil
                ackIsHeld = true
                var iterator = ack.release.makeAsyncIterator()
                _ = await iterator.next()
                ackIsHeld = false
                if ack.loseResponse {
                    throw URLError(.networkConnectionLost)
                }
            }

            return HealthSyncReply(version: written, records: nil, missing: false)
        }
    }
#endif
