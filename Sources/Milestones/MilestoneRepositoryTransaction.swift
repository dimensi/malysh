@preconcurrency import CoreData
import Foundation
import os

enum MilestoneRepositoryOperation: Equatable, Sendable {
    case fetch, generate, refresh(MilestoneKind)
}

struct MilestoneRepositoryRoot: Equatable, Sendable {
    let babyID: UUID
    let uri: URL
    let storeID: String
    let payload: Data
}

/// Managed objects never leave their context queue; only values cross back to the repository.
final class MilestoneRepositoryTransaction: Sendable {
    private let context: NSManagedObjectContext
    private let verifier: NSManagedObjectContext
    private let cancelled = OSAllocatedUnfairLock(initialState: false)

    init(container: NSPersistentCloudKitContainer) {
        context = container.newBackgroundContext()
        verifier = container.newBackgroundContext()
    }

    func cancel() {
        cancelled.withLock { $0 = true }
    }

    func prepare(babyID: UUID) async throws -> MilestoneRepositoryRoot {
        try await context.perform {
            try self.checkCancellation()
            if self.context.persistentStoreCoordinator?.persistentStores.allSatisfy({ !$0.isReadOnly }) == true {
                try self.context.setQueryGenerationFrom(.current)
            }
            return try Self.identity(for: Self.root(babyID: babyID, context: self.context), babyID: babyID)
        }
    }

    func verify(root: MilestoneRepositoryRoot) async throws {
        try await verifier.perform {
            defer { self.verifier.reset() }
            try self.checkCancellation()
            let current = try Self.root(babyID: root.babyID, context: self.verifier)
            guard try Self.identity(for: current, babyID: root.babyID) == root else {
                throw Persistence.Failure.diaryChanged
            }
        }
    }

    func stage(root: MilestoneRepositoryRoot, operation: MilestoneRepositoryOperation, asOf: Date,
               cloudOpenedAt: Date?, cloudFallback: Bool = false) async throws -> [MilestoneSnapshot]
    {
        let localDay = CivilDay(date: asOf)
        return try await context.perform {
            try self.checkCancellation()
            let object = try Self.root(babyID: root.babyID, context: self.context)
            guard let store = object.objectID.persistentStore else { throw Persistence.Failure.missingStore }
            let baby = try JSONDecoder().decode(Baby.self, from: root.payload)
            guard baby.id == root.babyID else { throw CocoaError(.coderReadCorrupt) }
            let profileWindows = MilestoneCalendar.windows(for: baby)
            let windows = profileWindows.filter {
                let end = $0.period.endDayExclusive
                return (end.year, end.month, end.day) <= (localDay.year, localDay.month, localDay.day)
            }
            let imported = try !cloudFallback && (operation == .fetch
                || cloudOpenedAt.map { try self.hasCompletedImport(store: store, since: $0) } != false)
            if case let .refresh(kind) = operation {
                guard windows.contains(where: { $0.id.kind == kind })
                else { throw MilestoneRepositoryFailure.notReached }
                if !imported {
                    throw MilestoneRepositoryFailure.importPending
                }
            }

            let rows = try self.candidates(babyID: baby.id, store: store)
            if operation != .fetch {
                self.context.transactionAuthor = milestoneTransactionAuthor
                self.removeRedundantRows(rows, profileWindows: profileWindows, availableWindows: windows)
            }
            return try self.stageSnapshots(
                operation: operation, asOf: asOf, profile: (baby.name, windows),
                source: Source(root: object, store: store, rows: rows), imported: imported
            )
        }
    }

    func save() async throws {
        try await context.perform {
            try self.checkCancellation()
            if self.context.hasChanges {
                try self.context.save()
            }
        }
    }

    func reset() async {
        await context.perform { self.context.reset() }
    }

    private struct Source {
        let root: NSManagedObject
        let store: NSPersistentStore
        let rows: [MilestoneKind: [Candidate]]
    }

    private func stageSnapshots(operation: MilestoneRepositoryOperation, asOf: Date,
                                profile: (name: String, windows: [MilestoneWindow]), source: Source,
                                imported: Bool) throws -> [MilestoneSnapshot]
    {
        let windows = profile.windows
        let targets = windows.filter { window in
            switch operation {
            case .fetch: return false
            case let .refresh(kind): return window.id.kind == kind
            case .generate:
                guard let payload = source.rows[window.id.kind]?.first?.snapshot.payload else { return true }
                return payload.window != window
                    || (imported && window.period.endExclusive <= asOf && payload.status == .preliminary)
            }
        }
        var replacements: [MilestoneKind: MilestoneSnapshot] = [:]
        if let first = targets.first, let last = targets.last {
            let start = min(
                first.period.start,
                targets.compactMap { $0.monthPeriods.first?.start }.min() ?? first.period.start
            )
            let inputs = try inputs(
                babyID: first.id.babyID, store: source.store, start: start, end: last.period.endExclusive, asOf: asOf
            )
            for window in targets {
                try checkCancellation()
                let timerIntersects = inputs.events.contains {
                    ($0.kind == .sleep || $0.kind == .breast) && $0.end == nil
                        && $0.start < window.period.endExclusive && $0.start < asOf
                }
                let status: MilestoneStatus = imported && window.period.endExclusive <= asOf && !timerIntersects
                    ? .complete : .preliminary
                let payload = MilestoneAggregation.makePayload(
                    window: window, babyName: profile.name, events: inputs.events, measurements: inputs.measurements,
                    asOf: asOf, status: status
                )
                replacements[window.id.kind] = try stageReplacement(payload, source: source)
            }
        }

        return windows.compactMap { window in
            if let replacement = replacements[window.id.kind] {
                return replacement
            }
            guard let snapshot = source.rows[window.id.kind]?.first?.snapshot,
                  snapshot.payload.window == window
            else { return nil }
            return snapshot
        }
    }

    private func removeRedundantRows(_ rows: [MilestoneKind: [Candidate]], profileWindows: [MilestoneWindow],
                                     availableWindows: [MilestoneWindow])
    {
        let available = Set(availableWindows.map(\.id.kind))
        let current = Dictionary(uniqueKeysWithValues: profileWindows.map { ($0.id.kind, $0) })
        for (kind, candidates) in rows {
            // Keep the current winner's revision when replacing an available window.
            // A future row can already exist on another device: keep it if its window still matches.
            let retained = available.contains(kind)
                ? candidates.first
                : candidates.first { $0.snapshot.payload.window == current[kind] }
            for candidate in candidates where candidate.object != retained?.object {
                context.delete(candidate.object)
            }
        }
    }

    private func stageReplacement(_ payload: MilestonePayload, source: Source) throws -> MilestoneSnapshot? {
        // Compare persisted wire values (including second-precision dates), not freshly aggregated dates.
        let normalized = try MilestoneJSON.decodePayload(MilestoneJSON.encodePayload(payload))
        let winner = source.rows[payload.id.kind]?.first
        if let current = winner?.snapshot.payload, Self.sameContent(current, normalized) {
            return nil
        }

        let snapshot = MilestoneSnapshot(
            payload: normalized,
            generatedAt: Date(),
            revision: (winner?.snapshot.revision ?? 0) + 1
        )
        let object: NSManagedObject
        if let winner {
            object = winner.object
        } else {
            object = NSEntityDescription.insertNewObject(forEntityName: "MilestoneRecord", into: context)
            context.assign(object, to: source.store)
        }
        let encoded = try MilestoneJSON.encode(snapshot)
        let stored = try MilestoneJSON.decode(encoded)
        object.setValue(payload.id.babyID, forKey: "babyID")
        object.setValue(payload.id.kind.rawValue, forKey: "kind")
        object.setValue(source.root, forKey: "baby")
        object.setValue(stored.generatedAt, forKey: "generatedAt")
        object.setValue(encoded, forKey: "payload")
        return stored
    }

    private struct Candidate {
        let object: NSManagedObject
        let snapshot: MilestoneSnapshot
    }

    private func candidates(babyID: UUID, store: NSPersistentStore) throws -> [MilestoneKind: [Candidate]] {
        let request = NSFetchRequest<NSManagedObject>(entityName: "MilestoneRecord")
        request.affectedStores = [store]
        request.predicate = NSPredicate(format: "babyID == %@", babyID as NSUUID)
        var result: [MilestoneKind: [Candidate]] = [:]
        for object in try context.fetch(request) {
            try checkCancellation()
            let snapshot = try MilestoneJSON.decode(Self.payload(of: object))
            guard snapshot.id.babyID == babyID, object.value(forKey: "kind") as? String == snapshot.id.kind.rawValue
            else { throw CocoaError(.coderReadCorrupt) }
            result[snapshot.id.kind, default: []].append(Candidate(object: object, snapshot: snapshot))
        }
        return try result.mapValues { try $0.sorted(by: Self.preferred) }
    }

    private static func preferred(_ lhs: Candidate, _ rhs: Candidate) throws -> Bool {
        if lhs.snapshot.revision != rhs.snapshot.revision {
            return lhs.snapshot.revision > rhs.snapshot.revision
        }
        if lhs.snapshot.payload.status != rhs.snapshot.payload.status {
            return lhs.snapshot.payload.status == .complete
        }
        if lhs.snapshot.payload.asOf != rhs.snapshot.payload.asOf {
            return lhs.snapshot.payload.asOf > rhs.snapshot.payload.asOf
        }
        let lhsBytes = try MilestoneJSON.encodePayload(lhs.snapshot.payload)
        let rhsBytes = try MilestoneJSON.encodePayload(rhs.snapshot.payload)
        return lhsBytes.lexicographicallyPrecedes(rhsBytes)
    }

    private static func sameContent(_ lhs: MilestonePayload, _ rhs: MilestonePayload) -> Bool {
        lhs.schemaVersion == rhs.schemaVersion && lhs.window == rhs.window && lhs.babyName == rhs.babyName
            && lhs.status == rhs.status && lhs.illustrationID == rhs.illustrationID && lhs.totalDays == rhs.totalDays
            && lhs.livedDays == rhs.livedDays && lhs.coverage == rhs.coverage && lhs.totals == rhs.totals
            && lhs.daily == rhs.daily && lhs.months == rhs.months && lhs.yearlyStatistics == rhs.yearlyStatistics
    }

    private func hasCompletedImport(store: NSPersistentStore, since openedAt: Date) throws -> Bool {
        let events = NSPersistentCloudKitContainerEventRequest.fetchForEvents()
        events.predicate = NSPredicate(
            format: "type == %d AND startDate >= %@ AND endDate != nil AND succeeded == YES",
            NSPersistentCloudKitContainer.EventType.import.rawValue, openedAt as NSDate
        )
        let request = NSPersistentCloudKitContainerEventRequest.fetchEvents(matchingFetch: events)
        guard let result = try context.execute(request) as? NSPersistentCloudKitContainerEventResult,
              let imports = result.result as? [NSPersistentCloudKitContainer.Event]
        else { return false }
        return imports.contains { $0.storeIdentifier == store.identifier }
    }

    private static func root(babyID: UUID, context: NSManagedObjectContext) throws -> NSManagedObject {
        let request = NSFetchRequest<NSManagedObject>(entityName: "BabyRecord")
        request.predicate = NSPredicate(format: "id == %@", babyID as NSUUID)
        request.fetchLimit = 2
        let matches = try context.fetch(request)
        guard let root = matches.first else { throw Persistence.Failure.missingBaby }
        guard matches.count == 1 else { throw Persistence.Failure.diaryChanged }
        return root
    }

    private static func identity(for root: NSManagedObject, babyID: UUID) throws -> MilestoneRepositoryRoot {
        guard let store = root.objectID.persistentStore else { throw Persistence.Failure.missingStore }
        return try MilestoneRepositoryRoot(
            babyID: babyID, uri: root.objectID.uriRepresentation(), storeID: store.identifier,
            payload: payload(of: root)
        )
    }

    private static func payload(of object: NSManagedObject) throws -> Data {
        guard let data = object.value(forKey: "payload") as? Data else { throw CocoaError(.coderReadCorrupt) }
        return data
    }

    private func checkCancellation() throws {
        if cancelled.withLock({ $0 }) {
            throw CancellationError()
        }
    }
}

private extension MilestoneRepositoryTransaction {
    func inputs(babyID: UUID, store: NSPersistentStore, start: Date, end: Date, asOf: Date)
        throws -> (events: [CareEvent], measurements: [ChildMeasurement])
    {
        // Legacy clients can leave kind/endAt stale. An older start may still
        // overlap the window as sleep, so only payloads decide the lower bound.
        let eventPredicate = NSPredicate(
            format: "babyID == %@ AND (start == nil OR (start < %@ AND start <= %@))",
            babyID as NSUUID, end as NSDate, asOf as NSDate
        )
        let measurementPredicate = NSPredicate(
            format: "babyID == %@ AND (measuredAt == nil OR (measuredAt >= %@ AND measuredAt < %@ AND measuredAt <= %@))",
            babyID as NSUUID, start as NSDate, end as NSDate, asOf as NSDate
        )
        let events: [CareEvent] = try readInputs(
            ("EventRecord", "start"), store: store, predicate: eventPredicate,
            keys: (\.id, \.modifiedAt)
        ) {
            $0.babyID == babyID && $0.start < end && $0.start <= asOf
                && ($0.start >= start || ($0.kind == .sleep && ($0.end ?? asOf) > start)
                    || ($0.kind == .breast && $0.end == nil && asOf > start))
        }
        let measurements: [ChildMeasurement] = try readInputs(
            ("MeasurementRecord", "measuredAt"), store: store, predicate: measurementPredicate,
            keys: (\.id, \.modifiedAt)
        ) {
            $0.babyID == babyID && $0.measuredAt >= start && $0.measuredAt < end && $0.measuredAt <= asOf
        }
        return (events, measurements)
    }

    func readInputs<Value: Decodable>(
        _ source: (entity: String, dateKey: String), store: NSPersistentStore, predicate: NSPredicate,
        keys: (id: KeyPath<Value, UUID>, modifiedAt: KeyPath<Value, Date>), includes: (Value) -> Bool
    ) throws -> [Value] {
        let request = NSFetchRequest<NSDictionary>(entityName: source.entity)
        request.affectedStores = [store]
        request.resultType = .dictionaryResultType
        request.predicate = predicate
        request.sortDescriptors = [
            NSSortDescriptor(key: source.dateKey, ascending: true),
            NSSortDescriptor(key: "id", ascending: true),
        ]
        request.propertiesToFetch = ["payload"]
        request.fetchLimit = 128

        let decoder = JSONDecoder()
        var unique: [UUID: (value: Value, bytes: Data)] = [:]
        while true {
            try checkCancellation()
            let count = try autoreleasepool {
                let page = try context.fetch(request)
                for row in page {
                    try checkCancellation()
                    guard let bytes = row["payload"] as? Data else { throw CocoaError(.coderReadCorrupt) }
                    let value = try decoder.decode(Value.self, from: bytes)
                    guard includes(value) else { continue }
                    let key = value[keyPath: keys.id]
                    if let previous = unique[key] {
                        let time = value[keyPath: keys.modifiedAt]
                        let previousTime = previous.value[keyPath: keys.modifiedAt]
                        guard time > previousTime ||
                            (time == previousTime && bytes.lexicographicallyPrecedes(previous.bytes))
                        else { continue }
                    }
                    unique[key] = (value, bytes)
                }
                return page.count
            }
            if count < request.fetchLimit {
                break
            }
            request.fetchOffset += count
        }
        return unique.sorted { $0.key.uuidString < $1.key.uuidString }.map(\.value.value)
    }
}
