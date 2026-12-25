@preconcurrency import CloudKit
@preconcurrency import CoreData
import SwiftUI
import UIKit

/// A single durable intent covers enabling iCloud and waiting for the invited diary to import.
struct PendingFamilyInvitation {
    static let preferenceKey = "onboarding.familyInvitation"

    let metadata: CKShare.Metadata
    var accepted = false

    private struct Archive: Codable {
        let metadata: Data
        let accepted: Bool
    }

    init(metadata: CKShare.Metadata) {
        self.metadata = metadata
    }

    init(data: Data) throws {
        let archive = try PropertyListDecoder().decode(Archive.self, from: data)
        guard let metadata = try NSKeyedUnarchiver.unarchivedObject(
            ofClass: CKShare.Metadata.self,
            from: archive.metadata
        )
        else { throw CocoaError(.coderReadCorrupt) }
        self.metadata = metadata
        accepted = archive.accepted
    }

    func archive() throws -> Data {
        let data = try NSKeyedArchiver.archivedData(withRootObject: metadata, requiringSecureCoding: true)
        return try PropertyListEncoder().encode(Archive(metadata: data, accepted: accepted))
    }
}

/// Typed invitation state; presentation text never participates in logic.
enum FamilyMemberAcceptance: String, Codable, Sendable, Equatable {
    case accepted, pending, removed, unknown

    init(acceptanceStatus: CKShare.ParticipantAcceptanceStatus) {
        switch acceptanceStatus {
        case .accepted: self = .accepted
        case .pending: self = .pending
        case .removed: self = .removed
        case .unknown: self = .unknown
        @unknown default: self = .unknown
        }
    }

    /// Reads pre-localization roster cache rows that stored the Russian display text.
    init?(legacyStatus: String) {
        switch legacyStatus {
        case "В семье": self = .accepted
        case "Приглашение отправлено": self = .pending
        case "Доступ прекращён": self = .removed
        case "Статус пока неизвестен": self = .unknown
        default: return nil
        }
    }

    var label: String {
        switch self {
        case .accepted: String(localized: "В семье")
        case .pending: String(localized: "Приглашение отправлено")
        case .removed: String(localized: "Доступ прекращён")
        case .unknown: String(localized: "Статус пока неизвестен")
        }
    }

    /// Stable legacy text for downgrade compatibility of the local presentation cache.
    var legacyStatus: String {
        switch self {
        case .accepted: "В семье"
        case .pending: "Приглашение отправлено"
        case .removed: "Доступ прекращён"
        case .unknown: "Статус пока неизвестен"
        }
    }
}

/// Presentation-only identities; never persist this snapshot or display its internal IDs.
struct FamilyMember: Identifiable, Equatable {
    let id: String
    let name: String
    let role: String
    /// Typed role for live presentation members so caches never infer it from translated text.
    let parentRole: ParentRole?
    let acceptance: FamilyMemberAcceptance?
    let isCurrentUser: Bool
    let isOwner: Bool
    let canEdit: Bool
    /// Whether the name is user/contact content rather than an empty or legacy placeholder value.
    let hasCustomName: Bool

    var status: String {
        acceptance?.label ?? ""
    }

    /// Placeholder labels written by older builds in every supported language. They are
    /// presentation fallbacks, never user names; comparing only the current language would
    /// leak Russian placeholders after switching language.
    private static let legacyPlaceholderNames: Set<String> = [
        "Вы", "Другой родитель",
    ]

    static func inferredHasCustomName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && !legacyPlaceholderNames.contains(trimmed)
    }

    init(id: String, name: String, role: String, parentRole: ParentRole? = nil,
         acceptance: FamilyMemberAcceptance? = .accepted, isCurrentUser: Bool, isOwner: Bool = false,
         canEdit: Bool = true, hasCustomName: Bool? = nil)
    {
        self.id = id
        self.name = name
        self.role = role
        self.parentRole = parentRole
        self.acceptance = acceptance
        self.isCurrentUser = isCurrentUser
        self.isOwner = isOwner
        self.canEdit = canEdit
        self.hasCustomName = hasCustomName ?? Self.inferredHasCustomName(name)
    }

    static func make(
        id: String,
        nameComponents: PersonNameComponents?,
        isOwner: Bool,
        acceptanceStatus: CKShare.ParticipantAcceptanceStatus,
        isCurrentUser: Bool,
        profile: ParentProfile? = nil,
        canEdit: Bool = true
    ) -> FamilyMember {
        let formattedName = displayName(nameComponents) ?? ""
        let profileName = profile.flatMap { $0.name.isEmpty ? nil : $0.name }
        let parentRole = profile?.role ?? .parent
        return FamilyMember(
            id: id,
            name: profileName ?? formattedName,
            role: parentRole.label,
            parentRole: parentRole,
            acceptance: FamilyMemberAcceptance(acceptanceStatus: acceptanceStatus),
            isCurrentUser: isCurrentUser,
            isOwner: isOwner,
            canEdit: canEdit,
            hasCustomName: profileName != nil || !formattedName.isEmpty
        )
    }

    static func displayName(_ components: PersonNameComponents?) -> String? {
        guard let components else { return nil }
        let name = PersonNameComponentsFormatter.localizedString(from: components, style: .default)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    static func stableRecordName(_ name: String?) -> String? {
        guard let name, !name.isEmpty, name != CKCurrentUserDefaultName,
              name != CKRecordZone.default().zoneID.ownerName else { return nil }
        return name
    }

    /// Stable names for the relay. CloudKit may hide the current user's own
    /// record name behind `CKCurrentUserDefaultName`, so only the current
    /// participant may fall back to the locally confirmed identity.
    static func relayRecordNames(
        isOwner: Bool,
        ownerRecordName: String?,
        currentParticipantRecordName: String?,
        currentUserRecordName: String?
    ) -> (owner: String, account: String)? {
        let confirmed = stableRecordName(currentUserRecordName)
        let owner = stableRecordName(ownerRecordName) ?? (isOwner ? confirmed : nil)
        let account = stableRecordName(currentParticipantRecordName) ?? confirmed
        guard let owner, let account else { return nil }
        return (owner, account)
    }

    /// Presentation identity of a share participant. The owner is stable within
    /// this diary; everyone else needs CloudKit's user record name. Only the
    /// current participant may fall back to the locally confirmed record name —
    /// never participant order, email addresses or the selected local parent.
    static func identity(
        recordName: String?,
        isOwner: Bool,
        isCurrentUser: Bool,
        currentUserRecordName: String?,
        pendingIndex: Int
    ) -> (id: String, canEdit: Bool) {
        if isOwner {
            return ("owner", true)
        }
        let stable = stableRecordName(recordName)
        let confirmed = stable ?? (isCurrentUser ? stableRecordName(currentUserRecordName) : nil)
        let id = confirmed.map { "user-\($0)" } ?? "pending-\(pendingIndex)"
        return (id, canEdit: confirmed != nil)
    }
}

struct FamilySnapshot: Equatable {
    let isOwner: Bool
    let members: [FamilyMember]
    var ownerRecordName: String?

    static func recoveredEventAuthor(
        creatorRecordName: String?, zoneOwnerName: String, family: Self?,
        profiles: [String: ParentProfile], currentUserRecordName: String? = nil
    ) -> EventAuthor? {
        if let creator = FamilyMember.stableRecordName(creatorRecordName) {
            let id = creator == family?.ownerRecordName || creator == zoneOwnerName ? "owner" : "user-\(creator)"
            return memberAuthor(id, family: family, profiles: profiles)
        }
        // CloudKit can report the current user's own records with the default zone
        // owner name; attribute them only when the current member matches the
        // confirmed identity, so a stale cache cannot re-sign the previous account.
        if creatorRecordName == CKCurrentUserDefaultName,
           let current = family?.members.first(where: \.isCurrentUser)
        {
            let matchesCurrentMember = if current.id == "owner" {
                family?.isOwner == true
            } else if let recordName = currentUserRecordName {
                current.id == "user-\(recordName)"
            } else {
                false
            }
            if matchesCurrentMember {
                return memberAuthor(current.id, family: family, profiles: profiles)
            }
        }

        return nil
    }

    private static func memberAuthor(_ id: String, family: Self?, profiles: [String: ParentProfile])
        -> EventAuthor?
    {
        let profile = profiles[id]
        let member = family?.members.first { $0.id == id }
        let name = [profile?.name, member?.name].compactMap(\.self).first { !$0.isEmpty }
        guard name != nil || profile != nil else { return nil }
        return EventAuthor(id: id, nameSnapshot: name, role: profile?.role)
    }
}

@MainActor
private enum SharingThumbnail {
    static let data: Data? = {
        guard let image = UIImage(named: "SharingThumbnail") else { return nil }

        let bounds = CGRect(origin: .zero, size: image.size)
        let cornerRadius = min(bounds.width, bounds.height) * 0.22
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        format.scale = image.scale
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: bounds.size, format: format).pngData { _ in
            UIBezierPath(roundedRect: bounds, cornerRadius: cornerRadius).addClip()
            image.draw(in: bounds)
        }
    }()
}

extension Persistence {
    struct DiaryDeletionZone: Hashable {
        let scope: DiaryDeletionJournal.TargetScope
        let name: String
        let owner: String
    }

    /// A full reset must account for zones whose roots have not imported yet;
    /// it must not silently treat an incomplete local catalog as the target.
    func cloudDeletionZones() async throws -> (zones: Set<DiaryDeletionZone>, privateRoots: Set<CKRecord.ID>) {
        let generation = generation
        let accountToken = authorBackfillAccountToken
        guard cloudEnabled, let ownership = confirmedStoreOwnership, ownership.scope == .cloud
        else { throw Failure.diaryChanged }
        let account = try await storeAccountProvider()
        try requireLiveStoreAccount(account, generation: generation)
        guard account == ownership.account, accountToken == authorBackfillAccountToken,
              confirmedStoreOwnership == ownership else { throw Failure.accountUnavailable }
        let cloud = CKContainer(identifier: Self.containerIdentifier)
        let shared = try await cloud.sharedCloudDatabase.allRecordZones()
        try requireStoreGeneration(generation)
        guard accountToken == authorBackfillAccountToken, confirmedStoreOwnership == ownership
        else { throw Failure.diaryChanged }
        let owned = try await cloud.privateCloudDatabase.allRecordZones()
        try requireStoreGeneration(generation)
        guard accountToken == authorBackfillAccountToken, confirmedStoreOwnership == ownership
        else { throw Failure.diaryChanged }
        let commonZones = owned.filter { $0.zoneID.zoneName == "com.apple.coredata.cloudkit.zone" }
        guard commonZones.count <= 1 else { throw Failure.diaryChanged }
        var privateRoots: Set<CKRecord.ID> = []
        if let zone = commonZones.first {
            privateRoots = try await cloudPrivateRootRecords(in: zone.zoneID, database: cloud.privateCloudDatabase)
            try requireStoreGeneration(generation)
            guard accountToken == authorBackfillAccountToken, confirmedStoreOwnership == ownership
            else { throw Failure.diaryChanged }
        }
        let sharedZones = shared.map {
            DiaryDeletionZone(scope: .sharedCloud, name: $0.zoneID.zoneName, owner: $0.zoneID.ownerName)
        }
        // Core Data's ordinary private zone can contain several unrelated
        // unshared roots. It is never a purge target.
        let ownedZones = owned.filter {
            $0.zoneID != CKRecordZone.default().zoneID && $0.zoneID.zoneName != "com.apple.coredata.cloudkit.zone"
        }.map {
            DiaryDeletionZone(scope: .privateCloud, name: $0.zoneID.zoneName, owner: $0.zoneID.ownerName)
        }
        let current = try await storeAccountProvider()
        try requireLiveStoreAccount(current, generation: generation)
        guard current == account, accountToken == authorBackfillAccountToken,
              confirmedStoreOwnership == ownership else { throw Failure.accountUnavailable }
        return (Set(sharedZones + ownedZones), privateRoots)
    }

    private func cloudPrivateRootRecords(
        in zone: CKRecordZone.ID, database: CKDatabase
    ) async throws -> Set<CKRecord.ID> {
        var token: CKServerChangeToken?
        var roots: Set<CKRecord.ID> = []
        var moreComing = true
        while moreComing {
            let page = try await database.recordZoneChanges(inZoneWith: zone, since: token, desiredKeys: [])
            let deletedIDs = Set(page.deletions.map(\.recordID))
            guard deletedIDs.isDisjoint(with: page.modificationResultsByID.keys)
            else { throw Failure.diarySyncPending }
            var changedRoots: Set<CKRecord.ID> = []
            for (id, result) in page.modificationResultsByID {
                let modification = try result.get()
                guard id.zoneID == zone, modification.record.recordID == id else { throw Failure.diaryChanged }
                if modification.record.recordType == "CD_BabyRecord" {
                    changedRoots.insert(id)
                }
            }
            guard page.deletions.allSatisfy({ $0.recordID.zoneID == zone }) else { throw Failure.diaryChanged }
            let removedRoots = Set(page.deletions.filter { $0.recordType == "CD_BabyRecord" }.map(\.recordID))
            roots = try Self.mergeCloudRootPage(roots, changed: changedRoots, deleted: removedRoots)
            token = page.changeToken
            moreComing = page.moreComing
        }
        return roots
    }

    static func mergeCloudRootPage(
        _ roots: Set<CKRecord.ID>, changed: Set<CKRecord.ID>, deleted: Set<CKRecord.ID>
    ) throws -> Set<CKRecord.ID> {
        guard changed.isDisjoint(with: deleted) else { throw Failure.diarySyncPending }
        return roots.union(changed).subtracting(deleted)
    }

    private func cloudPrivateRootExists(_ recordID: CKRecord.ID, ownership: DiaryStoreOwnership) async throws -> Bool {
        let generation = generation
        let accountToken = authorBackfillAccountToken
        let account = try await storeAccountProvider()
        try requireLiveStoreAccount(account, generation: generation)
        guard account == ownership.account, accountToken == authorBackfillAccountToken,
              confirmedStoreOwnership == ownership else { throw Failure.accountUnavailable }
        let exists: Bool
        do {
            #if DEBUG
                if let cloudDeletionRecordExistsOverride {
                    exists = try await cloudDeletionRecordExistsOverride(recordID)
                } else {
                    let record = try await CKContainer(identifier: Self.containerIdentifier)
                        .privateCloudDatabase.record(for: recordID)
                    guard record.recordID == recordID, record.recordType == "CD_BabyRecord"
                    else { throw Failure.diaryChanged }
                    exists = true
                }
            #else
                let record = try await CKContainer(identifier: Self.containerIdentifier)
                    .privateCloudDatabase.record(for: recordID)
                guard record.recordID == recordID, record.recordType == "CD_BabyRecord"
                else { throw Failure.diaryChanged }
                exists = true
            #endif
        } catch let error as CKError where error.code == .unknownItem {
            exists = false
        } catch let error as CKError where error.code == .zoneNotFound {
            let zoneExists: Bool
            #if DEBUG
                if let cloudDeletionZoneExistsOverride {
                    zoneExists = try await cloudDeletionZoneExistsOverride(recordID.zoneID)
                } else {
                    zoneExists = try await CKContainer(identifier: Self.containerIdentifier)
                        .privateCloudDatabase.allRecordZones().contains { $0.zoneID == recordID.zoneID }
                }
            #else
                zoneExists = try await CKContainer(identifier: Self.containerIdentifier)
                    .privateCloudDatabase.allRecordZones().contains { $0.zoneID == recordID.zoneID }
            #endif
            guard !zoneExists else { throw error }
            exists = false
        }
        let current = try await storeAccountProvider()
        try requireLiveStoreAccount(current, generation: generation)
        guard current == account, accountToken == authorBackfillAccountToken,
              confirmedStoreOwnership == ownership else { throw Failure.accountUnavailable }
        return exists
    }

    func observeCloudPrivateRootRemote(_ target: DiaryDeletionJournal.Target) async throws -> Bool {
        guard target.scope == .privateCloudRoot, let ownership = confirmedStoreOwnership, ownership.scope == .cloud,
              let name = target.zoneName, let owner = target.zoneOwner, let record = target.rootRecordName
        else { throw Failure.diaryChanged }
        let zone = CKRecordZone.ID(zoneName: name, ownerName: owner)
        return try await cloudPrivateRootExists(CKRecord.ID(recordName: record, zoneID: zone), ownership: ownership)
    }

    /// Captures the exact shared CloudKit root before any destructive action.
    /// A fresh change tag prevents a retry from silently targeting a replaced
    /// or modified share that happens to use the same zone coordinates.
    func cloudDeletionTarget(id: UUID, invited: Bool) async throws
        -> (DiaryDeletionJournal.Target, PartnerPushMembership?)
    {
        let generation = generation
        let accountToken = authorBackfillAccountToken
        guard cloudEnabled, let ownership = confirmedStoreOwnership, ownership.scope == .cloud,
              let account = ownership.account, let root = try babyObject(id: id),
              root.objectID.persistentStore == (invited ? sharedStore : privateStore)
        else { throw Failure.diaryChanged }
        let rootID = root.objectID
        guard try cloudDeletionRootIsUnique(id, objectID: rootID) else { throw Failure.diaryChanged }
        let uri = rootID.uriRepresentation()
        guard let localShare = try container.fetchShares(matching: [rootID])[rootID] else {
            guard !invited else { throw Failure.diaryChanged }
            guard let recordID = cloudDeletionRecordID(for: rootID),
                  recordID.zoneID.zoneName == "com.apple.coredata.cloudkit.zone",
                  try await cloudPrivateRootExists(recordID, ownership: ownership)
            else { throw Failure.diarySyncPending }
            try requireStoreGeneration(generation)
            guard accountToken == authorBackfillAccountToken, confirmedStoreOwnership == ownership,
                  let current = try babyObject(id: id), current.objectID == rootID,
                  cloudDeletionRecordID(for: rootID) == recordID,
                  try container.fetchShares(matching: [rootID])[rootID] == nil
            else { throw Failure.diaryChanged }
            return (DiaryDeletionJournal.Target(
                diaryID: id, scope: .privateCloudRoot, zoneName: recordID.zoneID.zoneName,
                zoneOwner: recordID.zoneID.ownerName, rootURI: uri, rootRecordName: recordID.recordName
            ), nil)
        }
        let shareID = localShare.recordID
        let cloud = CKContainer(identifier: Self.containerIdentifier)
        let database = invited ? cloud.sharedCloudDatabase : cloud.privateCloudDatabase
        let record = try await database.record(for: shareID)
        try requireStoreGeneration(generation)
        guard accountToken == authorBackfillAccountToken, confirmedStoreOwnership == ownership,
              let currentRoot = try babyObject(id: id), currentRoot.objectID == rootID,
              let share = record as? CKShare, share.recordID == shareID,
              let tag = share.recordChangeTag, !tag.isEmpty,
              let membership = cloudShareMembership(
                  babyID: id, share: share, isOwner: !invited, includeOwnerRoster: false
              ), membership.account == account else { throw Failure.diaryChanged }
        let target = DiaryDeletionJournal.Target(
            diaryID: id, scope: invited ? .sharedCloud : .privateCloud,
            zoneName: shareID.zoneID.zoneName, zoneOwner: shareID.zoneID.ownerName,
            shareRecordName: shareID.recordName, shareChangeTag: tag, rootURI: uri,
            externalDiary: membership.diary
        )
        return (target, membership)
    }

    /// Checks the recorded zone itself after a lost response. A missing share in
    /// a still-existing zone is ambiguous and never counts as a successful purge.
    func observeCloudDeletionTarget(_ target: DiaryDeletionJournal.Target) async throws
        -> DiaryDeletionJournal.TargetObservation
    {
        let generation = generation
        let accountToken = authorBackfillAccountToken
        guard cloudEnabled, let ownership = confirmedStoreOwnership, ownership.scope == .cloud,
              target.scope == .privateCloud || target.scope == .sharedCloud,
              let zoneName = target.zoneName, let zoneOwner = target.zoneOwner,
              let shareName = target.shareRecordName, let expectedTag = target.shareChangeTag,
              let diary = target.externalDiary, let id = target.diaryID, let rootURI = target.rootURI,
              UUID(uuidString: diary.id) == id, diary.zoneName == zoneName, diary.shareRecordName == shareName,
              diary.isOwner == (target.scope == .privateCloud),
              diary.isOwner ? (diary.ownerRecordName == ownership.account &&
                  (zoneOwner == CKCurrentUserDefaultName || zoneOwner == diary.ownerRecordName))
              : zoneOwner == diary.ownerRecordName
        else { throw Failure.diaryChanged }
        let zoneID = CKRecordZone.ID(zoneName: zoneName, ownerName: zoneOwner)
        let cloud = CKContainer(identifier: Self.containerIdentifier)
        let database = target.scope == .sharedCloud ? cloud.sharedCloudDatabase : cloud.privateCloudDatabase
        let zones = try await database.allRecordZones()
        // Absence in a newly selected account is not confirmation that the
        // original zone was removed. CKAccountChanged may still be queued.
        let zoneAccount = try await storeAccountProvider()
        try requireLiveStoreAccount(zoneAccount, generation: generation)
        guard accountToken == authorBackfillAccountToken, confirmedStoreOwnership == ownership
        else { throw Failure.diaryChanged }
        guard zones.contains(where: { $0.zoneID == zoneID }) else {
            // A missing remote zone alone does not prove that the local mirror
            // also removed the exact captured root. A replacement is not it.
            guard try !cloudDeletionOriginalRootExists(target) else { throw Failure.diaryChanged }
            return .targetAbsent
        }
        if let root = try babyObject(id: id) {
            guard root.objectID.uriRepresentation() == rootURI else { throw Failure.diaryChanged }
        }
        let shareID = CKRecord.ID(recordName: shareName, zoneID: zoneID)
        let record = try await database.record(for: shareID)
        let shareAccount = try await storeAccountProvider()
        try requireLiveStoreAccount(shareAccount, generation: generation)
        guard accountToken == authorBackfillAccountToken, confirmedStoreOwnership == ownership,
              record is CKShare, record.recordID == shareID, record.recordChangeTag == expectedTag
        else { throw Failure.diaryChanged }
        if let root = try babyObject(id: id) {
            guard root.objectID.uriRepresentation() == rootURI else { throw Failure.diaryChanged }
        }
        return .sameTargetPresent
    }

    /// Unlike a purge preflight, cancellation may tolerate a changed share
    /// tag. The exact family and current owner/guest authority remain required.
    func observeCloudDeletionCancellation(_ target: DiaryDeletionJournal.Target) async throws
        -> DiaryDeletionJournal.TargetObservation
    {
        let generation = generation
        let accountToken = authorBackfillAccountToken
        guard cloudEnabled, let ownership = confirmedStoreOwnership, ownership.scope == .cloud,
              let account = ownership.account, let id = target.diaryID, let uri = target.rootURI,
              let zoneName = target.zoneName, let zoneOwner = target.zoneOwner,
              let shareName = target.shareRecordName, target.shareChangeTag != nil,
              let diary = target.externalDiary,
              target.scope == .privateCloud || target.scope == .sharedCloud,
              diary.isOwner == (target.scope == .privateCloud),
              diary.isOwner ? (diary.ownerRecordName == account &&
                  (zoneOwner == CKCurrentUserDefaultName || zoneOwner == account))
              : zoneOwner == diary.ownerRecordName
        else { throw Failure.diaryChanged }
        let currentAccount = try await storeAccountProvider()
        try requireLiveStoreAccount(currentAccount, generation: generation)
        guard currentAccount == account, accountToken == authorBackfillAccountToken,
              confirmedStoreOwnership == ownership else { throw Failure.accountUnavailable }
        let zoneID = CKRecordZone.ID(zoneName: zoneName, ownerName: zoneOwner)
        let database = target.scope == .sharedCloud
            ? CKContainer(identifier: Self.containerIdentifier).sharedCloudDatabase
            : CKContainer(identifier: Self.containerIdentifier).privateCloudDatabase
        let zones = try await database.allRecordZones()
        let zoneAccount = try await storeAccountProvider()
        try requireLiveStoreAccount(zoneAccount, generation: generation)
        guard zoneAccount == account, accountToken == authorBackfillAccountToken, confirmedStoreOwnership == ownership
        else { throw Failure.diaryChanged }
        guard zones.contains(where: { $0.zoneID == zoneID }) else {
            guard try !cloudDeletionOriginalRootExists(target) else { throw Failure.diaryChanged }
            return .targetAbsent
        }
        let shareID = CKRecord.ID(recordName: shareName, zoneID: zoneID)
        let record = try await database.record(for: shareID)
        let verifiedAccount = try await storeAccountProvider()
        try requireLiveStoreAccount(verifiedAccount, generation: generation)
        guard verifiedAccount == account, accountToken == authorBackfillAccountToken,
              confirmedStoreOwnership == ownership,
              let root = try babyObject(id: id), root.objectID.uriRepresentation() == uri,
              root.objectID.persistentStore == (diary.isOwner ? privateStore : sharedStore),
              try container.fetchShares(matching: [root.objectID])[root.objectID]?.recordID == shareID,
              let share = record as? CKShare, share.recordID == shareID,
              let membership = cloudShareMembership(
                  babyID: id, share: share, isOwner: diary.isOwner, includeOwnerRoster: false
              ), membership.account == account, membership.diary == diary
        else { throw Failure.diaryChanged }
        return .sameTargetPresent
    }

    /// This error is emitted only before purgeObjectsAndRecordsInZone is called.
    struct CloudDeletionNotSent: Error {
        let underlying: Error
    }

    /// The durable journal must already record this exact target as in-flight.
    func purgeCloudDeletionTarget(_ target: DiaryDeletionJournal.Target) async throws {
        let generation = generation
        let ownership = confirmedStoreOwnership
        let accountToken = authorBackfillAccountToken
        let zone: CKRecordZone.ID
        let store: NSPersistentStore
        do {
            guard try await observeCloudDeletionTarget(target) == .sameTargetPresent else {
                throw Failure.diaryChanged
            }
            try requireStoreGeneration(generation)
            guard confirmedStoreOwnership == ownership, accountToken == authorBackfillAccountToken,
                  let zoneName = target.zoneName, let zoneOwner = target.zoneOwner,
                  let selectedStore = target.scope == .privateCloud ? privateStore : sharedStore
            else { throw Failure.diaryChanged }
            zone = CKRecordZone.ID(zoneName: zoneName, ownerName: zoneOwner)
            store = selectedStore
        } catch {
            throw CloudDeletionNotSent(underlying: error)
        }
        try await purgeDiaryZone(zone, in: store, expectedGeneration: generation, expectedAccountToken: accountToken)
        try requireStoreGeneration(generation)
        guard confirmedStoreOwnership == ownership, accountToken == authorBackfillAccountToken
        else { throw Failure.diaryChanged }
    }

    /// Used after an Apple ID switch: the old access projection alone cannot
    /// establish access for the new account.
    func partnerDiaryIDs(_ ids: Set<UUID>, verifiedAccount: String) throws -> Set<UUID> {
        let records = try ids.compactMap { id in
            try babyObject(id: id).map { ($0.objectID, id) }
        }
        guard !records.isEmpty else { return [] }
        let shares = try container.fetchShares(matching: records.map(\.0))
        return Set(records.compactMap { objectID, id in
            guard let share = shares[objectID] else { return nil }
            let isOwner = objectID.persistentStore == privateStore
            let participant = isOwner ? share.owner : share.participants.first {
                FamilyMember.stableRecordName($0.userIdentity.userRecordID?.recordName) == verifiedAccount
            }
            guard let participant, participant.acceptanceStatus == .accepted,
                  participant.permission == .readOnly || participant.permission == .readWrite else { return nil }
            let account = FamilyMember.stableRecordName(participant.userIdentity.userRecordID?.recordName)
                ?? (isOwner ? FamilyMember.stableRecordName(share.recordID.zoneID.ownerName) : nil)
            return account == verifiedAccount ? id : nil
        })
    }

    func partnerPushMemberships(_ ids: Set<UUID>) -> [UUID: PartnerPushMembership] {
        guard PartnerPushConfiguration.current != nil else { return [:] }
        return cloudShareMemberships(ids, includeOwnerRoster: true)
    }

    /// Unwraps Core Data's local share metadata; remote services independently verify access.
    func cloudShareMemberships(_ ids: Set<UUID>, includeOwnerRoster: Bool) -> [UUID: PartnerPushMembership] {
        guard cloudEnabled, isLoaded else { return [:] }
        let records = ids.compactMap { id in
            (try? babyObject(id: id)).map { ($0.objectID, id) }
        }
        guard !records.isEmpty, let shares = try? container.fetchShares(matching: records.map(\.0))
        else { return [:] }
        return records.reduce(into: [:]) { result, record in
            let (objectID, id) = record
            guard let share = shares[objectID] else { return }
            result[id] = cloudShareMembership(
                babyID: id, share: share, isOwner: objectID.persistentStore == privateStore,
                includeOwnerRoster: includeOwnerRoster
            )
        }
    }

    /// Projects already-resolved metadata without a fetch. `isOwner` comes from the
    /// diary's store scope (as returned by `shareWithStoreScope`), not from the UI.
    /// After suspension, the caller must verify the diary, account and store generation.
    func cloudShareMembership(
        babyID: UUID, share: CKShare, isOwner: Bool, includeOwnerRoster: Bool
    ) -> PartnerPushMembership? {
        let current = isOwner ? share.owner : share.currentUserParticipant
        guard let current, current.acceptanceStatus == .accepted,
              current.permission != CKShare.ParticipantPermission.none,
              let names = FamilyMember.relayRecordNames(
                  isOwner: isOwner,
                  ownerRecordName: share.owner.userIdentity.userRecordID?.recordName,
                  currentParticipantRecordName: current.userIdentity.userRecordID?.recordName,
                  currentUserRecordName: currentUserRecordName
              )
        else { return nil }
        let diary = PartnerPushDiary(id: babyID.uuidString.lowercased(),
                                     shareRecordName: share.recordID.recordName,
                                     zoneName: share.recordID.zoneID.zoneName,
                                     ownerRecordName: names.owner, isOwner: isOwner)
        // Only the owner's device knows the full accepted participant list
        // and may publish it; guests are authorized by the stored roster.
        let roster = isOwner && includeOwnerRoster
            ? PartnerPushRosterBuilder.build(diary: diary, ownerRecordName: names.owner,
                                             participants: rosterParticipants(share, ownerRecordName: names.owner),
                                             sourceModifiedAt: Self.shareModifiedAt(share))
            : nil
        return PartnerPushMembership(diary: diary, account: names.account, roster: roster)
    }

    private static func shareModifiedAt(_ share: CKShare) -> Int64? {
        share.modificationDate.map { Int64($0.timeIntervalSince1970 * 1000) }
    }

    /// Owner-side diary reference for publishing the owner-only roster when
    /// sharing stops; uses the same identity resolution as the membership
    /// path so the relay addresses the same family.
    func partnerPushDiary(id: UUID, share: CKShare) -> PartnerPushDiary? {
        guard let names = FamilyMember.relayRecordNames(
            isOwner: true,
            ownerRecordName: share.owner.userIdentity.userRecordID?.recordName,
            currentParticipantRecordName: share.owner.userIdentity.userRecordID?.recordName,
            currentUserRecordName: currentUserRecordName
        ) else { return nil }
        return PartnerPushDiary(id: id.uuidString.lowercased(),
                                shareRecordName: share.recordID.recordName,
                                zoneName: share.recordID.zoneID.zoneName,
                                ownerRecordName: names.owner, isOwner: true)
    }

    /// Accepted share participants as roster entries. CloudKit can hide the
    /// current user's own record name behind `CKCurrentUserDefaultName`; on
    /// the owner's device only the owner's own entry may fall back to the
    /// locally confirmed identity.
    private func rosterParticipants(_ share: CKShare, ownerRecordName: String)
        -> [(recordName: String, permission: String)]
    {
        var participants: [(recordName: String, permission: String)] = [(
            recordName: ownerRecordName,
            permission: "owner"
        )]
        for participant in share.participants {
            guard participant.acceptanceStatus == .accepted,
                  participant.permission != .none,
                  participant.role != .publicUser
            else { continue }
            let raw = participant.userIdentity.userRecordID?.recordName
            let recordName = FamilyMember.stableRecordName(raw) ??
                (raw == CKCurrentUserDefaultName ? ownerRecordName : nil)
            guard let recordName else { continue }
            let permission = participant.permission == .readWrite ? "readWrite" : "readOnly"
            participants.append((recordName: recordName, permission: permission))
        }
        return participants
    }

    func resolvedRevocations(_ ids: Set<UUID>) -> [UUID: Bool] {
        guard cloudEnabled else { return [:] }
        let records = ids.compactMap { id in
            (try? babyObject(id: id)).map { ($0.objectID, id) }
        }
        guard !records.isEmpty, let shares = try? container.fetchShares(matching: records.map(\.0)) else { return [:] }
        var result: [UUID: Bool] = [:]
        for (objectID, id) in records {
            guard let participant = shares[objectID]?.currentUserParticipant else { continue }
            if participant.acceptanceStatus == .removed || participant.permission == CKShare.ParticipantPermission
                .none
            {
                result[id] = true
            } else if participant.acceptanceStatus == .accepted {
                result[id] = false
            }
        }
        return result
    }

    /// A pending placeholder that matches an accepted participant by the lookup
    /// info CloudKit exposes for the invitation is the same person: CloudKit does
    /// not merge the placeholder with the participant created on acceptance, so
    /// the accepted participant wins. Matching requires a non-empty normalized
    /// email or phone on both sides; absent lookup info never merges.
    private static func isSameInvitation(
        _ pending: CKShare.Participant,
        accepted: [CKShare.Participant]
    ) -> Bool {
        let lookups = accepted.compactMap(\.userIdentity.lookupInfo)
        let emails = Set(lookups.compactMap { normalizedEmail($0.emailAddress) })
        let phones = Set(lookups.compactMap { phoneDigits($0.phoneNumber) })
        if let email = normalizedEmail(pending.userIdentity.lookupInfo?.emailAddress), emails.contains(email) {
            return true
        }
        if let phone = phoneDigits(pending.userIdentity.lookupInfo?.phoneNumber), phones.contains(phone) {
            return true
        }

        return false
    }

    private static func normalizedEmail(_ email: String?) -> String? {
        guard let email = email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !email.isEmpty
        else { return nil }
        return email
    }

    private static func phoneDigits(_ phone: String?) -> String? {
        guard let phone else { return nil }
        let digits = phone.filter(\.isNumber)
        return digits.isEmpty ? nil : digits
    }

    /// Reads Core Data's locally maintained share, including while offline.
    func familySnapshot(babyID: UUID) throws -> FamilySnapshot? {
        guard let baby = try babyObject(id: babyID) else { throw Failure.missingBaby }
        guard let share = try container.fetchShares(matching: [baby.objectID])[baby.objectID] else { return nil }
        let profiles = try self.baby(id: babyID)?.parentProfiles ?? [:]
        let owner = share.owner
        let current = share.currentUserParticipant
        let isOwner: Bool = if let current {
            current.role == .owner || current.isEqual(owner)
        } else {
            // A share in this user's private store belongs to them. A shared store
            // proves they are a participant, but does not identify which participant.
            privateStore != nil && baby.objectID.persistentStore == privateStore
        }
        var participants = [owner]
        // CloudKit can retain the pending placeholder created for the invitation
        // after the invitee accepts: acceptance registers a separate participant
        // with the invitee's identity, so the placeholder is not merged and would
        // surface as a stale extra pending "Родитель". Removed participants and
        // public users are never family members.
        var others: [CKShare.Participant] = []
        for participant in share.participants {
            guard participant.role != .owner, participant.role != .publicUser,
                  participant.acceptanceStatus != .removed,
                  !participants.contains(where: { $0.isEqual(participant) }),
                  !others.contains(where: { $0.isEqual(participant) })
            else { continue }
            others.append(participant)
        }
        let accepted = others.filter { $0.acceptanceStatus == .accepted }
        // The current user's accepted participant can be absent from the cached
        // participant list; keep it so they still see themselves in the family.
        var currentAccepted: CKShare.Participant?
        if let current, !isOwner, current.acceptanceStatus == .accepted,
           !accepted.contains(where: { $0.isEqual(current) })
        {
            currentAccepted = current
        }
        // When CloudKit exposes lookup info, a pending placeholder that matches an
        // accepted participant by email or phone is the same invitation; prefer
        // the accepted participant and drop the placeholder.
        let acceptedLookups = accepted + [owner] + [currentAccepted].compactMap(\.self)
        let pending = others.filter { participant in
            participant.acceptanceStatus != .accepted
                && !Self.isSameInvitation(participant, accepted: acceptedLookups)
        }
        // Until the first non-owner participant accepts, pending invites stay
        // visible so the owner still sees "Приглашение отправлено"; afterwards
        // only accepted participants are shown and further invites are managed
        // in the system CKShare "Управлять доступом" sheet. The share is never
        // modified here.
        if accepted.isEmpty, currentAccepted == nil {
            participants.append(contentsOf: pending)
        } else {
            participants.append(contentsOf: accepted)
            if let currentAccepted {
                participants.append(currentAccepted)
            }
        }
        let members = participants.enumerated().map { index, participant in
            let participantIsOwner = index == 0
            let isCurrent = (participantIsOwner && isOwner) || (current.map { participant.isEqual($0) } ?? false)
            // Owner is stable within this diary; other profiles use CloudKit's user identity,
            // never participant array order, email addresses or contact names. The current
            // participant's own share can hide their record name behind CKCurrentUserDefaultName,
            // so the locally confirmed identity completes it.
            let identity = FamilyMember.identity(
                recordName: participant.userIdentity.userRecordID?.recordName,
                isOwner: participantIsOwner,
                isCurrentUser: isCurrent,
                currentUserRecordName: currentUserRecordName,
                pendingIndex: index
            )
            return FamilyMember.make(
                id: identity.id,
                nameComponents: participant.userIdentity.nameComponents,
                isOwner: participantIsOwner,
                acceptanceStatus: participant.acceptanceStatus,
                isCurrentUser: isCurrent,
                profile: profiles[identity.id],
                canEdit: identity.canEdit
            )
        }
        return FamilySnapshot(isOwner: isOwner, members: members,
                              ownerRecordName: FamilyMember
                                  .stableRecordName(owner.userIdentity.userRecordID?.recordName))
    }

    func share(babyID: UUID) async throws -> CKShare {
        try await shareWithStoreScope(babyID: babyID).share
    }

    /// Also returns the resolved store scope for consumers of the same share metadata.
    func shareWithStoreScope(babyID: UUID) async throws -> (share: CKShare, isOwner: Bool) {
        guard cloudEnabled else { throw Failure.cloudDisabled }
        guard isLoaded else { throw Failure.notLoaded }
        let result = try await Self.archivedShare(
            babyID: babyID, container: container,
            privateStoreIdentity: privateStore.map(ObjectIdentifier.init),
            thumbnail: SharingThumbnail.data
        )
        guard let share = try NSKeyedUnarchiver.unarchivedObject(ofClass: CKShare.self, from: result.archive) else {
            throw CocoaError(.coderReadCorrupt)
        }
        return (share, result.isOwner)
    }

    private nonisolated static func archivedShare(
        babyID: UUID, container: NSPersistentCloudKitContainer, privateStoreIdentity: ObjectIdentifier?,
        thumbnail: Data?
    ) async throws -> (archive: Data, isOwner: Bool) {
        let context = container.newBackgroundContext()

        return try await withCheckedThrowingContinuation { continuation in
            context.perform {
                do {
                    let request = NSFetchRequest<NSManagedObject>(entityName: "BabyRecord")
                    request.predicate = NSPredicate(format: "id == %@", babyID as NSUUID)
                    request.fetchLimit = 1
                    guard let baby = try context.fetch(request).first else { throw Failure.missingBaby }
                    let objectID = baby.objectID
                    guard let store = objectID.persistentStore else { throw Failure.missingStore }
                    let storeIdentity = ObjectIdentifier(store)
                    let isOwner = storeIdentity == privateStoreIdentity
                    let thumbnailKey = CKShare.SystemFieldKey.thumbnailImageData

                    @Sendable func finish(_ share: CKShare) {
                        let archive = Result {
                            try NSKeyedArchiver.archivedData(withRootObject: share, requiringSecureCoding: true)
                        }
                        continuation.resume(with: archive.map { ($0, isOwner) })
                    }

                    @Sendable func persist(_ share: CKShare, fallback: CKShare? = nil) {
                        context.perform {
                            @Sendable func complete(_ savedShare: CKShare?, _ error: (any Error)?) {
                                if let error {
                                    if let fallback {
                                        finish(fallback)
                                    } else {
                                        continuation.resume(throwing: error)
                                    }
                                } else {
                                    finish(savedShare ?? share)
                                }
                            }

                            let store = context.persistentStoreCoordinator?.persistentStores.first {
                                ObjectIdentifier($0) == storeIdentity
                            }
                            guard let store else {
                                complete(nil, Failure.missingStore)
                                return
                            }
                            container.persistUpdatedShare(share, in: store, completion: complete)
                        }
                    }

                    if let existing = try container.fetchShares(matching: [objectID])[objectID] {
                        guard isOwner, let thumbnail, existing[thumbnailKey] as? Data != thumbnail,
                              let updated = existing.copy() as? CKShare
                        else {
                            finish(existing)
                            return
                        }
                        updated[thumbnailKey] = thumbnail as CKRecordValue
                        // A cosmetic update must not make the existing share unusable.
                        persist(updated, fallback: existing)
                        return
                    }

                    container.share([baby], to: nil) { _, share, _, error in
                        if let error {
                            continuation.resume(throwing: error)
                        } else if let share {
                            share.publicPermission = .none
                            share[CKShare.SystemFieldKey.title] = String(localized: "app.name") as CKRecordValue
                            if let thumbnail {
                                share[thumbnailKey] = thumbnail as CKRecordValue
                            }
                            persist(share)
                        } else {
                            continuation.resume(throwing: Failure.missingStore)
                        }
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Acceptance registers the share locally before its diary records finish importing.
    func containsShare(_ id: CKRecord.ID) -> Bool {
        guard let sharedStore, let shares = try? container.fetchShares(in: sharedStore) else { return false }
        return shares.contains { $0.recordID == id }
    }

    /// Call from the app/scene delegate after loading this persistence instance.
    func accept(metadata: CKShare.Metadata) async throws {
        guard cloudEnabled else { throw Failure.cloudDisabled }
        guard let sharedStore else { throw Failure.missingStore }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            container.acceptShareInvitations(from: [metadata], into: sharedStore) { _, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    func purgeDiaryZone(
        _ zoneID: CKRecordZone.ID, in store: NSPersistentStore,
        expectedGeneration: UUID? = nil, expectedAccountToken: UUID? = nil
    ) async throws {
        let expectedGeneration = expectedGeneration ?? generation
        do {
            try requireStoreGeneration(expectedGeneration)
            guard expectedAccountToken == nil || expectedAccountToken == authorBackfillAccountToken
            else { throw Failure.diaryChanged }
        } catch {
            throw CloudDeletionNotSent(underlying: error)
        }
        let active = container
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            // A private-store purge deletes an owned share. A shared-store purge ends only our participation.
            active.purgeObjectsAndRecordsInZone(with: zoneID, in: store) { _, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
        try requireStoreGeneration(expectedGeneration)
        active.viewContext.reset()
    }
}

extension Notification.Name {
    static let malyshSharingChanged = Notification.Name("Malysh.sharingChanged")
}

@MainActor
struct ShareSheet: UIViewControllerRepresentable {
    let share: CKShare
    let container: CKContainer
    var onStopSharing: @MainActor (CKShare) -> Void = { _ in }
    var onSaveShare: @MainActor () -> Void = {}
    var onError: @MainActor (Error) -> Void = { _ in }

    func makeCoordinator() -> Coordinator {
        Coordinator(share: share, onStopSharing: onStopSharing, onSaveShare: onSaveShare, onError: onError)
    }

    func makeUIViewController(context: Context) -> UICloudSharingController {
        let controller = UICloudSharingController(share: share, container: container)
        controller.availablePermissions = [.allowPrivate, .allowReadWrite]
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_: UICloudSharingController, context _: Context) {}

    @MainActor
    final class Coordinator: NSObject, UICloudSharingControllerDelegate {
        let share: CKShare
        let onStopSharing: @MainActor (CKShare) -> Void
        let onSaveShare: @MainActor () -> Void
        let onError: @MainActor (Error) -> Void
        init(share: CKShare, onStopSharing: @escaping @MainActor (CKShare) -> Void,
             onSaveShare: @escaping @MainActor () -> Void,
             onError: @escaping @MainActor (Error) -> Void)
        {
            self.share = share
            self.onStopSharing = onStopSharing
            self.onSaveShare = onSaveShare
            self.onError = onError
        }

        func itemTitle(for _: UICloudSharingController) -> String? {
            String(localized: "Дневник малыша")
        }

        func itemThumbnailData(for _: UICloudSharingController) -> Data? {
            SharingThumbnail.data
        }

        func cloudSharingController(_: UICloudSharingController, failedToSaveShareWithError error: Error) {
            onError(error)
        }

        func cloudSharingControllerDidStopSharing(_: UICloudSharingController) {
            // iOS 17 automatically observes system sharing changes. Never purge the
            // owner's zone here: that API also deletes their original object graph.
            // Participant removal is imported by Core Data into the shared store.
            // Publish the owner-only roster before the share disappears locally.
            onStopSharing(share)
            NotificationCenter.default.post(name: .malyshSharingChanged, object: nil)
        }

        func cloudSharingControllerDidSaveShare(_: UICloudSharingController) {
            // iOS 16.4+ Core Data already observes and imports system sharing UI saves.
            // Do not schedule a second export of the system UI's share changes.
            onSaveShare()
            NotificationCenter.default.post(name: .malyshSharingChanged, object: nil)
        }
    }
}
