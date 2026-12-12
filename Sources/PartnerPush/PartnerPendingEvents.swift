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
    /// Milliseconds since 1970.
    let occurredAt: Int64
    var receivedAt: Date

    init(eventID: UUID, diaryID: UUID, kind: String, start: Int64, end: Int64? = nil, side: String? = nil,
         bottleType: String? = nil, volumeML: Int? = nil, diaperType: String? = nil, actorRole: String? = nil,
         deleted: Bool? = nil, occurredAt: Int64, receivedAt: Date = Date())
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
        self.occurredAt = occurredAt
        self.receivedAt = receivedAt
    }

    private enum CodingKeys: String, CodingKey {
        case eventID, diaryID, kind, start, end, side, bottleType, volumeML, diaperType, actorRole, deleted,
             occurredAt, receivedAt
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
        occurredAt = try values.decode(Int64.self, forKey: .occurredAt)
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

    private static var directory: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppConfiguration.appGroup)?
            .appendingPathComponent("PartnerPendingEvents", isDirectory: true)
    }

    static func upsert(_ event: PartnerPendingEvent) {
        guard let directory else { return }
        let url = directory.appendingPathComponent(fileName(eventID: event.eventID))
        // A delayed or replayed push must not roll the cached state back: only a
        // strictly newer revision (or a terminal timer at the same revision)
        // replaces the file, so an ignored push never resets `receivedAt`.
        if let data = try? Data(contentsOf: url),
           let existing = try? JSONDecoder().decode(PartnerPendingEvent.self, from: data),
           !shouldReplace(existing: existing, with: event)
        {
            return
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
        }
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

    static func remove(eventID: UUID) {
        guard let directory else { return }
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(fileName(eventID: eventID)))
    }

    /// Events sorted by start ascending, pruning entries not refreshed within
    /// the retention window. Malformed files are ignored, not deleted.
    static func all() -> [PartnerPendingEvent] {
        guard let directory,
              let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        else { return [] }
        let cutoff = Date().addingTimeInterval(-maxAge)
        var events: [PartnerPendingEvent] = []
        for file in files {
            guard let event = try? JSONDecoder().decode(PartnerPendingEvent.self, from: Data(contentsOf: file))
            else { continue }
            if event.receivedAt < cutoff {
                try? FileManager.default.removeItem(at: file)
            } else {
                events.append(event)
            }
        }
        return events.sorted {
            ($0.start, $0.eventID.uuidString) < ($1.start, $1.eventID.uuidString)
        }
    }

    private static func fileName(eventID: UUID) -> String {
        "partner.\(eventID.uuidString)"
    }
}
