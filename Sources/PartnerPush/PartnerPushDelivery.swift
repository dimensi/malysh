import Foundation
import UserNotifications

/// Shared by the notification service extension and the app. A file per delivery
/// avoids read-modify-write races between the two processes.
enum PartnerPushDelivery {
    static let summaryIdentifiersKey = "partnerSummaryIdentifiers"
    static let kindsKey = "partnerFallbackKinds"
    private static let detailsKey = "partnerNotifications.showDetails"

    static var showDetails: Bool {
        UserDefaults(suiteName: AppConfiguration.appGroup)?.object(forKey: detailsKey) as? Bool ?? true
    }

    static func setShowDetails(_ value: Bool) {
        UserDefaults(suiteName: AppConfiguration.appGroup)?.set(value, forKey: detailsKey)
    }

    static func identifier(eventID: UUID, transition: String) -> String {
        "partner.\(eventID.uuidString).\(transition)"
    }

    struct Payload: Sendable {
        let eventID: UUID
        let diaryID: UUID
        let transition: String
        let kind: String?
        let deliveryID: UUID?

        func acknowledgement(_ stage: PartnerPushAck.Stage, at date: Date = Date()) -> PartnerPushAck? {
            guard let transition = PartnerPushAck.Transition(rawValue: transition) else { return nil }
            return PartnerPushAck(eventID: eventID, diaryID: diaryID, stage: stage, transition: transition,
                                  observedAt: date, deliveryID: deliveryID)
        }
    }

    static func payload(_ userInfo: [AnyHashable: Any]) -> Payload? {
        guard let event = userInfo["partnerEventID"] as? String, let eventID = UUID(uuidString: event),
              let diary = userInfo["partnerDiaryID"] as? String, let diaryID = UUID(uuidString: diary),
              let transition = userInfo["partnerTransition"] as? String,
              transition == "created" || transition == "ended" else { return nil }
        return Payload(eventID: eventID, diaryID: diaryID, transition: transition,
                       kind: userInfo["partnerEventKind"] as? String,
                       deliveryID: (userInfo["partnerDeliveryID"] as? String).flatMap(UUID.init(uuidString:)))
    }

    /// A partner timer recorded before its CloudKit import, so a local start of the
    /// same kind can be rejected. Shared with the notification service extension,
    /// which does not compile `EventKind`: kinds are plain strings here.
    struct PartnerTimerMarker: Codable {
        let diaryID: UUID
        let eventID: UUID
        let kind: String
        let createdAt: Date
    }

    /// An unseen end keeps the marker only this long; the guard itself stays advisory.
    static let partnerTimerLifetime: TimeInterval = 24 * 60 * 60

    /// The duplicate-start guard reads this in-memory snapshot instead of
    /// scanning the app-group directory: the lock plus `nonisolated(unsafe)`
    /// statics are the manual discipline, the enum has no actor isolation.
    private static let timerIndexLock = NSLock()
    private nonisolated(unsafe) static var timerIndexLoaded = false
    private nonisolated(unsafe) static var timerMarkersByID: [UUID: PartnerTimerMarker] = [:]
    private nonisolated(unsafe) static var timerIndexRefreshTask: Task<Void, Never>?

    private static var timersDirectory: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppConfiguration.appGroup)?
            .appendingPathComponent("PartnerTimers", isDirectory: true)
    }

    static func rememberPartnerTimer(diaryID: UUID, eventID: UUID, kind: String) {
        guard let directory = timersDirectory else { return }
        let url = directory.appendingPathComponent("partner.\(eventID.uuidString)")
        if let saved = try? JSONDecoder().decode(PartnerTimerMarker.self, from: Data(contentsOf: url)),
           saved.diaryID == diaryID, saved.kind == kind,
           Date().timeIntervalSince(saved.createdAt) < partnerTimerLifetime
        {
            return
        }
        let marker = PartnerTimerMarker(diaryID: diaryID, eventID: eventID, kind: kind, createdAt: Date())
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.protectionKey: FileProtectionType
                                                        .completeUntilFirstUserAuthentication])
            try JSONEncoder().encode(marker)
                .write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            // A missing marker only weakens duplicate protection for this timer.
            return
        }
        // The in-process snapshot follows the durable write, so the guard sees
        // the marker without waiting for the next background reload.
        timerIndexLock.lock()
        timerMarkersByID[eventID] = marker
        timerIndexLock.unlock()
    }

    static func forgetPartnerTimer(eventID: UUID) {
        guard let directory = timersDirectory else { return }
        try? FileManager.default.removeItem(at: directory.appendingPathComponent("partner.\(eventID.uuidString)"))
        timerIndexLock.lock()
        timerMarkersByID.removeValue(forKey: eventID)
        timerIndexLock.unlock()
    }

    static func hasActivePartnerTimer(diaryID: UUID, kind: String) -> Bool {
        timerIndexLock.lock()
        let loaded = timerIndexLoaded
        let cutoff = Date().addingTimeInterval(-partnerTimerLifetime)
        let active = loaded && timerMarkersByID.values.contains { marker in
            marker.diaryID == diaryID && marker.kind == kind && marker.createdAt >= cutoff
        }
        timerIndexLock.unlock()
        if !loaded {
            // The index has never loaded: schedule the background refresh and
            // stay advisory, like a missing container today. The extension is a
            // separate process: its writes surface on the next refresh.
            refreshPartnerTimerIndex()
        }
        return active
    }

    /// Reloads the timer-marker index off the main actor: one detached task
    /// enumerates the directory, decodes the markers, prunes every expired
    /// file regardless of diary or kind, and replaces the snapshot. A refresh
    /// already in flight makes this a no-op.
    static func refreshPartnerTimerIndex() {
        timerIndexLock.lock()
        defer { timerIndexLock.unlock() }
        guard timerIndexRefreshTask == nil else { return }
        timerIndexRefreshTask = Task.detached(priority: .utility) {
            PartnerPushDelivery.reloadTimerIndex()
            PartnerPushDelivery.timerIndexRefreshDidFinish()
        }
    }

    /// All marker file I/O lives here, off the main actor.
    private static func reloadTimerIndex() {
        guard let directory = timersDirectory,
              let markers = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        else { return }
        let cutoff = Date().addingTimeInterval(-partnerTimerLifetime)
        var index: [UUID: PartnerTimerMarker] = [:]
        for marker in markers {
            guard let saved = try? JSONDecoder().decode(PartnerTimerMarker.self, from: Data(contentsOf: marker))
            else { continue }
            if saved.createdAt < cutoff {
                try? FileManager.default.removeItem(at: marker)
            } else {
                index[saved.eventID] = saved
            }
        }
        timerIndexLock.lock()
        timerMarkersByID = index
        timerIndexLoaded = true
        timerIndexLock.unlock()
    }

    private static func timerIndexRefreshDidFinish() {
        timerIndexLock.lock()
        timerIndexRefreshTask = nil
        timerIndexLock.unlock()
    }

    private static var directory: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppConfiguration.appGroup)?
            .appendingPathComponent("PartnerPushDelivery", isDirectory: true)
    }

    static func received(_ identifier: String) -> Bool {
        guard let marker = directory?.appendingPathComponent(identifier) else { return false }
        return FileManager.default.fileExists(atPath: marker.path)
    }

    static func record(_ identifier: String, completion: @escaping @Sendable () -> Void = {}) {
        guard let directory else {
            completion()
            return
        }
        let files = FileManager.default
        do {
            try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                      attributes: [.protectionKey: FileProtectionType
                                          .completeUntilFirstUserAuthentication])
            try Data().write(to: directory.appendingPathComponent(identifier), options: .atomic)
        } catch {
            completion()
            return
        }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        center.getPendingNotificationRequests { requests in
            let redundantSummaries = requests.filter {
                guard let ids = $0.content.userInfo[summaryIdentifiersKey] as? [String],
                      ids.contains(identifier) else { return false }
                return ids.allSatisfy(received)
            }
            UNUserNotificationCenter.current()
                .removePendingNotificationRequests(withIdentifiers: redundantSummaries.map(\.identifier))
            completion()
        }
    }

    static func alreadyPresentedLocally(_ identifier: String) async -> Bool {
        let delivered = await UNUserNotificationCenter.current().deliveredNotifications()
        return delivered.contains {
            let request = $0.request
            return request.identifier == identifier
                || (request.content.userInfo[summaryIdentifiersKey] as? [String])?.contains(identifier) == true
        }
    }

    static func prune() {
        guard let directory,
              let markers = try? FileManager.default.contentsOfDirectory(
                  at: directory, includingPropertiesForKeys: [.contentModificationDateKey]
              ) else { return }
        // Delivery markers outlive the 48-hour fallback window: a CloudKit
        // import delayed past two days must not re-present an already-alerted
        // push as a duplicate local notification.
        let cutoff = Date().addingTimeInterval(-14 * 24 * 60 * 60)
        for marker in markers {
            if let date = try? marker.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               date < cutoff
            {
                try? FileManager.default.removeItem(at: marker)
            }
        }
    }
}
