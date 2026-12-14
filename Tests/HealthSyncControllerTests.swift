import CloudKit
import Foundation
@testable import Malysh
import XCTest

#if DEBUG
    @MainActor
    final class HealthSyncControllerTests: XCTestCase {
        // HE-SYNC: local commits must finish even when the server has committed but not acknowledged a push.
        func testLocalEditsContinueWhilePushAckIsHeldAndSurviveItsLoss() async throws {
            let pair = try await makeClients(firstActive: true)
            defer { pair.stop() }
            let ack = AsyncStream<Void>.makeStream()
            defer { ack.continuation.finish() }
            await pair.server.loseNextAck(after: ack.stream)

            let edited = pair.original[0]
            let removed = pair.original[1]
            try await pair.first.store.save([edit(edited, title: "First edit")])
            try await until("automatic push reaches the server and waits for ACK") {
                await pair.server.ackIsHeld
            }
            let firstPushVersions = await pair.server.pushVersions
            XCTAssertEqual(firstPushVersions, [1])
            let pullsBeforeFirstPush = await pair.server.pullCount
            XCTAssertEqual(pullsBeforeFirstPush, 2, "A local edit with a known base must push without an extra pull")
            let firstEdit = try XCTUnwrap(pair.first.store.records.first { $0.id == edited.id })

            var localResult: Result<Void, Error>?
            let localWrite = Task {
                do {
                    try await pair.first.store.save([edit(firstEdit, title: "Second edit")])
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
            let expected = HealthSyncMerge.ordered(pair.first.store.records)
            XCTAssertEqual(expected.count, 1)
            XCTAssertEqual(expected.first?.id, edited.id)
            XCTAssertEqual(expected.first?.body, try edit(firstEdit, title: "Second edit").body)

            ack.continuation.finish()
            try await until("controller observes the lost response") {
                pair.first.controller.status == "Не удалось синхронизировать. Повторите позже"
            }
            pair.first.controller.retry()
            try await waitForCheckpoint(pair.first, version: 3, records: expected)

            // No retry or local write on the other client: activation alone must pull the newer revision.
            XCTAssertEqual(HealthSyncMerge.ordered(pair.second.store.records), pair.original)
            pair.second.controller.setActive(true)
            try await waitForCheckpoint(pair.second, version: 3, records: expected)
            let pushes = await pair.server.pushVersions
            XCTAssertEqual(pushes, [1, 2])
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
            baby: UUID, endpoint: URL, account: String, server: HealthSyncCASServer, active: Bool = false
        ) -> Client {
            let diary = PartnerPushDiary(id: baby.uuidString.lowercased(), shareRecordName: "health-sync-share",
                                         zoneName: "health-sync-zone", ownerRecordName: "owner",
                                         isOwner: account == "owner")
            let membership = PartnerPushMembership(diary: diary, account: account, roster: nil)
            let configuration = PartnerPushConfiguration(endpoint: endpoint, environment: "sandbox")
            let context = HealthSyncContext(membership: membership, configuration: configuration, container: .default())
            let key = Data(repeating: 1, count: 32)
            let keys = HealthSyncController.Keys(
                load: { $0 == context.channel ? key : nil }, save: { _, _ in }, remove: { _ in }, generate: { key }
            )
            let controller = HealthSyncController(exchange: { _, action, version, _, records, _, base in
                try await server.exchange(action: action, version: version, records: records, base: base)
            }, keys: keys)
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

        private func waitForCheckpoint(_ client: Client, version: Int64, records: [HealthRecord]) async throws {
            let expected = HealthSyncMerge.ordered(records)
            try await until("local checkpoint reaches revision \(version) with expected records") {
                guard client.store.isReady, !client.controller.busy,
                      HealthSyncMerge.ordered(client.store.records) == expected else { return false }
                let state = try await client.store.syncState(channel: client.context.channel, epoch: client.store.epoch)
                return state.version == version && state.pending == nil && HealthSyncMerge
                    .ordered(state.base) == expected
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
        private var version: Int64 = 1
        private var records: [HealthRecord]
        private var ackRelease: AsyncStream<Void>?
        private(set) var ackIsHeld = false
        private(set) var pushVersions: [Int64] = []
        private(set) var pullCount = 0

        init(records: [HealthRecord]) {
            self.records = records
        }

        func loseNextAck(after release: AsyncStream<Void>) {
            ackRelease = release
        }

        func exchange(
            action: String, version requested: Int64, records draft: [HealthRecord]?, base: [HealthRecord]
        ) async throws -> HealthSyncReply {
            if action == "pull" {
                pullCount += 1
                return HealthSyncReply(version: version, records: requested == version ? nil : records, missing: false)
            }
            guard action == "push", let draft else { throw HealthSyncError.damaged }
            pushVersions.append(requested)
            guard requested == version else { throw HealthSyncError.stale }
            guard HealthSyncMerge.ordered(base) == records else { throw HealthSyncError.damaged }
            records = HealthSyncMerge.ordered(draft)
            version += 1
            if let release = ackRelease {
                ackRelease = nil
                ackIsHeld = true
                var iterator = release.makeAsyncIterator()
                _ = await iterator.next()
                ackIsHeld = false
                throw URLError(.networkConnectionLost)
            }

            return HealthSyncReply(version: version, records: nil, missing: false)
        }
    }
#endif
