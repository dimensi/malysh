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
        let cutoff = Date().addingTimeInterval(-172_800)
        for marker in markers {
            if let date = try? marker.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               date < cutoff
            {
                try? FileManager.default.removeItem(at: marker)
            }
        }
    }
}
