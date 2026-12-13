import CryptoKit
import Foundation

struct PartnerPushAck: Codable, Equatable, Sendable {
    enum Stage: String, Codable, Sendable {
        case nse
        case appBackground = "app_background"
        case appForeground = "app_foreground"
        case activityContent = "activity_content"
        case activityEnded = "activity_ended"
        case activityDismissed = "activity_dismissed"
        case activityStale = "activity_stale"
        case fallbackDelivered = "fallback_delivered"
    }

    enum Transition: String, Codable, Sendable { case created, updated, ended }

    let eventID: String
    let diaryID: String
    let stage: Stage
    let transition: Transition
    let observedAt: Int64
    let deliveryID: String?
    let activityID: String?
    private static let zeroID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))

    init?(eventID: UUID, diaryID: UUID, stage: Stage, transition: Transition, observedAt: Date = Date(),
          deliveryID: UUID? = nil, activityID: String? = nil)
    {
        guard eventID != Self.zeroID, diaryID != Self.zeroID, deliveryID != Self.zeroID, Self.valid(
            stage,
            transition: transition,
            hasDelivery: deliveryID != nil,
            hasActivity: activityID != nil
        )
        else { return nil }
        self.eventID = eventID.uuidString.lowercased()
        self.diaryID = diaryID.uuidString.lowercased()
        self.stage = stage
        self.transition = transition
        self.observedAt = Self.milliseconds(observedAt)
        self.deliveryID = deliveryID?.uuidString.lowercased()
        self.activityID = activityID
    }

    private static func valid(_ stage: Stage, transition: Transition, hasDelivery: Bool, hasActivity: Bool) -> Bool {
        switch stage {
        case .nse, .appBackground, .appForeground:
            hasDelivery && !hasActivity && transition != .updated
        case .activityContent:
            hasDelivery && hasActivity
        case .activityEnded, .activityDismissed:
            !hasDelivery && hasActivity && transition == .ended
        case .activityStale:
            !hasDelivery && hasActivity && transition == .updated
        case .fallbackDelivered:
            !hasDelivery && !hasActivity && transition != .updated
        }
    }

    static func milliseconds(_ date: Date) -> Int64 {
        Int64(date.timeIntervalSince1970 * 1000)
    }
}

/// Shared with the NSE. Only the app binds a scope or marks an observation sent.
struct PartnerPushAckQueue: Sendable {
    struct Scope: Codable, Equatable, Sendable {
        let key: String
        let generation: UUID
    }

    struct Entry: Codable, Sendable {
        let generation: UUID
        let ack: PartnerPushAck
        var sent = false
    }

    static let shared = Self(directory: FileManager.default
        .containerURL(forSecurityApplicationGroupIdentifier: AppConfiguration.appGroup)?
        .appendingPathComponent("PartnerPushAcks", isDirectory: true))
    let directory: URL?
    private var scopeFile: URL? {
        directory?.appendingPathComponent("scope")
    }

    func scope() -> Scope? {
        guard let scopeFile, let data = try? Data(contentsOf: scopeFile) else { return nil }
        return try? JSONDecoder().decode(Scope.self, from: data)
    }

    @discardableResult
    func bind(key: String) -> Scope? {
        if let scope = scope(), scope.key == key {
            return scope
        }
        guard let scopeFile else { return nil }
        let scope = Scope(key: key, generation: UUID())
        do {
            try prepareDirectory()
            try write(scope, to: scopeFile)
            return scope
        } catch {
            return nil
        }
    }

    func unbind() {
        if let scopeFile {
            try? FileManager.default.removeItem(at: scopeFile)
        }
    }

    func enqueue(_ ack: PartnerPushAck, in scope: Scope) {
        guard let directory, Self.isCurrent(ack, at: Date()) else { return }
        // Keep the observation's fingerprint across scope changes: rereading an
        // old ActivityKit state must not recreate the observation for a new key.
        let identity = [ack.diaryID, ack.eventID, ack.stage.rawValue, ack.transition.rawValue,
                        ack.deliveryID ?? "", ack.activityID ?? ""]
        let file = directory.appendingPathComponent(Self.digest(identity.joined(separator: "\n")))
            .appendingPathExtension("ack")
        let temporary = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("tmp")
        guard !FileManager.default.fileExists(atPath: file.path) else { return }
        // Publish a complete protected file without replacing the first observation,
        // including when the app and the service extension race one another.
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard (try? write(Entry(generation: scope.generation, ack: ack), to: temporary)) != nil else { return }
        try? FileManager.default.linkItem(at: temporary, to: file)
    }

    func pending(in scope: Scope?, now: Date = Date()) -> [(URL, Entry)] {
        guard let directory, let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return [] }
        return files.compactMap { file in
            if file.pathExtension == "tmp" {
                if let date = try? file.resourceValues(forKeys: [.contentModificationDateKey])
                    .contentModificationDate, now.timeIntervalSince(date) >= 86400
                {
                    try? FileManager.default.removeItem(at: file)
                }
                return nil
            }
            guard file.pathExtension == "ack", let data = try? Data(contentsOf: file),
                  let entry = try? JSONDecoder().decode(Entry.self, from: data) else { return nil }
            guard Self.isCurrent(entry.ack, at: now) else {
                try? FileManager.default.removeItem(at: file)
                return nil
            }
            guard entry.generation == scope?.generation, !entry.sent else { return nil }
            return (file, entry)
        }.sorted { $0.1.ack.observedAt < $1.1.ack.observedAt }
    }

    func markSent(_ batch: [(URL, Entry)]) {
        for (file, entry) in batch {
            // Keep the first observation until expiry so a later scan of delivered
            // notifications or current ActivityKit content cannot recreate it.
            var sent = entry
            sent.sent = true
            try? write(sent, to: file)
        }
    }

    static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func isCurrent(_ ack: PartnerPushAck, at date: Date) -> Bool {
        let age = PartnerPushAck.milliseconds(date) - ack.observedAt
        return (0 ..< 86_400_000).contains(age)
    }

    private func prepareDirectory() throws {
        guard var directory else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType
                                                    .completeUntilFirstUserAuthentication])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
    }

    private func write(_ value: some Encodable, to url: URL) throws {
        try JSONEncoder().encode(value).write(
            to: url,
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }
}
