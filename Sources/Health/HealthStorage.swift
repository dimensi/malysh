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
        case .unavailable: "Локальное здоровье недоступно."
        case .contextChanged: "Дневник изменился. Откройте форму заново."
        case .conflict: "Запись уже изменилась или удалена. Откройте её заново."
        case .damagedRecords: "Некоторые записи здоровья не удалось прочитать."
        }
    }
}

/// The UI can revoke an outstanding operation without waiting for Core Data's queue.
final class HealthAccess: Sendable {
    let babyID: UUID
    let scope: String
    let promoteLocal: Bool
    let localMode: Bool
    private let valid = NSLock()
    private nonisolated(unsafe) var active = true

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
}

actor HealthStorage {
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
    }

    private let inMemory: Bool
    private let testing: Bool
    private let directory: URL?
    private var container: NSPersistentContainer?
    private var context: NSManagedObjectContext?

    init(inMemory: Bool, testing: Bool, directory: URL? = nil) {
        self.inMemory = inMemory
        self.testing = testing
        self.directory = directory
    }

    func read(_ access: HealthAccess) throws -> Snapshot {
        try Task.checkCancellation()
        try access.check()
        return try transaction { context in
            let scope = try Self.resolveScope(access, in: context)
            let rows = try Self.fetchRows(babyID: access.babyID, scope: scope, in: context)
            let records = rows.compactMap { try? Self.decode($0) }
            try Self.save(context, access: access)

            return Snapshot(records: records, hasDamage: rows.count != records.count)
        }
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
        remoteBaseline: [HealthRecord]? = nil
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

    func write(_ write: Write, access: HealthAccess) throws -> [HealthRecord] {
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
            let changed = try changes.compactMap { record, change in
                try Self.stage(record, change: change, scope: scope, context: context, encoder: encoder)
            }
            let keys = Set(changed.compactMap { Self.singletonKey($0.body) })
            if !keys.isEmpty {
                let rows = try Self.fetchRows(babyID: access.babyID, scope: scope, in: context)
                try Self.checkSingletons(rows, keys: keys)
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

    private static func resolveScope(_ access: HealthAccess, in context: NSManagedObjectContext) throws -> String {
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
            try adoptUnboundRows(access, in: context)
        }
        return access.scope
    }

    private static func isAccountBound(_ babyID: UUID, in context: NSManagedObjectContext) throws -> Bool {
        let binding = NSFetchRequest<NSManagedObject>(entityName: "HealthAccountBinding")
        binding.predicate = NSPredicate(format: "babyID == %@", babyID as NSUUID)
        binding.fetchLimit = 1
        return try !context.fetch(binding).isEmpty
    }

    private static func adoptUnboundRows(_ access: HealthAccess, in context: NSManagedObjectContext) throws {
        let all = try fetchRows(babyID: access.babyID, scope: nil, in: context)
        let scopes: Set<String> = ["local", access.scope]
        if all.allSatisfy({ row in (row.value(forKey: "scope") as? String).map(scopes.contains) == true }) {
            try moveRows(babyID: access.babyID, from: "local", to: access.scope, in: context)
        }
        let marker = NSEntityDescription.insertNewObject(forEntityName: "HealthAccountBinding", into: context)
        marker.setValue(access.babyID, forKey: "babyID")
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
                return nil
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
        let model = Self.modelV3()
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
                                      attributes: [.protectionKey: FileProtectionType.complete])
            // Backup exclusion applies to the directory contents, including SQLite sidecars.
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try directory.setResourceValues(values)
            let url = directory.appendingPathComponent("Health.sqlite")
            if files.fileExists(atPath: url.path) {
                try Self.migrate(at: url, to: model, coordinator: coordinator)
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
            NSPersistentStoreFileProtectionKey: FileProtectionType.complete.rawValue as NSString,
            NSMigratePersistentStoresAutomaticallyOption: NSNumber(value: true),
            NSInferMappingModelAutomaticallyOption: NSNumber(value: true),
        ]
    }

    private static func migrate(
        at url: URL, to model: NSManagedObjectModel, coordinator: NSPersistentStoreCoordinator
    ) throws {
        let metadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(
            ofType: NSSQLiteStoreType, at: url, options: sqliteOptions
        )
        guard !model.isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata) else { return }
        let source: NSManagedObjectModel
        if modelV1().isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata) {
            source = modelV1()
        } else if modelV2().isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata) {
            source = modelV2()
        } else {
            throw HealthStorageError.unavailable
        }
        let mapping = try NSMappingModel.inferredMappingModel(forSourceModel: source, destinationModel: model)
        let temporary = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".sqlite")
        defer { try? coordinator.destroyPersistentStore(at: temporary, ofType: NSSQLiteStoreType, options: nil) }
        try NSMigrationManager(sourceModel: source, destinationModel: model).migrateStore(
            from: url, sourceType: NSSQLiteStoreType, options: sqliteOptions,
            with: mapping, toDestinationURL: temporary, destinationType: NSSQLiteStoreType,
            destinationOptions: sqliteOptions
        )
        try coordinator.replacePersistentStore(at: url, destinationOptions: sqliteOptions,
                                               withPersistentStoreFrom: temporary, sourceOptions: sqliteOptions,
                                               ofType: NSSQLiteStoreType)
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

    static func modelV1() -> NSManagedObjectModel {
        let entity = NSEntityDescription()
        entity.name = "HealthRow"
        entity.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
        let fields: [(String, NSAttributeType)] = [
            ("id", .UUIDAttributeType), ("babyID", .UUIDAttributeType),
            ("scope", .stringAttributeType), ("payload", .binaryDataAttributeType),
        ]
        entity.properties = fields.map { name, type in
            let attribute = NSAttributeDescription()
            attribute.name = name
            attribute.attributeType = type
            attribute.isOptional = false
            return attribute
        }
        entity.uniquenessConstraints = [["id"]]
        let binding = NSEntityDescription()
        binding.name = "HealthAccountBinding"
        binding.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
        let babyID = NSAttributeDescription()
        babyID.name = "babyID"
        babyID.attributeType = .UUIDAttributeType
        babyID.isOptional = false
        binding.properties = [babyID]
        binding.uniquenessConstraints = [["babyID"]]
        let model = NSManagedObjectModel()
        model.entities = [entity, binding]
        model.versionIdentifiers = ["HealthV1"]

        return model
    }

    static func modelV2() -> NSManagedObjectModel {
        let model = modelV1()
        let base = NSEntityDescription()
        base.name = "HealthSyncBase"
        base.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
        let fields: [(String, NSAttributeType)] = [
            ("babyID", .UUIDAttributeType), ("scope", .stringAttributeType), ("channel", .stringAttributeType),
            ("version", .integer64AttributeType), ("payload", .binaryDataAttributeType),
        ]
        base.properties = fields.map { name, type in
            let attribute = NSAttributeDescription()
            attribute.name = name
            attribute.attributeType = type
            attribute.isOptional = false
            return attribute
        }
        let pending = NSAttributeDescription()
        pending.name = "pending"
        pending.attributeType = .binaryDataAttributeType
        pending.isOptional = true
        base.properties += [pending]
        base.uniquenessConstraints = [["babyID", "scope", "channel"]]
        model.entities += [base]
        model.versionIdentifiers = ["HealthV2"]

        return model
    }

    static func modelV3() -> NSManagedObjectModel {
        let model = modelV2()
        model.entities.first { $0.name == "HealthRow" }?.uniquenessConstraints = [["id", "scope"]]
        model.versionIdentifiers = ["HealthV3"]

        return model
    }
}
