import CloudKit
import Foundation

struct HealthSyncMembership: Sendable {
    let canWrite: Bool
    let roster: PartnerPushRoster?

    static func fetch(_ context: HealthSyncContext) async throws -> Self {
        let expected = context.membership
        let diary = expected.diary
        let container = context.container
        let database = diary.isOwner ? container.privateCloudDatabase : container.sharedCloudDatabase
        let zone = CKRecordZone.ID(zoneName: diary.zoneName,
                                   ownerName: diary.isOwner ? CKCurrentUserDefaultName : diary.ownerRecordName)
        let shareID = CKRecord.ID(recordName: diary.shareRecordName, zoneID: zone)

        let account = try await verifyAccount(context)
        do {
            let record = try await database.record(for: shareID)
            try Task.checkCancellation()
            let receivedZone = record.recordID.zoneID
            let zoneOwner = diary.isOwner && receivedZone.ownerName == CKCurrentUserDefaultName
                ? account : receivedZone.ownerName
            guard let share = record as? CKShare, record.recordID.recordName == diary.shareRecordName,
                  receivedZone.zoneName == diary.zoneName, zoneOwner == diary.ownerRecordName,
                  share.publicPermission == .none
            else { throw HealthSyncError.shareDenied }

            return try resolve(share, diary: diary, account: account)
        } catch let error as CKError {
            try Task.checkCancellation()
            switch error.code {
            case .unknownItem, .zoneNotFound:
                throw diary.isOwner ? HealthSyncError.shareMissing : HealthSyncError.shareDenied
            case .userDeletedZone where !diary.isOwner:
                throw HealthSyncError.revoked
            case .userDeletedZone, .permissionFailure, .notAuthenticated:
                throw HealthSyncError.shareDenied
            default:
                throw HealthSyncError.shareUnavailable
            }
        }
    }

    @discardableResult
    static func verifyAccount(_ context: HealthSyncContext) async throws -> String {
        let expected = context.membership
        let diary = expected.diary
        let account: String
        do {
            account = try await context.container.userRecordID().recordName
        } catch let error as CKError {
            try Task.checkCancellation()
            switch error.code {
            case .notAuthenticated, .permissionFailure: throw HealthSyncError.identityDenied
            default: throw HealthSyncError.identityUnavailable
            }
        }
        try Task.checkCancellation()
        guard !account.isEmpty, account != CKCurrentUserDefaultName, account == expected.account,
              account != CKRecordZone.default().zoneID.ownerName,
              !diary.ownerRecordName.isEmpty, diary.ownerRecordName != CKCurrentUserDefaultName,
              diary.ownerRecordName != CKRecordZone.default().zoneID.ownerName,
              diary.isOwner == (account == diary.ownerRecordName)
        else { throw HealthSyncError.identityDenied }

        return account
    }

    private static func resolve(_ share: CKShare, diary: PartnerPushDiary, account: String) throws -> Self {
        let owner = share.owner
        let current = share.currentUserParticipant ?? (diary.isOwner ? owner : nil)
        guard owner.role == .owner, owner.acceptanceStatus == .accepted, owner.permission == .readWrite,
              recordName(owner, currentAccount: diary.isOwner ? account : nil) == diary.ownerRecordName,
              let current,
              recordName(current, currentAccount: account) == account
        else { throw HealthSyncError.membership }

        if !diary.isOwner, current.acceptanceStatus == .removed {
            throw HealthSyncError.revoked
        }
        guard current.acceptanceStatus == .accepted,
              diary.isOwner ? current.role == .owner : isPrivateGuest(current)
        else { throw HealthSyncError.membership }

        if !diary.isOwner {
            guard current.permission == .readWrite || current.permission == .readOnly
            else { throw HealthSyncError.membership }
            return Self(canWrite: current.permission == .readWrite, roster: nil)
        }

        guard current.permission == .readWrite else { throw HealthSyncError.shareDenied }

        return try Self(canWrite: true, roster: ownerRoster(share, diary: diary, account: account))
    }

    private static func ownerRoster(_ share: CKShare, diary: PartnerPushDiary, account: String) throws
        -> PartnerPushRoster
    {
        guard let modified = share.modificationDate else { throw HealthSyncError.shareDenied }

        var permissions = [account: "owner"]
        for participant in share.participants where isPrivateGuest(participant) &&
            participant.acceptanceStatus == .accepted
        {
            guard let name = recordName(participant), name != account else { continue }
            let permission: String
            switch participant.permission {
            case .readOnly: permission = "readOnly"
            case .readWrite: permission = "readWrite"
            default: continue
            }
            guard permissions[name] == nil || permissions[name] == permission
            else { throw HealthSyncError.shareDenied }
            permissions[name] = permission
        }

        return PartnerPushRoster(
            version: 1, diaryID: diary.id, ownerRecordName: account,
            issuedAt: Int64(modified.timeIntervalSince1970 * 1000),
            participants: permissions.sorted { $0.key < $1.key }.map {
                PartnerPushRosterParticipant(recordName: $0.key, permission: $0.value)
            },
            revoked: nil
        )
    }

    private static func isPrivateGuest(_ participant: CKShare.Participant) -> Bool {
        participant.role == .privateUser || participant.role == .administrator
    }

    private static func recordName(_ participant: CKShare.Participant, currentAccount: String? = nil) -> String? {
        guard let name = participant.userIdentity.userRecordID?.recordName else { return currentAccount }
        if name == CKCurrentUserDefaultName || name == CKRecordZone.default().zoneID.ownerName {
            return currentAccount
        }
        return name.isEmpty ? nil : name
    }
}
