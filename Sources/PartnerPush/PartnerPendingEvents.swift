import Foundation

/// A partner event delivered by a relay push before CloudKit imports its row.
/// Shared by the notification service extension and the app: the extension
/// caches the event in the app group, the app maps it into the diary projection.
/// Kinds and roles stay plain strings because the extension does not compile
/// `EventKind`.
struct PartnerPendingEvent: Codable, Equatable, Sendable {
    let eventID: UUID
    let diaryID: UUID
    /// sleep, breast, bottle, diaper.
    let kind: String
    /// Milliseconds since 1970.
    let start: Int64
    /// Milliseconds since 1970.
    let end: Int64?
    /// left/right.
    let side: String?
    /// formula/expressed.
    let bottleType: String?
    let volumeML: Int?
    /// wet/dirty/mixed.
    let diaperType: String?
    /// mother/father/parent.
    let actorRole: String?
    let deleted: Bool?
    /// `true` only for a feed excluded from reminders; absent in pushes from older relays.
    let excludedFromReminders: Bool?
    /// Accumulated breast-feeding seconds per side.
    let leftSeconds: Double?
    let rightSeconds: Double?
    /// Milliseconds since 1970; the current side's start for an active timer.
    let sideStartedAt: Int64?
    /// Milliseconds since 1970.
    let occurredAt: Int64
    var receivedAt: Date

    init(eventID: UUID, diaryID: UUID, kind: String, start: Int64, end: Int64? = nil, side: String? = nil,
         bottleType: String? = nil, volumeML: Int? = nil, diaperType: String? = nil, actorRole: String? = nil,
         deleted: Bool? = nil, leftSeconds: Double? = nil, rightSeconds: Double? = nil,
         sideStartedAt: Int64? = nil, occurredAt: Int64, receivedAt: Date = Date(),
         excludedFromReminders: Bool? = nil)
    {
        self.eventID = eventID
        self.diaryID = diaryID
        self.kind = kind
        self.start = start
        self.end = end
        self.side = side
        self.bottleType = bottleType
        self.volumeML = volumeML
        self.diaperType = diaperType
        self.actorRole = actorRole
        self.deleted = deleted
        self.leftSeconds = leftSeconds
        self.rightSeconds = rightSeconds
        self.sideStartedAt = sideStartedAt
        self.occurredAt = occurredAt
        self.receivedAt = receivedAt
        self.excludedFromReminders = excludedFromReminders
    }

    private enum CodingKeys: String, CodingKey {
        case eventID, diaryID, kind, start, end, side, bottleType, volumeML, diaperType, actorRole, deleted,
             leftSeconds, rightSeconds, sideStartedAt, occurredAt, receivedAt, excludedFromReminders
    }

    /// Milliseconds since 1970: the revision clock the relay pushes and the
    /// card mirror share for `occurredAt`.
    static func milliseconds(_ date: Date) -> Int64 {
        Int64(date.timeIntervalSince1970 * 1000)
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        eventID = try values.decode(UUID.self, forKey: .eventID)
        diaryID = try values.decode(UUID.self, forKey: .diaryID)
        kind = try values.decode(String.self, forKey: .kind)
        start = try values.decode(Int64.self, forKey: .start)
        end = try values.decodeIfPresent(Int64.self, forKey: .end)
        side = try values.decodeIfPresent(String.self, forKey: .side)
        bottleType = try values.decodeIfPresent(String.self, forKey: .bottleType)
        volumeML = try values.decodeIfPresent(Int.self, forKey: .volumeML)
        diaperType = try values.decodeIfPresent(String.self, forKey: .diaperType)
        actorRole = try values.decodeIfPresent(String.self, forKey: .actorRole)
        deleted = try values.decodeIfPresent(Bool.self, forKey: .deleted)
        leftSeconds = try values.decodeIfPresent(Double.self, forKey: .leftSeconds)
        rightSeconds = try values.decodeIfPresent(Double.self, forKey: .rightSeconds)
        sideStartedAt = try values.decodeIfPresent(Int64.self, forKey: .sideStartedAt)
        occurredAt = try values.decode(Int64.self, forKey: .occurredAt)
        excludedFromReminders = try values.decodeIfPresent(Bool.self, forKey: .excludedFromReminders)
        // A push payload never carries receivedAt; the store writes it.
        receivedAt = try values.decodeIfPresent(Date.self, forKey: .receivedAt) ?? Date()
    }

    /// Decodes the `partnerEvent` dictionary the relay push carries alongside the
    /// legacy flat keys. Nil for an absent or malformed payload keeps pushes from
    /// old relays working.
    static func fromPush(_ userInfo: [AnyHashable: Any]) -> PartnerPendingEvent? {
        guard let payload = partnerEventPayload(userInfo),
              let data = try? JSONSerialization.data(withJSONObject: payload),
              let event = try? JSONDecoder().decode(PartnerPendingEvent.self, from: data)
        else { return nil }
        var pending = event
        pending.receivedAt = Date()
        return pending
    }

    /// APNs bridges the payload dictionary as `NSDictionary`, not as a
    /// string-keyed Swift dictionary, so keys are normalized before
    /// `JSONSerialization` can consume the object.
    private static func partnerEventPayload(_ userInfo: [AnyHashable: Any]) -> [String: Any]? {
        guard let raw = userInfo["partnerEvent"] as? [AnyHashable: Any] else { return nil }
        var payload: [String: Any] = [:]
        for (key, value) in raw {
            guard let key = key as? String else { continue }
            payload[key] = value
        }
        return payload.isEmpty ? nil : payload
    }
}

/// A JSON file per event in the app-group `PartnerPendingEvents` directory —
/// the same layout as `PartnerTimers` — so the extension and the app never
/// read-modify-write the same file. All failures are ignored: the push already
/// alerted, and the CloudKit import stays the source of truth.
enum PartnerPendingEventStore {
    static let maxAge: TimeInterval = 14 * 24 * 60 * 60

    /// The app-group cache shared with the notification service extension;
    /// tests inject a temporary directory instead.
    private static var appGroupDirectory: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppConfiguration.appGroup)?
            .appendingPathComponent("PartnerPendingEvents", isDirectory: true)
    }

    /// Returns true only when the event was written; a tombstoned id, a
    /// revision older than or equal to the supersede marker or the cached one,
    /// and a write failure (or a missing container) leave the cache untouched
    /// and return false.
    @discardableResult
    static func upsert(_ event: PartnerPendingEvent, directory: URL? = appGroupDirectory) -> Bool {
        // A confirmed canonical deletion outlives the push: no replayed or
        // delayed push may resurrect the cached row.
        guard let directory, !isTombstoned(event.eventID, in: directory) else { return false }
        // A canonical import superseded the cached revision: only a strictly
        // newer push re-caches the row and clears the marker.
        if let superseded = supersededOccurredAt(event.eventID, in: directory) {
            guard event.occurredAt > superseded else { return false }
            clearSuperseded(event.eventID, in: directory)
        }
        let url = directory.appendingPathComponent(fileName(eventID: event.eventID))
        // A delayed or replayed push must not roll the cached state back: only a
        // strictly newer revision (or a terminal timer at the same revision)
        // replaces the file, so an ignored push never resets `receivedAt`.
        if let data = try? Data(contentsOf: url),
           let existing = try? JSONDecoder().decode(PartnerPendingEvent.self, from: data),
           !shouldReplace(existing: existing, with: event)
        {
            return false
        }
        var stored = event
        stored.receivedAt = Date()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.protectionKey: FileProtectionType
                                                        .completeUntilFirstUserAuthentication])
            try JSONEncoder().encode(stored)
                .write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            // A missing cached event only delays it until the import.
            return false
        }
        return true
    }

    /// The relay's `occurredAt` orders revisions of the same event: a strictly
    /// newer push replaces the cached one, an older push is dropped. At equal
    /// revisions a terminal timer state (an end) supersedes an active one, while
    /// identical states are idempotent and keep the cached `receivedAt`.
    static func shouldReplace(existing: PartnerPendingEvent, with new: PartnerPendingEvent) -> Bool {
        if new.occurredAt != existing.occurredAt {
            return new.occurredAt > existing.occurredAt
        }
        return new.end != nil && existing.end == nil
    }

    /// Removes the cached body without any marker: the id stays cacheable and
    /// a replayed push re-caches it. `supersede` and `confirmDeleted` build
    /// their retirement semantics on top of the body drop.
    static func remove(eventID: UUID, directory: URL? = appGroupDirectory) {
        guard let directory else { return }
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(fileName(eventID: eventID)))
    }

    /// Retires a pending entry a canonical row replaced: the body is dropped
    /// and a marker in `PartnerPendingEvents/Superseded` remembers the last
    /// accepted revision, so a replayed older/equal push stays ignored while a
    /// strictly newer one — a later ending push before its import — re-caches
    /// the row. A cached body strictly newer than the import's revision stays
    /// untouched without a marker: the canonical row replaced only the
    /// revision it saw.
    static func supersede(eventID: UUID, occurredAt: Int64, directory: URL? = appGroupDirectory) {
        guard let directory else { return }
        if let cached = cachedBody(eventID: eventID, in: directory), cached.occurredAt > occurredAt {
            return
        }
        remove(eventID: eventID, directory: directory)
        let url = supersededURL(eventID: eventID, in: directory)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true,
                                                    attributes: [.protectionKey: FileProtectionType
                                                        .completeUntilFirstUserAuthentication])
            try Data(String(occurredAt).utf8)
                .write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            // A missing marker only risks a replayed push re-caching the row.
        }
    }

    /// A confirmed canonical deletion: the body is dropped and a tombstone in
    /// `PartnerPendingEvents/Deleted` keeps a restart or a replayed push from
    /// resurrecting the row for the retention window.
    static func confirmDeleted(eventID: UUID, directory: URL? = appGroupDirectory) {
        guard let directory else { return }
        remove(eventID: eventID, directory: directory)
        let url = tombstoneURL(eventID: eventID, in: directory)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true,
                                                    attributes: [.protectionKey: FileProtectionType
                                                        .completeUntilFirstUserAuthentication])
            try Data().write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            // A missing tombstone only risks a re-shown row until the import.
        }
    }

    /// Drops every cached body of a diary: a removed diary must not leave
    /// pending rows behind. Tombstones stay, so a replayed push for a deleted
    /// event of that diary remains ignored.
    static func removeAll(diaryID: UUID, directory: URL? = appGroupDirectory) {
        guard let directory,
              let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        else { return }
        for file in files where !file.hasDirectoryPath {
            guard let event = try? JSONDecoder().decode(PartnerPendingEvent.self, from: Data(contentsOf: file)),
                  event.diaryID == diaryID
            else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Events sorted by start ascending, pruning entries not refreshed within
    /// the retention window. Malformed files are ignored, not deleted, and a
    /// tombstoned or superseded id never re-enters the projection — except a
    /// body strictly newer than the marker revision: a revision cached
    /// concurrently with the import survives and clears the stale marker.
    static func all(directory: URL? = appGroupDirectory) -> [PartnerPendingEvent] {
        guard let directory,
              let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        else { return [] }
        let cutoff = Date().addingTimeInterval(-maxAge)
        let tombstones = prunedMarkerFileNames(subdirectory: deletedDirectoryName, in: directory, cutoff: cutoff)
        let superseded = prunedSupersededRevisions(in: directory, cutoff: cutoff)
        var events: [PartnerPendingEvent] = []
        for file in files where !file.hasDirectoryPath {
            guard let event = try? JSONDecoder().decode(PartnerPendingEvent.self, from: Data(contentsOf: file))
            else { continue }
            let name = fileName(eventID: event.eventID)
            if event.receivedAt < cutoff {
                try? FileManager.default.removeItem(at: file)
                continue
            }
            // A confirmed deletion outlives every concurrent revision.
            if tombstones.contains(name) {
                continue
            }
            if let revision = superseded[name] {
                // The marker retired only revisions at or below the imported
                // one: a body that landed concurrently in the other order
                // stays valid until its own import and drops the stale marker.
                guard event.occurredAt > revision else { continue }
                clearSuperseded(event.eventID, in: directory)
            }
            events.append(event)
        }
        return events.sorted {
            ($0.start, $0.eventID.uuidString) < ($1.start, $1.eventID.uuidString)
        }
    }

    /// Marker file names in a subdirectory, deleting markers older than the
    /// retention window.
    private static func prunedMarkerFileNames(subdirectory: String, in directory: URL, cutoff: Date) -> Set<String> {
        guard let markers = try? FileManager.default.contentsOfDirectory(
            at: directory.appendingPathComponent(subdirectory, isDirectory: true),
            includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return [] }
        var names: Set<String> = []
        for marker in markers {
            if let date = try? marker.resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate, date < cutoff
            {
                try? FileManager.default.removeItem(at: marker)
            } else {
                names.insert(marker.lastPathComponent)
            }
        }
        return names
    }

    /// Supersede markers within the retention window, keyed by the cached
    /// body's file name; the value is the retired revision. Expired markers
    /// are deleted, and an unreadable one is treated as absent, matching the
    /// `upsert` guard.
    private static func prunedSupersededRevisions(in directory: URL, cutoff: Date) -> [String: Int64] {
        guard let markers = try? FileManager.default.contentsOfDirectory(
            at: directory.appendingPathComponent(supersededDirectoryName, isDirectory: true),
            includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return [:] }
        var revisions: [String: Int64] = [:]
        for marker in markers {
            guard let date = try? marker.resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate
            else { continue }
            guard date >= cutoff else {
                try? FileManager.default.removeItem(at: marker)
                continue
            }
            guard let data = try? Data(contentsOf: marker),
                  let text = String(data: data, encoding: .utf8),
                  let revision = Int64(text)
            else { continue }
            revisions[marker.lastPathComponent] = revision
        }
        return revisions
    }

    /// The currently cached body, or nil when absent, unreadable or malformed.
    private static func cachedBody(eventID: UUID, in directory: URL) -> PartnerPendingEvent? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(fileName(eventID: eventID)))
        else { return nil }
        return try? JSONDecoder().decode(PartnerPendingEvent.self, from: data)
    }

    static func isTombstoned(_ eventID: UUID, in directory: URL? = appGroupDirectory) -> Bool {
        guard let directory else { return false }
        let url = tombstoneURL(eventID: eventID, in: directory)
        guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        else { return false }
        return date >= Date().addingTimeInterval(-maxAge)
    }

    /// The revision a canonical import superseded, or nil when the marker is
    /// absent, unreadable or beyond the retention window.
    private static func supersededOccurredAt(_ eventID: UUID, in directory: URL) -> Int64? {
        let url = supersededURL(eventID: eventID, in: directory)
        guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              date >= Date().addingTimeInterval(-maxAge),
              let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8)
        else { return nil }
        return Int64(text)
    }

    private static func clearSuperseded(_ eventID: UUID, in directory: URL) {
        try? FileManager.default.removeItem(at: supersededURL(eventID: eventID, in: directory))
    }

    private static func tombstoneURL(eventID: UUID, in directory: URL) -> URL {
        directory.appendingPathComponent(deletedDirectoryName, isDirectory: true)
            .appendingPathComponent(fileName(eventID: eventID))
    }

    private static func supersededURL(eventID: UUID, in directory: URL) -> URL {
        directory.appendingPathComponent(supersededDirectoryName, isDirectory: true)
            .appendingPathComponent(fileName(eventID: eventID))
    }

    private static let deletedDirectoryName = "Deleted"
    private static let supersededDirectoryName = "Superseded"

    private static func fileName(eventID: UUID) -> String {
        "partner.\(eventID.uuidString)"
    }
}
