@preconcurrency import CoreData
import Foundation
import ImageIO
import OSLog
import UniformTypeIdentifiers

enum DiaryRecord: Equatable, Sendable {
    case baby(Baby, shared: Bool)
    case event(CareEvent, origin: EventOrigin? = nil)
    case measurement(ChildMeasurement)
    case photo(BabyPhoto)

    struct Key: Hashable, Sendable {
        let entity: String
        let id: UUID
    }

    struct EventOrigin: Codable, Equatable, Sendable {
        let creator: String?
        let zoneOwner: String
    }

    var key: Key {
        switch self {
        case let .baby(value, _): Key(entity: "BabyRecord", id: value.id)
        case let .event(value, _): Key(entity: "EventRecord", id: value.id)
        case let .measurement(value): Key(entity: "MeasurementRecord", id: value.id)
        case let .photo(value): Key(entity: "PhotoRecord", id: value.id)
        }
    }

    var babyID: UUID {
        switch self {
        case let .baby(value, _): value.id
        case let .event(value, _): value.babyID
        case let .measurement(value): value.babyID
        case let .photo(value): value.babyID
        }
    }
}

struct DiaryRead: Sendable {
    let generation: UUID
    let revision: Int
    let replacesProjection: Bool
    let upserts: [DiaryRecord]
    let removals: Set<DiaryRecord.Key>
    var importedEventIDs: Set<UUID> = []
    /// Events whose stored scalars diverge from the decoded payload; AppStore
    /// schedules a repair pass for them.
    var scalarRepairIDs: Set<UUID> = []

    var partnerEventCandidates: [DiaryRecord] {
        guard !replacesProjection, !importedEventIDs.isEmpty else { return [] }
        return upserts.filter {
            guard case let .event(event, _) = $0 else { return false }
            return importedEventIDs.contains(event.id)
        }
    }
}

struct DiaryOriginRecovery: Sendable {
    struct Candidate: Sendable {
        let event: CareEvent
        let origin: DiaryRecord.EventOrigin?
    }

    /// Only rows whose decoded origin changed; AppStore applies them as upserts.
    let changed: [DiaryRecord]
    /// Every unsigned legacy candidate of the pass — recovered, remembered or
    /// without a CloudKit record — for the one-time author backfill planning.
    let candidates: [Candidate]
}

#if DEBUG
    struct DiaryAuthorRecoveryDiagnostics: Sendable {
        var idBatches = 0
        var candidateIDs = 0
        var recordLookups = 0
        var recordBatches = 0
        var cacheHits = 0
    }
#endif

actor DiaryReader {
    private let queue: ReadQueue

    init(container: NSPersistentCloudKitContainer, generation: UUID, cloudEnabled: Bool) {
        queue = ReadQueue(container: container, generation: generation, cloudEnabled: cloudEnabled)
    }

    func bootstrap(afterBaseline: (@Sendable () -> Void)? = nil) async throws -> DiaryRead {
        let queue = queue
        return try await queue.context.perform {
            try queue.read(replace: true, changedStores: nil, afterBaseline: afterBaseline)
        }
    }

    func drain(changedStores: Set<String>? = nil) async throws -> DiaryRead {
        let queue = queue
        return try await queue.context.perform { try queue.read(replace: false, changedStores: changedStores) }
    }

    func materialize(_ keys: Set<DiaryRecord.Key>) async throws -> [DiaryRecord.Key: DiaryRecord] {
        let queue = queue
        return try await queue.context.perform { try queue.materialize(keys) }
    }

    /// Reprojects already decoded rows after an access change without rereading history.
    func cachedRecords(babyIDs: Set<UUID>) async throws -> [DiaryRecord] {
        let queue = queue
        return try await queue.context.perform { try queue.cachedRecords(babyIDs: babyIDs) }
    }

    func widgetAvatarJPEG(babyID: UUID, photoID: UUID) async throws -> Data? {
        try Task.checkCancellation()
        let queue = queue
        return try await queue.context.perform {
            try queue.widgetAvatarJPEG(babyID: babyID, photoID: photoID)
        }
    }

    func committedPartnerTransactions(_ authors: [String]) async throws -> Set<String> {
        let queue = queue
        return try await queue.context.perform {
            guard !queue.invalidated,
                  let entity = NSPersistentHistoryTransaction.entityDescription(with: queue.context)
            else { throw CocoaError(.persistentStoreOperation) }
            let fetch = NSFetchRequest<NSFetchRequestResult>()
            fetch.entity = entity
            fetch.predicate = NSPredicate(format: "author IN %@", authors)
            let request = NSPersistentHistoryChangeRequest.fetchHistory(withFetch: fetch)
            request.resultType = .transactionsOnly
            let result = try queue.context.execute(request) as? NSPersistentHistoryResult
            guard let transactions = result?.result as? [NSPersistentHistoryTransaction]
            else { throw CocoaError(.persistentStoreOperation) }
            return Set(transactions.compactMap(\.author))
        }
    }

    /// `record(for:)` can block for a long time when CloudKit is unreachable, so
    /// origin lookups stay disabled until the account check confirmed iCloud.
    func setAuthorRecoveryEnabled(_ enabled: Bool) async {
        let queue = queue
        await queue.context.perform { queue.authorRecoveryEnabled = enabled }
    }

    /// Seeds the remembered backfill outcomes so recovery passes skip repeated
    /// CloudKit `record(for:)` lookups for already-attempted legacy events.
    func setAuthorBackfillAttempts(_ attempts: [UUID: EventAuthorBackfillAttempt]) async {
        let queue = queue
        await queue.context.perform { queue.authorBackfillAttempts = attempts }
    }

    /// One background recovery pass over the projected rows. `changed` carries
    /// only the event records whose origin changed, so AppStore can apply them
    /// as upserts; `candidates` lists every unsigned legacy event for the
    /// one-time payload backfill planning.
    func recoverOrigins() async -> DiaryOriginRecovery {
        let queue = queue
        return await queue.context.perform { queue.recoverOrigins() }
    }

    nonisolated func invalidate() async {
        let queue = queue
        await queue.context.perform { queue.invalidated = true }
    }

    #if DEBUG
        func decodedRows() async -> Int {
            let queue = queue
            return await queue.context.perform { queue.decodedRows }
        }

        func authorRecoveryLookups() async -> DiaryAuthorRecoveryDiagnostics {
            let queue = queue
            return await queue.context.perform { queue.authorRecoveryLookups }
        }
    #endif
}

/// Only the context's private queue accesses mutable reader state. Store invalidation
/// runs on that same queue before Persistence detaches the old stores.
private final class ReadQueue: @unchecked Sendable {
    let context: NSManagedObjectContext
    let generation: UUID
    var invalidated = false
    var authorRecoveryEnabled = false
    var authorBackfillAttempts: [UUID: EventAuthorBackfillAttempt] = [:]

    private struct State {
        var cursors: [String: NSPersistentHistoryToken] = [:]
        var identities: [NSManagedObjectID: DiaryRecord.Key] = [:]
        var rows: [DiaryRecord.Key: [NSManagedObjectID: DiaryRecord]] = [:]

        func identity(for key: DiaryRecord.Key) -> NSManagedObjectID? {
            guard let matches = rows[key] else { return nil }
            if matches.count == 1 {
                return matches.keys.first
            }
            return matches.keys.min(by: ReadQueue.earlierIdentity)
        }

        func record(for key: DiaryRecord.Key) -> DiaryRecord? {
            identity(for: key).flatMap { rows[key]?[$0] }
        }

        mutating func remove(_ id: NSManagedObjectID) -> DiaryRecord.Key? {
            guard let key = identities.removeValue(forKey: id) else { return nil }
            rows[key]?.removeValue(forKey: id)
            if rows[key]?.isEmpty == true {
                rows.removeValue(forKey: key)
            }
            return key
        }

        mutating func insert(_ record: DiaryRecord, id: NSManagedObjectID) -> DiaryRecord.Key {
            let key = record.key
            identities[id] = key
            rows[key, default: [:]][id] = record
            return key
        }
    }

    private enum Failure: Error {
        case resyncRequired
    }

    private struct DrainResult {
        var state: State
        var keys: Set<DiaryRecord.Key> = []
        var importedEventIDs: Set<UUID> = []
    }

    private static let log = Logger(subsystem: "dev.dimensi.malysh", category: "DiaryReader")
    private let entities = ["BabyRecord", "EventRecord", "MeasurementRecord", "PhotoRecord"]
    private let cloudEnabled: Bool
    private let canPin: Bool
    private let container: NSPersistentCloudKitContainer
    private var state: State?
    private var revision = 0
    private var scalarRepairIDs: Set<UUID> = []
    #if DEBUG
        private(set) var decodedRows = 0
        private(set) var authorRecoveryLookups = DiaryAuthorRecoveryDiagnostics()
    #endif

    init(container: NSPersistentCloudKitContainer, generation: UUID, cloudEnabled: Bool) {
        context = container.newBackgroundContext()
        self.container = container
        self.cloudEnabled = cloudEnabled
        canPin = container.persistentStoreCoordinator.persistentStores.allSatisfy { !$0.isReadOnly }
        self.generation = generation
    }

    func read(replace: Bool, changedStores: Set<String>?, afterBaseline: (@Sendable () -> Void)? = nil) throws
        -> DiaryRead
    {
        guard !invalidated, let coordinator = context.persistentStoreCoordinator,
              coordinator.persistentStores.count == 2 else { throw Persistence.Failure.missingStore }
        // Repairs accumulated by an interleaved materialize are never exposed.
        scalarRepairIDs.removeAll()
        let stores = coordinator.persistentStores
        let usesHistory = stores.allSatisfy { $0.type == NSSQLiteStoreType }
        let previous = state
        var replacing = replace || previous == nil
        let start = ContinuousClock.now
        defer {
            Self.log.debug("Diary reader replace=\(replacing) duration=\(String(describing: start.duration(to: .now)))")
        }
        var next: State
        let keys: Set<DiaryRecord.Key>
        var importedEventIDs: Set<UUID> = []
        defer { context.reset() }
        if !replacing, usesHistory, let previous {
            do {
                let drained = try drain(previous, stores: stores.filter {
                    changedStores?.contains($0.identifier) ?? true
                })
                next = drained.state
                keys = drained.keys
                importedEventIDs = drained.importedEventIDs
            } catch let error where Self.requiresResync(error) {
                replacing = true
                next = try snapshot(stores: stores, usesHistory: usesHistory)
                keys = Set(next.rows.keys)
            }
        } else {
            next = try snapshot(stores: stores, usesHistory: usesHistory, afterBaseline: afterBaseline)
            keys = Set(next.rows.keys).union(previous?.rows.keys.map(\.self) ?? [])
        }
        _ = recoverEventOrigins(in: &next, keys: keys)

        var upserts: [DiaryRecord] = []
        var removals: Set<DiaryRecord.Key> = []
        for key in keys {
            let value = next.record(for: key)
            let oldIdentity = previous?.identity(for: key)
            let changedIdentity = next.identity(for: key) != oldIdentity
            // A second physical root invalidates UUID-based access even if
            // the row chosen for display and its payload have not changed.
            let rootsChanged = key.entity == "BabyRecord" && next.rows[key]?.count != previous?.rows[key]?.count
            guard replacing || changedIdentity || rootsChanged || value != previous?.record(for: key) else { continue }
            if !replacing, oldIdentity != nil, changedIdentity {
                removals.insert(key)
            }
            if let value {
                upserts.append(value)
            } else if !replacing {
                removals.insert(key)
            }
        }
        state = next
        revision += 1
        return DiaryRead(generation: generation, revision: revision, replacesProjection: replacing,
                         upserts: upserts, removals: removals, importedEventIDs: importedEventIDs,
                         scalarRepairIDs: scalarRepairIDs)
    }

    func cachedRecords(babyIDs: Set<UUID>) throws -> [DiaryRecord] {
        guard !invalidated, let state else { throw Persistence.Failure.missingStore }
        return state.rows.keys.compactMap { state.record(for: $0) }.filter { babyIDs.contains($0.babyID) }
    }

    private static func requiresResync(_ error: Error) -> Bool {
        if case Failure.resyncRequired = error {
            return true
        }
        let nsError = error as NSError
        return nsError.domain == NSCocoaErrorDomain && nsError.code == NSPersistentHistoryTokenExpiredError
    }

    private func snapshot(
        stores: [NSPersistentStore], usesHistory: Bool, afterBaseline: (@Sendable () -> Void)? = nil
    ) throws -> State {
        do {
            return try capture(stores: stores, usesHistory: usesHistory, afterBaseline: afterBaseline)
        } catch Failure.resyncRequired {
            // A delete can fall between the baseline token and the pinned snapshot.
            // Retry with a new baseline; never publish a partly covered snapshot.
            return try capture(stores: stores, usesHistory: usesHistory)
        }
    }

    private func capture(
        stores: [NSPersistentStore], usesHistory: Bool, afterBaseline: (@Sendable () -> Void)? = nil
    ) throws -> State {
        var initial = State()
        if usesHistory, let coordinator = context.persistentStoreCoordinator {
            for store in stores {
                initial.cursors[store.identifier] = coordinator.currentPersistentHistoryToken(fromStores: [store])
            }
            try pinCurrent()
            afterBaseline?()
        }
        for entity in entities {
            for row in try rows(entity: entity) {
                _ = try initial.insert(decode(row), id: row.objectID)
            }
        }
        return usesHistory ? try drain(initial, stores: stores).state : initial
    }

    private func drain(_ previous: State, stores: [NSPersistentStore]) throws -> DrainResult {
        context.reset()
        try context.setQueryGenerationFrom(nil)
        var result = DrainResult(state: previous)
        let changes = try changedRows(stores: stores, cursors: &result.state.cursors)
        guard !changes.isEmpty else { return result }
        try pinCurrent()
        for (id, change) in changes {
            let previousKey = result.state.remove(id)
            if let previousKey {
                result.keys.insert(previousKey)
            }
            if change.type == .delete {
                guard previousKey != nil else { throw Failure.resyncRequired }
            } else {
                guard let entity = id.entity.name, let row = try rows(entity: entity, id: id).first else {
                    throw Failure.resyncRequired
                }
                let key = try result.state.insert(decode(row), id: id)
                result.keys.insert(key)
                if change.importedEvent {
                    result.importedEventIDs.insert(key.id)
                }
            }
        }
        return result
    }

    private func changedRows(stores: [NSPersistentStore], cursors: inout [String: NSPersistentHistoryToken]) throws
        -> [NSManagedObjectID: (type: NSPersistentHistoryChangeType, importedEvent: Bool)]
    {
        var changes: [NSManagedObjectID: (type: NSPersistentHistoryChangeType, importedEvent: Bool)] = [:]
        for store in stores {
            for transaction in try history(in: store, after: cursors[store.identifier]) {
                // Scalar-only and milestone writes change no projected payload: advance past them
                // so it neither re-decodes rows nor overwrites an import marker
                // recorded for the same object by an earlier transaction.
                if transaction.author == eventScalarBackfillAuthor || transaction.author == milestoneTransactionAuthor {
                    cursors[store.identifier] = transaction.token
                    continue
                }
                // App, Watch and relay outbox writes share the Malysh author prefix.
                let local = transaction.author?.hasPrefix("Malysh") == true
                for change in transaction.changes ?? [] {
                    if let entity = change.changedObjectID.entity.name, entities.contains(entity) {
                        if entity == "BabyRecord", change.changeType == .update,
                           change.updatedProperties?.map(\.name) == ["milestones"]
                        {
                            continue
                        }
                        changes[change.changedObjectID] = (
                            change.changeType,
                            cloudEnabled && entity == "EventRecord" && !local
                        )
                    }
                }
                cursors[store.identifier] = transaction.token
            }
        }

        return changes
    }

    private func history(in store: NSPersistentStore, after token: NSPersistentHistoryToken?) throws
        -> [NSPersistentHistoryTransaction]
    {
        let request = NSPersistentHistoryChangeRequest.fetchHistory(after: token)
        request.affectedStores = [store]
        request.resultType = .transactionsAndChanges
        guard let result = try context.execute(request) as? NSPersistentHistoryResult,
              let transactions = result.result as? [NSPersistentHistoryTransaction]
        else { throw Failure.resyncRequired }
        return transactions
    }

    private func pinCurrent() throws {
        context.reset()
        try context.setQueryGenerationFrom(nil)
        // SQLite opens a write-based tracking connection to pin a generation.
        if canPin {
            try context.setQueryGenerationFrom(.current)
        }
    }

    private func rows(entity: String, id: NSManagedObjectID? = nil) throws -> [NSManagedObject] {
        let request = NSFetchRequest<NSManagedObject>(entityName: entity)
        if let id {
            request.predicate = NSPredicate(format: "SELF == %@", id)
        }
        return try context.fetch(request)
    }

    private static func earlierIdentity(_ lhs: NSManagedObjectID, _ rhs: NSManagedObjectID) -> Bool {
        lhs.uriRepresentation().absoluteString < rhs.uriRepresentation().absoluteString
    }

    func widgetAvatarJPEG(babyID: UUID, photoID: UUID) throws -> Data? {
        guard !invalidated else { return nil }
        context.reset()
        try context.setQueryGenerationFrom(nil)
        defer { context.reset() }
        let request = NSFetchRequest<NSDictionary>(entityName: "PhotoRecord")
        request.predicate = NSPredicate(format: "id == %@ AND babyID == %@", photoID as NSUUID, babyID as NSUUID)
        request.resultType = .dictionaryResultType
        request.propertiesToFetch = ["thumbnailData"]
        request.fetchLimit = 1
        guard let thumbnail = try context.fetch(request).first?["thumbnailData"] as? Data,
              thumbnail.count <= 2_000_000,
              let source = CGImageSourceCreateWithData(thumbnail as CFData,
                                                       [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 96,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        let result = NSMutableData()
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let destination = CGImageDestinationCreateWithData(result, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        // Re-encode pixels, not source EXIF/GPS or any original image attributes.
        CGImageDestinationAddImage(
            destination,
            image,
            [kCGImageDestinationLossyCompressionQuality: 0.72] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination), result.length <= 64 * 1024 else { return nil }
        return result as Data
    }

    func materialize(_ keys: Set<DiaryRecord.Key>) throws -> [DiaryRecord.Key: DiaryRecord] {
        guard !invalidated else { throw Persistence.Failure.missingStore }
        context.reset()
        try context.setQueryGenerationFrom(nil)
        defer { context.reset() }
        var latest = State()
        for key in keys {
            let request = NSFetchRequest<NSManagedObject>(entityName: key.entity)
            request.predicate = NSPredicate(format: "id == %@", key.id as NSUUID)
            if let row = try context.fetch(request).min(by: { Self.earlierIdentity($0.objectID, $1.objectID) }) {
                _ = try latest.insert(decode(row), id: row.objectID)
            }
        }
        _ = recoverEventOrigins(in: &latest, keys: keys, fallbackBabies: state)
        return latest.rows.compactMapValues { $0.values.first }
    }

    func recoverOrigins() -> DiaryOriginRecovery {
        guard !invalidated, let previous = state else {
            return DiaryOriginRecovery(changed: [], candidates: [])
        }
        var next = previous
        let keys = Set(next.rows.keys)
        let recovered = recoverEventOrigins(in: &next, keys: keys)
        state = next
        var upserts: [DiaryRecord] = []
        for key in keys where key.entity == "EventRecord" {
            let value = next.record(for: key)
            guard value != previous.record(for: key), let value else { continue }
            upserts.append(value)
        }
        var seen: Set<UUID> = []
        var candidates: [DiaryOriginRecovery.Candidate] = []
        for candidate in recovered where seen.insert(candidate.event.id).inserted {
            candidates.append(candidate)
        }

        return DiaryOriginRecovery(changed: upserts, candidates: candidates)
    }

    /// Fills missing origins in the already decoded state without reading rows.
    /// Unlike bootstrap this is not on the diary-opening critical path: it runs
    /// only after a confirmed iCloud account, see `setAuthorRecoveryEnabled`.
    /// Returns every unsigned candidate — with the recovered origin, a remembered
    /// one, or nil when CloudKit has no record — so AppStore can plan the
    /// one-time payload backfill.
    private struct LegacyCandidates {
        var resolved: [DiaryOriginRecovery.Candidate] = []
        var unresolved: [NSManagedObjectID: (DiaryRecord.Key, CareEvent)] = [:]
    }

    private func legacyCandidates(
        in state: State, keys: Set<DiaryRecord.Key>, fallbackBabies: State?
    ) -> LegacyCandidates {
        var result = LegacyCandidates()
        for key in keys where key.entity == "EventRecord" {
            for (id, record) in state.rows[key] ?? [:] {
                guard case let .event(event, origin) = record, event.createdBy == nil else { continue }
                let babyKey = DiaryRecord.Key(entity: "BabyRecord", id: event.babyID)
                let babyRecord = state.record(for: babyKey)
                    ?? (keys.contains(babyKey) ? nil : fallbackBabies?.record(for: babyKey))
                guard case let .baby(baby, shared) = babyRecord,
                      shared || !baby.parentProfiles.isEmpty else { continue }
                if let origin {
                    result.resolved.append(.init(event: event, origin: origin))
                } else {
                    result.unresolved[id] = (key, event)
                }
            }
        }

        return result
    }

    private func recoverEventOrigins(
        in next: inout State, keys: Set<DiaryRecord.Key>, fallbackBabies: State? = nil
    ) -> [DiaryOriginRecovery.Candidate] {
        guard cloudEnabled, authorRecoveryEnabled else { return [] }
        let legacy = legacyCandidates(in: next, keys: keys, fallbackBabies: fallbackBabies)
        guard !legacy.unresolved.isEmpty else { return legacy.resolved }

        #if DEBUG
            authorRecoveryLookups.idBatches += 1
            authorRecoveryLookups.candidateIDs += legacy.unresolved.count
        #endif
        var resolved = legacy.resolved
        // Batch lookup can crash for local rows that mirroring has not assigned a record ID.
        for (id, (key, event)) in legacy.unresolved {
            if let attempt = authorBackfillAttempts[event.id], attempt.matches(event) {
                #if DEBUG
                    authorRecoveryLookups.cacheHits += 1
                #endif
                // A remembered outcome answers without another CloudKit call; an
                // absent origin means no candidate at all.
                if let origin = attempt.origin {
                    next.rows[key]?[id] = .event(event, origin: origin)
                    resolved.append(.init(event: event, origin: origin))
                }
                continue
            }
            #if DEBUG
                authorRecoveryLookups.recordLookups += 1
            #endif
            guard let record = container.record(for: id) else {
                // No CloudKit record: report the candidate so AppStore can remember the negative result.
                resolved.append(.init(event: event, origin: nil))
                continue
            }
            #if DEBUG
                authorRecoveryLookups.recordBatches += 1
            #endif
            let origin = DiaryRecord.EventOrigin(creator: record.creatorUserRecordID?.recordName,
                                                 zoneOwner: record.recordID.zoneID.ownerName)
            next.rows[key]?[id] = .event(event, origin: origin)
            resolved.append(.init(event: event, origin: origin))
        }

        return resolved
    }

    /// An older client can rewrite the payload without updating the derived
    /// scalars; the mismatch is reported so AppStore schedules a repair pass.
    private func recordScalarMismatch(row: NSManagedObject, event: CareEvent) {
        let scalars = event.scalarFields
        if row.value(forKey: "kind") as? String != scalars.kind
            || row.value(forKey: "endAt") as? Date != scalars.endAt
        {
            scalarRepairIDs.insert(event.id)
        }
    }

    private func decode(_ row: NSManagedObject) throws -> DiaryRecord {
        guard let payload = row.value(forKey: "payload") as? Data else { throw CocoaError(.coderReadCorrupt) }
        #if DEBUG
            decodedRows += 1
        #endif
        let decoder = JSONDecoder()
        switch row.entity.name {
        case "BabyRecord":
            var baby = try decoder.decode(Baby.self, from: payload)
            baby.birthMeasurementsCompleted = row.value(forKey: "birthMeasurementsCompleted") as? Bool == true
            return .baby(baby, shared: row.objectID.persistentStore?.url?.lastPathComponent == "Malysh-shared.sqlite")
        case "EventRecord":
            let event = try decoder.decode(CareEvent.self, from: payload)
            recordScalarMismatch(row: row, event: event)
            return .event(event)
        case "MeasurementRecord":
            return try .measurement(decoder.decode(ChildMeasurement.self, from: payload))
        case "PhotoRecord":
            return try .photo(decoder.decode(BabyPhoto.self, from: payload))
        default:
            throw CocoaError(.coderReadCorrupt)
        }
    }
}
