import CloudKit
import Combine
@preconcurrency import CoreData
import CryptoKit
import Darwin
import Foundation
import OSLog

/// All application access is on the main actor. CloudKit mirroring runs in Core Data.
/// Local history author of the event scalar backfill; DiaryReader advances past
/// its transactions without decoding rows. File scope so the reader queue can
/// reference it: a class static would be main-actor isolated.
let eventScalarBackfillAuthor = "Malysh.backfill"

/// Fingerprints only detached local files. SHM participates in the physical
/// cleanup proof, but not in the logical-content comparison around copying.
private enum StoreFingerprint {
    static let absent = "absent"
    static let empty = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

    static func supportName(for database: String) -> String {
        "." + String(database.dropLast(".sqlite".count)) + "_SUPPORT"
    }

    static var physicalKeys: [String] {
        DiaryStoreOwnership.databaseNames.flatMap { [$0, $0 + "-wal", $0 + "-shm", supportName(for: $0)] }
    }

    static func capture(at directory: URL, physical: Bool) async throws -> [String: String] {
        try await Task.detached(priority: .utility) {
            var result: [String: String] = [:]
            for name in DiaryStoreOwnership.databaseNames {
                let base = directory.appendingPathComponent(name)
                result[name] = try file(at: base)
                let wal = try file(at: directory.appendingPathComponent(name + "-wal"))
                result[name + "-wal"] = !physical && wal == empty ? absent : wal
                if physical {
                    result[name + "-shm"] = try file(at: directory.appendingPathComponent(name + "-shm"))
                }
                let support = supportName(for: name)
                let contents = try directoryContents(at: directory.appendingPathComponent(support))
                result[support] = contents.digest
                if physical {
                    for (path, value) in contents.entries {
                        result[support + "/" + path] = value
                    }
                }
            }
            return result
        }.value
    }

    static func captureSupport(at directory: URL) async throws -> [String: String] {
        try await Task.detached(priority: .utility) {
            try Dictionary(uniqueKeysWithValues: DiaryStoreOwnership.databaseNames.map { name in
                let key = supportName(for: name)
                return try (key, directoryContents(at: directory.appendingPathComponent(key)).digest)
            })
        }.value
    }

    private static func type(at url: URL) throws -> FileAttributeType? {
        do {
            guard let type = try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
            else { throw CocoaError(.fileReadUnknown) }
            return type
        } catch let error as NSError
            where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError
        {
            return nil
        }
    }

    private static func file(at url: URL) throws -> String {
        guard let type = try type(at: url) else { return absent }
        guard type == .typeRegular else { throw CocoaError(.fileReadCorruptFile) }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty {
            hash.update(data: data)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func directoryContents(at directory: URL) throws -> (digest: String, entries: [String: String]) {
        guard let type = try type(at: directory) else { return (absent, [:]) }
        guard type == .typeDirectory else { throw CocoaError(.fileReadCorruptFile) }
        var traversalError: Error?
        guard let enumerator = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: nil, options: [],
            errorHandler: { _, error in traversalError = error; return false }
        ) else { throw CocoaError(.fileReadUnknown) }
        var entries: [(String, URL)] = []
        for case let url as URL in enumerator {
            let path = String(url.path.dropFirst(directory.path.count + 1))
            entries.append((path, url))
        }
        if let traversalError {
            throw traversalError
        }
        var hash = SHA256()
        var fingerprints: [String: String] = [:]
        for (path, url) in entries.sorted(by: { $0.0 < $1.0 }) {
            let entryType = try Self.type(at: url)
            guard entryType == .typeDirectory || entryType == .typeRegular
            else { throw CocoaError(.fileReadCorruptFile) }
            let value = entryType == .typeDirectory ? "directory" : try file(at: url)
            fingerprints[path] = value
            hash.update(data: Data("\(path.utf8.count):\(path):\(value)\n".utf8))
        }
        return ("directory:" + hash.finalize().map { String(format: "%02x", $0) }.joined(), fingerprints)
    }
}

/// A diary event mirrored in CloudKit before this device imported its row.
/// Stop on a partner card can beat the first import, so the intent reads the
/// server record and finishes it in place instead of inserting a local row.
struct RemoteEventRecord {
    let record: CKRecord
    let event: CareEvent
    let database: CKDatabase

    /// Decodes the mirrored payload; the server record of a save conflict
    /// needs the same read before the end is re-applied to it.
    static func event(from record: CKRecord) throws -> CareEvent {
        guard let data = record["CD_payload"] as? Data else { throw CocoaError(.coderReadCorrupt) }
        return try JSONDecoder().decode(CareEvent.self, from: data)
    }
}

@MainActor
final class Persistence {
    static let containerIdentifier = AppConfiguration.cloudKitContainer
    var container: NSPersistentCloudKitContainer {
        guard let activeContainer else { preconditionFailure("The persistence container is unavailable") }
        return activeContainer
    }

    private var activeContainer: NSPersistentCloudKitContainer?
    private(set) var cloudEnabled: Bool
    private(set) var cloudStartupError: Error?
    private(set) var milestoneCloudFallback = false
    private(set) var milestoneCloudOpenedAt: Date?
    private let model: NSManagedObjectModel?
    private let directory: URL
    private var storeDirectory: URL
    private let inMemory: Bool
    private let configureStoreDescription: ((NSPersistentStoreDescription) -> Void)?
    private let parentProfileCache: ParentProfileCache
    private let eventAuthorCache: EventAuthorCache
    private let eventAuthorBackfillCache: EventAuthorBackfillCache
    private let currentUserIdentityCache: CurrentUserIdentityCache
    private(set) var currentUserRecordName: String?
    /// Changes when the confirmed account or local identity cache is invalidated.
    /// It lets an in-flight background author pass detect that its candidates no
    /// longer belong to the current account.
    private(set) var authorBackfillAccountToken = UUID()
    private var currentUserIdentityGeneration = UUID()
    private var currentUserIdentityTask: (token: UUID, task: Task<String?, Never>)?
    private var storeOwnership: DiaryStoreOwnership?
    /// Bind deferred work to the pair, not to the current mirroring preference
    /// or the progress of source cleanup. Neither changes the owner.
    var confirmedStoreOwnership: DiaryStoreOwnership? {
        guard isLoaded else { return nil }
        return inMemory ? .local : storeOwnership?.withSourceDigests(nil).withCloudRequested(nil)
    }

    var hasPendingPairedRecovery: Bool {
        guard !inMemory else { return false }
        let file = pairedRecoveryDirectory
            .appendingPathComponent("pending.json")
        return FileManager.default.fileExists(atPath: file.path)
    }

    var pairedRecoveryDirectory: URL {
        directory.appendingPathComponent(PairedRecoveryJournalStore.directoryName, isDirectory: true)
    }

    var diaryDeletionDirectory: URL {
        directory.appendingPathComponent("DiaryDeletion", isDirectory: true)
    }

    var supportsDurablePairedRecovery: Bool {
        !inMemory
    }

    private var verifiedStoreAccount: String?
    private var verifiedStoreAccountGeneration: UUID?
    private var accountInvalidationTask: Task<Void, Never>?
    var isStoreAccessSuspended: Bool {
        !isLoaded && storeOwnership?.scope == .cloud
    }

    var isStoreAuthorizationUnavailable: Bool {
        guard let owner = storeOwnership, owner.scope == .cloud else { return false }
        guard let verifiedStoreAccount else { return true }
        return verifiedStoreAccountGeneration != currentUserIdentityGeneration
            || !owner.matchesCloud(account: verifiedStoreAccount)
    }

    var hasCloudStoreOwnership: Bool {
        storeOwnership?.scope == .cloud
    }

    var hasDurableCloudRequest: Bool {
        storeOwnership?.cloudRequested == true
    }

    var durableCloudRequest: Bool? {
        storeOwnership?.cloudRequested
    }

    private var confirmedSharedAccess: [URL: DiaryAccessDecision] = [:]
    #if DEBUG
        var sharedAccessOverride: ((NSManagedObjectID) -> DiaryAccessDecision)?
        var beforeCloudPairCommit: (@MainActor (Persistence) async throws -> Void)?
        var afterQuarantinedFileRemoved: (() throws -> Void)?
        var beforeCleanupProofCleared: (() throws -> Void)?
        var beforeStoreOpen: ((Bool) async throws -> Void)?
        var afterFirstStoreCopy: (() throws -> Void)?
        var afterSourceQuarantineMoves: ((URL) throws -> Void)?
        var afterSourceQuarantineMarked: (() throws -> Void)?
        var cloudDeletionRecordIDOverride: ((NSManagedObjectID) -> CKRecord.ID?)?
        var cloudDeletionRecordExistsOverride: ((CKRecord.ID) async throws -> Bool)?
        var cloudDeletionZoneExistsOverride: ((CKRecordZone.ID) async throws -> Bool)?
    #endif
    var shouldCommitCloudSwitch: (() -> Bool)?
    var isCloudSwitchCurrent: (() -> Bool)?
    var storeAccountProvider: @MainActor () async throws -> String = {
        let container = CKContainer(identifier: Persistence.containerIdentifier)
        let status = try await container.accountStatus()
        if status == .noAccount {
            throw Failure.noAccount
        }
        guard status == .available,
              let name = try await FamilyMember.stableRecordName(container.userRecordID().recordName)
        else { throw Failure.accountUnavailable }
        return name
    }

    /// Called on `CKAccountChanged` with the confirmed record name captured
    /// before the identity caches clear, for the partner-card account check.
    var cloudAccountDidChange: ((String?) -> Void)?
    private var accountChangeObserver: AnyCancellable?
    private(set) var isLoaded = false
    private(set) var generation = UUID()
    private(set) var diaryReader: DiaryReader?
    private var attemptedLoad = false
    private var openingStores = false
    private var openingAccountGeneration: UUID?
    private var importingDiary = false
    // The scalar backfill serializes concurrent callers through these fields.
    var eventScalarBackfillRunning = false
    var eventScalarBackfillWaiters: [CheckedContinuation<Void, Never>] = []
    var milestoneOperationRunning = false
    var milestoneOperationWaiters: [CheckedContinuation<Void, Never>] = []

    enum Failure: LocalizedError {
        case missingModel, notLoaded, missingBaby, missingStore, cloudDisabled, diaryChanged
        case diaryAlreadyImported, unknownOwnership, accountUnavailable, noAccount, sourceCleanupPending
        case diarySyncPending, diaryDeletionPartial, diaryDeletionCardsUnconfirmed
        case cloudRollbackFailed(switchError: Error, rollbackError: Error)

        var errorDescription: String? {
            switch self {
            case .missingModel: String(localized: "Не найдена модель базы данных.")
            case .notLoaded: String(localized: "База данных ещё не открыта.")
            case .missingBaby: String(localized: "Профиль ребёнка не найден.")
            case .missingStore: String(localized: "Хранилище недоступно.")
            case .cloudDisabled: String(localized: "Включите iCloud в настройках.")
            case .cloudRollbackFailed:
                String(localized: "Не удалось открыть базу данных после переключения iCloud. Повторите попытку.")
            case .diaryChanged: String(localized: "Список дневников изменился. Проверьте его и повторите действие.")
            case .diaryAlreadyImported: String(localized: "Этот дневник уже импортирован.")
            case .unknownOwnership:
                String(localized: "Не удалось подтвердить принадлежность дневника. Данные сохранены на устройстве.")
            case .accountUnavailable:
                String(localized: "Не удалось подтвердить учётную запись iCloud. Данные сохранены на устройстве.")
            case .noAccount:
                String(localized: "Войдите в iCloud в настройках iPhone.")
            case .sourceCleanupPending:
                String(localized: "Не удалось безопасно завершить переключение хранилища. Данные сохранены.")
            case .diarySyncPending:
                String(localized: "Дождитесь синхронизации iCloud и повторите проверку удаления.")
            case .diaryDeletionPartial:
                String(localized: "Удаление завершено частично. Проверьте оставшиеся данные.")
            case .diaryDeletionCardsUnconfirmed:
                String(
                    localized: "Удаление завершено частично. Новые отправки остановлены. Закрытие прежних карточек не подтверждено."
                )
            }
        }
    }

    init(
        directory: URL? = nil,
        inMemory: Bool = false,
        cloudEnabled: Bool = false,
        configureStoreDescription: ((NSPersistentStoreDescription) -> Void)? = nil
    ) {
        self.cloudEnabled = cloudEnabled && !inMemory
        self.directory = directory ?? NSPersistentContainer.defaultDirectoryURL()
        storeDirectory = self.directory
        self.inMemory = inMemory
        self.configureStoreDescription = configureStoreDescription
        let modelURL = Bundle.main.url(forResource: "Malysh", withExtension: "momd")
        model = modelURL.flatMap(NSManagedObjectModel.init(contentsOf:))
        parentProfileCache = ParentProfileCache(directory: self.directory, inMemory: inMemory)
        eventAuthorCache = EventAuthorCache(directory: self.directory, inMemory: inMemory)
        eventAuthorBackfillCache = EventAuthorBackfillCache(directory: self.directory, inMemory: inMemory)
        currentUserIdentityCache = CurrentUserIdentityCache(directory: self.directory, inMemory: inMemory)
        // Load synchronously so a relaunch restores the identity before any UI read.
        currentUserRecordName = try? currentUserIdentityCache.recordName()
        if let model {
            activeContainer = makeContainer(model: model, cloudEnabled: self.cloudEnabled, allowsMigration: true)
        }
        accountChangeObserver = NotificationCenter.default.publisher(for: .CKAccountChanged)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.handleAccountChanged() }
    }

    /// A live lookup may observe a switch before `.CKAccountChanged`. Never
    /// let a late reply suspend a newer pair, or treat an unknown ID as logout.
    func requireLiveStoreAccount(_ account: String, generation expected: UUID) throws {
        try requireStoreGeneration(expected)
        guard let ownership = confirmedStoreOwnership, ownership.scope == .cloud,
              let name = FamilyMember.stableRecordName(account)
        else { throw Failure.accountUnavailable }
        guard ownership.matchesCloud(account: name) else {
            handleAccountChanged()
            throw Failure.accountUnavailable
        }
    }

    /// Capture the confirmed identity before clearing it, then notify the observer.
    func handleAccountChanged() {
        let confirmedAccount = currentUserRecordName
        verifiedStoreAccount = nil
        invalidateDiaryAccess()
        if storeOwnership?.scope == .cloud {
            // Invalidate reads and writes synchronously; actual store detachment
            // waits for existing readers and is serialized by the caller.
            isLoaded = false
            generation = UUID()
            let previous = accountInvalidationTask
            accountInvalidationTask = Task { [weak self] in
                await previous?.value
                await self?.closeInvalidatedStores()
            }
        }
        try? clearEventAuthorCache()
        clearCurrentUserIdentity()
        cloudAccountDidChange?(confirmedAccount)
    }

    private func makeContainer(
        model: NSManagedObjectModel,
        cloudEnabled: Bool,
        allowsMigration: Bool,
        preflight: Bool = false
    ) -> NSPersistentCloudKitContainer {
        let container = NSPersistentCloudKitContainer(name: "Malysh", managedObjectModel: model)
        container.persistentStoreDescriptions = ["private", "shared"].map { name in
            let description = NSPersistentStoreDescription(url: storeDirectory
                .appendingPathComponent("Malysh-\(name).sqlite"))
            description.type = inMemory ? NSInMemoryStoreType : NSSQLiteStoreType
            description.shouldMigrateStoreAutomatically = allowsMigration
            description.shouldInferMappingModelAutomatically = allowsMigration
            description.setOption(true as NSNumber, forKey: NSPersistentHistoryTrackingKey)
            description.setOption(true as NSNumber, forKey: NSPersistentStoreRemoteChangeNotificationPostOptionKey)
            if cloudEnabled {
                let options = NSPersistentCloudKitContainerOptions(containerIdentifier: Self.containerIdentifier)
                options.databaseScope = name == "private" ? .private : .shared
                description.cloudKitContainerOptions = options
            }
            configureStoreDescription?(description)
            if preflight {
                // Configuration and URL overrides are still validated, but
                // Core Data must not start mirroring before ownership commits.
                description.cloudKitContainerOptions = nil
            }
            description.shouldAddStoreAsynchronously = true
            return description
        }
        container.viewContext.automaticallyMergesChangesFromParent = false
        container.viewContext.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
        container.viewContext.transactionAuthor = "Malysh"
        return container
    }

    func load(cloudRequestOverride: Bool? = nil) async throws {
        await accountInvalidationTask?.value
        guard !openingStores else { throw Failure.notLoaded }
        guard !isLoaded else { return }
        openingStores = true
        openingAccountGeneration = currentUserIdentityGeneration
        defer { finishOpeningStores() }
        if attemptedLoad {
            try await detachStores()
        }
        if !inMemory {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let original = cloudEnabled
            let requested = cloudRequestOverride ?? original
            cloudEnabled = try await authorizeStoreOpen(cloudEnabled: requested, explicit: cloudRequestOverride != nil)
            if original != cloudEnabled {
                activeContainer = nil
            }
        }
        attemptedLoad = true
        let accountGeneration = currentUserIdentityGeneration
        do {
            try await openStores(
                cloudEnabled: cloudEnabled,
                allowsMigration: true,
                accountGeneration: accountGeneration,
                reusePreparedContainer: true
            )
            guard isStoreAccountCurrent(accountGeneration) else { throw Failure.accountUnavailable }
            cloudStartupError = nil
        } catch {
            try await detachStores()
            guard cloudEnabled, isStoreAccountCurrent(accountGeneration) else { throw error }
            cloudStartupError = error
            // Reopen the same files locally; retain CloudKit metadata for a later launch.
            do {
                try await openStores(cloudEnabled: false, allowsMigration: true, accountGeneration: accountGeneration,
                                     milestoneCloudFallback: true)
                guard isStoreAccountCurrent(accountGeneration) else { throw Failure.accountUnavailable }
            } catch {
                try await detachStores()
                throw error
            }
        }
        try await finishStoreLoad(accountGeneration: accountGeneration)
    }

    private func finishStoreLoad(accountGeneration: UUID) async throws {
        do {
            if isLoaded, let model {
                try await cleanupCommittedSource(model: model)
            }
        } catch {
            try? await detachStores()
            throw error
        }
        guard isStoreAccountCurrent(accountGeneration) else {
            try? await detachStores()
            throw Failure.accountUnavailable
        }
    }

    func waitForAccountInvalidation() async {
        await accountInvalidationTask?.value
    }

    func switchCloud(to enabled: Bool, reopen: Bool = false) async throws {
        await accountInvalidationTask?.value
        try await loadBeforeSwitchIfNeeded(to: enabled)
        guard !importingDiary, !hasPendingPairedRecovery || enabled == cloudEnabled else { throw Failure.diaryChanged }
        guard !openingStores else { throw Failure.notLoaded }
        openingStores = true
        openingAccountGeneration = currentUserIdentityGeneration
        defer { finishOpeningStores() }
        let enabled = enabled && !inMemory
        let previousMode = cloudEnabled
        let previousFallback = milestoneCloudFallback
        if try await prepareCloudSwitch(to: enabled) {
            return
        }
        let accountGeneration = currentUserIdentityGeneration
        if isLoaded {
            guard enabled != previousMode || previousFallback || (reopen && !inMemory) else {
                try recordCloudRequestIfCurrent(enabled)
                cloudStartupError = nil
                return
            }
            try await verifyMirroringReconnect(enabled: enabled)
            if container.viewContext.hasChanges {
                try container.viewContext.save()
            }
        }

        do {
            try await detachStores()
            try await openStores(cloudEnabled: enabled, allowsMigration: false, accountGeneration: accountGeneration)
            guard isStoreAccountCurrent(accountGeneration) else { throw Failure.accountUnavailable }
            cloudStartupError = nil
            try recordCloudRequestIfCurrent(enabled)
        } catch {
            let switchError = error
            guard isStoreAccountCurrent(accountGeneration) else {
                try? await detachStores()
                throw switchError
            }
            do {
                try await detachStores()
                try await openStores(
                    cloudEnabled: previousMode, allowsMigration: false, accountGeneration: accountGeneration,
                    milestoneCloudFallback: previousFallback
                )
            } catch {
                try? await detachStores()
                throw Failure.cloudRollbackFailed(switchError: switchError, rollbackError: error)
            }
            throw switchError
        }
    }

    /// The cached identity authorizes this offline session, not a new
    /// mirroring connection. Do not detach on transient failure.
    private func verifyMirroringReconnect(enabled: Bool) async throws {
        guard enabled else { return }
        let currentGeneration = generation
        let current = try await storeAccountProvider()
        try requireLiveStoreAccount(current, generation: currentGeneration)
    }

    private func loadBeforeSwitchIfNeeded(to enabled: Bool) async throws {
        guard !isLoaded, !inMemory else { return }
        try await load(cloudRequestOverride: enabled ? nil : false)
    }

    private func prepareCloudSwitch(to enabled: Bool) async throws -> Bool {
        guard !inMemory else { return false }
        if enabled, storeOwnership?.scope == .local {
            try await switchLocalStoreToCloud()
            return true
        }
        _ = try await authorizeStoreOpen(cloudEnabled: enabled)
        return false
    }

    private func recordCloudRequestIfCurrent(_ enabled: Bool) throws {
        guard isCloudSwitchCurrent?() != false else { return }
        try recordCloudRequest(enabled)
    }

    func recordCloudRequest(_ enabled: Bool) throws {
        guard !hasPendingPairedRecovery, let owner = storeOwnership, owner.scope == .cloud,
              owner.cloudRequested != enabled else { return }
        guard !isStoreAuthorizationUnavailable else {
            throw Failure.accountUnavailable
        }
        let updated = owner.withCloudRequested(enabled)
        try updated.write(in: directory)
        storeOwnership = updated
    }

    /// The local pair remains authoritative until the isolated cloud candidate
    /// has opened and the exact account is verified again. The proof write is
    /// the commit point; a failed candidate is never adopted as local data.
    private func switchLocalStoreToCloud() async throws {
        guard isLoaded, let owner = storeOwnership, owner.scope == .local, let model else {
            throw Failure.notLoaded
        }
        try ensureNoUnprovenCandidates()
        let account = try await verifiedAccountForStore()
        let accountGeneration = currentUserIdentityGeneration
        let source = storeDirectory
        var candidate = DiaryStoreOwnership.cloud(account: account, pairID: UUID())
        let destination = candidate.storeDirectory(in: directory)
        if container.viewContext.hasChanges {
            try container.viewContext.save()
        }
        do {
            try await detachStores()
            // This content snapshot precedes the first physical store copy.
            // Any change during copy, preflight, or account verification aborts.
            let sourceContents = try await captureSourceContents(at: source)
            try await copyStorePair(from: source, to: destination, model: model)
            guard accountGeneration == currentUserIdentityGeneration else { throw Failure.accountUnavailable }
            storeDirectory = destination
            try await openStores(cloudEnabled: true, allowsMigration: false,
                                 accountGeneration: accountGeneration, activate: false, preflight: true)
            #if DEBUG
                try await beforeCloudPairCommit?(self)
            #endif
            try await detachStores()
            let verified = try await storeAccountProvider()
            let candidateSupport = try await StoreFingerprint.captureSupport(at: destination)
            let digests = try await StoreFingerprint.capture(at: source, physical: true)
            let currentContents = try await StoreFingerprint.capture(at: source, physical: false)
            guard sourceContents == currentContents else { throw Failure.diaryChanged }
            try validateCopiedSupport(source: sourceContents, candidate: candidateSupport)
            try validateCloudCommit(account: account, verified: verified, generation: accountGeneration)
            candidate = candidate.withSourceDigests(digests).withCloudRequested(true)
            try candidate.write(in: directory)
            storeOwnership = candidate
        } catch {
            let switchError = error
            do {
                try await detachStores()
                storeOwnership = owner
                storeDirectory = source
                try await openStores(cloudEnabled: false, allowsMigration: false,
                                     accountGeneration: currentUserIdentityGeneration)
            } catch {
                try? await detachStores()
                throw Failure.cloudRollbackFailed(switchError: switchError, rollbackError: error)
            }
            await discardStorePair(at: destination, model: model, removeDirectory: true)
            throw switchError
        }

        // The durable owner now points at the candidate. Never roll back to
        // the old local pair after this point, including when mirroring fails.
        do {
            try await openStores(cloudEnabled: true, allowsMigration: false, accountGeneration: accountGeneration)
            guard isStoreAccountCurrent(accountGeneration) else { throw Failure.accountUnavailable }
            cloudStartupError = nil
        } catch {
            let mirrorError = error
            try await detachStores()
            guard isStoreAccountCurrent(accountGeneration) else { throw mirrorError }
            do {
                try await openStores(cloudEnabled: false, allowsMigration: false,
                                     accountGeneration: accountGeneration, milestoneCloudFallback: true)
            } catch {
                try? await detachStores()
                throw Failure.cloudRollbackFailed(switchError: mirrorError, rollbackError: error)
            }
            cloudStartupError = mirrorError
            try await finishCommittedSourceCleanup(model: model, accountGeneration: accountGeneration)
            throw mirrorError
        }
        try await finishCommittedSourceCleanup(model: model, accountGeneration: accountGeneration)
    }

    private func validateCloudCommit(account: String, verified: String, generation: UUID) throws {
        guard generation == currentUserIdentityGeneration,
              FamilyMember.stableRecordName(verified) == account else { throw Failure.accountUnavailable }
        guard shouldCommitCloudSwitch?() != false else { throw CocoaError(.userCancelled) }
    }

    private func captureSourceContents(at source: URL) async throws -> [String: String] {
        let contents = try await StoreFingerprint.capture(at: source, physical: false)
        guard DiaryStoreOwnership.databaseNames.allSatisfy({ contents[$0] != StoreFingerprint.absent })
        else { throw Failure.missingStore }
        return contents
    }

    private func validateCopiedSupport(source: [String: String], candidate: [String: String]) throws {
        for name in DiaryStoreOwnership.databaseNames {
            let key = StoreFingerprint.supportName(for: name)
            guard source[key] == StoreFingerprint.absent || source[key] == candidate[key]
            else { throw Failure.diaryChanged }
        }
    }

    private func ensureNoUnprovenCandidates() throws {
        let candidates = directory.appendingPathComponent(DiaryStoreOwnership.candidatesDirectory, isDirectory: true)
        guard FileManager.default.fileExists(atPath: candidates.path) else { return }
        guard try FileManager.default.contentsOfDirectory(atPath: candidates.path).isEmpty else {
            throw Failure.sourceCleanupPending
        }
    }

    private func copyStorePair(from source: URL, to destination: URL, model: NSManagedObjectModel) async throws {
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        #if DEBUG
            let afterFirstStoreCopy = afterFirstStoreCopy
        #endif
        try await coordinator.perform {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            for name in DiaryStoreOwnership.databaseNames {
                try coordinator.replacePersistentStore(at: destination.appendingPathComponent(name),
                                                       withPersistentStoreFrom: source.appendingPathComponent(name),
                                                       type: .sqlite)
                #if DEBUG
                    if name == DiaryStoreOwnership.databaseNames.first {
                        try afterFirstStoreCopy?()
                    }
                #endif
            }
        }
    }

    private func discardStorePair(at location: URL, model: NSManagedObjectModel, removeDirectory: Bool) async {
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        do {
            try await coordinator.perform {
                for name in DiaryStoreOwnership.databaseNames {
                    let url = location.appendingPathComponent(name)
                    if FileManager.default.fileExists(atPath: url.path) {
                        try coordinator.destroyPersistentStore(at: url, type: .sqlite)
                    }
                }
                if removeDirectory, FileManager.default.fileExists(atPath: location.path) {
                    try FileManager.default.removeItem(at: location)
                }
            }
        } catch {
            Logger(subsystem: "dev.dimensi.malysh", category: "Persistence")
                .error("Could not discard an inactive store pair: \(error.localizedDescription)")
        }
    }

    private func sourceStoreDigests(at location: URL) async throws -> [String: String] {
        try await StoreFingerprint.capture(at: location, physical: true)
    }

    private func expectedPhysicalDigest(_ expected: [String: String], key: String) throws -> String {
        if let value = expected[key] {
            return value
        }
        throw Failure.sourceCleanupPending
    }

    private func samePhysicalDigest(_ lhs: String?, _ rhs: String?, key: String) -> Bool {
        guard let lhs, let rhs else { return false }
        if lhs == rhs {
            return true
        }
        return key.hasSuffix("-wal")
            && ((lhs == StoreFingerprint.absent && rhs == StoreFingerprint.empty)
                || (lhs == StoreFingerprint.empty && rhs == StoreFingerprint.absent))
    }

    private func cleanupCommittedSource(model _: NSManagedObjectModel) async throws {
        guard var owner = storeOwnership, owner.pairID != nil, let expected = owner.sourceDigests else { return }
        let supports = DiaryStoreOwnership.databaseNames.map(StoreFingerprint.supportName)
        // Earlier proofs did not bind the candidate to the pre-copy source.
        // Preserve every remaining file; the committed pair can still open.
        if supports.allSatisfy({ expected[$0] == nil }) {
            return
        }
        guard supports.allSatisfy({ expected[$0] != nil }) else { throw Failure.sourceCleanupPending }
        let quarantine = owner.storeDirectory(in: directory).appendingPathComponent(
            "CommittedSource",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: quarantine, withIntermediateDirectories: true)
        if owner.sourceQuarantined != true {
            try await quarantineCommittedSource(expected: expected, destination: quarantine)
            guard let latest = storeOwnership, latest.pairID == owner.pairID else { throw Failure.diaryChanged }
            owner = owner.withCloudRequested(latest.cloudRequested).withSourceQuarantined()
            try owner.write(in: directory)
            storeOwnership = owner
            #if DEBUG
                try afterSourceQuarantineMarked?()
            #endif
        }
        // Only this pair's private quarantine is touched after the durable
        // move marker. Missing files mean a previous cleanup already removed
        // them; files subsequently created at the old paths are never touched.
        let currentQuarantine = try await sourceStoreDigests(at: quarantine)
        let removals = try verifiedQuarantineRemovals(expected: expected, current: currentQuarantine)
        for key in removals {
            let url = quarantine.appendingPathComponent(key)
            let isRoot = DiaryStoreOwnership.databaseNames.contains { StoreFingerprint.supportName(for: $0) == key }
            let result = currentQuarantine[key] == "directory" || isRoot ? rmdir(url.path) : unlink(url.path)
            guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            #if DEBUG
                try afterQuarantinedFileRemoved?()
            #endif
        }
        #if DEBUG
            try beforeCleanupProofCleared?()
        #endif
        guard let latest = storeOwnership, latest.pairID == owner.pairID else { throw Failure.diaryChanged }
        let completed = owner.withCloudRequested(latest.cloudRequested).withSourceDigests(nil)
        try completed.write(in: directory)
        storeOwnership = completed
    }

    private func verifiedQuarantineRemovals(expected: [String: String], current: [String: String]) throws -> [String] {
        var removals: [String] = []
        for key in StoreFingerprint.physicalKeys where !key.hasSuffix("_SUPPORT") {
            let fingerprint = try expectedPhysicalDigest(expected, key: key)
            guard let found = current[key],
                  found == StoreFingerprint.absent || samePhysicalDigest(found, fingerprint, key: key)
            else { throw Failure.sourceCleanupPending }
            if !samePhysicalDigest(found, StoreFingerprint.absent, key: key) {
                removals.append(key)
            }
        }
        for name in DiaryStoreOwnership.databaseNames {
            let support = StoreFingerprint.supportName(for: name)
            let fingerprint = try expectedPhysicalDigest(expected, key: support)
            guard let found = current[support] else { throw Failure.sourceCleanupPending }
            if found == StoreFingerprint.absent {
                continue
            }
            guard fingerprint != StoreFingerprint.absent else { throw Failure.sourceCleanupPending }
            let children = current.keys.filter { $0.hasPrefix(support + "/") }
            for child in children {
                guard current[child] == expected[child] else { throw Failure.sourceCleanupPending }
            }
            removals.append(contentsOf: children.sorted { $0.count > $1.count })
            removals.append(support)
        }
        return removals
    }

    private func quarantineCommittedSource(expected: [String: String], destination: URL) async throws {
        let source = try await sourceStoreDigests(at: directory)
        let moved = try await sourceStoreDigests(at: destination)
        for key in StoreFingerprint.physicalKeys {
            let fingerprint = try expectedPhysicalDigest(expected, key: key)
            if samePhysicalDigest(fingerprint, StoreFingerprint.absent, key: key) {
                guard samePhysicalDigest(source[key], StoreFingerprint.absent, key: key),
                      samePhysicalDigest(moved[key], StoreFingerprint.absent, key: key)
                else { throw Failure.sourceCleanupPending }
            } else {
                guard (source[key] == fingerprint && moved[key] == StoreFingerprint.absent)
                    || (source[key] == StoreFingerprint.absent && moved[key] == fingerprint)
                else { throw Failure.sourceCleanupPending }
            }
        }
        for key in StoreFingerprint.physicalKeys {
            let fingerprint = try expectedPhysicalDigest(expected, key: key)
            guard !samePhysicalDigest(fingerprint, StoreFingerprint.absent, key: key),
                  moved[key] == StoreFingerprint.absent else { continue }
            try FileManager.default.moveItem(at: directory.appendingPathComponent(key),
                                             to: destination.appendingPathComponent(key))
        }
        #if DEBUG
            try afterSourceQuarantineMoves?(destination)
        #endif
        let finalSource = try await sourceStoreDigests(at: directory)
        let finalMoved = try await sourceStoreDigests(at: destination)
        for key in StoreFingerprint.physicalKeys {
            let fingerprint = try expectedPhysicalDigest(expected, key: key)
            guard samePhysicalDigest(finalSource[key], StoreFingerprint.absent, key: key),
                  samePhysicalDigest(finalMoved[key], fingerprint, key: key)
            else { throw Failure.sourceCleanupPending }
        }
    }

    private func finishCommittedSourceCleanup(model: NSManagedObjectModel, accountGeneration: UUID) async throws {
        do {
            try await cleanupCommittedSource(model: model)
            guard isStoreAccountCurrent(accountGeneration), isLoaded else { throw Failure.accountUnavailable }
        } catch {
            try? await detachStores()
            throw error
        }
    }

    private func finishOpeningStores() {
        openingStores = false
        openingAccountGeneration = nil
        guard !isLoaded, storeOwnership?.scope == .cloud else { return }
        let previous = accountInvalidationTask
        accountInvalidationTask = Task { [weak self] in
            await previous?.value
            await self?.closeInvalidatedStores()
        }
    }

    private func isStoreAccountCurrent(_ accountGeneration: UUID) -> Bool {
        storeOwnership?.scope != .cloud || currentUserIdentityGeneration == accountGeneration
    }

    private func closeInvalidatedStores() async {
        guard !openingStores, !isLoaded, storeOwnership?.scope == .cloud else { return }
        openingStores = true
        defer { openingStores = false }
        do {
            try await detachStores()
        } catch {
            Logger(subsystem: "dev.dimensi.malysh", category: "Persistence")
                .error("Failed to detach an invalidated store: \(error.localizedDescription)")
        }
    }

    @discardableResult
    func invalidateCloudStoreForConfirmedDenial() -> Bool {
        guard storeOwnership?.scope == .cloud,
              !isStoreAuthorizationUnavailable || openingAccountGeneration == currentUserIdentityGeneration
        else { return false }
        handleAccountChanged()
        return true
    }

    /// Resolve the account before Core Data can attach a mirrored store.
    private func authorizeStoreOpen(cloudEnabled: Bool, explicit: Bool = false) async throws -> Bool {
        let proof = directory.appendingPathComponent(DiaryStoreOwnership.filename)
        let initial: DiaryStoreOwnership = if cloudEnabled, !FileManager.default.fileExists(atPath: proof.path) {
            try await .cloud(account: verifiedAccountForStore())
        } else {
            .local
        }
        let owner = try DiaryStoreOwnership.readOrCreate(in: directory, initial: initial)
        storeOwnership = owner
        if owner.scope == .cloud {
            let current = try await verifiedAccountForStore()
            guard owner.matchesCloud(account: current) else { throw Failure.accountUnavailable }
        }
        storeDirectory = owner.storeDirectory(in: directory)
        return (explicit ? cloudEnabled : owner.cloudRequested ?? cloudEnabled) && owner.scope == .cloud
    }

    private func verifiedAccountForStore() async throws -> String {
        if let verifiedStoreAccount, verifiedStoreAccountGeneration == currentUserIdentityGeneration {
            return verifiedStoreAccount
        }
        let token = currentUserIdentityGeneration
        let account: String
        do {
            account = try await storeAccountProvider()
        } catch Failure.noAccount {
            throw Failure.noAccount
        } catch {
            throw Failure.accountUnavailable
        }
        guard currentUserIdentityGeneration == token,
              let stable = FamilyMember.stableRecordName(account) else { throw Failure.accountUnavailable }
        verifiedStoreAccount = stable
        verifiedStoreAccountGeneration = token
        return stable
    }

    private func openStores(
        cloudEnabled: Bool,
        allowsMigration: Bool,
        accountGeneration: UUID,
        reusePreparedContainer: Bool = false,
        milestoneCloudFallback: Bool = false,
        activate: Bool = true,
        preflight: Bool = false
    ) async throws {
        let start = ContinuousClock.now
        defer {
            Logger(subsystem: "dev.dimensi.malysh", category: "Persistence")
                .debug("Store open duration=\(String(describing: start.duration(to: .now)))")
        }
        guard isStoreAccountCurrent(accountGeneration) else { throw Failure.accountUnavailable }
        #if DEBUG
            try await beforeStoreOpen?(cloudEnabled)
            guard isStoreAccountCurrent(accountGeneration) else { throw Failure.accountUnavailable }
        #endif
        guard let model else { throw Failure.missingModel }
        if activeContainer == nil || !reusePreparedContainer
            || activeContainer?.persistentStoreDescriptions.first?.url?.deletingLastPathComponent()
            .standardizedFileURL.path != storeDirectory.standardizedFileURL.path
        {
            activeContainer = makeContainer(model: model, cloudEnabled: cloudEnabled,
                                            allowsMigration: allowsMigration, preflight: preflight)
        }
        let container = container
        let milestoneCloudOpenedAt = cloudEnabled ? Date() : nil
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let result = StoreLoadResult(continuation: continuation, count: container.persistentStoreDescriptions.count)
            container.loadPersistentStores { _, error in result.record(error) }
        }
        guard isStoreAccountCurrent(accountGeneration) else { throw Failure.accountUnavailable }
        let coordinator = container.persistentStoreCoordinator
        guard coordinator.persistentStores.count == 2 else { throw Failure.missingStore }
        guard activate else { return }
        if let owner = storeOwnership, owner.initializing {
            let completed = owner.withInitializing(false)
            try completed.write(in: directory)
            storeOwnership = completed
        }
        activateOpenedStores(cloudEnabled: cloudEnabled, milestoneCloudFallback: milestoneCloudFallback,
                             milestoneCloudOpenedAt: milestoneCloudOpenedAt)
    }

    private func activateOpenedStores(cloudEnabled: Bool, milestoneCloudFallback: Bool,
                                      milestoneCloudOpenedAt: Date?)
    {
        self.cloudEnabled = cloudEnabled
        self.milestoneCloudFallback = milestoneCloudFallback
        self.milestoneCloudOpenedAt = milestoneCloudOpenedAt
        generation = UUID()
        diaryReader = DiaryReader(container: container, generation: generation, cloudEnabled: cloudEnabled)
        isLoaded = true
    }

    /// Waits until an in-flight scalar pass releases the write slot. Only
    /// `releaseBackfillSlot` resumes the waiters, and every pass exit runs it,
    /// so this cannot deadlock.
    func waitForEventScalarIndex() async {
        while eventScalarBackfillRunning {
            await withCheckedContinuation { eventScalarBackfillWaiters.append($0) }
        }
    }

    private func detachStores() async throws {
        isLoaded = false
        let reader = diaryReader
        diaryReader = nil
        if let reader {
            generation = UUID()
            await reader.invalidate()
        }
        // An in-flight scalar batch must finish before its stores are removed:
        // the pass sees isLoaded == false and stops after the current batch,
        // then releaseBackfillSlot resumes this waiter.
        await waitForEventScalarIndex()
        await waitForMilestoneOperations()
        try autoreleasepool {
            guard let activeContainer else { return }
            activeContainer.viewContext.reset()
            // Detaching a store does not delete its SQLite file or CloudKit records.
            for store in activeContainer.persistentStoreCoordinator.persistentStores {
                try activeContainer.persistentStoreCoordinator.remove(store)
            }
            self.activeContainer = nil
        }
    }

    #if DEBUG
        func closeStoresForTesting() async throws {
            try await detachStores()
        }
    #endif

    var privateStore: NSPersistentStore? {
        guard isLoaded else { return nil }
        return container.persistentStoreCoordinator.persistentStores
            .first { $0.url?.lastPathComponent == "Malysh-private.sqlite" }
    }

    var sharedStore: NSPersistentStore? {
        guard isLoaded else { return nil }
        return container.persistentStoreCoordinator.persistentStores
            .first { $0.url?.lastPathComponent == "Malysh-shared.sqlite" }
    }

    func diaryAccess(babyID: UUID) throws -> DiaryAccessDecision {
        guard isLoaded else { return .unavailable }
        let roots = try diaryRoots(id: babyID)
        guard roots.count <= 1 else { return .resolving }
        guard let root = roots.first else { return .unavailable }
        return diaryAccess(to: root.objectID)
    }

    /// Check permission on the very object that will be read, not a second UUID lookup.
    func readableDiaryRoot(_ id: UUID) throws -> NSManagedObjectID {
        guard let root = try babyObject(id: id)?.objectID, diaryAccess(to: root).canRead else {
            throw Failure.accountUnavailable
        }
        return root
    }

    func diaryAccess(to root: NSManagedObjectID) -> DiaryAccessDecision {
        guard isLoaded, let store = root.persistentStore else { return .unavailable }
        if store == privateStore {
            return store.isReadOnly ? .readOnly : .readWrite
        }
        guard store == sharedStore else { return .unavailable }
        let access = sharedDiaryAccess(root)
        return store.isReadOnly && access.canWrite ? .readOnly : access
    }

    private func sharedDiaryAccess(_ objectID: NSManagedObjectID) -> DiaryAccessDecision {
        #if DEBUG
            if let sharedAccessOverride {
                return sharedAccessOverride(objectID)
            }
        #endif
        let key = objectID.uriRepresentation()
        guard cloudEnabled else {
            return confirmedSharedAccess[key] ?? (cloudStartupError == nil ? .unavailable : .resolving)
        }
        let participant: CKShare.Participant?
        do {
            participant = try container.fetchShares(matching: [objectID])[objectID]?.currentUserParticipant
        } catch {
            confirmedSharedAccess.removeValue(forKey: key)
            return .resolving
        }
        if let access = DiaryAccessDecision.participant(status: participant?.acceptanceStatus,
                                                        permission: participant?.permission)
        {
            if access.canRead {
                confirmedSharedAccess[key] = access
            } else {
                confirmedSharedAccess.removeValue(forKey: key)
            }
            return access
        }
        guard !objectID.isTemporaryID, let storeURL = objectID.persistentStore?.url,
              container.persistentStoreDescriptions.contains(where: {
                  $0.url == storeURL && $0.cloudKitContainerOptions?.databaseScope == .shared
              }),
              container.canUpdateRecord(forManagedObjectWith: objectID)
        else {
            confirmedSharedAccess.removeValue(forKey: key)
            return .resolving
        }
        confirmedSharedAccess[key] = .readWrite
        return .readWrite
    }

    func invalidateDiaryAccess() {
        confirmedSharedAccess.removeAll()
    }

    func requireDiaryWriteAccess(babyID: UUID) throws {
        guard try diaryAccess(babyID: babyID).canWrite else { throw Failure.accountUnavailable }
    }

    func requireStoreGeneration(_ expected: UUID) throws {
        guard isLoaded, generation == expected else { throw Failure.diaryChanged }
    }

    private func canReadDiary(babyID: UUID) throws -> Bool {
        guard isLoaded else { throw Failure.notLoaded }
        guard try babyObject(id: babyID) != nil else { return false }
        guard try diaryAccess(babyID: babyID).canRead else { throw Failure.accountUnavailable }
        return true
    }

    /// The local SQLite stores are created on the first load. Their creation date is
    /// the only pre-existing local evidence of how long this install has been used;
    /// diary contents (which may be imported or synced) are deliberately not used.
    var earliestStoreCreationDate: Date? {
        guard !inMemory else { return nil }
        let names = ["Malysh-private.sqlite", "Malysh-shared.sqlite"]
        return names.compactMap { name in
            let url = directory.appendingPathComponent(name)
            return (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate
        }.min()
    }

    func babies() throws -> [Baby] {
        try objects(entity: "BabyRecord", predicate: nil, sort: "birthDate").compactMap { record in
            guard let id = record.value(forKey: "id") as? UUID else { throw CocoaError(.coderReadCorrupt) }
            guard try diaryAccess(babyID: id).canRead else { return nil }
            return try readBaby(record)
        }
    }

    func hasDiaries() throws -> Bool {
        try !objects(entity: "BabyRecord", predicate: nil, limit: 1).isEmpty
    }

    func baby(id: UUID) throws -> Baby? {
        guard try canReadDiary(babyID: id) else { return nil }
        return try babyObject(id: id).map(readBaby)
    }

    private func readBaby(_ record: NSManagedObject) throws -> Baby {
        var value: Baby = try decode(record)
        value.birthMeasurementsCompleted = record.value(forKey: "birthMeasurementsCompleted") as? Bool == true
        value.parentProfiles = try ParentProfile.merging(
            value.parentProfiles, parentProfileCache.profiles(babyID: value.id)
        )
        return value
    }

    func reconcileParentProfiles(_ incoming: Baby) throws -> Baby {
        guard let record = try babyObject(id: incoming.id) else { return incoming }
        var latest: Baby = try decode(record)
        latest.birthMeasurementsCompleted = record.value(forKey: "birthMeasurementsCompleted") as? Bool == true
        let profiles = try ParentProfile.merging(latest.parentProfiles, parentProfileCache.profiles(babyID: latest.id))
        let access = try diaryAccess(babyID: incoming.id)
        guard access.canRead else { throw Failure.accountUnavailable }
        if profiles != latest.parentProfiles, access.canWrite {
            latest.parentProfiles = profiles
            try transaction { try record.setValue(JSONEncoder().encode(latest), forKey: "payload") }
        }
        try parentProfileCache.remember(babyID: latest.id, profiles: profiles)
        var displayed = incoming
        displayed.parentProfiles = profiles
        return displayed
    }

    func retainEventAuthors(babyIDs: Set<UUID>) {
        try? eventAuthorCache.retain(babyIDs: babyIDs)
    }

    /// Uses only local share metadata and a durable last-known-current-user cache.
    func currentEventAuthor(babyID: UUID) throws -> EventAuthor? {
        guard let record = try babyObject(id: babyID) else { throw Failure.missingBaby }
        let baby = try readBaby(record)
        let share = (try? container.fetchShares(matching: [record.objectID]))?[record.objectID]
        if privateStore != nil, record.objectID.persistentStore == privateStore {
            let profile = baby.parentProfiles["owner"]
            let name = FamilyMember.displayName(share?.owner.userIdentity.nameComponents)
            return EventAuthor(id: "owner", nameSnapshot: profile?.name ?? name, role: profile?.role)
        }
        let participant = share?.currentUserParticipant
        // The current participant's own share can hide their record name behind
        // CKCurrentUserDefaultName; the locally confirmed identity completes it.
        let recordName = participant
            .flatMap { FamilyMember.stableRecordName($0.userIdentity.userRecordID?.recordName) }
            ?? currentUserRecordName
        if let recordName {
            let id = "user-\(recordName)"
            let profile = baby.parentProfiles[id]
            let name = participant.flatMap { FamilyMember.displayName($0.userIdentity.nameComponents) }
            let author = EventAuthor(id: id, nameSnapshot: profile?.name ?? name, role: profile?.role)
            try? eventAuthorCache.remember(author, babyID: babyID)
            return author
        }
        // A shared store never proves the owner is the person using this device.
        guard let cached = try? eventAuthorCache.author(babyID: babyID),
              cached.id.hasPrefix("user-") else { return nil }
        let profile = baby.parentProfiles[cached.id]
        return EventAuthor(
            id: cached.id,
            nameSnapshot: profile?.name ?? cached.nameSnapshot,
            role: profile?.role ?? cached.role
        )
    }

    func clearEventAuthorCache() throws {
        try eventAuthorCache.clear()
    }

    func authorBackfillAttempts() -> [UUID: EventAuthorBackfillAttempt] {
        eventAuthorBackfillCache.attempts()
    }

    func rememberAuthorBackfillAttempts(_ attempts: [EventAuthorBackfillAttempt]) {
        try? eventAuthorBackfillCache.remember(attempts)
    }

    func removeAuthorBackfillAttempts(eventIDs: Set<UUID>) {
        try? eventAuthorBackfillCache.remove(eventIDs: eventIDs)
    }

    func retainAuthorBackfillAttempts(babyIDs: Set<UUID>) {
        try? eventAuthorBackfillCache.retain(babyIDs: babyIDs)
    }

    func clearAuthorBackfillCache() {
        try? eventAuthorBackfillCache.clear()
    }

    func removeAuthorBackfillMissingOrigins() {
        try? eventAuthorBackfillCache.removeMissingOrigins()
    }

    /// Resolves the current user's CloudKit record name. With `force` the cached
    /// identity is re-verified against CloudKit; a failed forced check returns nil
    /// without erasing the cached value. Concurrent callers share one fetch.
    @discardableResult
    func resolveCurrentUserRecordName(force: Bool = false) async -> String? {
        if let currentUserRecordName, !force,
           storeOwnership?.scope != .cloud || storeOwnership?.account == currentUserRecordName
        {
            return currentUserRecordName
        }
        let token: UUID
        let task: Task<String?, Never>
        if let inFlight = currentUserIdentityTask {
            token = inFlight.token
            task = inFlight.task
        } else {
            token = UUID()
            task = Task { await fetchCurrentUserRecordName() }
            currentUserIdentityTask = (token, task)
        }
        let value = await task.value
        // Do not clear a slot that a newer task already occupies.
        if let inFlight = currentUserIdentityTask, inFlight.token == token {
            currentUserIdentityTask = nil
        }

        return force ? value : value ?? currentUserRecordName
    }

    private func fetchCurrentUserRecordName() async -> String? {
        let generation = currentUserIdentityGeneration
        do {
            let recordID = try await CKContainer(identifier: Self.containerIdentifier).userRecordID()
            guard !Task.isCancelled, generation == currentUserIdentityGeneration,
                  let stable = FamilyMember.stableRecordName(recordID.recordName),
                  rememberCurrentUserRecordName(stable) else { return nil }
            return stable
        } catch {
            // Offline or signed out: keep the last confirmed identity.
            return nil
        }
    }

    /// Internal: seeds a confirmed identity from tests or after a successful fetch.
    @discardableResult
    func rememberCurrentUserRecordName(_ recordName: String) -> Bool {
        guard let stable = FamilyMember.stableRecordName(recordName) else { return false }
        if storeOwnership?.scope == .cloud, storeOwnership?.account != stable {
            handleAccountChanged()
            return false
        }
        if currentUserRecordName != stable {
            // A different confirmed account must not reuse the previous account's
            // participant cache or unresolved legacy-author outcomes.
            try? eventAuthorCache.clear()
            clearAuthorBackfillCache()
            authorBackfillAccountToken = UUID()
        }
        currentUserRecordName = stable
        try? currentUserIdentityCache.remember(stable)
        return true
    }

    func clearCurrentUserIdentity() {
        if storeOwnership?.scope == .cloud, isLoaded {
            handleAccountChanged()
            return
        }
        verifiedStoreAccount = nil
        verifiedStoreAccountGeneration = nil
        // Invalidate the generation first so an in-flight fetch cannot write a
        // stale record name back after the caches are cleared.
        currentUserIdentityGeneration = UUID()
        currentUserIdentityTask?.task.cancel()
        currentUserIdentityTask = nil
        currentUserRecordName = nil
        try? currentUserIdentityCache.clear()
        clearAuthorBackfillCache()
        authorBackfillAccountToken = UUID()
    }

    func events(babyID: UUID) throws -> [CareEvent] {
        guard try canReadDiary(babyID: babyID) else { return [] }
        return try eventRecords(babyID: babyID).map { try decode($0) }
    }

    /// Indexed active-timer lookup: unrelated payload rows are never decoded.
    /// One fetch covers both index states, so a row cannot slip between the
    /// legacy and indexed predicates while the backfill commits. Rows written
    /// before V6 carry no scalars and are included until it completes; the
    /// decoded payload stays authoritative in case a scalar ever diverges.
    func activeEvents(babyID: UUID, kinds: [EventKind] = [.breast, .sleep]) throws -> [CareEvent] {
        guard !kinds.isEmpty, try canReadDiary(babyID: babyID) else { return [] }
        let rows = try objects(
            entity: "EventRecord",
            predicate: NSPredicate(format: "babyID == %@ AND (kind == nil OR (kind IN %@ AND endAt == nil))",
                                   babyID as NSUUID, kinds.map(\.rawValue))
        )

        return try rows.map { try decode($0) as CareEvent }
            .filter { $0.end == nil && kinds.contains($0.kind) }
    }

    func hasActiveEvent(babyID: UUID, kind: EventKind) throws -> Bool {
        try !activeEvents(babyID: babyID, kinds: [kind]).isEmpty
    }

    func event(id: UUID, babyID: UUID) throws -> CareEvent? {
        guard try canReadDiary(babyID: babyID) else { return nil }
        return try objects(
            entity: "EventRecord",
            predicate: NSPredicate(format: "id == %@ AND babyID == %@", id as NSUUID, babyID as NSUUID),
            sort: "start",
            limit: 1
        ).first.map { try decode($0) }
    }

    func requireRemoteDiaryTarget(babyID: UUID, generation: UUID, rootURI: URL) throws {
        try requireStoreGeneration(generation)
        guard try babyObject(id: babyID)?.objectID.uriRepresentation() == rootURI
        else { throw Failure.diaryChanged }
    }

    /// Direct CloudKit actions need a fresh identity, not the cached account
    /// that originally opened the pair. Keep the target stable across the await.
    func requireRemoteDiaryAccess(babyID: UUID, generation expected: UUID, rootURI: URL) async throws {
        try requireRemoteDiaryTarget(babyID: babyID, generation: expected, rootURI: rootURI)
        guard cloudEnabled, let ownership = confirmedStoreOwnership, ownership.scope == .cloud,
              try diaryAccess(babyID: babyID).canWrite
        else { throw Failure.accountUnavailable }
        let accountGeneration = currentUserIdentityGeneration
        let account = try await storeAccountProvider()
        try requireLiveStoreAccount(account, generation: expected)
        try requireRemoteDiaryTarget(babyID: babyID, generation: expected, rootURI: rootURI)
        guard cloudEnabled, confirmedStoreOwnership == ownership, currentUserIdentityGeneration == accountGeneration,
              try diaryAccess(babyID: babyID).canWrite
        else { throw Failure.accountUnavailable }
    }

    /// Reads a mirrored event straight from CloudKit when the local import has
    /// not delivered its row yet. The diary's share resolves the database and
    /// zone matching its store; Core Data does not guarantee UUID string case,
    /// so an empty query retries with the lowercased spelling.
    func remoteEventRecord(id: UUID, babyID: UUID, validate: () throws -> Void) async throws -> RemoteEventRecord? {
        let generation = generation
        guard isLoaded, let rootURI = try babyObject(id: babyID)?.objectID.uriRepresentation()
        else { throw Failure.missingBaby }
        try await requireRemoteDiaryAccess(babyID: babyID, generation: generation, rootURI: rootURI)
        try validate()
        guard let baby = try babyObject(id: babyID), let store = baby.objectID.persistentStore else {
            throw Failure.missingStore
        }
        // A partner timer requires an existing share. Do not create or update
        // a share as a side effect of resolving a background Stop.
        guard let share = try container.fetchShares(matching: [baby.objectID])[baby.objectID]
        else { throw Failure.accountUnavailable }
        let cloud = CKContainer(identifier: Self.containerIdentifier)
        let database = store == privateStore ? cloud.privateCloudDatabase : cloud.sharedCloudDatabase
        func matching(_ idString: String) async throws -> [CKRecord] {
            let query = CKQuery(
                recordType: "CD_EventRecord",
                predicate: NSPredicate(format: "CD_id == %@", idString)
            )
            let (results, _) = try await database.records(matching: query, inZoneWith: share.recordID.zoneID)
            try validate()
            try await requireRemoteDiaryAccess(babyID: babyID, generation: generation, rootURI: rootURI)
            try validate()
            return results.compactMap { try? $0.1.get() }
        }
        var records = try await matching(id.uuidString)
        if records.isEmpty {
            records = try await matching(id.uuidString.lowercased())
        }
        for record in records {
            guard let event = try? RemoteEventRecord.event(from: record),
                  event.id == id, event.babyID == babyID
            else { continue }
            return RemoteEventRecord(record: record, event: event, database: database)
        }
        return nil
    }

    private func eventRecords(babyID: UUID) throws -> [NSManagedObject] {
        try objects(
            entity: "EventRecord",
            predicate: NSPredicate(format: "babyID == %@", babyID as NSUUID),
            sort: "start"
        )
    }

    func measurements(babyID: UUID) throws -> [ChildMeasurement] {
        guard try canReadDiary(babyID: babyID) else { return [] }
        return try objects(
            entity: "MeasurementRecord",
            predicate: NSPredicate(format: "babyID == %@", babyID as NSUUID)
        )
        .map { try decode($0) as ChildMeasurement }.sorted(by: ChildMeasurement.newestFirst)
    }

    func measurement(id: UUID) throws -> ChildMeasurement? {
        guard let record = try objects(entity: "MeasurementRecord",
                                       predicate: NSPredicate(format: "id == %@", id as NSUUID), limit: 1).first
        else { return nil }
        guard let babyID = record.value(forKey: "babyID") as? UUID, try canReadDiary(babyID: babyID)
        else { throw Failure.accountUnavailable }
        return try decode(record)
    }

    /// Each measurement is its own CloudKit record. Saving replaces its complete payload;
    /// concurrent edits of the same measurement use Core Data's object-trump policy.
    func saveMeasurement(_ measurement: ChildMeasurement) throws {
        try requireDiaryWriteAccess(babyID: measurement.babyID)
        try transaction {
            guard let baby = try babyObject(id: measurement.babyID) else { throw Failure.missingBaby }
            let existing = try objects(entity: "MeasurementRecord",
                                       predicate: NSPredicate(format: "id == %@", measurement.id as NSUUID)).first
            try writeMeasurement(measurement, baby: baby, existing: existing)
        }
    }

    private func writeMeasurement(_ measurement: ChildMeasurement, baby: NSManagedObject,
                                  existing: NSManagedObject? = nil) throws
    {
        try measurement.validate()
        let object = try existing ?? insert(entity: "MeasurementRecord", store: baby.objectID.persistentStore)
        guard object.objectID.isTemporaryID || object.objectID.persistentStore == baby.objectID.persistentStore
        else { throw Failure.missingStore }
        try Self.writeMeasurementFields(measurement, to: object, baby: baby)
    }

    private nonisolated static func writeMeasurementFields(
        _ measurement: ChildMeasurement, to object: NSManagedObject, baby: NSManagedObject
    ) throws {
        object.setValue(measurement.id, forKey: "id")
        object.setValue(measurement.babyID, forKey: "babyID")
        object.setValue(measurement.measuredAt, forKey: "measuredAt")
        object.setValue(measurement.modifiedAt, forKey: "modifiedAt")
        try object.setValue(JSONEncoder().encode(measurement), forKey: "payload")
        object.setValue(baby, forKey: "baby")
    }

    func deleteMeasurement(id: UUID) throws {
        try transaction {
            let records = try objects(
                entity: "MeasurementRecord",
                predicate: NSPredicate(format: "id == %@", id as NSUUID)
            )
            try requireWriteAccess(for: records)
            for object in records {
                container.viewContext.delete(object)
            }
        }
    }

    func photos(babyID: UUID) throws -> [BabyPhoto] {
        guard try canReadDiary(babyID: babyID) else { return [] }
        return try objects(entity: "PhotoRecord", predicate: NSPredicate(format: "babyID == %@", babyID as NSUUID))
            .map { try decode($0) as BabyPhoto }.sorted(by: BabyPhoto.newestFirst)
    }

    func photoData(id: UUID, thumbnail: Bool = false) throws -> Data? {
        guard let record = try objects(entity: "PhotoRecord",
                                       predicate: NSPredicate(format: "id == %@", id as NSUUID)).first
        else { return nil }
        guard let babyID = record.value(forKey: "babyID") as? UUID, try canReadDiary(babyID: babyID)
        else { throw Failure.accountUnavailable }
        return record.value(forKey: thumbnail ? "thumbnailData" : "imageData") as? Data
    }

    func photoData(id: UUID, babyID: UUID, expectedRootURI: URL, thumbnail: Bool = false) throws -> Data? {
        guard let baby = try babyObject(id: babyID), baby.objectID.uriRepresentation() == expectedRootURI,
              try canReadDiary(babyID: babyID) else { throw Failure.diaryChanged }
        let records = try objects(entity: "PhotoRecord", predicate: NSPredicate(
            format: "id == %@ AND baby == %@", id as NSUUID, baby
        ))
        guard records.count == 1 else { return nil }
        return records[0].value(forKey: thumbnail ? "thumbnailData" : "imageData") as? Data
    }

    @discardableResult
    func requirePhotoWriteAccess(babyID: UUID) throws -> NSManagedObject {
        guard let baby = try babyObject(id: babyID) else { throw Failure.missingBaby }
        let access = try diaryAccess(babyID: babyID)
        if access == .unavailable || access == .resolving {
            throw PhotoFailure.sharedDiaryUnavailable
        }
        guard access.canWrite else { throw PhotoFailure.diaryReadOnly }
        return baby
    }

    func savePhoto(_ photo: BabyPhoto, imageData: Data, thumbnailData: Data, expectedRootURI: URL? = nil) throws {
        try transaction {
            let baby = try requirePhotoWriteAccess(babyID: photo.babyID)
            if let expectedRootURI, baby.objectID.uriRepresentation() != expectedRootURI {
                throw Failure.diaryChanged
            }
            let object = try photoObject(for: photo, baby: baby, create: true)
            if expectedRootURI != nil,
               (object.value(forKey: "baby") as? NSManagedObject)?.objectID != baby.objectID
            {
                throw Failure.diaryChanged
            }
            try Self.writePhotoFields(photo, to: object)
            object.setValue(imageData, forKey: "imageData")
            object.setValue(thumbnailData, forKey: "thumbnailData")
        }
    }

    func updatePhoto(_ photo: BabyPhoto) throws {
        try requireDiaryWriteAccess(babyID: photo.babyID)
        try transaction {
            guard let baby = try babyObject(id: photo.babyID) else { throw Failure.missingBaby }
            let object = try photoObject(for: photo, baby: baby, create: false)
            try Self.writePhotoFields(photo, to: object)
        }
    }

    func deletePhoto(id: UUID) throws {
        try transaction {
            let records = try objects(entity: "PhotoRecord", predicate: NSPredicate(format: "id == %@", id as NSUUID))
            try requireWriteAccess(for: records)
            for object in records {
                container.viewContext.delete(object)
            }
        }
    }

    private func photoObject(for photo: BabyPhoto, baby: NSManagedObject, create: Bool) throws -> NSManagedObject {
        let existing = try objects(entity: "PhotoRecord",
                                   predicate: NSPredicate(format: "id == %@", photo.id as NSUUID)).first
        if let existing {
            guard existing.value(forKey: "babyID") as? UUID == photo.babyID,
                  existing.objectID.persistentStore == baby.objectID.persistentStore else { throw Failure.missingStore }
            return existing
        }
        guard create else { throw CocoaError(.validationMissingMandatoryProperty) }
        let object = try insert(entity: "PhotoRecord", store: baby.objectID.persistentStore)
        object.setValue(baby, forKey: "baby")
        return object
    }

    private nonisolated static func writePhotoFields(_ photo: BabyPhoto, to object: NSManagedObject) throws {
        object.setValue(photo.id, forKey: "id")
        object.setValue(photo.babyID, forKey: "babyID")
        object.setValue(photo.capturedAt, forKey: "capturedAt")
        try object.setValue(JSONEncoder().encode(photo), forKey: "payload")
    }

    @discardableResult
    func saveBaby(_ baby: Baby) throws -> [String: ParentProfile] {
        if try babyObject(id: baby.id) != nil {
            try requireDiaryWriteAccess(babyID: baby.id)
        }
        var mergedProfiles = baby.parentProfiles
        try transaction {
            let object = try babyObject(id: baby.id) ?? insert(entity: "BabyRecord", store: privateStore)
            mergedProfiles = try writeBaby(baby, to: object)
        }
        try? parentProfileCache.remember(babyID: baby.id, profiles: mergedProfiles)
        return mergedProfiles
    }

    /// An empty array completes onboarding by skipping it. A nil array only saves the profile.
    func saveChildProfile(_ baby: Baby, initialMeasurements: [ChildMeasurement]?) throws {
        try requireDiaryWriteAccess(babyID: baby.id)
        try transaction {
            guard let object = try babyObject(id: baby.id) else { throw Failure.missingBaby }
            _ = try writeBaby(baby, to: object)
            if let initialMeasurements {
                guard object.value(forKey: "birthMeasurementsCompleted") as? Bool != true
                else { throw ChildProfileError.conflict }
                guard initialMeasurements.isEmpty || baby.birthDateConfirmed
                else { throw ChildProfileError.missingConfirmedBirthday }
                object.setValue(true, forKey: "birthMeasurementsCompleted")
                for measurement in initialMeasurements {
                    guard measurement.babyID == baby.id else { throw Failure.missingBaby }
                    try writeMeasurement(measurement, baby: object)
                }
            }
        }
    }

    private func writeBaby(_ baby: Baby, to object: NSManagedObject) throws -> [String: ParentProfile] {
        let stored: Baby? = object.value(forKey: "payload") == nil ? nil : try decode(object)
        let cached = try parentProfileCache.profiles(babyID: baby.id)
        var merged = baby
        // Completion is a separate CloudKit field. Ordinary payload writes never change it.
        merged.birthMeasurementsCompleted = false
        merged.parentProfiles = ParentProfile.merging(
            ParentProfile.merging(stored?.parentProfiles ?? [:], cached), baby.parentProfiles
        )
        object.setValue(baby.id, forKey: "id")
        object.setValue(baby.name, forKey: "name")
        object.setValue(baby.birthDate, forKey: "birthDate")
        if stored != merged {
            try object.setValue(JSONEncoder().encode(merged), forKey: "payload")
        }
        return merged.parentProfiles
    }

    func replaceableDiaryObjectID(_ id: UUID) throws -> NSManagedObjectID {
        guard let privateStore, let root = try babyObject(id: id),
              root.objectID.persistentStore == privateStore,
              try container.fetchShares(matching: [root.objectID])[root.objectID] == nil
        else { throw Failure.diaryChanged }
        return root.objectID
    }

    func importDiary(_ snapshot: DiarySnapshot, replacing target: UUID? = nil) async throws -> (Baby, [BabyPhoto]) {
        guard !openingStores, !importingDiary else { throw Failure.diaryChanged }
        guard let storeID = privateStore?.identifier else { throw Failure.missingStore }
        try Task.checkCancellation()

        importingDiary = true
        defer { importingDiary = false }

        let targetObjectID = try target.map { try replaceableDiaryObjectID($0) }
        let container = container
        let context = container.newBackgroundContext()
        let result = try await context.perform {
            defer {
                if context.hasChanges {
                    context.rollback()
                }
            }
            guard let store = context.persistentStoreCoordinator?.persistentStores.first(where: {
                $0.identifier == storeID
            }) else { throw Failure.missingStore }
            let existing = NSFetchRequest<NSManagedObjectID>(entityName: "BabyRecord")
            existing.resultType = .managedObjectIDResultType
            existing.predicate = NSPredicate(format: "id == %@", snapshot.baby.id as NSUUID)
            existing.fetchLimit = 1
            guard try context.fetch(existing).isEmpty else { throw Failure.diaryAlreadyImported }

            context.transactionAuthor = "Malysh.import"
            func insert(_ entity: String) -> NSManagedObject {
                let object = NSEntityDescription.insertNewObject(forEntityName: entity, into: context)
                context.assign(object, to: store)
                return object
            }

            let root = insert("BabyRecord")
            var baby = snapshot.baby
            var photos: [BabyPhoto] = []
            if let target, let targetObjectID {
                (baby.pinnedPhotoID, photos) = try Self.stageDiaryReplacement(
                    (target, targetObjectID), newID: baby.id, root: root, store: store, context: context
                )
            }

            root.setValue(baby.id, forKey: "id")
            root.setValue(baby.name, forKey: "name")
            root.setValue(baby.birthDate, forKey: "birthDate")
            root.setValue(baby.birthMeasurementsCompleted, forKey: "birthMeasurementsCompleted")
            baby.birthMeasurementsCompleted = false
            try root.setValue(JSONEncoder().encode(baby), forKey: "payload")

            for event in snapshot.events {
                try Self.writeEventFields(event, to: insert("EventRecord"), baby: root)
            }
            for measurement in snapshot.measurements {
                try Self.writeMeasurementFields(measurement, to: insert("MeasurementRecord"), baby: root)
            }
            if let targetObjectID,
               try container.fetchShares(matching: [targetObjectID])[targetObjectID] != nil
            {
                throw Failure.diaryChanged
            }
            try context.save()
            baby.birthMeasurementsCompleted = snapshot.baby.birthMeasurementsCompleted
            return (baby, photos)
        }
        if let target {
            forgetDiaryCaches(ids: [target])
        }
        return result
    }

    private nonisolated static func stageDiaryReplacement(
        _ target: (id: UUID, objectID: NSManagedObjectID), newID: UUID, root: NSManagedObject,
        store: NSPersistentStore, context: NSManagedObjectContext
    ) throws -> (UUID?, [BabyPhoto]) {
        let oldRoot = try context.existingObject(with: target.objectID)
        guard oldRoot.value(forKey: "id") as? UUID == target.id else { throw Failure.diaryChanged }

        func rows(_ entity: String) throws -> [NSManagedObject] {
            let request = NSFetchRequest<NSManagedObject>(entityName: entity)
            request.affectedStores = [store]
            // The scalar also matches legacy records without a relationship.
            request.predicate = NSPredicate(format: "babyID == %@ OR baby == %@", target.id as NSUUID, oldRoot)
            return try context.fetch(request)
        }
        let pinnedID: UUID? = try decode(oldRoot, as: Baby.self).pinnedPhotoID
        let photos = try rows("PhotoRecord").map { object in
            var photo = try decode(object, as: BabyPhoto.self)
            photo.babyID = newID
            try writePhotoFields(photo, to: object)
            object.setValue(root, forKey: "baby")
            return photo
        }
        for entity in ["EventRecord", "MeasurementRecord", "MilestoneRecord"] {
            for record in try rows(entity) {
                context.delete(record)
            }
        }
        context.delete(oldRoot)
        return (pinnedID, photos)
    }

    func saveEvent(_ event: CareEvent, transactionAuthor: String? = nil, replacing original: CareEvent? = nil) throws {
        guard isLoaded else { throw Failure.notLoaded }
        try requireDiaryWriteAccess(babyID: event.babyID)
        let context = container.viewContext
        let previousAuthor = context.transactionAuthor
        let previousMergePolicy = context.mergePolicy
        if let transactionAuthor {
            context.transactionAuthor = transactionAuthor
        }
        if original != nil {
            context.mergePolicy = NSErrorMergePolicy
        }
        defer {
            context.transactionAuthor = previousAuthor
            if original != nil {
                context.mergePolicy = previousMergePolicy
            }
        }
        do {
            try performEventWrite(event, original: original)
        } catch let error as NSError where original != nil && isEventSaveConflict(error) {
            // A background writer (mirroring touch, scalar repair, author backfill)
            // can move the row version after the fetch while the payload still
            // matches the verified editor copy. Refresh only the touched rows (a
            // Watch command can register a whole diary here) and retry once; a
            // real imported change then fails the equality check and stays a
            // conflict. Without `original` there is no snapshot to re-check: no retry.
            if let baby = try? babyObject(id: event.babyID) {
                context.refresh(baby, mergeChanges: false)
            }
            let staleRows = (try? objects(entity: "EventRecord",
                                          predicate: NSPredicate(format: "id == %@", event.id as NSUUID))) ?? []
            for row in staleRows {
                context.refresh(row, mergeChanges: false)
            }
            do {
                try performEventWrite(event, original: original)
            } catch let retryError as NSError where isEventSaveConflict(retryError) {
                throw ChildProfileError.conflict
            }
        }
        try? eventAuthorBackfillCache.remove(eventIDs: [event.id])
    }

    private func isEventSaveConflict(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == NSCocoaErrorDomain
            && (error.code == NSPersistentStoreSaveConflictsError || error.code == NSManagedObjectMergeError)
    }

    private func performEventWrite(_ event: CareEvent, original: CareEvent?) throws {
        try transaction {
            guard let baby = try babyObject(id: event.babyID) else { throw Failure.missingBaby }
            let existing = try objects(
                entity: "EventRecord",
                predicate: NSPredicate(format: "id == %@", event.id as NSUUID)
            ).first
            if let original {
                guard let existing, try decode(existing) == original else { throw ChildProfileError.conflict }
            }
            let object = try existing ?? insert(entity: "EventRecord", store: baby.objectID.persistentStore)
            guard object.objectID.isTemporaryID || object.objectID.persistentStore == baby.objectID.persistentStore
            else { throw Failure.missingStore }
            try Self.writeEventFields(event, to: object, baby: baby)
        }
    }

    private nonisolated static func writeEventFields(
        _ event: CareEvent, to object: NSManagedObject, baby: NSManagedObject
    ) throws {
        object.setValue(1, forKey: "schemaVersion")
        object.setValue(event.id, forKey: "id")
        object.setValue(event.babyID, forKey: "babyID")
        object.setValue(event.start, forKey: "start")
        object.setValue(event.modifiedAt, forKey: "modifiedAt")
        // Scalars are derived in the same transaction as the payload, which stays authoritative.
        let scalars = event.scalarFields
        object.setValue(scalars.kind, forKey: "kind")
        object.setValue(scalars.endAt, forKey: "endAt")
        try object.setValue(JSONEncoder().encode(event), forKey: "payload")
        object.setValue(baby, forKey: "baby")
    }

    func deleteBabyAndEvents(ids: Set<UUID>) throws {
        guard !ids.isEmpty else { return }
        try transaction {
            guard let privateStore else { throw Failure.missingStore }
            let babies = try ids.flatMap { id in
                try objects(entity: "BabyRecord", predicate: NSPredicate(format: "id == %@", id as NSUUID))
            }
            // Validate the complete batch before making any changes.
            for baby in babies {
                let value: Baby = try decode(baby)
                guard baby.objectID.persistentStore == privateStore, value.name == Baby.legacyStarterName,
                      value.explicitlyCreated != true
                else {
                    throw Failure.missingBaby
                }
            }
            for baby in babies {
                guard let id = baby.value(forKey: "id") as? UUID else { throw Failure.missingBaby }
                let events = try objects(
                    entity: "EventRecord",
                    predicate: NSPredicate(format: "babyID == %@", id as NSUUID)
                )
                for event in events where event.objectID.persistentStore == privateStore {
                    container.viewContext.delete(event)
                }
                container.viewContext.delete(baby)
            }
        }
        try parentProfileCache.forget(babyIDs: ids)
        try? eventAuthorCache.forget(babyIDs: ids)
        try? eventAuthorBackfillCache.forget(babyIDs: ids)
    }

    func isInvitedDiary(id: UUID) -> Bool {
        guard let sharedStore, let record = try? babyObject(id: id) else { return false }
        return record.objectID.persistentStore == sharedStore
    }

    /// Captures the physical root rather than treating a reused diary UUID as
    /// authority to delete whatever happens to have that UUID after a retry.
    func localDeletionTarget(id: UUID, healthScopes: Set<String> = []) throws -> DiaryDeletionJournal.Target {
        guard !cloudEnabled, let baby = try babyObject(id: id),
              baby.objectID.persistentStore == privateStore else { throw Failure.diaryChanged }
        try requireDiaryWriteAccess(babyID: id)
        guard try container.fetchShares(matching: [baby.objectID])[baby.objectID] == nil else {
            throw Failure.cloudDisabled
        }
        return DiaryDeletionJournal.Target(
            diaryID: id, scope: .local, rootURI: baby.objectID.uriRepresentation(),
            localHealthScopes: healthScopes.sorted(), localHealthCleanup: healthScopes.isEmpty ? .notRequired : .pending
        )
    }

    func observeLocalDeletionTarget(_ target: DiaryDeletionJournal.Target) throws
        -> DiaryDeletionJournal.TargetObservation
    {
        guard isLoaded, !cloudEnabled, target.scope == .local, let id = target.diaryID,
              let uri = target.rootURI else { throw Failure.diaryChanged }
        guard let current = try babyObject(id: id) else { return .targetAbsent }
        guard current.objectID.persistentStore == privateStore,
              current.objectID.uriRepresentation() == uri else { throw Failure.diaryChanged }
        return .sameTargetPresent
    }

    func removeLocalDeletionTarget(_ target: DiaryDeletionJournal.Target) throws {
        guard let id = target.diaryID,
              try observeLocalDeletionTarget(target) == .sameTargetPresent,
              let store = privateStore, let baby = try babyObject(id: id),
              try container.fetchShares(matching: [baby.objectID])[baby.objectID] == nil
        else {
            throw Failure.diaryChanged
        }
        try requireDiaryWriteAccess(babyID: id)
        try transaction { try deleteDiaryRecords(babyID: id, in: store) }
        forgetDiaryCaches(ids: [id])
    }

    /// An unshared cloud root lives in Core Data's common private zone. Delete
    /// only its records in one local transaction; mirroring sends those deletes.
    func cloudDeletionRecordID(for objectID: NSManagedObjectID) -> CKRecord.ID? {
        #if DEBUG
            if let cloudDeletionRecordIDOverride {
                return cloudDeletionRecordIDOverride(objectID)
            }
        #endif
        return container.recordID(for: objectID)
    }

    func cloudDeletionRootIsUnique(_ id: UUID, objectID: NSManagedObjectID) throws -> Bool {
        let roots = try objects(entity: "BabyRecord", predicate: NSPredicate(format: "id == %@", id as NSUUID))
        return roots.count == 1 && roots.first?.objectID == objectID
    }

    func cloudDeletionHasReplacement(_ target: DiaryDeletionJournal.Target) throws -> Bool {
        guard let id = target.diaryID, let uri = target.rootURI else { throw Failure.diaryChanged }
        return try objects(entity: "BabyRecord", predicate: NSPredicate(format: "id == %@", id as NSUUID))
            .contains { $0.objectID.uriRepresentation() != uri }
    }

    /// UUID may already belong to a replacement. Test absence of the captured
    /// Core Data root, never absence of every root with that UUID.
    func cloudDeletionOriginalRootExists(_ target: DiaryDeletionJournal.Target) throws -> Bool {
        guard let id = target.diaryID, let uri = target.rootURI,
              let objectID = container.persistentStoreCoordinator.managedObjectID(forURIRepresentation: uri),
              [.privateCloudRoot, .privateCloud, .sharedCloud].contains(target.scope),
              let expectedStore = target.scope == .sharedCloud ? sharedStore : privateStore,
              objectID.persistentStore == expectedStore else { throw Failure.diaryChanged }
        let roots = try objects(entity: "BabyRecord", predicate: NSPredicate(format: "SELF == %@", objectID))
        guard roots.count <= 1 else { throw Failure.diaryChanged }
        guard let root = roots.first else { return false }
        guard root.value(forKey: "id") as? UUID == id else { throw Failure.diaryChanged }
        return true
    }

    func observeCloudPrivateRootDeletionTarget(_ target: DiaryDeletionJournal.Target) throws
        -> DiaryDeletionJournal.TargetObservation
    {
        guard isLoaded, cloudEnabled, confirmedStoreOwnership?.scope == .cloud,
              target.scope == .privateCloudRoot, let id = target.diaryID, let uri = target.rootURI,
              let objectID = container.persistentStoreCoordinator.managedObjectID(forURIRepresentation: uri),
              objectID.persistentStore == privateStore else { throw Failure.diaryChanged }
        let roots = try objects(entity: "BabyRecord", predicate: NSPredicate(format: "SELF == %@", objectID))
        guard !roots.isEmpty else { return .targetAbsent }
        guard roots.count == 1, let root = roots.first,
              root.value(forKey: "id") as? UUID == id,
              let record = cloudDeletionRecordID(for: root.objectID),
              record.recordName == target.rootRecordName, record.zoneID.zoneName == target.zoneName,
              record.zoneID.ownerName == target.zoneOwner,
              try container.fetchShares(matching: [root.objectID])[root.objectID] == nil
        else { throw Failure.diaryChanged }
        return .sameTargetPresent
    }

    func removeCloudPrivateRootDeletionTarget(_ target: DiaryDeletionJournal.Target) throws {
        guard let id = target.diaryID,
              try observeCloudPrivateRootDeletionTarget(target) == .sameTargetPresent,
              let uri = target.rootURI,
              let objectID = container.persistentStoreCoordinator.managedObjectID(forURIRepresentation: uri),
              let store = privateStore else { throw Failure.diaryChanged }
        try requireDiaryWriteAccess(babyID: id)
        try transaction {
            let roots = try objects(entity: "BabyRecord", predicate: NSPredicate(format: "id == %@", id as NSUUID))
            guard roots.count == 1, let root = roots.first, root.objectID == objectID,
                  try observeCloudPrivateRootDeletionTarget(target) == .sameTargetPresent
            else { throw Failure.diaryChanged }
            // UUID-only legacy children cannot be attributed safely when a
            // root is replaced or imported concurrently.
            for entity in ["EventRecord", "MeasurementRecord", "PhotoRecord", "MilestoneRecord"] {
                let records = try objects(entity: entity, predicate: NSPredicate(format: "babyID == %@", id as NSUUID))
                guard !records.contains(where: {
                    $0.objectID.persistentStore == store && $0.value(forKey: "baby") == nil
                })
                else { throw Failure.diaryChanged }
            }
            container.viewContext.delete(root)
        }
    }

    func removeDiary(id: UUID, invited: Bool) async throws {
        // Cloud targets require the exact durable deletion journal.
        guard !cloudEnabled else { throw Failure.diaryChanged }
        let expectedGeneration = generation
        try requireStoreGeneration(expectedGeneration)
        guard let baby = try babyObject(id: id) else { return }
        guard let store = baby.objectID.persistentStore,
              store == (invited ? sharedStore : privateStore) else { throw Failure.diaryChanged }
        let share = try container.fetchShares(matching: [baby.objectID])[baby.objectID]
        if let share {
            guard cloudEnabled else { throw Failure.cloudDisabled }
            try await purgeDiaryZone(share.recordID.zoneID, in: store)
            try requireStoreGeneration(expectedGeneration)
        } else {
            guard !invited else { throw cloudEnabled ? Failure.diaryChanged : Failure.cloudDisabled }
            try transaction { try deleteDiaryRecords(babyID: id, in: store) }
        }
        forgetDiaryCaches(ids: [id])
    }

    private func deleteDiaryRecords(babyID: UUID?, in store: NSPersistentStore) throws {
        // The foreign key also finds legacy records without a Core Data relationship.
        for entity in ["EventRecord", "MeasurementRecord", "PhotoRecord", "MilestoneRecord", "BabyRecord"] {
            let key = entity == "BabyRecord" ? "id" : "babyID"
            let predicate = babyID.map { NSPredicate(format: "%K == %@", key, $0 as NSUUID) }
            for record in try objects(entity: entity, predicate: predicate)
                where record.objectID.persistentStore == store
            {
                container.viewContext.delete(record)
            }
        }
    }

    private func forgetDiaryCaches(ids: Set<UUID>) {
        try? parentProfileCache.forget(babyIDs: ids)
        try? eventAuthorCache.forget(babyIDs: ids)
        try? eventAuthorBackfillCache.forget(babyIDs: ids)
    }

    func forgetConfirmedDeletedDiary(_ id: UUID) {
        forgetDiaryCaches(ids: [id])
    }

    func deleteEvent(id: UUID, transactionAuthor: String? = nil) throws {
        guard isLoaded else { throw Failure.notLoaded }
        let context = container.viewContext
        let previousAuthor = context.transactionAuthor
        if let transactionAuthor {
            context.transactionAuthor = transactionAuthor
        }
        defer { context.transactionAuthor = previousAuthor }
        try transaction {
            let records = try objects(entity: "EventRecord", predicate: NSPredicate(format: "id == %@", id as NSUUID))
            try requireWriteAccess(for: records)
            for object in records {
                container.viewContext.delete(object)
            }
        }
        try? eventAuthorBackfillCache.remove(eventIDs: [id])
    }

    private func requireWriteAccess(for records: [NSManagedObject]) throws {
        for record in records {
            guard let babyID = record.value(forKey: "babyID") as? UUID else { throw Failure.missingBaby }
            try requireDiaryWriteAccess(babyID: babyID)
        }
    }

    func babyObject(id: UUID) throws -> NSManagedObject? {
        let roots = try diaryRoots(id: id)
        // Ambiguity must not look like absence to callers creating or deleting a root.
        guard roots.count <= 1 else { throw Failure.diaryChanged }
        return roots.first
    }

    private func diaryRoots(id: UUID) throws -> [NSManagedObject] {
        try objects(entity: "BabyRecord", predicate: NSPredicate(format: "id == %@", id as NSUUID), limit: 2)
    }

    private func objects(entity: String, predicate: NSPredicate?, sort: String? = nil, limit: Int = 0) throws
        -> [NSManagedObject]
    {
        guard isLoaded else { throw Failure.notLoaded }
        let request = NSFetchRequest<NSManagedObject>(entityName: entity)
        request.predicate = predicate
        request.shouldRefreshRefetchedObjects = true
        request.fetchLimit = limit
        if let sort {
            request.sortDescriptors = [NSSortDescriptor(key: sort, ascending: true)]
        }
        return try container.viewContext.fetch(request)
    }

    private func insert(entity: String, store: NSPersistentStore?) throws -> NSManagedObject {
        guard let store else { throw Failure.missingStore }
        let object = NSEntityDescription.insertNewObject(forEntityName: entity, into: container.viewContext)
        container.viewContext.assign(object, to: store)
        return object
    }

    private func decode<T: Decodable>(_ object: NSManagedObject) throws -> T {
        try Self.decode(object, as: T.self)
    }

    private nonisolated static func decode<T: Decodable>(_ object: NSManagedObject, as _: T.Type) throws -> T {
        guard let data = object.value(forKey: "payload") as? Data else {
            throw CocoaError(.coderReadCorrupt)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func transaction(_ body: () throws -> Void) throws {
        guard isLoaded else { throw Failure.notLoaded }
        do {
            try body()
            if container.viewContext.hasChanges {
                try container.viewContext.save()
            }
        } catch {
            container.viewContext.rollback()
            throw error
        }
    }
}

/// Core Data may invoke load callbacks on its own queue.
private final class StoreLoadResult: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var remaining: Int
    private var failure: Error?

    init(continuation: CheckedContinuation<Void, Error>, count: Int) {
        self.continuation = continuation
        remaining = count
    }

    func record(_ error: Error?) {
        let completion = lock.withLock { () -> (CheckedContinuation<Void, Error>, Result<Void, Error>)? in
            guard let continuation else { return nil }
            if failure == nil {
                failure = error
            }
            remaining -= 1
            // Wait for the other description even on error so rollback can safely detach it.
            guard remaining == 0 else { return nil }
            self.continuation = nil
            return (continuation, failure.map { .failure($0) } ?? .success(()))
        }
        if let (continuation, result) = completion {
            continuation.resume(with: result)
        }
    }
}
