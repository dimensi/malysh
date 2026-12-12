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

    struct Payload {
        let eventID: UUID
        let diaryID: UUID
        let transition: String
        let kind: String?
    }

    static func payload(_ userInfo: [AnyHashable: Any]) -> Payload? {
        guard let event = userInfo["partnerEventID"] as? String, let eventID = UUID(uuidString: event),
              let diary = userInfo["partnerDiaryID"] as? String, let diaryID = UUID(uuidString: diary),
              let transition = userInfo["partnerTransition"] as? String,
              transition == "created" || transition == "ended" else { return nil }
        return Payload(eventID: eventID, diaryID: diaryID, transition: transition,
                       kind: userInfo["partnerEventKind"] as? String)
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
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.protectionKey: FileProtectionType
                                                        .completeUntilFirstUserAuthentication])
            try JSONEncoder().encode(PartnerTimerMarker(diaryID: diaryID, eventID: eventID, kind: kind,
                                                        createdAt: Date()))
                .write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            // A missing marker only weakens duplicate protection for this timer.
        }
    }

    static func forgetPartnerTimer(eventID: UUID) {
        guard let directory = timersDirectory else { return }
        try? FileManager.default.removeItem(at: directory.appendingPathComponent("partner.\(eventID.uuidString)"))
    }

    static func hasActivePartnerTimer(diaryID: UUID, kind: String) -> Bool {
        guard let directory = timersDirectory,
              let markers = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        else { return false }
        let cutoff = Date().addingTimeInterval(-partnerTimerLifetime)
        var active = false
        for marker in markers {
            guard let saved = try? JSONDecoder().decode(PartnerTimerMarker.self, from: Data(contentsOf: marker)),
                  saved.diaryID == diaryID, saved.kind == kind
            else { continue }
            if saved.createdAt < cutoff {
                try? FileManager.default.removeItem(at: marker)
            } else {
                active = true
            }
        }
        return active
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
