@preconcurrency import CloudKit
@preconcurrency import CoreData
import CryptoKit
import UIKit

/// Composes the export service with the same persistence used by the app.
/// An intent opens the stores, not the scene's selection or history projection.
@MainActor
final class DiaryAutoExportRuntime {
    static let shared = DiaryAutoExportRuntime()

    let service: DiaryAutoExport
    private var observesProAccess = false

    #if DEBUG
        var verifiedIdentityOverride: (@MainActor () async throws -> VerifiedIdentity)?
    #endif

    private static let localEpochKey = "diaryAutoExport.localEpoch"

    private init() {
        service = DiaryAutoExport(
            authorize: { await Self.shared.automationAccess() },
            validateAccess: { binding, authorize in
                try await Self.shared.validate(binding, authorize: authorize)
            },
            read: { binding, range, asOf in
                try await Self.shared.read(binding, range: range, asOf: asOf)
            }
        )
    }

    private func automationAccess() async -> Bool {
        let pro = MalyshPro.shared
        if !observesProAccess {
            observesProAccess = true
            pro.automationAccessDidEnd = { [weak service] in
                service?.invalidateDeliveryStart()
                Task { await service?.invalidateInFlight() }
            }
        }
        return await pro.sessionAccess().allowsAutomation
    }

    /// Invalidate local consent when changing mirroring mode, even if the
    /// same SQLite files and object IDs survive a round-trip back to local.
    static func invalidateLocalBindings() {
        UserDefaults.standard.set(UUID().uuidString, forKey: localEpochKey)
    }

    func binding(for diaryID: UUID) async throws -> DiaryAutoExportBinding {
        try await verifiedTarget(for: diaryID).binding
    }

    func catalogueGuard() async throws -> @MainActor () -> Bool {
        do {
            try await CareActivityRuntime.current.ensureStoresOpen()
            let store = store
            let expected = try stamp(for: store)
            return { [weak self] in
                guard let self else { return false }
                return (try? stamp(for: store)) == expected
            }
        } catch {
            throw safePersistenceError(error)
        }
    }

    func validateCatalogue(_ bindings: [DiaryAutoExportBinding]) async throws -> Bool {
        guard let first = bindings.first else { return true }
        do {
            let target = try await verifiedTarget(for: first.diaryID)
            guard target.binding == first else { return false }
            let store = store
            try check(target, store: store)
            for binding in bindings {
                guard try root(for: binding.diaryID, store: store).uri == binding.expectedRecordURI
                else { return false }
            }
            return true
        } catch {
            throw safePersistenceError(error)
        }
    }

    func bindingForLocalDeletion(_ diaryID: UUID, in expectedStore: AppStore) async throws -> DiaryAutoExportBinding {
        guard store === expectedStore, expectedStore.diaryRemovalInProgress, !expectedStore.persistence.cloudEnabled
        else { throw DiaryAutoExportError.diaryUnavailable }
        return try await verifiedTarget(for: diaryID, allowRemoval: true).binding
    }

    struct ShortcutDescriptor {
        let name: String
        let kind: ShortcutDiaryKind
    }

    enum ShortcutDiaryKind {
        case local, owned, shared

        var label: String {
            switch self {
            case .local: String(localized: "На устройстве")
            case .owned: String(localized: "Мой iCloud")
            case .shared: String(localized: "Общий iCloud")
            }
        }
    }

    private struct DiaryName: Decodable {
        let name: String
    }

    func shortcutDescriptor(for binding: DiaryAutoExportBinding) async throws -> ShortcutDescriptor {
        do {
            let target = try await verifiedTarget(for: binding.diaryID)
            guard target.binding == binding else {
                throw DiaryAutoExportError.diaryUnavailable
            }
            let store = store
            return try await store.photoGallery.withExclusiveAccess {
                try Task.checkCancellation()
                try check(target, store: store)
                let container = store.persistence.container
                guard let objectID = container.persistentStoreCoordinator.managedObjectID(
                    forURIRepresentation: target.root.uri
                ) else { throw DiaryAutoExportError.diaryUnavailable }
                let context = container.newBackgroundContext()
                let name = try await context.perform {
                    let record = try context.existingObject(with: objectID)
                    guard let payload = record.value(forKey: "payload") as? Data else {
                        throw DiaryAutoExportError.diaryUnavailable
                    }
                    return try JSONDecoder().decode(DiaryName.self, from: payload).name
                }
                try Task.checkCancellation()
                try check(target, store: store)
                return ShortcutDescriptor(name: name, kind: target.kind)
            }
        } catch {
            throw safePersistenceError(error)
        }
    }

    private var store: AppStore {
        CareActivityRuntime.current.store
    }

    func invalidateRevokedDeliveries(in store: AppStore) async {
        guard store.persistence.isLoaded, store.persistence.cloudEnabled else { return }
        let generation = store.persistence.generation
        let deliveries = await service.activeDeliveries()
        guard store.persistence.isLoaded, store.persistence.cloudEnabled, store.persistence.generation == generation
        else { return }

        let revocations = store.persistence.resolvedRevocations(Set(deliveries.keys))
        let revokedDeliveries = deliveries.filter { diaryID, delivery in
            revocations[diaryID] == true ||
                hasLostRoot(diaryID, expectedURI: delivery.expectedRecordURI, in: store.persistence)
        }
        for (diaryID, delivery) in revokedDeliveries {
            service.invalidateDeliveryStart(for: diaryID, ifDeliveryIs: delivery.id)
        }
        for (diaryID, delivery) in revokedDeliveries {
            await service.invalidateInFlight(for: diaryID, ifDeliveryIs: delivery.id)
        }
    }

    private func hasLostRoot(_ diaryID: UUID, expectedURI: URL?, in persistence: Persistence) -> Bool {
        // A read error is not evidence that the root was deleted or replaced.
        guard let matches = try? rootIDs(for: diaryID, in: persistence) else { return false }
        guard matches.count == 1, let root = matches.first else { return true }
        return expectedURI.map { root.uriRepresentation() != $0 } ?? false
    }

    func validate(_ binding: DiaryAutoExportBinding, authorize: DiaryAutoExport.Authorization) async throws {
        let target = try await verifiedTarget(for: binding.diaryID)
        guard target.binding == binding else {
            throw DiaryAutoExportError.diaryUnavailable
        }
        guard await authorize() else { throw DiaryAutoExportError.notEntitled }
        try Task.checkCancellation()
        // Pro authorization can suspend across an account transition even before
        // CKAccountChanged is delivered. Obtain a fresh live proof afterwards.
        let refreshed = try await verifiedTarget(for: binding.diaryID)
        guard refreshed.binding == target.binding, refreshed.stamp == target.stamp, refreshed.root == target.root
        else { throw DiaryAutoExportError.diaryUnavailable }
        try check(refreshed, store: store)
    }

    private func read(_ binding: DiaryAutoExportBinding, range: DiaryExportRange, asOf: Date) async throws
        -> CompactDiaryExport
    {
        let target = try await verifiedTarget(for: binding.diaryID)
        guard target.binding == binding else { throw DiaryAutoExportError.diaryUnavailable }
        let store = store
        return try await store.photoGallery.withExclusiveAccess {
            try check(target, store: store)
            do {
                let result = try await store.persistence.exportCompactDiary(
                    id: binding.diaryID, range: range, asOf: asOf, expectedRecordURI: target.root.uri
                )
                try Task.checkCancellation()
                try check(target, store: store)
                return result
            } catch {
                throw safePersistenceError(error)
            }
        }
    }

    private struct Stamp: Equatable {
        let generation: UUID
        let accountToken: UUID
        let localEpoch: String
        let ownership: DiaryStoreOwnership
    }

    private enum Location: Equatable {
        case local
        case owned(CKRecord.ID)
        case shared(record: CKRecord.ID, share: CKRecord.ID)
    }

    private struct Root: Equatable {
        let uri: URL
        let location: Location
    }

    private struct Target {
        let binding: DiaryAutoExportBinding
        let stamp: Stamp
        let root: Root
        let kind: ShortcutDiaryKind
    }

    enum VerifiedIdentity {
        case signedOut
        case account(CKRecord.ID)

        var parts: [String] {
            switch self {
            case .signedOut: ["noAccount"]
            case let .account(record): ["account"] + DiaryAutoExportRuntime.identity(of: record)
            }
        }
    }

    private func verifiedTarget(for id: UUID, allowRemoval: Bool = false) async throws -> Target {
        let store = store
        do {
            try await CareActivityRuntime.current.ensureStoresOpen()
            guard !store.diaryDeletionBlocks(id) else { throw DiaryAutoExportError.diaryUnavailable }
            let stamp = try stamp(for: store, allowRemoval: allowRemoval)
            let root = try root(for: id, store: store)
            let identity = try await verify(root.location, stamp: stamp)
            try Task.checkCancellation()
            try check(store, stamp: stamp, allowRemoval: allowRemoval)
            guard !store.diaryDeletionBlocks(id), try self.root(for: id, store: store) == root else {
                throw DiaryAutoExportError.diaryUnavailable
            }

            let (kind, parts): (ShortcutDiaryKind, [String]) = switch root.location {
            case .local:
                (.local, ["local", stamp.localEpoch, root.uri.absoluteString] + identity.parts)
            case let .owned(record):
                (.owned, ["owned", root.uri.absoluteString] + Self.identity(of: record) + identity.parts)
            case let .shared(record, share):
                (
                    .shared,
                    ["shared", root.uri.absoluteString] + Self.identity(of: record) + Self.identity(of: share)
                        + identity.parts
                )
            }
            let digest = try SHA256.hash(data: JSONEncoder().encode(parts))
            let binding = DiaryAutoExportBinding(
                diaryID: id, scope: Data(digest).base64EncodedString(), expectedRecordURI: root.uri
            )
            return Target(binding: binding, stamp: stamp, root: root, kind: kind)
        } catch {
            throw safePersistenceError(error)
        }
    }

    private func stamp(for store: AppStore, allowRemoval: Bool = false) throws -> Stamp {
        let persistence = store.persistence
        guard persistence.isLoaded, persistence.cloudStartupError == nil,
              let ownership = persistence.confirmedStoreOwnership,
              ownership.scope == .cloud || !persistence.cloudEnabled,
              store.cloudRequested == persistence.cloudEnabled,
              !store.cloudSwitchInProgress, allowRemoval || !store.diaryRemovalInProgress
        else { throw DiaryAutoExportError.diaryUnavailable }
        let localEpoch: String
        if let existing = UserDefaults.standard.string(forKey: Self.localEpochKey) {
            localEpoch = existing
        } else {
            localEpoch = UUID().uuidString
            UserDefaults.standard.set(localEpoch, forKey: Self.localEpochKey)
        }
        return Stamp(
            generation: persistence.generation,
            accountToken: persistence.authorBackfillAccountToken,
            localEpoch: localEpoch,
            ownership: ownership
        )
    }

    private func check(_ store: AppStore, stamp: Stamp, allowRemoval: Bool = false) throws {
        guard try self.stamp(for: store, allowRemoval: allowRemoval) == stamp
        else { throw DiaryAutoExportError.diaryUnavailable }
    }

    private func check(_ target: Target, store: AppStore) throws {
        try check(store, stamp: target.stamp)
        guard !store.diaryDeletionBlocks(target.binding.diaryID),
              try root(for: target.binding.diaryID, store: store) == target.root
        else {
            throw DiaryAutoExportError.diaryUnavailable
        }
        if case .shared = target.root.location,
           store.persistence.resolvedRevocations([target.binding.diaryID])[target.binding.diaryID] == true
        {
            throw DiaryAutoExportError.diaryUnavailable
        }
    }

    private func rootIDs(for id: UUID, in persistence: Persistence) throws -> [NSManagedObjectID] {
        let request = NSFetchRequest<NSManagedObjectID>(entityName: "BabyRecord")
        request.resultType = .managedObjectIDResultType
        request.predicate = NSPredicate(format: "id == %@", id as NSUUID)
        request.fetchLimit = 2
        return try persistence.container.viewContext.fetch(request)
    }

    private func root(for id: UUID, store: AppStore) throws -> Root {
        guard store.replacingDiaryID != id else { throw DiaryAutoExportError.diaryUnavailable }
        let persistence = store.persistence
        let objectID = try Self.requireReadableDiary(id, in: persistence)
        let container = persistence.container
        guard let physicalStore = objectID.persistentStore else { throw DiaryAutoExportError.diaryUnavailable }

        let uri = objectID.uriRepresentation()
        if !persistence.cloudEnabled {
            guard physicalStore === persistence.privateStore else { throw DiaryAutoExportError.diaryUnavailable }
            return Root(uri: uri, location: .local)
        }
        guard let record = container.recordID(for: objectID) else {
            throw DiaryAutoExportError.diaryUnavailable
        }
        if physicalStore === persistence.privateStore {
            return Root(uri: uri, location: .owned(record))
        }
        guard physicalStore === persistence.sharedStore,
              let share = try container.fetchShares(matching: [objectID])[objectID]
        else { throw DiaryAutoExportError.diaryUnavailable }
        return Root(uri: uri, location: .shared(record: record, share: share.recordID))
    }

    static func requireReadableDiary(_ id: UUID, in persistence: Persistence) throws -> NSManagedObjectID {
        do {
            return try persistence.readableDiaryRoot(id)
        } catch is Persistence.Failure {
            throw DiaryAutoExportError.diaryUnavailable
        }
    }

    private func checkAccount(_ identity: VerifiedIdentity, stamp: Stamp) throws {
        guard stamp.ownership.scope == .cloud else { return }
        guard case let .account(account) = identity,
              let accountName = FamilyMember.stableRecordName(account.recordName)
        else { throw DiaryAutoExportError.diaryUnavailable }
        try store.persistence.requireLiveStoreAccount(accountName, generation: stamp.generation)
    }

    private func verify(_ location: Location, stamp: Stamp) async throws -> VerifiedIdentity {
        #if DEBUG
            if let verifiedIdentityOverride {
                let identity = try await verifiedIdentityOverride()
                try checkAccount(identity, stamp: stamp)
                return identity
            }
        #endif
        return try await verifyLive(location, stamp: stamp)
    }

    private func verifyLive(_ location: Location, stamp: Stamp) async throws -> VerifiedIdentity {
        let cloud = CKContainer(identifier: Persistence.containerIdentifier)
        let configuration = CKOperation.Configuration()
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 15
        if location == .local, stamp.ownership.scope == .local {
            // A local diary still lives on a device where the iCloud account
            // can change. Never interpret an unresolved status as signed out.
            switch try await cloud
                .configuredWith(configuration: configuration, body: { try await $0.accountStatus() })
            {
            case .noAccount: return .signedOut
            case .available: break
            default: throw DiaryAutoExportError.diaryUnavailable
            }
        }
        let account = try await cloud.configuredWith(configuration: configuration) { try await $0.userRecordID() }
        guard let accountName = FamilyMember.stableRecordName(account.recordName) else {
            throw DiaryAutoExportError.diaryUnavailable
        }
        try checkAccount(.account(account), stamp: stamp)
        switch location {
        case .local: break
        case let .owned(record):
            // The cache can still hold a different account's private rows.
            try await cloud.privateCloudDatabase.configuredWith(configuration: configuration) { database in
                try await Self.verifyRecord(record, in: database)
            }
        case let .shared(record, shareID):
            try await cloud.sharedCloudDatabase.configuredWith(configuration: configuration) { database in
                guard let share = try await database.record(for: shareID) as? CKShare,
                      let participant = share.currentUserParticipant,
                      participant.acceptanceStatus == .accepted,
                      participant.permission == .readOnly || participant.permission == .readWrite
                else { throw DiaryAutoExportError.diaryUnavailable }
                // CloudKit can redact the account for the current participant.
                // Compare it when supplied, but trust the server's designation.
                if let participantName = FamilyMember
                    .stableRecordName(participant.userIdentity.userRecordID?.recordName),
                   participantName != accountName
                {
                    throw DiaryAutoExportError.diaryUnavailable
                }
                try await Self.verifyRecord(record, in: database)
            }
        }
        return .account(account)
    }

    private nonisolated static func verifyRecord(_ record: CKRecord.ID, in database: CKDatabase) async throws {
        let result = try await database.records(for: [record], desiredKeys: [])[record]
        guard case .success? = result else { throw DiaryAutoExportError.diaryUnavailable }
    }

    private nonisolated static func identity(of record: CKRecord.ID) -> [String] {
        [record.zoneID.ownerName, record.zoneID.zoneName, record.recordName]
    }

    private func safePersistenceError(_ error: any Error) -> DiaryAutoExportError {
        if Task.isCancelled || error is CancellationError {
            return .cancelled
        }
        if let safe = error as? DiaryAutoExportError {
            return safe
        }
        if error is CKError {
            return .diaryUnavailable
        }
        if !UIApplication.shared.isProtectedDataAvailable {
            return .protectedDataUnavailable
        }
        return .diaryUnavailable
    }
}
