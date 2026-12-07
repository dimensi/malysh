@preconcurrency import CoreData
import Foundation
import OSLog

private let eventScalarBackfillLog = Logger(subsystem: "dev.dimensi.malysh", category: "EventScalarBackfill")

/// Core Data reports an optimistic-lock failure under the error merge policy
/// either as a save conflict or as a merge error; both mean the whole batch
/// must roll back and re-derive from the current payload.
private func isEventScalarBackfillConflict(_ error: Error) -> Bool {
    let error = error as NSError
    guard error.domain == NSCocoaErrorDomain else { return false }

    return error.code == NSPersistentStoreSaveConflictsError || error.code == NSManagedObjectMergeError
}

/// Shared-store write access snapshot taken before the pass.
private struct EventScalarBackfillAccess {
    let sharedStoreIdentifier: String?
    let readOnlySharedBabyIDs: Set<UUID>
    let writableSharedBabyIDs: Set<UUID>
}

extension Persistence {
    /// Derives the indexed `kind`/`endAt` projection for rows written before V6.
    /// The JSON payload stays authoritative: a conflicting batch rolls back as a
    /// whole and is retried from the current payload. Property-level merge is
    /// deliberately avoided — it could keep a stale `endAt` beside a newer
    /// payload. The pass is idempotent, saves per batch, and cancellation between
    /// batches keeps the progress already saved. Rows of shared diaries without
    /// write access are never written.
    @discardableResult
    func backfillEventScalars(batchSize: Int = 200) async throws -> Int {
        guard isLoaded else { throw Failure.notLoaded }
        // Concurrent callers wait for the running pass instead of stacking writes.
        while eventScalarBackfillRunning {
            await withCheckedContinuation { eventScalarBackfillWaiters.append($0) }
        }
        // A store switch during the wait invalidates this caller's snapshot.
        guard isLoaded else { throw Failure.notLoaded }
        eventScalarBackfillRunning = true
        defer { releaseBackfillSlot() }

        // A store switch or reopen invalidates this pass's context.
        let generation = generation
        let access = try sharedDiaryAccess()
        let context = container.newBackgroundContext()
        context.transactionAuthor = eventScalarBackfillAuthor
        // A save conflict rolls the whole batch back; derived scalars are never
        // property-merged into a concurrently saved row.
        context.mergePolicy = NSMergePolicy.error
        var indexed = 0
        var failed: [NSManagedObjectID] = []
        var skipped: [NSManagedObjectID] = []
        var consecutiveConflicts = 0
        let start = ContinuousClock.now
        while !Task.isCancelled {
            // Stop the old pass instead of writing through its detached context.
            guard isLoaded, generation == self.generation else { break }
            let excluded = failed + skipped
            do {
                let batch = try await context.perform {
                    try EventScalarBackfillBatch.run(
                        context: context,
                        excluded: excluded,
                        batchSize: batchSize,
                        access: access
                    )
                }
                consecutiveConflicts = 0
                indexed += batch.indexed
                failed += batch.failed
                skipped += batch.skipped
                if batch.done {
                    break
                }
            } catch let error where isEventScalarBackfillConflict(error) {
                // Re-derive from the current payload: a row the local save already
                // indexed is skipped, an imported finished payload is indexed fresh.
                consecutiveConflicts += 1
                eventScalarBackfillLog.error(
                    "Event scalar backfill conflict #\(consecutiveConflicts): \(error.localizedDescription, privacy: .public)"
                )
                if consecutiveConflicts >= 3 {
                    throw error
                }
                continue
            }
        }
        eventScalarBackfillLog.info(
            "Event scalar backfill indexed \(indexed) rows in \(String(describing: start.duration(to: .now)))"
        )
        if !skipped.isEmpty {
            eventScalarBackfillLog.info("Event scalar backfill skipped \(skipped.count) read-only shared rows")
        }

        return indexed
    }

    /// Repairs scalars of already-indexed rows whose payload was rewritten by an
    /// older client: the reader reports the mismatched ids, and this pass
    /// rewrites `kind`/`endAt` from the current payload. Serialized with the
    /// full backfill through the same slot; same whole-chunk rollback guarantee.
    @discardableResult
    func reconcileEventScalars(ids: Set<UUID>) async throws -> Int {
        guard isLoaded, !ids.isEmpty else { return 0 }
        while eventScalarBackfillRunning {
            await withCheckedContinuation { eventScalarBackfillWaiters.append($0) }
        }
        // A store switch during the wait invalidates this caller's snapshot.
        guard isLoaded else { throw Failure.notLoaded }
        eventScalarBackfillRunning = true
        defer { releaseBackfillSlot() }

        let generation = generation
        let access = try sharedDiaryAccess()
        let context = container.newBackgroundContext()
        context.transactionAuthor = eventScalarBackfillAuthor
        // A save conflict rolls the whole chunk back; scalars are never merged.
        context.mergePolicy = NSMergePolicy.error
        var repaired = 0
        var remaining = Array(ids)
        var consecutiveConflicts = 0
        let start = ContinuousClock.now
        while !remaining.isEmpty {
            // Stop instead of writing through a detached context; cancellation
            // keeps the progress of completed chunks.
            guard isLoaded, generation == self.generation, !Task.isCancelled else { break }
            let chunk = Array(remaining.prefix(200))
            do {
                let chunkRepaired = try await context.perform {
                    try EventScalarBackfillBatch.reconcile(context: context, ids: chunk, access: access)
                }
                consecutiveConflicts = 0
                repaired += chunkRepaired
                remaining.removeFirst(chunk.count)
            } catch let error where isEventScalarBackfillConflict(error) {
                // Retry the same chunk from the current payload.
                consecutiveConflicts += 1
                eventScalarBackfillLog.error(
                    "Event scalar reconcile conflict #\(consecutiveConflicts): \(error.localizedDescription, privacy: .public)"
                )
                if consecutiveConflicts >= 3 {
                    throw error
                }
                continue
            }
        }
        eventScalarBackfillLog.info(
            "Event scalar reconcile repaired \(repaired) rows in \(String(describing: start.duration(to: .now)))"
        )

        return repaired
    }

    /// Access snapshot for the pass: a shared diary is writable only with
    /// enabled iCloud and a confirmed write permission. With iCloud off, a
    /// cached shared diary is never writable — the same rule the app applies
    /// to event and photo writes.
    private func sharedDiaryAccess() throws -> EventScalarBackfillAccess {
        var readOnly: Set<UUID> = []
        var writable: Set<UUID> = []
        for baby in try babies() {
            guard let object = try babyObject(id: baby.id),
                  object.objectID.persistentStore == sharedStore
            else { continue }
            if cloudEnabled, container.canUpdateRecord(forManagedObjectWith: object.objectID) {
                writable.insert(baby.id)
            } else {
                readOnly.insert(baby.id)
            }
        }

        return EventScalarBackfillAccess(
            sharedStoreIdentifier: sharedStore?.identifier,
            readOnlySharedBabyIDs: readOnly,
            writableSharedBabyIDs: writable
        )
    }

    private func releaseBackfillSlot() {
        eventScalarBackfillRunning = false
        let waiters = eventScalarBackfillWaiters
        eventScalarBackfillWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }
}

private struct EventScalarBackfillBatch {
    let indexed: Int
    let failed: [NSManagedObjectID]
    let skipped: [NSManagedObjectID]
    let done: Bool

    /// One batch on the caller-provided context queue. Rows are re-fetched right
    /// before deriving scalars; a save conflict rolls the whole batch back and is
    /// rethrown so the caller retries from the current payload. Corrupt payloads
    /// and read-only shared rows are excluded from the next fetch instead of
    /// looping the batch forever.
    static func run(
        context: NSManagedObjectContext,
        excluded: [NSManagedObjectID],
        batchSize: Int,
        access: EventScalarBackfillAccess
    ) throws -> Self {
        let request = NSFetchRequest<NSManagedObject>(entityName: "EventRecord")
        request.predicate = fetchPredicate(excluded: excluded, access: access)
        request.fetchLimit = max(1, batchSize)
        let candidates = try context.fetch(request).map(\.objectID)
        if candidates.isEmpty {
            return Self(indexed: 0, failed: [], skipped: [], done: true)
        }

        let refreshed = NSFetchRequest<NSManagedObject>(entityName: "EventRecord")
        refreshed.predicate = NSPredicate(format: "SELF IN %@", candidates)
        refreshed.shouldRefreshRefetchedObjects = true
        var indexed = 0
        var failed: [NSManagedObjectID] = []
        var skipped: [NSManagedObjectID] = []
        let decoder = JSONDecoder()
        for row in try context.fetch(refreshed) {
            if row.value(forKey: "kind") != nil {
                continue
            }
            if isReadOnlySharedRow(row, access: access) {
                skipped.append(row.objectID)
                continue
            }
            do {
                guard let payload = row.value(forKey: "payload") as? Data else {
                    throw CocoaError(.coderReadCorrupt)
                }
                let event = try decoder.decode(CareEvent.self, from: payload)
                let scalars = event.scalarFields
                row.setValue(scalars.kind, forKey: "kind")
                row.setValue(scalars.endAt, forKey: "endAt")
                indexed += 1
            } catch {
                failed.append(row.objectID)
                eventScalarBackfillLog.error(
                    "Event scalar backfill row failed: \(error.localizedDescription, privacy: .public)"
                )
            }
        }
        if context.hasChanges {
            do {
                try context.save()
            } catch let error where isEventScalarBackfillConflict(error) {
                // The whole batch rolls back; the caller re-derives from the
                // current payload instead of merging stale scalar properties.
                context.reset()
                throw error
            }
        }
        context.reset()

        return Self(indexed: indexed, failed: failed, skipped: skipped, done: false)
    }

    /// One reconcile chunk: rewrites `kind`/`endAt` only where the current
    /// payload differs. Missing or corrupt rows are skipped; read-only shared
    /// rows are never written. A save conflict rolls the whole chunk back and
    /// is rethrown for the caller to retry from the current payload.
    static func reconcile(
        context: NSManagedObjectContext,
        ids: [UUID],
        access: EventScalarBackfillAccess
    ) throws -> Int {
        let request = NSFetchRequest<NSManagedObject>(entityName: "EventRecord")
        request.predicate = NSPredicate(format: "id IN %@", ids.map { $0 as NSUUID })
        request.shouldRefreshRefetchedObjects = true
        var repaired = 0
        let decoder = JSONDecoder()
        for row in try context.fetch(request) {
            if isReadOnlySharedRow(row, access: access) {
                continue
            }
            do {
                guard let payload = row.value(forKey: "payload") as? Data else {
                    throw CocoaError(.coderReadCorrupt)
                }
                let event = try decoder.decode(CareEvent.self, from: payload)
                let scalars = event.scalarFields
                if row.value(forKey: "kind") as? String == scalars.kind,
                   row.value(forKey: "endAt") as? Date == scalars.endAt
                {
                    continue
                }
                row.setValue(scalars.kind, forKey: "kind")
                row.setValue(scalars.endAt, forKey: "endAt")
                repaired += 1
            } catch {
                eventScalarBackfillLog.error(
                    "Event scalar reconcile row failed: \(error.localizedDescription, privacy: .public)"
                )
            }
        }
        if context.hasChanges {
            do {
                try context.save()
            } catch let error where isEventScalarBackfillConflict(error) {
                // The whole chunk rolls back; the caller retries instead of
                // merging stale scalar properties.
                context.reset()
                throw error
            }
        }
        context.reset()

        return repaired
    }

    /// Read-only diaries are excluded upfront; the objectID exclusion covers
    /// this run's corrupt and skipped rows.
    private static func fetchPredicate(excluded: [NSManagedObjectID], access: EventScalarBackfillAccess)
        -> NSPredicate
    {
        var predicates = [NSPredicate(format: "kind == nil")]
        if !excluded.isEmpty {
            predicates.append(NSPredicate(format: "NOT (SELF IN %@)", excluded))
        }
        if !access.readOnlySharedBabyIDs.isEmpty {
            predicates.append(
                NSPredicate(format: "NOT (babyID IN %@)", access.readOnlySharedBabyIDs.map { $0 as NSUUID })
            )
        }

        return NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
    }

    /// Shared-store rows of diaries without confirmed write access stay on the
    /// payload-only fallback; private rows are always writable. The per-row
    /// check is a safety net for rows the upfront predicate cannot classify.
    private static func isReadOnlySharedRow(_ row: NSManagedObject, access: EventScalarBackfillAccess) -> Bool {
        guard let sharedStoreIdentifier = access.sharedStoreIdentifier,
              row.objectID.persistentStore?.identifier == sharedStoreIdentifier
        else { return false }
        let babyID = row.value(forKey: "babyID") as? UUID

        return babyID.map { !access.writableSharedBabyIDs.contains($0) } ?? true
    }
}
