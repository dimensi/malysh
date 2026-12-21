import CloudKit
import Foundation

/// Value proof of a server-verified, existing family share. Keep pending operations
/// scoped to this account and zone; never replay against just a matching baby UUID.
struct SharedSleepScope: Equatable, Hashable, Codable, Sendable {
    let babyID: UUID
    let containerIdentifier: String
    let accountRecordName: String
    let zoneName: String
    let zoneOwnerName: String
    let isOwner: Bool
    let canWrite: Bool

    fileprivate var zoneID: CKRecordZone.ID {
        CKRecordZone.ID(zoneName: zoneName, ownerName: zoneOwnerName)
    }

    fileprivate var shareID: CKRecord.ID {
        CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: zoneID)
    }

    fileprivate func permission(in share: CKShare) -> CKShare.ParticipantPermission? {
        let current = isOwner ? share.owner : share.currentUserParticipant
        guard let current, current.acceptanceStatus == .accepted,
              current.role == (isOwner ? .owner : .privateUser)
        else { return nil }
        let name = current.userIdentity.userRecordID?.recordName
        // CloudKit may return this sentinel only for the current identity. The
        // selected private store or currentUserParticipant identifies that role;
        // a nil or mismatched record name never authenticates the cached share.
        guard name == CKCurrentUserDefaultName || FamilyMember.stableRecordName(name) == accountRecordName,
              current.permission == .readWrite || (!isOwner && current.permission == .readOnly)
        else { return nil }
        return current.permission
    }
}

/// App-owned records in the *existing* CloudKit zone-wide share. This adapter
/// never creates or alters Core Data's CD_* records, CKShare, or store schema.
actor CloudKitSharedSleepTransport: SharedSleepTransport {
    private enum Kind: String {
        case head = "SleepDiaryHeadV1"
        case session = "SleepSessionV1"
        case receipt = "SleepCommandReceiptV1"
    }

    private static let payloadKey = "payload"
    private static let payloadByteLimit = 512 * 1024
    nonisolated let scope: SharedSleepScope

    init(scope: SharedSleepScope) { self.scope = scope }

    private var container: CKContainer { CKContainer(identifier: scope.containerIdentifier) }

    private var database: CKDatabase {
        scope.isOwner ? container.privateCloudDatabase : container.sharedCloudDatabase
    }

    func readHead() async throws -> SharedSleepSnapshot? {
        let result: SharedSleepSnapshot? = try await read(.head, id: scope.babyID)
        guard result == nil || result?.babyID == scope.babyID else { throw SharedSleepError.invalid }
        return result
    }

    func readSession(id: UUID) async throws -> SharedSleepSession? {
        let result: SharedSleepSession? = try await read(.session, id: id)
        guard let result else { return nil }
        guard result.id == id, result.events.allSatisfy({ $0.babyID == scope.babyID })
        else { throw SharedSleepError.invalid }
        return result
    }

    func readReceipt(id: UUID) async throws -> SharedSleepReceipt? {
        let result: SharedSleepReceipt? = try await read(.receipt, id: id)
        guard let result else { return nil }
        guard result.id == id, result.babyID == scope.babyID else { throw SharedSleepError.invalid }
        return result
    }

    func compareAndSwap(
        expected: SharedSleepSnapshot?, next: SharedSleepSnapshot,
        session: SharedSleepSession?, receipt: SharedSleepReceipt?
    ) async throws -> Bool {
        guard scope.canWrite, expected != nil || scope.isOwner else { throw SharedSleepError.unavailable }
        let (requiredGeneration, overflow) = (expected?.generation ?? -1).addingReportingOverflow(1)
        guard !overflow, next.generation == requiredGeneration, next.babyID == scope.babyID
        else { throw SharedSleepError.invalid }
        if let expected {
            guard expected.babyID == scope.babyID, expected.generation >= 0,
                  let session, let receipt, next.lastChangedSessionID == session.id,
                  session.events.allSatisfy({ $0.babyID == scope.babyID }),
                  receipt.babyID == scope.babyID, receipt.generation == next.generation
            else { throw SharedSleepError.invalid }
        } else {
            guard next.enabled, next.latestSessionID == nil, next.activeSessionID == nil,
                  next.lastChangedSessionID == nil, session == nil, receipt == nil
            else { throw SharedSleepError.invalid }
        }

        // Fetch fresh record system fields for this individual attempt. Actor
        // reentrancy does not create a lock: the server's head change tag fences
        // any interleaved preflight/network requests.
        let existingHead = try await fetch(.head, id: scope.babyID)
        let current: SharedSleepSnapshot? = try existingHead.map { try Self.decode($0, kind: .head) }
        guard current == expected else { return false }
        if let receipt, try await readReceipt(id: receipt.id) != nil { return false }
        let head = try makeRecord(.head, id: scope.babyID, existing: existingHead, payload: next)
        var records = [head]
        if let session {
            let existingSession = try await fetch(.session, id: session.id)
            records.append(try makeRecord(.session, id: session.id, existing: existingSession, payload: session))
        }
        if let receipt {
            records.append(try makeRecord(.receipt, id: receipt.id, existing: nil, payload: receipt))
        }

        // Cached scope can describe the same user's offline projection, but
        // cannot authorize the write. Recheck live identity and share permission;
        // CloudKit separately enforces membership at the commit itself.
        guard try await container.userRecordID().recordName == scope.accountRecordName,
              let share = try await database.record(for: scope.shareID) as? CKShare,
              scope.permission(in: share) == .readWrite
        else { throw SharedSleepError.unavailable }

        do {
            let saved = try await database.modifyRecords(
                saving: records, deleting: [],
                savePolicy: .ifServerRecordUnchanged, atomically: true
            ).saveResults
            var failures: [any Error] = []
            for record in records {
                // A missing per-record result is an unknown outcome, not success.
                guard let result = saved[record.recordID] else { throw SharedSleepError.unavailable }
                if case let .failure(error) = result { failures.append(error) }
            }
            if let fatal = failures.first(where: { !Self.isAtomicFailureConsequence($0) }) {
                throw fatal
            }
            if failures.contains(where: Self.isCASConflict) { return false }
            if let unknown = failures.first { throw unknown }
            return true
        } catch {
            if Self.isCASConflict(error) { return false }
            throw error
        }
    }

    private func read<T: Decodable>(_ kind: Kind, id: UUID) async throws -> T? {
        try await fetch(kind, id: id).map { try Self.decode($0, kind: kind) }
    }

    private func fetch(_ kind: Kind, id: UUID) async throws -> CKRecord? {
        do {
            return try await database.record(for: recordID(kind, id: id))
        } catch let error as CKError where error.code == .unknownItem {
            // This one exact record is absent. Authentication, unknown types,
            // network errors, zone deletion and revocation are never absence.
            return nil
        }
    }

    private func recordID(_ kind: Kind, id: UUID) -> CKRecord.ID {
        let baby = scope.babyID.uuidString.lowercased()
        let object = id.uuidString.lowercased()
        return CKRecord.ID(recordName: "malysh-sleep-v1-\(kind.rawValue)-\(baby)-\(object)", zoneID: scope.zoneID)
    }

    private func makeRecord<T: Encodable>(_ kind: Kind, id: UUID, existing: CKRecord?, payload: T) throws
        -> CKRecord
    {
        let record = existing ?? CKRecord(recordType: kind.rawValue, recordID: recordID(kind, id: id))
        guard record.recordType == kind.rawValue else { throw SharedSleepError.invalid }
        let encoded = try JSONEncoder().encode(payload)
        guard encoded.count <= Self.payloadByteLimit else { throw SharedSleepError.invalid }
        record[Self.payloadKey] = encoded as NSData
        return record
    }

    private static func decode<T: Decodable>(_ record: CKRecord, kind: Kind) throws -> T {
        guard record.recordType == kind.rawValue, let data = record[payloadKey] as? Data,
              data.count <= payloadByteLimit else { throw SharedSleepError.invalid }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private static func isAtomicFailureConsequence(_ error: any Error) -> Bool {
        guard let ck = error as? CKError else { return false }
        return ck.code == .batchRequestFailed || isCASConflict(ck)
    }

    private static func isCASConflict(_ error: any Error) -> Bool {
        guard let ck = error as? CKError else { return false }
        if ck.code == .serverRecordChanged { return true }
        guard ck.code == .partialFailure,
              let errors = ck.partialErrorsByItemID?.values, !errors.isEmpty else { return false }
        return errors.contains(where: isCASConflict) && errors.allSatisfy(isAtomicFailureConsequence)
    }
}

extension Persistence {
    /// Discover share existence separately from account and permissions. A
    /// known family share whose participant proof isn't available is not a
    /// confirmed legacy timer, even if the family UI hasn't loaded yet.
    func hasSharedSleepZone(babyID: UUID) throws -> Bool {
        guard cloudEnabled, isLoaded, let baby = try babyObject(id: babyID),
              let store = baby.objectID.persistentStore else { throw SharedSleepError.unavailable }
        if store == sharedStore { return true }
        guard store == privateStore else { throw SharedSleepError.unavailable }
        return try container.fetchShares(matching: [baby.objectID])[baby.objectID] != nil
    }

    /// Read-only offline address proof. It describes the current cached
    /// account's existing share, never network/auth success or write authority.
    func cachedSharedSleepScope(babyID: UUID) throws -> SharedSleepScope {
        guard cloudEnabled, isLoaded,
              let account = FamilyMember.stableRecordName(currentUserRecordName),
              let baby = try babyObject(id: babyID),
              let store = baby.objectID.persistentStore,
              let cached = try container.fetchShares(matching: [baby.objectID])[baby.objectID],
              cached.recordID.recordName == CKRecordNameZoneWideShare
        else { throw SharedSleepError.unavailable }
        let isOwner = store == privateStore
        guard isOwner || store == sharedStore else { throw SharedSleepError.unavailable }
        let scope = SharedSleepScope(
            babyID: babyID, containerIdentifier: Self.containerIdentifier, accountRecordName: account,
            zoneName: cached.recordID.zoneID.zoneName, zoneOwnerName: cached.recordID.zoneID.ownerName,
            isOwner: isOwner, canWrite: false
        )
        guard let permission = scope.permission(in: cached) else { throw SharedSleepError.unavailable }
        return scope.withWritePermission(permission == .readWrite)
    }

    /// Verify the live zone and Apple account without generating or changing any
    /// family invitation. After network suspension, verify the local address again.
    func sharedSleepScope(babyID: UUID) async throws -> SharedSleepScope {
        guard cloudEnabled, isLoaded else { throw SharedSleepError.unavailable }
        let sourceGeneration = generation
        guard let account = await resolveCurrentUserRecordName(force: true),
              generation == sourceGeneration
        else { throw SharedSleepError.unavailable }
        let cached = try cachedSharedSleepScope(babyID: babyID)
        guard account == cached.accountRecordName else { throw SharedSleepError.unavailable }
        let cloud = CKContainer(identifier: Self.containerIdentifier)
        let database = cached.isOwner ? cloud.privateCloudDatabase : cloud.sharedCloudDatabase
        let zone = try await database.recordZone(for: cached.zoneID)
        guard zone.capabilities.contains(.atomic), zone.capabilities.contains(.zoneWideSharing),
              let share = try await database.record(for: cached.shareID) as? CKShare,
              let permission = cached.permission(in: share),
              generation == sourceGeneration,
              try cachedSharedSleepScope(babyID: babyID) == cached
        else { throw SharedSleepError.unavailable }
        return cached.withWritePermission(permission == .readWrite)
    }
}

private extension SharedSleepScope {
    func withWritePermission(_ allowed: Bool) -> Self {
        Self(babyID: babyID, containerIdentifier: containerIdentifier, accountRecordName: accountRecordName,
             zoneName: zoneName, zoneOwnerName: zoneOwnerName, isOwner: isOwner, canWrite: allowed)
    }
}

/// APNs hint only: one app-owned, head-only database subscription for each
/// Apple account and scope. A coalesced, delayed or lost hint does not replace
/// the timed/foreground reconciliation or change canonical state.
actor SharedSleepCloudHints {
    static let shared = SharedSleepCloudHints()
    nonisolated static let ownerSubscriptionID = "malysh-shared-sleep-head-v1-owner"
    nonisolated static let guestSubscriptionID = "malysh-shared-sleep-head-v1-guest"

    private struct Key: Hashable {
        var containerIdentifier: String
        var accountRecordName: String
        var isOwner: Bool
    }

    private var checked: Set<Key> = []
    private var retryAfter: [Key: ContinuousClock.Instant] = [:]

    func ensureSubscribed(scope: SharedSleepScope) async {
        let key = Key(containerIdentifier: scope.containerIdentifier,
                      accountRecordName: scope.accountRecordName, isOwner: scope.isOwner)
        let clock = ContinuousClock()
        guard !checked.contains(key), retryAfter[key].map({ $0 <= clock.now }) != false else { return }
        // Set before the first await: actor reentrancy cannot register twice.
        retryAfter[key] = clock.now.advanced(by: .seconds(3600))
        do {
            let cloud = CKContainer(identifier: scope.containerIdentifier)
            guard try await cloud.userRecordID().recordName == scope.accountRecordName else { return }
            let database = scope.isOwner ? cloud.privateCloudDatabase : cloud.sharedCloudDatabase
            let id = scope.isOwner ? Self.ownerSubscriptionID : Self.guestSubscriptionID
            do {
                let subscription = try await database.subscription(for: id) as? CKDatabaseSubscription
                guard subscription?.recordType == "SleepDiaryHeadV1",
                      subscription?.notificationInfo?.shouldSendContentAvailable == true
                else { return }
            } catch let error as CKError where error.code == .unknownItem {
                let subscription = CKDatabaseSubscription(subscriptionID: id)
                subscription.recordType = "SleepDiaryHeadV1"
                let info = CKSubscription.NotificationInfo()
                info.shouldSendContentAvailable = true
                subscription.notificationInfo = info
                _ = try await database.save(subscription)
            }
            checked.insert(key)
            retryAfter.removeValue(forKey: key)
        } catch {
            // Defer a retry until a later online reconciliation; the push is
            // an optimization, never authority or a command delivery receipt.
        }
    }
}
