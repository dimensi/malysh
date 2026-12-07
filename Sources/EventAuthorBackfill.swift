@preconcurrency import CoreData
import Foundation

/// A remembered planning outcome for one legacy event, keyed by event UUID and
/// version. The stored origin (or its absence) lets later recovery passes skip
/// the CloudKit `record(for:)` lookup; an edit makes the attempt stale.
struct EventAuthorBackfillAttempt: Codable, Equatable, Sendable {
    let eventID: UUID
    let babyID: UUID
    let createdAt: Date
    let modifiedAt: Date
    let origin: DiaryRecord.EventOrigin?

    init(event: CareEvent, origin: DiaryRecord.EventOrigin?) {
        eventID = event.id
        babyID = event.babyID
        createdAt = event.createdAt
        modifiedAt = event.modifiedAt
        self.origin = origin
    }

    func matches(_ event: CareEvent) -> Bool {
        event.id == eventID && event.babyID == babyID && event.createdAt == createdAt
            && event.modifiedAt == modifiedAt
    }
}

/// An unsigned legacy snapshot plus the confirmed author to persist in its payload.
struct EventAuthorBackfillRequest: Sendable {
    let event: CareEvent
    let author: EventAuthor
}

/// The verified stored event of a completed request: `expected` is the snapshot
/// the write was checked against, `event` differs from it only in `createdBy`.
struct EventAuthorBackfillResult: Sendable {
    let expected: CareEvent
    let event: CareEvent
}

struct EventAuthorBackfillPlan: Sendable {
    let requests: [EventAuthorBackfillRequest]
    let attempts: [EventAuthorBackfillAttempt]
}

enum EventAuthorBackfill {
    /// Resolves recovery candidates into write requests and negative attempts.
    /// The only author-resolution rule stays `FamilySnapshot.recoveredEventAuthor`;
    /// an already signed candidate is skipped, an unresolvable one is remembered.
    static func plan(
        candidates: [DiaryOriginRecovery.Candidate],
        babies: [UUID: Baby],
        families: [UUID: FamilySnapshot?],
        currentUserRecordName: String?
    ) -> EventAuthorBackfillPlan {
        var requests: [EventAuthorBackfillRequest] = []
        var attempts: [EventAuthorBackfillAttempt] = []
        var seen: Set<UUID> = []
        for candidate in candidates where seen.insert(candidate.event.id).inserted {
            let event = candidate.event
            guard event.createdBy == nil, let baby = babies[event.babyID] else { continue }
            let author = candidate.origin.flatMap { origin in
                FamilySnapshot.recoveredEventAuthor(
                    creatorRecordName: origin.creator,
                    zoneOwnerName: origin.zoneOwner,
                    family: families[event.babyID] ?? nil,
                    profiles: baby.parentProfiles,
                    currentUserRecordName: currentUserRecordName
                )
            }
            if let author {
                requests.append(EventAuthorBackfillRequest(event: event, author: author))
            } else {
                attempts.append(EventAuthorBackfillAttempt(event: event, origin: candidate.origin))
            }
        }

        return EventAuthorBackfillPlan(requests: requests, attempts: attempts)
    }
}

/// Local planning outcomes of the one-time author backfill. This file stays on
/// this device and is never part of a diary payload.
@MainActor
final class EventAuthorBackfillCache {
    private let url: URL?
    private var entries: [String: EventAuthorBackfillAttempt]?

    init(directory: URL, inMemory: Bool) {
        url = inMemory ? nil : directory.appendingPathComponent("EventAuthorBackfills.json")
    }

    func attempts() -> [UUID: EventAuthorBackfillAttempt] {
        try? loadIfNeeded()
        var result: [UUID: EventAuthorBackfillAttempt] = [:]
        for (key, attempt) in entries ?? [:] {
            if let id = UUID(uuidString: key) {
                result[id] = attempt
            }
        }

        return result
    }

    func remember(_ attempts: [EventAuthorBackfillAttempt]) throws {
        try loadIfNeeded()
        var updated = entries ?? [:]
        var changed = false
        for attempt in attempts {
            let key = attempt.eventID.uuidString
            if updated[key] != attempt {
                updated[key] = attempt
                changed = true
            }
        }
        guard changed else { return }
        try write(updated)
    }

    func remove(eventIDs: Set<UUID>) throws {
        try loadIfNeeded()
        let keys = Set(eventIDs.map(\.uuidString))
        let updated = (entries ?? [:]).filter { !keys.contains($0.key) }
        guard updated != entries else { return }
        try write(updated)
    }

    func retain(babyIDs: Set<UUID>) throws {
        try loadIfNeeded()
        let updated = (entries ?? [:]).filter { babyIDs.contains($0.value.babyID) }
        guard updated != entries else { return }
        try write(updated)
    }

    func forget(babyIDs: Set<UUID>) throws {
        try loadIfNeeded()
        let updated = (entries ?? [:]).filter { !babyIDs.contains($0.value.babyID) }
        guard updated != entries else { return }
        try write(updated)
    }

    func removeMissingOrigins() throws {
        try loadIfNeeded()
        let updated = (entries ?? [:]).filter { $0.value.origin != nil }
        guard updated != entries else { return }
        try write(updated)
    }

    func clear() throws {
        // Invalidate memory even if a disk write fails; never reuse a previous account.
        entries = [:]
        try write([:])
    }

    private func loadIfNeeded() throws {
        guard entries == nil else { return }
        guard let url, FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url)
        else {
            entries = [:]
            return
        }
        // A corrupt file behaves like an empty cache; the next write replaces it.
        entries = (try? JSONDecoder().decode([String: EventAuthorBackfillAttempt].self, from: data)) ?? [:]
    }

    private func write(_ updated: [String: EventAuthorBackfillAttempt]) throws {
        if let url {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try JSONEncoder().encode(updated).write(
                to: url,
                options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
            )
        }
        entries = updated
    }
}

extension Persistence {
    /// Writes confirmed legacy authors once into the existing JSON payloads on
    /// a private background context. Store-trump plus the post-save re-read keep
    /// a concurrent edit: only rows that still match the expected snapshot and
    /// verify after the save are returned. The "Malysh" transaction author keeps
    /// the write local, so the history drain never classifies it as a partner
    /// import and no partner notification is produced.
    func backfillEventAuthors(_ requests: [EventAuthorBackfillRequest]) async -> [EventAuthorBackfillResult] {
        guard isLoaded, !requests.isEmpty else { return [] }
        let container = container
        let context = container.newBackgroundContext()
        context.mergePolicy = NSMergeByPropertyStoreTrumpMergePolicy
        context.transactionAuthor = "Malysh"
        var results: [EventAuthorBackfillResult] = []
        for start in stride(from: 0, to: requests.count, by: 50) {
            let chunk = Array(requests[start ..< min(start + 50, requests.count)])
            let written = await context.perform {
                writeAuthorBackfillChunk(chunk, in: context, container: container)
            }
            results += written
            await context.perform { context.reset() }
        }

        return results
    }
}

private func authorBackfillRow(
    for event: CareEvent, in context: NSManagedObjectContext
) throws -> NSManagedObject? {
    let request = NSFetchRequest<NSManagedObject>(entityName: "EventRecord")
    request.predicate = NSPredicate(format: "id == %@ AND babyID == %@",
                                    event.id as NSUUID, event.babyID as NSUUID)
    request.shouldRefreshRefetchedObjects = true
    // Mirror the reader's deterministic duplicate-identity choice.
    return try context.fetch(request).min {
        $0.objectID.uriRepresentation().absoluteString < $1.objectID.uriRepresentation().absoluteString
    }
}

private func authorBackfillPayload(_ payload: Data, author: EventAuthor) -> Data? {
    // Patch the existing JSON object instead of re-encoding `CareEvent`: this
    // preserves unknown/future keys and explicit nulls in the legacy payload.
    guard var object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
          let authorData = try? JSONEncoder().encode(author),
          let authorObject = try? JSONSerialization.jsonObject(with: authorData)
    else { return nil }
    object["createdBy"] = authorObject
    return try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
}

private func authorBackfillMutation(
    for request: EventAuthorBackfillRequest,
    in context: NSManagedObjectContext,
    container: NSPersistentCloudKitContainer
) -> (row: NSManagedObject, data: Data)? {
    guard let row = try? authorBackfillRow(for: request.event, in: context),
          container.canUpdateRecord(forManagedObjectWith: row.objectID),
          let payload = row.value(forKey: "payload") as? Data,
          let current = try? JSONDecoder().decode(CareEvent.self, from: payload),
          current.createdBy == nil, current == request.event,
          let data = authorBackfillPayload(payload, author: request.author)
    else { return nil }
    return (row, data)
}

private func writeAuthorBackfillChunk(
    _ requests: [EventAuthorBackfillRequest],
    in context: NSManagedObjectContext,
    container: NSPersistentCloudKitContainer
) -> [EventAuthorBackfillResult] {
    var written: [EventAuthorBackfillRequest] = []
    for request in requests {
        guard let mutation = authorBackfillMutation(for: request, in: context, container: container)
        else { continue }
        // The payload is the only written field: timestamps, scalars and relationships stay untouched.
        mutation.row.setValue(mutation.data, forKey: "payload")
        written.append(request)
    }
    guard !written.isEmpty else { return [] }
    do {
        try context.save()
    } catch {
        // Skip the whole chunk; the next confirmed account check can retry it.
        context.rollback()
        return []
    }
    return written.compactMap { request in
        guard let row = try? authorBackfillRow(for: request.event, in: context),
              let payload = row.value(forKey: "payload") as? Data,
              let stored = try? JSONDecoder().decode(CareEvent.self, from: payload)
        else { return nil }
        var unsigned = stored
        unsigned.createdBy = nil
        // Verify the merge neither lost a concurrent edit nor dropped the author.
        guard stored.createdBy == request.author, unsigned == request.event else { return nil }
        return EventAuthorBackfillResult(expected: request.event, event: stored)
    }
}
