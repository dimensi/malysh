import CoreData
import Foundation

struct HealthSyncState: Sendable {
    let version: Int64
    let base: [HealthRecord]
    let local: [HealthRecord]
    let pending: HealthSyncPending?

    init(version: Int64, base: [HealthRecord], local: [HealthRecord], pending: HealthSyncPending? = nil) {
        self.version = version
        self.base = base
        self.local = local
        self.pending = pending
    }
}

struct HealthSyncPending: Codable, Sendable {
    let version: Int64
    let expected: [HealthRecord]
    let records: [HealthRecord]
}

enum HealthStorageError: LocalizedError, Equatable {
    case unavailable, contextChanged, conflict, damagedRecords

    var errorDescription: String? {
        switch self {
        case .unavailable: String(localized: "Локальное здоровье недоступно.")
        case .contextChanged: String(localized: "Дневник изменился. Откройте форму заново.")
        case .conflict: String(localized: "Запись уже изменилась или удалена. Откройте её заново.")
        case .damagedRecords: String(localized: "Некоторые записи здоровья не удалось прочитать.")
        }
    }
}

enum HealthArchiveAccessError: Error {
    case needsAccount, unavailable
}

/// The UI can revoke an outstanding operation without waiting for Core Data's queue.
final class HealthAccess: Sendable {
    let babyID: UUID
    let scope: String
    let promoteLocal: Bool
    let localMode: Bool
    private let valid = NSLock()
    private nonisolated(unsafe) var active = true
    private nonisolated(unsafe) var archiveLocation: String?
    private nonisolated(unsafe) var archiveBlocked: HealthArchiveAccessError?

    init(babyID: UUID, scope: String, promoteLocal: Bool = false, localMode: Bool = false) {
        self.babyID = babyID
        self.scope = scope
        self.promoteLocal = promoteLocal
        self.localMode = localMode
    }

    func invalidate() {
        valid.withLock { active = false }
    }

    func check() throws {
        try valid.withLock {
            guard active else { throw HealthStorageError.contextChanged }
        }
    }

    func setArchiveScope(_ scope: String) throws {
        try valid.withLock {
            guard active else { throw HealthStorageError.contextChanged }
            archiveLocation = scope
            archiveBlocked = nil
        }
    }

    func blockArchive(_ reason: HealthArchiveAccessError) throws {
        try valid.withLock {
            guard active else { throw HealthStorageError.contextChanged }
            archiveBlocked = reason
        }
    }

    func archiveScope() throws -> String {
        try valid.withLock {
            guard active else { throw HealthStorageError.contextChanged }
            if let archiveBlocked {
                throw archiveBlocked
            }
            return archiveLocation ?? (localMode && scope != "local" ? "offline:" + scope : scope)
        }
    }

    func withValidAccess<T>(_ operation: () throws -> T) throws -> T {
        try valid.withLock {
            guard active else { throw HealthStorageError.contextChanged }
            return try operation()
        }
    }
}

actor HealthStorage {
    private nonisolated static let firstBindingLock = NSLock()
    // A private local metadata row, never addressed by a Health Sync channel.
    private static let archiveBindingScope = "__medical_archive_binding__"
    private static let archiveBindingChannel = "pending"
    private static let archiveEraseScope = "__medical_archive_erasure__:"

    private struct PendingArchiveBinding: Codable {
        let owner: String
        let adopted: Bool
    }

    private enum Change {
        case create, update, restore, delete
    }

    enum Write: Sendable {
        case commit(creating: [HealthRecord], updating: [HealthRecord])
        case restore([HealthRecord]), delete(HealthRecord)
    }

    struct Snapshot: Sendable {
        let records: [HealthRecord]
        let hasDamage: Bool
        let scope: String
        let isBound: Bool
    }

    private let inMemory: Bool
    private let testing: Bool
    private let directory: URL?
    let draftDisk: HealthDraftDisk
    private var container: NSPersistentContainer?
    private var context: NSManagedObjectContext?

    init(inMemory: Bool, testing: Bool, directory: URL? = nil) {
        self.inMemory = inMemory
        self.testing = testing
        self.directory = directory
        let root = directory ?? FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first?.appendingPathComponent(testing ? "UITesting" : "", isDirectory: true)
        draftDisk = HealthDraftDisk(directory: inMemory ? nil : root?
            .appendingPathComponent("HealthDrafts", isDirectory: true))
    }

    #if DEBUG
        func closeForTesting() throws {
            context?.performAndWait { context?.reset() }
            if let coordinator = container?.persistentStoreCoordinator {
                for store in coordinator.persistentStores {
                    try coordinator.remove(store)
                }
            }
            context = nil
            container = nil
        }
    #endif

    func read(
        _ access: HealthAccess, beforeFirstBinding: (@Sendable (Bool) throws -> Void)? = nil,
        archiveFirstBinding: (@Sendable (Bool) throws -> Bool)? = nil
    ) throws -> Snapshot {
        try Task.checkCancellation()
        try access.check()
        let load = {
            try self.transaction { context in
                let scope = try Self.resolveScope(access, in: context, beforeFirstBinding: beforeFirstBinding,
                                                  archiveFirstBinding: archiveFirstBinding)
                let rows = try Self.fetchRows(babyID: access.babyID, scope: scope, in: context)
                let records = rows.compactMap { try? Self.decode($0) }
                let bound = try Self.isAccountBound(access.babyID, in: context)
                try Self.save(context, access: access)

                return Snapshot(records: records, hasDamage: rows.count != records.count, scope: scope, isBound: bound)
            }
        }
        if access.promoteLocal, !access.localMode, beforeFirstBinding != nil || archiveFirstBinding != nil {
            return try Self.firstBindingLock.withLock { try load() }
        }
        return try load()
    }

    func readWithDraftBinding(_ access: HealthAccess, archiveRoot: URL) throws -> Snapshot {
        let directory = draftDisk.directory
        return try read(access, beforeFirstBinding: { adopted in
            try HealthDraftDisk.prepareFirstBinding(directory: directory, access: access, adopted: adopted)
        }, archiveFirstBinding: { adopted in
            do {
                return try MedicalArchive.prepareFirstBinding(root: archiveRoot, access: access, adopted: adopted)
            } catch {
                try Task.checkCancellation()
                try access.check()
                return false
            }
        })
    }

    func withDraft<T: Sendable>(_ operation: @Sendable (HealthDraftDisk) throws -> T) rethrows -> T {
        try operation(draftDisk)
    }

    func syncState(channel: String, access: HealthAccess) throws -> HealthSyncState {
        try Task.checkCancellation()
        try access.check()
        return try transaction { context in
            let scope = try Self.resolveScope(access, in: context)
            let rows = try Self.fetchRows(babyID: access.babyID, scope: scope, in: context)
            let local = try Self.syncRecords(rows, babyID: access.babyID)
            let checkpoint = try Self.fetchBase(channel: channel, babyID: access.babyID, scope: scope, in: context)
            let (version, base) = try Self.decodeBase(checkpoint, babyID: access.babyID)
            let pending = try Self.decodePending(checkpoint, after: version, babyID: access.babyID)
            try Self.save(context, access: access)

            return HealthSyncState(version: version, base: base, local: local, pending: pending)
        }
    }

    func markSyncPending(
        channel: String, access: HealthAccess, expected: [HealthRecord], records: [HealthRecord], version: Int64
    ) throws {
        try Task.checkCancellation()
        try access.check()
        try transaction { context in
            let scope = try Self.resolveScope(access, in: context)
            let rows = try Self.fetchRows(babyID: access.babyID, scope: scope, in: context)
            let local = try Self.syncRecords(rows, babyID: access.babyID)
            try Self.checkExpected(expected, current: Dictionary(uniqueKeysWithValues: local.map { ($0.id, $0) }))
            try Self.validateSyncRecords(records, babyID: access.babyID)
            let checkpoint = try Self.fetchBase(channel: channel, babyID: access.babyID, scope: scope, in: context)
            let (baseVersion, _) = try Self.decodeBase(checkpoint, babyID: access.babyID)
            _ = try Self.decodePending(checkpoint, after: baseVersion, babyID: access.babyID)
            guard version > baseVersion else { throw HealthStorageError.conflict }

            let row = checkpoint ?? Self.insertBase(channel: channel, babyID: access.babyID, scope: scope, in: context)
            let pending = HealthSyncPending(version: version, expected: expected, records: records)
            try row.setValue(JSONEncoder().encode(pending), forKey: "pending")
            try Self.save(context, access: access)
        }
    }

    func applySync(
        channel: String, access: HealthAccess, expected: [HealthRecord], records: [HealthRecord], version: Int64,
        remoteBaseline: [HealthRecord]? = nil, draftLocation: (scope: String, bound: Bool)? = nil
    ) throws -> Bool {
        try Task.checkCancellation()
        try access.check()
        return try transaction { context in
            let scope = try Self.resolveScope(access, in: context)
            let rows = try Self.fetchRows(babyID: access.babyID, scope: scope, in: context)
            let local = try Self.syncRecords(rows, babyID: access.babyID)
            let current = Dictionary(uniqueKeysWithValues: local.map { ($0.id, $0) })
            try Self.checkExpected(expected, current: current)
            try Self.validateSyncRecords(records, babyID: access.babyID)
            let baseline = remoteBaseline ?? records
            if let remoteBaseline {
                try Self.validateSyncRecords(remoteBaseline, babyID: access.babyID)
            }
            let checkpoint = try Self.fetchBase(channel: channel, babyID: access.babyID, scope: scope, in: context)
            let (baseVersion, base) = try Self.decodeBase(checkpoint, babyID: access.babyID)
            let next = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
            guard version >= baseVersion else { throw HealthStorageError.conflict }
            if version == baseVersion {
                let indexed = remoteBaseline.map { Dictionary(uniqueKeysWithValues: $0.map { ($0.id, $0) }) } ?? next
                try Self.checkExpected(base, current: indexed)
            }

            let encoder = JSONEncoder()
            for (row, record) in zip(rows, local) {
                if let replacement = next[record.id] {
                    if replacement != record {
                        try row.setValue(encoder.encode(replacement), forKey: "payload")
                    }
                } else {
                    context.delete(row)
                }
            }
            for record in records where current[record.id] == nil {
                let request = Self.rows()
                request.predicate = NSPredicate(format: "id == %@ AND scope == %@",
                                                record.id as NSUUID, scope)
                request.fetchLimit = 1
                guard try context.fetch(request).isEmpty else { throw HealthStorageError.conflict }
                let row = NSEntityDescription.insertNewObject(forEntityName: "HealthRow", into: context)
                row.setValue(record.id, forKey: "id")
                row.setValue(record.babyID, forKey: "babyID")
                row.setValue(scope, forKey: "scope")
                try row.setValue(encoder.encode(record), forKey: "payload")
            }
            if version != baseVersion {
                let row = checkpoint ?? Self.insertBase(
                    channel: channel,
                    babyID: access.babyID,
                    scope: scope,
                    in: context
                )
                row.setValue(version, forKey: "version")
                try row.setValue(encoder.encode(baseline), forKey: "payload")
            }
            if checkpoint?.value(forKey: "pending") != nil {
                checkpoint?.setValue(nil, forKey: "pending")
            }
            try draftDisk.consume(local.filter { next[$0.id] == nil }, location: draftLocation, access: access)
            try Self.save(context, access: access)

            return next != current
        }
    }

    private static func checkExpected(_ expected: [HealthRecord], current: [UUID: HealthRecord]) throws {
        guard expected.count == current.count, Set(expected.map(\.id)).count == expected.count,
              expected.allSatisfy({ current[$0.id] == $0 })
        else { throw HealthStorageError.conflict }
    }

    private static func syncRecords(_ rows: [NSManagedObject], babyID: UUID) throws -> [HealthRecord] {
        do {
            let records = try rows.map(decode)
            try validateSyncRecords(records, babyID: babyID)

            return records
        } catch {
            throw HealthStorageError.damagedRecords
        }
    }

    private static func decodeBase(_ row: NSManagedObject?, babyID: UUID) throws -> (Int64, [HealthRecord]) {
        guard let row else { return (0, []) }
        guard let version = row.value(forKey: "version") as? Int64, version >= 0,
              let payload = row.value(forKey: "payload") as? Data,
              let records = try? JSONDecoder().decode([HealthRecord].self, from: payload),
              version != 0 || records.isEmpty,
              (try? validateSyncRecords(records, babyID: babyID)) != nil
        else { throw HealthStorageError.damagedRecords }

        return (version, records)
    }

    private static func decodePending(
        _ row: NSManagedObject?, after version: Int64, babyID: UUID
    ) throws -> HealthSyncPending? {
        guard let payload = row?.value(forKey: "pending") as? Data else { return nil }
        guard let pending = try? JSONDecoder().decode(HealthSyncPending.self, from: payload),
              pending.version > version,
              (try? validateSyncRecords(pending.expected, babyID: babyID)) != nil,
              (try? validateSyncRecords(pending.records, babyID: babyID)) != nil
        else { throw HealthStorageError.damagedRecords }

        return pending
    }

    private static func validateSyncRecords(_ records: [HealthRecord], babyID: UUID) throws {
        var ids = Set<UUID>()
        var keys = Set<String>()
        for record in records {
            guard record.babyID == babyID, ids.insert(record.id).inserted, HealthBackupValidation.isValid(record),
                  singletonKey(record.body).map({ keys.insert($0).inserted }) != false
            else { throw HealthStorageError.conflict }
        }
    }

    func write(
        _ write: Write, access: HealthAccess, draftLocation: (scope: String, bound: Bool)? = nil
    ) throws -> [HealthRecord] {
        try Task.checkCancellation()
        try access.check()
        return try transaction { context in
            let scope = try Self.resolveScope(access, in: context)
            let changes: [(HealthRecord, Change)] = switch write {
            case let .commit(creating, updating):
                creating.map { ($0, .create) } + updating.map { ($0, .update) }
            case let .restore(batch):
                batch.map { ($0, .restore) }
            case let .delete(record):
                [(record, .delete)]
            }
            guard changes.allSatisfy({ $0.0.babyID == access.babyID }),
                  Set(changes.map(\.0.id)).count == changes.count
            else { throw HealthStorageError.conflict }

            let encoder = JSONEncoder()
            let staged = try changes.compactMap { record, change in
                try Self.stage(record, change: change, scope: scope, context: context, encoder: encoder)
            }
            let changed: [HealthRecord] = if case .delete = write {
                []
            } else {
                staged
            }
            let keys = Set(changed.compactMap { Self.singletonKey($0.body) })
            if !keys.isEmpty {
                let rows = try Self.fetchRows(babyID: access.babyID, scope: scope, in: context)
                try Self.checkSingletons(rows, keys: keys)
            }
            if case .delete = write, let draftLocation {
                try draftDisk.consume(staged, scope: draftLocation.scope, bound: draftLocation.bound, access: access)
            }
            try Self.save(context, access: access)

            return changed
        }
    }

    private static func save(_ context: NSManagedObjectContext, access: HealthAccess) throws {
        try access.check()
        try Task.checkCancellation()
        if context.hasChanges {
            try context.save()
        }
    }

    private static func resolveScope(
        _ access: HealthAccess, in context: NSManagedObjectContext,
        beforeFirstBinding: (@Sendable (Bool) throws -> Void)? = nil,
        archiveFirstBinding: (@Sendable (Bool) throws -> Bool)? = nil
    ) throws -> String {
        guard access.localMode || access.promoteLocal else { return access.scope }
        let bound = try isAccountBound(access.babyID, in: context)
        if access.localMode {
            guard bound else { return "local" }
            // The account-qualified local namespace survives a relaunch without
            // making these rows visible to an unverified or different Apple ID.
            guard access.scope != "local" else { throw HealthStorageError.unavailable }
            let target = "offline:" + access.scope
            try moveRows(babyID: access.babyID, from: access.scope, to: target, in: context)
            return target
        }
        if bound {
            try moveRows(babyID: access.babyID, from: "offline:" + access.scope, to: access.scope, in: context)
        } else {
            let adopted = try adoptUnboundRows(access, in: context)
            try beforeFirstBinding?(adopted)
            if let archiveFirstBinding, try !archiveFirstBinding(adopted) {
                let row = try fetchBase(channel: archiveBindingChannel, babyID: access.babyID,
                                        scope: archiveBindingScope, in: context)
                    ?? insertBase(channel: archiveBindingChannel, babyID: access.babyID,
                                  scope: archiveBindingScope, in: context)
                let pending = PendingArchiveBinding(owner: access.scope, adopted: adopted)
                try row.setValue(JSONEncoder().encode(pending), forKey: "payload")
            }
        }
        return access.scope
    }

    func finishPendingArchiveBinding(_ access: HealthAccess, archiveRoot: URL) throws {
        try Self.firstBindingLock.withLock {
            try transaction { context in
                guard let row = try Self.fetchBase(channel: Self.archiveBindingChannel, babyID: access.babyID,
                                                   scope: Self.archiveBindingScope, in: context)
                else { return }
                guard let data = row.value(forKey: "payload") as? Data,
                      let pending = try? JSONDecoder().decode(PendingArchiveBinding.self, from: data)
                else { throw HealthArchiveAccessError.unavailable }
                guard pending.owner == access.scope else { throw HealthArchiveAccessError.needsAccount }
                guard try MedicalArchive.prepareFirstBinding(
                    root: archiveRoot,
                    access: access,
                    adopted: pending.adopted,
                    requireExisting: true
                )
                else { throw HealthArchiveAccessError.unavailable }
                context.delete(row)
                try Self.save(context, access: access)
            }
        }
    }

    func hasPendingArchiveBinding(_ ids: Set<UUID>) throws -> Bool {
        guard !ids.isEmpty else { return false }
        return try transaction { context in
            let request = Self.bases()
            request.fetchLimit = 1
            request.predicate = NSPredicate(format: "scope == %@ AND channel == %@ AND babyID IN %@",
                                            Self.archiveBindingScope, Self.archiveBindingChannel,
                                            ids.map { $0 as NSUUID })
            return try !context.fetch(request).isEmpty
        }
    }

    func saveArchiveEraseJobs(_ jobs: [MedicalArchiveEraseJob], access: HealthAccess) throws {
        guard !jobs.isEmpty else { return }
        try transaction { context in
            let request = Self.bases()
            let scopes = Set(jobs.map { Self.archiveEraseScope + $0.ownerHash })
            request.predicate = NSPredicate(format: "scope IN %@", Array(scopes))
            var existing = try context.fetch(request).map { row in
                guard let data = row.value(forKey: "payload") as? Data,
                      let job = try? JSONDecoder().decode(MedicalArchiveEraseJob.self, from: data),
                      row.value(forKey: "scope") as? String == Self.archiveEraseScope + job.ownerHash
                else { throw HealthStorageError.damagedRecords }
                return job
            }
            for job in jobs {
                if existing.contains(where: {
                    $0.babyID == job.babyID && $0.ownerHash == job.ownerHash && $0.scopeHash == job.scopeHash
                        && $0.entries == job.entries
                }) {
                    continue
                }
                let scope = Self.archiveEraseScope + job.ownerHash
                guard try Self.fetchBase(channel: job.id.uuidString, babyID: job.babyID,
                                         scope: scope, in: context) == nil
                else { throw HealthStorageError.conflict }
                let row = Self.insertBase(channel: job.id.uuidString, babyID: job.babyID,
                                          scope: scope, in: context)
                try row.setValue(JSONEncoder().encode(job), forKey: "payload")
                existing.append(job)
            }
            try Self.save(context, access: access)
        }
    }

    func archiveEraseJobs(access: HealthAccess) throws -> [MedicalArchiveEraseJob] {
        try access.check()
        return try transaction { context in
            let request = Self.bases()
            let allowed = MedicalArchive.eraseOwnerHashes(scope: access.scope)
            request.predicate = NSPredicate(format: "scope IN %@", allowed.map { Self.archiveEraseScope + $0 })
            let jobs = try context.fetch(request).map { row in
                guard let data = row.value(forKey: "payload") as? Data,
                      let job = try? JSONDecoder().decode(MedicalArchiveEraseJob.self, from: data),
                      job.id.uuidString == row.value(forKey: "channel") as? String,
                      job.babyID == row.value(forKey: "babyID") as? UUID,
                      row.value(forKey: "scope") as? String == Self.archiveEraseScope + job.ownerHash
                else { throw HealthStorageError.damagedRecords }
                return job
            }
            try access.check()
            return jobs.filter { allowed.contains($0.ownerHash) }
        }
    }

    func completeArchiveEraseJob(_ job: MedicalArchiveEraseJob, access: HealthAccess) throws {
        try transaction { context in
            guard let row = try Self.fetchBase(channel: job.id.uuidString, babyID: job.babyID,
                                               scope: Self.archiveEraseScope + job.ownerHash, in: context)
            else { return }
            try Self.validateArchiveEraseJob(job, row: row, access: access)
            context.delete(row)
            try Self.save(context, access: access)
        }
    }

    func validateArchiveEraseJob(_ job: MedicalArchiveEraseJob, access: HealthAccess) throws -> Bool {
        try transaction { context in
            try access.check()
            guard let row = try Self.fetchBase(channel: job.id.uuidString, babyID: job.babyID,
                                               scope: Self.archiveEraseScope + job.ownerHash, in: context)
            else { return false }
            try Self.validateArchiveEraseJob(job, row: row, access: access)
            return true
        }
    }

    private static func validateArchiveEraseJob(
        _ job: MedicalArchiveEraseJob, row: NSManagedObject, access: HealthAccess
    ) throws {
        try access.check()
        guard let data = row.value(forKey: "payload") as? Data,
              let saved = try? JSONDecoder().decode(MedicalArchiveEraseJob.self, from: data)
        else { throw HealthStorageError.conflict }
        guard MedicalArchive.eraseOwnerHashes(scope: access.scope).contains(saved.ownerHash)
        else { throw HealthArchiveAccessError.needsAccount }
        guard saved == job else { throw HealthStorageError.conflict }
    }

    private static func isAccountBound(_ babyID: UUID, in context: NSManagedObjectContext) throws -> Bool {
        let binding = NSFetchRequest<NSManagedObject>(entityName: "HealthAccountBinding")
        binding.predicate = NSPredicate(format: "babyID == %@", babyID as NSUUID)
        binding.fetchLimit = 1
        return try !context.fetch(binding).isEmpty
    }

    private static func adoptUnboundRows(_ access: HealthAccess, in context: NSManagedObjectContext) throws -> Bool {
        let all = try fetchRows(babyID: access.babyID, scope: nil, in: context)
        let scopes: Set<String> = ["local", access.scope]
        let adopted = all.allSatisfy { row in (row.value(forKey: "scope") as? String).map(scopes.contains) == true }
        if adopted {
            try moveRows(babyID: access.babyID, from: "local", to: access.scope, in: context)
        }
        let marker = NSEntityDescription.insertNewObject(forEntityName: "HealthAccountBinding", into: context)
        marker.setValue(access.babyID, forKey: "babyID")
        return adopted
    }

    private static func moveRows(
        babyID: UUID, from source: String, to target: String, in context: NSManagedObjectContext
    ) throws {
        let rows = try fetchRows(babyID: babyID, scope: source, in: context)
        if !rows.isEmpty {
            let existing = try fetchRows(babyID: babyID, scope: target, in: context)
            try checkSingletons(rows + existing)
        }
        let bases = Self.bases()
        bases.predicate = NSPredicate(format: "babyID == %@ AND scope == %@", babyID as NSUUID, source)
        for row in try rows + context.fetch(bases) {
            row.setValue(target, forKey: "scope")
        }
    }

    private static func fetchBase(
        channel: String, babyID: UUID, scope: String, in context: NSManagedObjectContext
    ) throws -> NSManagedObject? {
        let request = bases()
        request.predicate = NSPredicate(format: "babyID == %@ AND scope == %@ AND channel == %@",
                                        babyID as NSUUID, scope, channel)
        request.fetchLimit = 1

        return try context.fetch(request).first
    }

    private static func insertBase(
        channel: String, babyID: UUID, scope: String, in context: NSManagedObjectContext
    ) -> NSManagedObject {
        let row = NSEntityDescription.insertNewObject(forEntityName: "HealthSyncBase", into: context)
        row.setValue(babyID, forKey: "babyID")
        row.setValue(scope, forKey: "scope")
        row.setValue(channel, forKey: "channel")
        row.setValue(Int64(0), forKey: "version")
        row.setValue(Data("[]".utf8), forKey: "payload")

        return row
    }

    private static func fetchRows(
        babyID: UUID, scope: String?, in context: NSManagedObjectContext
    ) throws -> [NSManagedObject] {
        let request = rows()
        if let scope {
            request.predicate = NSPredicate(format: "babyID == %@ AND scope == %@", babyID as NSUUID, scope)
        } else {
            request.predicate = NSPredicate(format: "babyID == %@", babyID as NSUUID)
        }

        return try context.fetch(request)
    }

    private static func singletonKey(_ body: HealthBody) -> String? {
        switch body {
        case let .plan(item): "plan:" + item.key
        case .calendar: "calendar"
        case let .vaccinationCourse(course): "optional-vaccine-course:" + course.direction.rawValue
        default: nil
        }
    }

    private static func checkSingletons(_ rows: [NSManagedObject], keys: Set<String>? = nil) throws {
        var seen: Set<String> = []
        for row in rows {
            guard let record = try? decode(row), let key = singletonKey(record.body),
                  keys?.contains(key) != false else { continue }
            guard seen.insert(key).inserted else { throw HealthStorageError.conflict }
        }
    }

    private static func stage(
        _ record: HealthRecord, change: Change, scope: String, context: NSManagedObjectContext,
        encoder: JSONEncoder
    ) throws -> HealthRecord? {
        let request = rows()
        request.predicate = NSPredicate(format: "id == %@ AND scope == %@",
                                        record.id as NSUUID, scope)
        request.fetchLimit = 1
        let existing = try context.fetch(request).first
        try checkAccess(to: existing, babyID: record.babyID, scope: scope)
        var next = record
        switch change {
        case .create:
            guard existing == nil else { throw HealthStorageError.conflict }
            next.modifiedAt = Date()
        case .update, .delete:
            guard let existing, let current = try? decode(existing),
                  current.revision == record.revision else { throw HealthStorageError.conflict }
            if case .delete = change {
                context.delete(existing)
                return current
            }
            next.createdAt = current.createdAt
            next.modifiedAt = Date()
        case .restore:
            if let existing {
                guard let current = try? decode(existing) else { throw HealthStorageError.conflict }
                next.revision = current.revision
                guard next == current else { throw HealthStorageError.conflict }
                return nil
            }
        }
        next.revision = UUID()
        let row = existing ?? NSEntityDescription.insertNewObject(forEntityName: "HealthRow", into: context)
        row.setValue(next.id, forKey: "id")
        row.setValue(next.babyID, forKey: "babyID")
        row.setValue(scope, forKey: "scope")
        try row.setValue(encoder.encode(next), forKey: "payload")

        return next
    }

    private static func checkAccess(to row: NSManagedObject?, babyID: UUID, scope: String) throws {
        guard let row else { return }
        guard row.value(forKey: "scope") as? String == scope,
              row.value(forKey: "babyID") as? UUID == babyID
        else { throw HealthStorageError.conflict }
    }

    func occupiedDiaries(_ ids: Set<UUID>) throws -> Set<UUID> {
        guard !ids.isEmpty else { return [] }
        return try transaction { context in
            let request = NSFetchRequest<NSDictionary>(entityName: "HealthRow")
            request.resultType = .dictionaryResultType
            request.propertiesToFetch = ["babyID"]
            request.returnsDistinctResults = true
            request.predicate = NSPredicate(format: "babyID IN %@", ids.map { $0 as NSUUID })

            return try Set(context.fetch(request).compactMap { $0["babyID"] as? UUID })
        }
    }

    func unboundLocalDiaries(_ candidates: Set<UUID>, ids: Set<UUID>?) throws -> Set<UUID> {
        let selected = ids.map { candidates.intersection($0) } ?? candidates
        guard !selected.isEmpty else { return [] }
        return try transaction { context in
            try Set(selected.filter { try !Self.isAccountBound($0, in: context) })
        }
    }

    func boundDiaries(_ ids: Set<UUID>?) throws -> Set<UUID> {
        if ids?.isEmpty == true {
            return []
        }
        return try transaction { context in
            let request = NSFetchRequest<NSManagedObject>(entityName: "HealthAccountBinding")
            if let ids {
                request.predicate = NSPredicate(format: "babyID IN %@", ids.map { $0 as NSUUID })
            }
            return try Set(context.fetch(request).compactMap { $0.value(forKey: "babyID") as? UUID })
        }
    }

    @discardableResult
    func purge(
        _ ids: Set<UUID>?, scopes: Set<String>, unboundLocalDiaries: Set<UUID> = []
    ) throws -> [UUID: Set<UUID>] {
        if ids?.isEmpty == true || (scopes.isEmpty && unboundLocalDiaries.isEmpty) {
            return [:]
        }
        return try transaction { context in
            let request = Self.rows()
            var scopePredicates = [NSPredicate(format: "scope IN %@", Array(scopes))]
            let local = try unboundLocalDiaries.filter { try !Self.isAccountBound($0, in: context) }
            if !local.isEmpty {
                scopePredicates.append(NSPredicate(format: "scope == %@ AND babyID IN %@",
                                                   "local", local.map { $0 as NSUUID }))
            }
            var predicates: [NSPredicate] = [NSCompoundPredicate(orPredicateWithSubpredicates: scopePredicates)]
            if let ids {
                predicates.append(NSPredicate(format: "babyID IN %@", ids.map { $0 as NSUUID }))
            }
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
            var removed: [UUID: Set<UUID>] = [:]
            for row in try context.fetch(request) {
                if let babyID = row.value(forKey: "babyID") as? UUID, let id = row.value(forKey: "id") as? UUID {
                    removed[babyID, default: []].insert(id)
                }
                context.delete(row)
            }
            let bases = Self.bases()
            bases.predicate = request.predicate
            for row in try context.fetch(bases) {
                context.delete(row)
            }
            if context.hasChanges {
                try context.save()
            }
            return removed
        }
    }

    private func transaction<T: Sendable>(
        _ operation: @Sendable (NSManagedObjectContext) throws -> T
    ) throws -> T {
        let context = try open()
        return try context.performAndWait {
            defer { context.reset() }
            return try operation(context)
        }
    }

    private func open() throws -> NSManagedObjectContext {
        if let context {
            return context
        }
        let model = Self.model()
        let container = NSPersistentContainer(name: "Health", managedObjectModel: model)
        let coordinator = container.persistentStoreCoordinator
        if inMemory {
            try coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil,
                                               options: nil)
        } else {
            let files = FileManager.default
            var directory: URL = if let configuredDirectory = self.directory {
                configuredDirectory
            } else {
                try files.url(for: .applicationSupportDirectory, in: .userDomainMask,
                              appropriateFor: nil, create: true)
                    .appendingPathComponent(testing ? "UITesting/LocalHealth" : "LocalHealth", isDirectory: true)
            }
            try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                      attributes: [.protectionKey: FileProtectionType
                                          .completeUntilFirstUserAuthentication])
            // Backup exclusion applies to the directory contents, including SQLite sidecars.
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try directory.setResourceValues(values)
            let url = directory.appendingPathComponent("Health.sqlite")
            if files.fileExists(atPath: url.path),
               let metadata = try? NSPersistentStoreCoordinator.metadataForPersistentStore(
                   ofType: NSSQLiteStoreType, at: url, options: Self.sqliteOptions
               ),
               !model.isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata)
            {
                // Health has not shipped yet, so there is no production schema
                // history to migrate; replace an incompatible local development store.
                try? coordinator.destroyPersistentStore(at: url, ofType: NSSQLiteStoreType, options: Self.sqliteOptions)
            }
            try coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: url,
                                               options: Self.sqliteOptions)
        }
        let context = container.newBackgroundContext()
        self.container = container
        self.context = context

        return context
    }

    static var sqliteOptions: [String: NSObject] {
        [
            NSPersistentStoreFileProtectionKey: FileProtectionType.completeUntilFirstUserAuthentication.rawValue
                as NSString,
            NSMigratePersistentStoresAutomaticallyOption: NSNumber(value: true),
            NSInferMappingModelAutomaticallyOption: NSNumber(value: true),
        ]
    }

    private static func rows() -> NSFetchRequest<NSManagedObject> {
        NSFetchRequest(entityName: "HealthRow")
    }

    private static func bases() -> NSFetchRequest<NSManagedObject> {
        NSFetchRequest(entityName: "HealthSyncBase")
    }

    private static func decode(_ row: NSManagedObject) throws -> HealthRecord {
        guard let payload = row.value(forKey: "payload") as? Data else { throw HealthStorageError.damagedRecords }
        let record = try JSONDecoder().decode(HealthRecord.self, from: payload)
        guard record.id == (row.value(forKey: "id") as? UUID),
              record.babyID == (row.value(forKey: "babyID") as? UUID)
        else { throw HealthStorageError.damagedRecords }

        return record
    }

    static func model() -> NSManagedObjectModel {
        let row = NSEntityDescription()
        row.name = "HealthRow"
        row.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
        let rowFields: [(String, NSAttributeType)] = [
            ("id", .UUIDAttributeType), ("babyID", .UUIDAttributeType),
            ("scope", .stringAttributeType), ("payload", .binaryDataAttributeType),
        ]
        row.properties = rowFields.map(attribute)
        row.uniquenessConstraints = [["id", "scope"]]

        let binding = NSEntityDescription()
        binding.name = "HealthAccountBinding"
        binding.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
        let babyID = NSAttributeDescription()
        babyID.name = "babyID"
        babyID.attributeType = .UUIDAttributeType
        babyID.isOptional = false
        binding.properties = [babyID]
        binding.uniquenessConstraints = [["babyID"]]

        let base = NSEntityDescription()
        base.name = "HealthSyncBase"
        base.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
        let baseFields: [(String, NSAttributeType)] = [
            ("babyID", .UUIDAttributeType), ("scope", .stringAttributeType), ("channel", .stringAttributeType),
            ("version", .integer64AttributeType), ("payload", .binaryDataAttributeType),
        ]
        base.properties = baseFields.map(attribute) + [{
            let pending = NSAttributeDescription()
            pending.name = "pending"
            pending.attributeType = .binaryDataAttributeType
            pending.isOptional = true
            return pending
        }()]
        base.uniquenessConstraints = [["babyID", "scope", "channel"]]

        let model = NSManagedObjectModel()
        model.entities = [row, binding, base]
        model.versionIdentifiers = ["HealthV1"]

        return model
    }

    private static func attribute(_ name: String, _ type: NSAttributeType) -> NSAttributeDescription {
        let attribute = NSAttributeDescription()
        attribute.name = name
        attribute.attributeType = type
        attribute.isOptional = false

        return attribute
    }
}
