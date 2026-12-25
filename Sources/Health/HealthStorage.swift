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

/// The UI can revoke an outstanding operation without waiting for Core Data's queue.
final class HealthAccess: Sendable {
    let babyID: UUID
    let rootURI: URL?
    let scope: String
    let promoteLocal: Bool
    let localMode: Bool
    let writable: Bool
    private let valid = NSLock()
    private nonisolated(unsafe) var active = true

    init(babyID: UUID, scope: String, promoteLocal: Bool = false, localMode: Bool = false,
         writable: Bool = true, rootURI: URL? = nil)
    {
        self.babyID = babyID
        self.rootURI = rootURI
        self.scope = scope
        self.promoteLocal = promoteLocal
        self.localMode = localMode
        self.writable = writable
    }

    func invalidate() {
        valid.withLock { active = false }
    }

    func check() throws {
        try valid.withLock {
            guard active else { throw HealthStorageError.contextChanged }
        }
    }

    func checkWritable() throws {
        try valid.withLock {
            guard active, writable else { throw HealthStorageError.contextChanged }
        }
    }

    /// A revoked access cannot commit a first binding after invalidation
    /// returns. The lock covers the actual Core Data save, not just a check.
    func whileValid<T>(_ operation: () throws -> T) throws -> T {
        try valid.withLock {
            guard active else { throw HealthStorageError.contextChanged }
            return try operation()
        }
    }
}

struct HealthCalendarVisitIdentity: Sendable {
    let access: HealthAccess
    let scope: String
    let visitID: UUID
    let incarnation: UUID
}

/// Identifies one recovery without storing a backup key or medical records.
struct HealthRecoveryReceipt: Sendable {
    let operationID: UUID
    let babyID: UUID
    let ownership: Data
}

actor HealthStorage {
    private nonisolated static let firstBindingLock = NSLock()
    private nonisolated static let transactionLock = NSLock()
    private enum Change {
        case create, update, restore, delete
    }

    enum Write: Sendable {
        case commit(creating: [HealthRecord], updating: [HealthRecord])
        case restore([HealthRecord]), delete(HealthRecord)
        case pairedRestore([HealthRecord], HealthRecoveryReceipt)
    }

    struct Snapshot: Sendable {
        let records: [HealthRecord]
        let hasDamage: Bool
        let scope: String
        let isBound: Bool
    }

    enum CalendarWrite: Sendable {
        case copied
        case unlink
        case select(HealthCalendarIntegrationStore.Event, HealthCalendarIntegrationStore.Visit)
    }

    struct CalendarTimeCommit: Sendable {
        let record: HealthRecord
        let savedLink: Bool
    }

    struct CalendarTimeRequest: Sendable {
        let event: HealthCalendarIntegrationStore.Event
        let link: HealthCalendarIntegrationStore.Link
        let identity: HealthCalendarVisitIdentity
        let expectedRevision: UUID?
    }

    private let inMemory: Bool
    private let testing: Bool
    private let directory: URL?
    private let calendarDirectory: URL
    private let validateCalendarEvent: @Sendable (HealthCalendarIntegrationStore.Event) throws -> Void
    let draftDisk: HealthDraftDisk
    private var container: NSPersistentContainer?
    private var context: NSManagedObjectContext?

    init(
        inMemory: Bool, testing: Bool, directory: URL? = nil,
        validateCalendarEvent: @escaping @Sendable (HealthCalendarIntegrationStore.Event) throws
            -> Void = HealthCalendarIntegrationStore.validateCurrent
    ) {
        self.inMemory = inMemory
        self.testing = testing
        self.directory = directory
        self.validateCalendarEvent = validateCalendarEvent
        let root = directory ?? (inMemory
            ? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            : FileManager.default.urls(
                for: .applicationSupportDirectory, in: .userDomainMask
            ).first?.appendingPathComponent(testing ? "UITesting" : "", isDirectory: true))
        calendarDirectory = (root ?? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
            .appendingPathComponent("HealthCalendarIntegration", isDirectory: true)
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
        _ access: HealthAccess, beforeFirstBinding: (@Sendable (Bool) throws -> Void)? = nil
    ) throws -> Snapshot {
        try Task.checkCancellation()
        try access.check()
        let calendarDirectory = calendarDirectory
        let load = {
            try self.transaction { context in
                let scope = try Self.resolveScope(access, in: context, beforeFirstBinding: beforeFirstBinding)
                let rows = try Self.fetchRows(babyID: access.babyID, scope: scope, in: context)
                let records = rows.compactMap { try? Self.decode($0) }
                let bound = try Self.isAccountBound(access.babyID, in: context)
                try Self.save(context, access: access)
                Self.reconcileCalendarFiles(in: context, directory: calendarDirectory)

                return Snapshot(records: records, hasDamage: rows.count != records.count, scope: scope, isBound: bound)
            }
        }
        if access.promoteLocal, !access.localMode, beforeFirstBinding != nil {
            return try Self.firstBindingLock.withLock { try load() }
        }
        return try load()
    }

    func readWithDraftBinding(_ access: HealthAccess) throws -> Snapshot {
        let directory = draftDisk.directory
        return try read(access) { adopted in
            try HealthDraftDisk.prepareFirstBinding(directory: directory, access: access, adopted: adopted)
        }
    }

    func calendarVisitIdentity(_ expected: HealthRecord, access: HealthAccess) throws -> HealthCalendarVisitIdentity {
        try Task.checkCancellation()
        try access.check()
        return try transaction { context in
            let scope = try Self.resolveScope(access, in: context)
            let rows = try Self.fetchRows(babyID: access.babyID, scope: scope, in: context)
            guard expected.babyID == access.babyID,
                  let row = rows.first(where: { $0.value(forKey: "id") as? UUID == expected.id }),
                  let record = try? Self.decode(row), record == expected,
                  case .visit = record.body
            else { throw HealthStorageError.conflict }
            let incarnation: UUID
            if let stored = row.value(forKey: "calendarIncarnation") as? UUID {
                incarnation = stored
            } else {
                incarnation = UUID()
                row.setValue(incarnation, forKey: "calendarIncarnation")
            }
            try Self.save(context, access: access)
            return HealthCalendarVisitIdentity(access: access, scope: scope, visitID: expected.id,
                                               incarnation: incarnation)
        }
    }

    func calendarRecord(_ identity: HealthCalendarVisitIdentity) throws -> HealthCalendarIntegrationStore.Record {
        try identity.access.check()
        let directory = calendarDirectory
        return try transaction { context in
            _ = try Self.calendarVisitRow(identity, in: context)
            let record = try Self.readCalendarRecord(identity.incarnation, directory: directory)
            try identity.access.check()
            return record
        }
    }

    func writeCalendar(
        _ write: CalendarWrite, identity: HealthCalendarVisitIdentity, expectedRevision: UUID?
    ) throws {
        try identity.access.checkWritable()
        let directory = calendarDirectory
        let validateCalendarEvent = validateCalendarEvent
        try transaction { context in
            _ = try Self.calendarVisitRow(identity, in: context)
            try Self.save(context, access: identity.access)
            var record = try Self.readCalendarRecord(identity.incarnation, directory: directory)
            guard record.revision == expectedRevision else { throw HealthCalendarSelectionChanged() }
            switch write {
            case .copied:
                record.copied = true
            case .unlink:
                record.link = nil
            case let .select(event, visit):
                try validateCalendarEvent(event)
                record.link = .init(event: event, visit: visit)
            }
            record.revision = UUID()
            try Task.checkCancellation()
            try identity.access.check()
            try Self.writeCalendarRecord(record, incarnation: identity.incarnation, directory: directory)
        }
    }

    func applyCalendarTime(_ replacement: HealthRecord, request: CalendarTimeRequest) throws -> CalendarTimeCommit {
        let identity = request.identity
        try identity.access.checkWritable()
        guard replacement.id == identity.visitID, replacement.babyID == identity.access.babyID,
              case let .visit(visit) = replacement.body,
              visit.start == request.event.start, visit.durationMinutes == request.event.minutes
        else {
            throw HealthStorageError.conflict
        }
        let directory = calendarDirectory
        let validateCalendarEvent = validateCalendarEvent
        return try transaction { context in
            _ = try Self.calendarVisitRow(identity, in: context)
            var calendar = try Self.readCalendarRecord(identity.incarnation, directory: directory)
            guard calendar.revision == request.expectedRevision, var current = calendar.link,
                  current.salt == request.link.salt else { throw HealthCalendarSelectionChanged() }
            try validateCalendarEvent(request.event)
            guard let changed = try Self.stage(replacement, change: .update, scope: identity.scope,
                                               context: context, encoder: JSONEncoder())
            else { throw HealthStorageError.conflict }
            try Self.save(context, access: identity.access)
            current.calendarStart = request.event.start
            current.calendarEnd = request.event.end
            current.visitStart = request.event.start
            current.visitMinutes = request.event.minutes
            calendar.link = current
            calendar.revision = UUID()
            let savedLink = if (try? identity.access.check()) != nil {
                (try? Self.writeCalendarRecord(calendar, incarnation: identity.incarnation, directory: directory)) !=
                    nil
            } else {
                false
            }
            return CalendarTimeCommit(record: changed, savedLink: savedLink)
        }
    }

    private static func calendarVisitRow(
        _ identity: HealthCalendarVisitIdentity, in context: NSManagedObjectContext
    ) throws -> NSManagedObject {
        try identity.access.check()
        let scope = try resolveScope(identity.access, in: context)
        guard scope == identity.scope else { throw HealthStorageError.contextChanged }
        let rows = try fetchRows(babyID: identity.access.babyID, scope: scope, in: context)
        guard let row = rows.first(where: { $0.value(forKey: "id") as? UUID == identity.visitID }),
              row.value(forKey: "calendarIncarnation") as? UUID == identity.incarnation,
              case .visit = try decode(row).body
        else { throw HealthStorageError.conflict }
        return row
    }

    private static func readCalendarRecord(
        _ incarnation: UUID, directory: URL
    ) throws -> HealthCalendarIntegrationStore.Record {
        do {
            let file = directory.appendingPathComponent("v2").appendingPathComponent(incarnation.uuidString)
            return try JSONDecoder().decode(HealthCalendarIntegrationStore.Record.self, from: Data(contentsOf: file))
        } catch CocoaError.fileReadNoSuchFile {
            return .init()
        }
    }

    private static func writeCalendarRecord(
        _ record: HealthCalendarIntegrationStore.Record, incarnation: UUID, directory: URL
    ) throws {
        var folder = directory.appendingPathComponent("v2", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        let file = folder.appendingPathComponent(incarnation.uuidString)
        try JSONEncoder().encode(record).write(to: file, options: [.atomic, .completeFileProtection])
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
        let calendarDirectory = calendarDirectory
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
            let removedCalendar = try Self.applyExistingSyncRows(rows, local: local, next: next,
                                                                 context: context, encoder: encoder)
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
            Self.removeCalendarFiles(removedCalendar, directory: calendarDirectory)

            return next != current
        }
    }

    private static func checkExpected(_ expected: [HealthRecord], current: [UUID: HealthRecord]) throws {
        guard expected.count == current.count, Set(expected.map(\.id)).count == expected.count,
              expected.allSatisfy({ current[$0.id] == $0 })
        else { throw HealthStorageError.conflict }
    }

    private static func calendarIdentityChanged(from current: HealthRecord, to next: HealthRecord) -> Bool {
        guard case .visit = current.body else { return false }
        guard case .visit = next.body else { return true }
        guard let instance = current.visitInstanceID else {
            // First edit of an unmarked visit uses its prior revision as proof
            // of continuity without a separate backfill.
            return next.visitInstanceID != current.revision
        }
        return next.visitInstanceID != instance
    }

    private static func replaceStoredRecord(
        _ current: HealthRecord, with next: HealthRecord, in row: NSManagedObject, encoder: JSONEncoder
    ) throws {
        guard next != current else { return }
        if calendarIdentityChanged(from: current, to: next) {
            row.setValue(nil, forKey: "calendarIncarnation")
        }
        try row.setValue(encoder.encode(next), forKey: "payload")
    }

    private static func applyExistingSyncRows(
        _ rows: [NSManagedObject], local: [HealthRecord], next: [UUID: HealthRecord],
        context: NSManagedObjectContext, encoder: JSONEncoder
    ) throws -> Set<UUID> {
        var removed = Set<UUID>()
        for (row, record) in zip(rows, local) {
            let replacement = next[record.id]
            if replacement == nil || (replacement != record &&
                replacement.map { calendarIdentityChanged(from: record, to: $0) } == true)
            {
                if let incarnation = row.value(forKey: "calendarIncarnation") as? UUID {
                    removed.insert(incarnation)
                }
            }
            if let replacement {
                try replaceStoredRecord(record, with: replacement, in: row, encoder: encoder)
            } else {
                context.delete(row)
            }
        }
        return removed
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
        try access.checkWritable()
        let calendarDirectory = calendarDirectory
        return try transaction { context in
            let scope = try Self.resolveScope(access, in: context)
            let (receipt, alreadyApplied) = try Self.prepareRecoveryReceipt(
                for: write, scope: scope, access: access, context: context
            )
            if alreadyApplied {
                try access.checkWritable()
                try Self.save(context, access: access)
                return []
            }
            let changes: [(HealthRecord, Change)] = switch write {
            case let .commit(creating, updating):
                creating.map { ($0, .create) } + updating.map { ($0, .update) }
            case let .restore(batch):
                batch.map { ($0, .restore) }
            case let .pairedRestore(batch, _):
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
            let removedCalendar = Self.deletedCalendarIncarnations(in: context)
            if let receipt {
                let row = try Self.recoveryReceipt(in: context)
                    ?? NSEntityDescription.insertNewObject(forEntityName: "HealthRecoveryReceipt", into: context)
                row.setValue(receipt.operationID, forKey: "operationID")
                row.setValue(receipt.babyID, forKey: "babyID")
                row.setValue(scope, forKey: "scope")
                row.setValue(receipt.ownership, forKey: "ownership")
            }
            try access.checkWritable()
            try Self.save(context, access: access)
            Self.removeCalendarFiles(removedCalendar, directory: calendarDirectory)

            return changed
        }
    }

    private static func prepareRecoveryReceipt(
        for write: Write, scope: String, access: HealthAccess, context: NSManagedObjectContext
    ) throws -> (HealthRecoveryReceipt?, Bool) {
        guard case let .pairedRestore(records, intent) = write else { return (nil, false) }
        guard intent.babyID == access.babyID else { throw HealthStorageError.conflict }
        try validateSyncRecords(records, babyID: access.babyID)
        let existing = try recoveryReceipt(in: context)
        guard let existing, existing.value(forKey: "operationID") as? UUID == intent.operationID else {
            return (intent, false)
        }
        guard existing.value(forKey: "babyID") as? UUID == intent.babyID,
              existing.value(forKey: "scope") as? String == scope,
              existing.value(forKey: "ownership") as? Data == intent.ownership
        else { throw HealthStorageError.conflict }
        return (nil, true)
    }

    /// Removing an obsolete receipt is best effort; the singleton bounds any
    /// orphan left by a crash and the next recovery replaces it.
    func clearRecoveryReceipt(_ receipt: HealthRecoveryReceipt) throws {
        try transaction { context in
            guard let row = try Self.recoveryReceipt(in: context),
                  row.value(forKey: "operationID") as? UUID == receipt.operationID,
                  row.value(forKey: "babyID") as? UUID == receipt.babyID,
                  row.value(forKey: "ownership") as? Data == receipt.ownership else { return }
            context.delete(row)
            try context.save()
        }
    }

    /// Caller holds the recovery lease and has proved the journal is absent.
    func clearOrphanedRecoveryReceipt() throws {
        try transaction { context in
            guard let row = try Self.recoveryReceipt(in: context) else { return }
            context.delete(row)
            try context.save()
        }
    }

    private static func recoveryReceipt(in context: NSManagedObjectContext) throws -> NSManagedObject? {
        let request = NSFetchRequest<NSManagedObject>(entityName: "HealthRecoveryReceipt")
        request.fetchLimit = 2
        let rows = try context.fetch(request)
        guard rows.count <= 1 else { throw HealthStorageError.damagedRecords }
        return rows.first
    }

    private static func save(_ context: NSManagedObjectContext, access: HealthAccess) throws {
        try access.whileValid {
            try Task.checkCancellation()
            if context.hasChanges {
                try context.save()
            }
        }
    }

    private static func resolveScope(
        _ access: HealthAccess, in context: NSManagedObjectContext,
        beforeFirstBinding: (@Sendable (Bool) throws -> Void)? = nil
    ) throws -> String {
        guard try !preservedDiaries([access.babyID], in: context).contains(access.babyID)
        else { throw HealthStorageError.unavailable }
        let scope = try accountScope(access, in: context, beforeFirstBinding: beforeFirstBinding)
        // This local-only binding moves with the scope, never with a shared
        // payload. Reusing a diary UUID must not grant access to the old rows.
        if let uri = access.rootURI {
            let proof = Data(uri.absoluteString.utf8)
            if let marker = try fetchBase(channel: rootChannel, babyID: access.babyID, scope: scope, in: context) {
                guard marker.value(forKey: "payload") as? Data == proof else { throw HealthStorageError.contextChanged }
            } else {
                let marker = insertBase(channel: rootChannel, babyID: access.babyID, scope: scope, in: context)
                marker.setValue(proof, forKey: "payload")
            }
        }
        return scope
    }

    private static let rootChannel = "binding:physical-diary-root"

    private static func accountScope(
        _ access: HealthAccess, in context: NSManagedObjectContext,
        beforeFirstBinding: (@Sendable (Bool) throws -> Void)?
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
        }
        return access.scope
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
        if let receipt = try recoveryReceipt(in: context),
           receipt.value(forKey: "babyID") as? UUID == babyID,
           receipt.value(forKey: "scope") as? String == source
        {
            receipt.setValue(target, forKey: "scope")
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
            assignNewVisitInstance(to: &next)
        case .update, .delete:
            guard let existing, let current = try? decode(existing),
                  current.revision == record.revision else { throw HealthStorageError.conflict }
            if case .delete = change {
                context.delete(existing)
                return current
            }
            next.createdAt = current.createdAt
            next.modifiedAt = Date()
            preserveVisitInstance(in: &next, from: current)
        case .restore:
            if let existing {
                guard let current = try? decode(existing) else { throw HealthStorageError.conflict }
                next.revision = current.revision
                preserveRestoredVisitInstance(in: &next, from: current)
                guard next == current else { throw HealthStorageError.conflict }
                return nil
            }
            assignNewVisitInstance(to: &next)
        }
        next.revision = UUID()
        let row = existing ?? NSEntityDescription.insertNewObject(forEntityName: "HealthRow", into: context)
        row.setValue(next.id, forKey: "id")
        row.setValue(next.babyID, forKey: "babyID")
        row.setValue(scope, forKey: "scope")
        try row.setValue(encoder.encode(next), forKey: "payload")

        return next
    }

    private static func assignNewVisitInstance(to record: inout HealthRecord) {
        if case .visit = record.body {
            record.visitInstanceID = UUID()
        }
    }

    private static func preserveVisitInstance(in record: inout HealthRecord, from current: HealthRecord) {
        if case .visit = record.body {
            record.visitInstanceID = current.visitInstanceID ?? current.revision
        }
    }

    private static func preserveRestoredVisitInstance(in record: inout HealthRecord, from current: HealthRecord) {
        if case .visit = record.body {
            record.visitInstanceID = current.visitInstanceID
        }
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

            let rows = try Set(context.fetch(request).compactMap { $0["babyID"] as? UUID })
            // A retained marker can represent drafts or a sync checkpoint
            // even when there are no HealthRow objects.
            return try rows.union(Self.preservedDiaries(ids, in: context))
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

    // A replacement with the same diary UUID cannot safely inherit the old
    // account scope. Keep this durable marker in the existing Health store,
    // outside every real sync scope; it is not a second deletion journal.
    private static let preservedScope = "preserved:diary-deletion"
    private static let preservedChannel = "ambiguous-ownership"

    func preserveAmbiguousDiary(_ id: UUID) throws {
        try transaction { context in
            guard try Self.fetchBase(
                channel: Self.preservedChannel, babyID: id, scope: Self.preservedScope, in: context
            ) == nil else { return }
            _ = Self.insertBase(channel: Self.preservedChannel, babyID: id, scope: Self.preservedScope, in: context)
            try context.save()
        }
    }

    func preservedDiaries(_ ids: Set<UUID>?, scopes: Set<String>, expectedRoot: URL?) throws -> Set<UUID> {
        try transaction { context in
            var preserved = try Self.preservedDiaries(ids, in: context)
            guard let expectedRoot, let ids, ids.count == 1, let id = ids.first else { return preserved }
            let proof = Data(expectedRoot.absoluteString.utf8)
            for scope in scopes {
                if let marker = try Self.fetchBase(channel: Self.rootChannel, babyID: id, scope: scope, in: context),
                   marker.value(forKey: "payload") as? Data != proof
                {
                    preserved.insert(id)
                    break
                }
            }
            return preserved
        }
    }

    private static func preservedDiaries(_ ids: Set<UUID>?, in context: NSManagedObjectContext) throws -> Set<UUID> {
        if ids?.isEmpty == true {
            return []
        }
        let request = bases()
        var predicates = [
            NSPredicate(format: "scope == %@", preservedScope),
            NSPredicate(format: "channel == %@", preservedChannel),
        ]
        if let ids {
            predicates.append(NSPredicate(format: "babyID IN %@", ids.map { $0 as NSUUID }))
        }
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        return try Set(context.fetch(request).compactMap { $0.value(forKey: "babyID") as? UUID })
    }

    @discardableResult
    func purge(
        _ ids: Set<UUID>?, scopes: Set<String>, unboundLocalDiaries: Set<UUID> = []
    ) throws -> [UUID: Set<UUID>] {
        if ids?.isEmpty == true || (scopes.isEmpty && unboundLocalDiaries.isEmpty) {
            return [:]
        }
        let calendarDirectory = calendarDirectory
        return try transaction { context in
            let preserved = try Self.preservedDiaries(ids, in: context)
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
            if !preserved.isEmpty {
                predicates.append(NSPredicate(format: "NOT (babyID IN %@)", preserved.map { $0 as NSUUID }))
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
            let removedCalendar = Self.deletedCalendarIncarnations(in: context)
            if context.hasChanges {
                try context.save()
            }
            Self.removeCalendarFiles(removedCalendar, directory: calendarDirectory)
            return removed
        }
    }

    private static func deletedCalendarIncarnations(in context: NSManagedObjectContext) -> Set<UUID> {
        Set(context.deletedObjects.compactMap { row in
            guard row.entity.name == "HealthRow" else { return nil }
            return row.value(forKey: "calendarIncarnation") as? UUID
        })
    }

    private static func removeCalendarFiles(_ ids: Set<UUID>, directory: URL) {
        let folder = directory.appendingPathComponent("v2", isDirectory: true)
        for id in ids {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(id.uuidString))
        }
    }

    private static func reconcileCalendarFiles(in context: NSManagedObjectContext, directory: URL) {
        let folder = directory.appendingPathComponent("v2", isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil),
              !files.isEmpty else { return }
        let request = NSFetchRequest<NSManagedObject>(entityName: "HealthRow")
        guard let rows = try? context.fetch(request) else { return }
        let live = Set(rows.compactMap { $0.value(forKey: "calendarIncarnation") as? UUID })
        let obsolete = Set(files.compactMap { UUID(uuidString: $0.lastPathComponent) }).subtracting(live)
        removeCalendarFiles(obsolete, directory: directory)
    }

    private func transaction<T: Sendable>(
        _ operation: @Sendable (NSManagedObjectContext) throws -> T
    ) throws -> T {
        try Self.transactionLock.withLock {
            let context = try open()
            return try context.performAndWait {
                defer { context.reset() }
                return try operation(context)
            }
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
            if files.fileExists(atPath: url.path) {
                try Self.migrateKnownStore(at: url, to: model, coordinator: coordinator)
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

    private static func migrateKnownStore(
        at url: URL, to model: NSManagedObjectModel, coordinator: NSPersistentStoreCoordinator
    ) throws {
        let metadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(
            ofType: NSSQLiteStoreType, at: url, options: sqliteOptions
        )
        guard !model.isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata) else { return }
        guard let source = [Self.model(includeRecoveryReceipt: false),
                            Self.model(includeCalendarIncarnation: false, includeRecoveryReceipt: false),
                            legacyModel(hasSync: false), legacyModel(hasSync: true)].first(where: {
            $0.isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata)
        }) else {
            // An inferred migration from an unknown model can silently discard rows.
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
        guard try storeContents(at: url, model: source) == storeContents(at: temporary, model: model) else {
            throw HealthStorageError.damagedRecords
        }
        try coordinator.replacePersistentStore(
            at: url, destinationOptions: sqliteOptions,
            withPersistentStoreFrom: temporary, sourceOptions: sqliteOptions, ofType: NSSQLiteStoreType
        )
    }

    private static func storeContents(at url: URL, model: NSManagedObjectModel) throws -> [String: Set<Data>] {
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        let store = try coordinator.addPersistentStore(
            ofType: NSSQLiteStoreType, configurationName: nil, at: url,
            options: [NSReadOnlyPersistentStoreOption: true as NSNumber]
        )
        defer { try? coordinator.remove(store) }
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        return try context.performAndWait {
            var contents: [String: Set<Data>] = [:]
            for entity in model.entities {
                guard let name = entity.name else { throw HealthStorageError.damagedRecords }
                let rows = try context.fetch(NSFetchRequest<NSManagedObject>(entityName: name))
                var values = Set<Data>()
                for row in rows {
                    guard try values.insert(storeRow(row, entity: entity)).inserted else {
                        throw HealthStorageError.damagedRecords
                    }
                }
                if !values.isEmpty {
                    contents[name] = values
                }
            }
            context.reset()
            return contents
        }
    }

    private static func storeRow(_ row: NSManagedObject, entity: NSEntityDescription) throws -> Data {
        var fields: [String: String] = [:]
        for key in entity.attributesByName.keys {
            switch row.value(forKey: key) {
            case let value as UUID: fields[key] = value.uuidString
            case let value as String: fields[key] = value
            case let value as Data: fields[key] = value.base64EncodedString()
            case let value as NSNumber: fields[key] = value.stringValue
            case nil: break
            default: throw HealthStorageError.damagedRecords
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(fields)
    }

    static func legacyModel(hasSync: Bool) -> NSManagedObjectModel {
        let model = model(includeCalendarIncarnation: false, includeRecoveryReceipt: false)
        guard let row = model.entitiesByName["HealthRow"] else { return model }
        row.uniquenessConstraints = [["id"]]
        if !hasSync {
            model.entities = model.entities.filter { $0.name != "HealthSyncBase" }
        }
        model.versionIdentifiers = [hasSync ? "HealthV2" : "HealthV1"]
        return model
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

    static func model(
        includeCalendarIncarnation: Bool = true, includeRecoveryReceipt: Bool = true
    ) -> NSManagedObjectModel {
        let row = NSEntityDescription()
        row.name = "HealthRow"
        row.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
        let rowFields: [(String, NSAttributeType)] = [
            ("id", .UUIDAttributeType), ("babyID", .UUIDAttributeType),
            ("scope", .stringAttributeType), ("payload", .binaryDataAttributeType),
        ]
        row.properties = rowFields.map(attribute)
        if includeCalendarIncarnation {
            let incarnation = NSAttributeDescription()
            incarnation.name = "calendarIncarnation"
            incarnation.attributeType = .UUIDAttributeType
            incarnation.isOptional = true
            row.properties.append(incarnation)
        }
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
        if includeRecoveryReceipt {
            let receipt = NSEntityDescription()
            receipt.name = "HealthRecoveryReceipt"
            receipt.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
            receipt.properties = [
                attribute("operationID", .UUIDAttributeType),
                attribute("babyID", .UUIDAttributeType),
                attribute("scope", .stringAttributeType),
                attribute("ownership", .binaryDataAttributeType),
            ]
            model.entities.append(receipt)
        }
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
