import Foundation
import UserNotifications

struct MilestoneRoute: Codable, Hashable, Sendable {
    let id: MilestoneID
}

enum MilestoneNotification {
    static let prefix = "milestone."
    static let preferenceKey = "milestones.notificationsEnabled"
    static let ownerKey = "milestones.notificationOwner"
    static let localizationVersionKey = "localizationVersion"
    static let currentLocalizationVersion = 1

    static func identifier(for id: MilestoneID) -> String {
        "\(prefix)\(id.babyID.uuidString).\(id.kind.rawValue)"
    }

    static func request(for window: MilestoneWindow, timeZone _: TimeZone) -> UNNotificationRequest {
        let day = window.period.endDayExclusive
        // Omit both calendar and time zone from the trigger: iOS matches 10:00 in the device's local zone.
        let components = DateComponents(year: day.year, month: day.month, day: day.day, hour: 10, minute: 0)
        let content = UNMutableNotificationContent()
        content.title = title(for: window.id.kind)
        content.body = NSString.localizedUserNotificationString(
            forKey: "Откройте «Малыш», чтобы отметить ещё один важный день.", arguments: nil
        )
        content.sound = .default
        content.userInfo = [
            "milestoneBabyID": window.id.babyID.uuidString,
            "milestoneKind": window.id.kind.rawValue,
            localizationVersionKey: currentLocalizationVersion,
        ]

        return UNNotificationRequest(identifier: identifier(for: window.id), content: content,
                                     trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false))
    }

    static func hasCurrentLocalizationFormat(_ request: UNNotificationRequest) -> Bool {
        request.content.userInfo[localizationVersionKey] as? Int == currentLocalizationVersion
    }

    private static func title(for kind: MilestoneKind) -> String {
        switch kind {
        case .week01:
            return NSString.localizedUserNotificationString(forKey: "Первая неделя! 🎉", arguments: nil)
        case .month12:
            return NSString.localizedUserNotificationString(forKey: "Первый день рождения! 🎉", arguments: nil)
        default:
            // One stable plain-string key per month because notification localization resolves
            // strings at delivery time and does not process stringsdict plural variables.
            let month = min(11, max(1, kind.monthNumber ?? 1))
            return NSString.localizedUserNotificationString(
                forKey: "milestone.month.\(month).title", arguments: nil
            )
        }
    }

    static func route(from request: UNNotificationRequest) -> MilestoneRoute? {
        let info = request.content.userInfo
        guard let babyID = (info["milestoneBabyID"] as? String).flatMap(UUID.init(uuidString:)),
              let kind = (info["milestoneKind"] as? String).flatMap(MilestoneKind.init(rawValue:))
        else { return nil }
        let id = MilestoneID(babyID: babyID, kind: kind)

        return request.identifier == identifier(for: id) ? MilestoneRoute(id: id) : nil
    }
}

struct MilestoneNotificationInput: Equatable {
    let viewer: MilestoneViewerID?
    let windows: [MilestoneWindow]
    let timeZone: TimeZone
}

@MainActor
enum MilestoneNotificationScheduler {
    /// iOS limits pending requests per app; leave room for other diary outputs.
    private static let limit = 48

    static func reconcile(_ input: MilestoneNotificationInput, reset: Bool, isCurrent: () -> Bool,
                          didAdd: (MilestoneID, MilestoneViewerID) -> Void) async
    {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        let pending = await center.pendingNotificationRequests()
        let delivered = await center.deliveredNotifications()
        guard isCurrent() else { return }
        let allowed = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
            || settings.authorizationStatus == .ephemeral
        let enabled = allowed && input.viewer != nil
        let requests = enabled ? input.windows
            .map { MilestoneNotification.request(for: $0, timeZone: input.timeZone) } : []
        let byID = Dictionary(uniqueKeysWithValues: requests.map { ($0.identifier, $0) })
        let owned = pending.filter { $0.identifier.hasPrefix(MilestoneNotification.prefix) }
        let capacity = max(0, min(limit, 64 - (pending.count - owned.count)))
        let now = Date()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = input.timeZone
        let future = requests.compactMap { request -> (UNNotificationRequest, Date)? in
            guard let trigger = request.trigger as? UNCalendarNotificationTrigger,
                  let date = calendar.date(from: trigger.dateComponents), date > now else { return nil }
            return (request, date)
        }.sorted {
            $0.1 == $1.1 ? $0.0.identifier < $1.0.identifier : $0.1 < $1.1
        }.prefix(capacity)
        let desired = Set(future.map(\.0.identifier))
        let unchanged = Set(owned.compactMap { request -> String? in
            guard !reset, desired.contains(request.identifier),
                  matches(request, byID[request.identifier]) else { return nil }
            return request.identifier
        })
        // Title-only changes (for example after a language switch) replace the pending request
        // atomically with the same identifier. Keeping the old request until add succeeds avoids
        // losing the reminder when the replacement is rejected.
        let sameSchedule = sameScheduleIDs(owned, desired: desired, byID: byID)
        center.removePendingNotificationRequests(withIdentifiers: owned
            .map(\.identifier).filter { !sameSchedule.contains($0) })
        center.removeDeliveredNotifications(withIdentifiers: removableDeliveredIDs(
            delivered, byID: byID, reset: reset
        ))
        for (request, date) in future where !unchanged.contains(request.identifier) {
            guard isCurrent() else { return }
            guard date > Date() else { continue }
            // A rejected add is retried on the next lifecycle reconciliation.
            if await (try? center.add(request)) != nil {
                if Task.isCancelled {
                    center.removePendingNotificationRequests(withIdentifiers: [request.identifier])
                    center.removeDeliveredNotifications(withIdentifiers: [request.identifier])
                    return
                }
                if isCurrent(), let viewer = input.viewer, let route = MilestoneNotification.route(from: request) {
                    didAdd(route.id, viewer)
                }
            }
        }
    }

    private static func sameScheduleIDs(
        _ pending: [UNNotificationRequest], desired: Set<String>, byID: [String: UNNotificationRequest]
    ) -> Set<String> {
        Set(pending.compactMap { request in
            guard desired.contains(request.identifier), scheduleMatches(request, byID[request.identifier]) else {
                return nil
            }
            return request.identifier
        })
    }

    private static func removableDeliveredIDs(
        _ delivered: [UNNotification], byID: [String: UNNotificationRequest], reset: Bool
    ) -> [String] {
        delivered.compactMap { notification in
            let request = notification.request
            guard request.identifier.hasPrefix(MilestoneNotification.prefix),
                  reset || !scheduleMatches(request, byID[request.identifier]) else { return nil }
            return request.identifier
        }
    }

    private static func scheduleMatches(
        _ request: UNNotificationRequest, _ expected: UNNotificationRequest?
    ) -> Bool {
        guard let actual = request.trigger as? UNCalendarNotificationTrigger,
              let desired = expected?.trigger as? UNCalendarNotificationTrigger else { return false }
        return actual.dateComponents == desired.dateComponents
    }

    private static func matches(_ request: UNNotificationRequest, _ expected: UNNotificationRequest?) -> Bool {
        scheduleMatches(request, expected)
            && MilestoneNotification.hasCurrentLocalizationFormat(request)
            && request.content.title == expected?.content.title
            && request.content.body == expected?.content.body
    }
}
