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
            await assertError(.denied) {
                _ = try await large.exchange(action: "pull", version: 0, key: self.wrongKey)
            }
            HealthRelayProtocol.simulate(largeID, fault: .ignoreCapability)
            await assertError(.damaged) {
                _ = try await large.exchange(action: "pull", version: 0, key: self.wrongKey)
            }
            HealthRelayProtocol.simulate(largeID, fault: .skipVersion(2))
            await assertError(.damaged) {
                _ = try await large.exchange(action: "pull", version: 1, key: self.key, base: base)
            }

            try await assertConflictAfterLostAcknowledgement(endpoint: endpoint, session: session)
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
            await assertError(.unavailable) {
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

            let fresh = try await deviceA.exchange(action: "pull", version: 1, key: key)
            let remote = try XCTUnwrap(fresh.records)
            XCTAssertEqual(remote, [edited])
            XCTAssertNil(try HealthSyncMerge.records(base: [], local: local, remote: remote, pending: pending))
            XCTAssertEqual(try HealthSyncMerge.records(
                base: [], local: local, remote: remote, useLocal: true, pending: pending
            ), [])
            XCTAssertEqual(try HealthSyncMerge.records(
                base: [], local: local, remote: remote, useLocal: false, pending: pending
            ), [edited])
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
            let base = records(diary: diaryID, count: 3)
            let empty = try await owner.exchange(action: "pull", version: 0, key: key)
            XCTAssertTrue(empty.missing)
            XCTAssertEqual(empty.version, 0, "Start a fresh local Go stub for each run")

            let edited = try await seedAndEdit(owner, records: base)
            let merged = try await mergeAndRetry(writer, base: base, edited: edited)
            try await assertPull(reader, since: 0, reaches: 3, records: merged)
            await assertError(.denied) {
                _ = try await reader.exchange(action: "erase", version: 3, key: self.key)
            }
            await assertError(.denied) {
                _ = try await writer.exchange(action: "pull", version: 0, key: self.wrongKey)
            }

            let erased = try await owner.exchange(action: "erase", version: 3, key: key)
            XCTAssertEqual(erased.version, 4)
            let afterErase = try await reader.exchange(action: "pull", version: 3, key: key, base: merged)
            XCTAssertTrue(afterErase.missing)
            XCTAssertNil(afterErase.records)
            XCTAssertEqual(afterErase.version, erased.version)
        }

        private func transport(diary: UUID, endpoint: URL, session: URLSession) -> HealthSyncTransport {
            let account = "_health-sync-owner"
            let reference = PartnerPushDiary(id: diary.uuidString.lowercased(), shareRecordName: "health-sync-share",
                                             zoneName: "health-sync-zone", ownerRecordName: account, isOwner: true)

            return transport(reference: reference, account: account, token: "health-sync-test-token",
                             endpoint: endpoint, session: session)
        }

        private func stubTransport(_ role: String, diary: UUID, endpoint: URL,
                                   session: URLSession) -> HealthSyncTransport
        {
            let reference = PartnerPushDiary(id: diary.uuidString.lowercased(), shareRecordName: "health-stub-share",
                                             zoneName: "health-stub-zone", ownerRecordName: "_health_stub_owner",
                                             isOwner: role == "owner")

            return transport(reference: reference, account: "_health_stub_\(role)", token: "health-stub-\(role)-token",
                             endpoint: endpoint, session: session)
        }

        private func transport(
            reference: PartnerPushDiary, account: String, token: String, endpoint: URL, session: URLSession
        ) -> HealthSyncTransport {
            let membership = PartnerPushMembership(diary: reference, account: account, roster: nil)
            let configuration = PartnerPushConfiguration(endpoint: endpoint, environment: "sandbox")
            let context = HealthSyncContext(membership: membership, configuration: configuration, container: .default())

            return HealthSyncTransport(context: context, session: session) { token }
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
            case skipVersion(Int64)
            case losePushAcknowledgement
        }

        private struct Request: Decodable {
            let diary: PartnerPushDiary
            let action: String
            let version: Int64
            let capability: String
            let blob: Data?
        }

        private struct Change: Encodable, Sendable {
            let version: Int64
            let blob: Data
            let reset: Bool
        }

        private struct Response: Encodable {
            let version: Int64
            let changes: [Change]?
            let more = false
        }

        private struct Diary: Sendable {
            var capability: String?
            var changes: [Change] = []
            var fault: Fault?
        }

        private static let diaries = OSAllocatedUnfairLock(initialState: [UUID: Diary]())

        static func patchSize(_ diary: UUID, version: Int64) -> Int? {
            diaries.withLock { $0[diary]?.changes.first { $0.version == version }?.blob.count }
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
                let (status, output) = try Self.respond(to: input)
                guard let url = request.url, let response = HTTPURLResponse(
                    url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"]
                ) else { throw URLError(.badServerResponse) }
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: output)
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

        private static func respond(to request: Request) throws -> (Int, Data) {
            guard let id = UUID(uuidString: request.diary.id) else { throw URLError(.badURL) }
            return try diaries.withLock { diaries in
                let diary = diaries[id, default: Diary()]
                let head = diary.changes.last?.version ?? 0
                if let capability = diary.capability, capability != request.capability,
                   diary.fault != .ignoreCapability
                {
                    return (403, Data())
                }
                switch request.action {
                case "push":
                    guard request.version == head else { return (409, Data()) }
                    guard let blob = request.blob else { return (400, Data()) }
                    let next = head + 1
                    diaries[id, default: Diary()].capability = request.capability
                    diaries[id, default: Diary()].changes.append(Change(version: next, blob: blob, reset: head == 0))
                    if diary.fault == .losePushAcknowledgement {
                        diaries[id]?.fault = nil
                        throw URLError(.networkConnectionLost)
                    }
                    return try (200, JSONEncoder().encode(Response(version: next, changes: nil)))
                case "pull":
                    let changes = diary.changes.filter {
                        $0.version > request.version && diary.fault != .skipVersion($0.version)
                    }
                    return try (200, JSONEncoder().encode(Response(version: head, changes: changes)))
                default:
                    return (400, Data())
                }
            }
        }
    }
#endif
