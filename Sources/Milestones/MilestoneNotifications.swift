import Foundation
import UserNotifications

struct MilestoneRoute: Codable, Hashable, Sendable {
    let id: MilestoneID
}

enum MilestoneNotification {
    static let prefix = "milestone."
    static let preferenceKey = "milestones.notificationsEnabled"
    static let ownerKey = "milestones.notificationOwner"

    static func identifier(for id: MilestoneID) -> String {
        "\(prefix)\(id.babyID.uuidString).\(id.kind.rawValue)"
    }

    static func request(for window: MilestoneWindow, timeZone _: TimeZone) -> UNNotificationRequest {
        let day = window.period.endDayExclusive
        // Omit both calendar and time zone from the trigger: iOS matches 10:00 in the device's local zone.
        let components = DateComponents(year: day.year, month: day.month, day: day.day, hour: 10, minute: 0)
        let content = UNMutableNotificationContent()
        content.title = title(for: window.id.kind)
        content.body = "Откройте «Малыш», чтобы отметить ещё один важный день."
        content.sound = .default
        content.userInfo = ["milestoneBabyID": window.id.babyID.uuidString, "milestoneKind": window.id.kind.rawValue]

        return UNNotificationRequest(identifier: identifier(for: window.id), content: content,
                                     trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false))
    }

    private static func title(for kind: MilestoneKind) -> String {
        switch kind {
        case .week01:
            return "Первая неделя! 🎉"
        case .month12:
            return "Первый день рождения! 🎉"
        default:
            let month = MilestoneKind.allCases.firstIndex(of: kind)!
            let unit = month == 1 ? "месяц" : (2 ... 4).contains(month) ? "месяца" : "месяцев"
            return "Уже \(month) \(unit)! 🎉"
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
        center.removePendingNotificationRequests(withIdentifiers: owned
            .map(\.identifier).filter { !unchanged.contains($0) })
        center.removeDeliveredNotifications(withIdentifiers: delivered.compactMap {
            let request = $0.request
            guard request.identifier.hasPrefix(MilestoneNotification.prefix),
                  reset || !matches(request, byID[request.identifier]) else { return nil }
            return request.identifier
        })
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

    private static func matches(_ request: UNNotificationRequest, _ expected: UNNotificationRequest?) -> Bool {
        guard let actual = request.trigger as? UNCalendarNotificationTrigger,
              let desired = expected?.trigger as? UNCalendarNotificationTrigger else { return false }
        return actual.dateComponents == desired.dateComponents && request.content.title == expected?.content.title
    }
}
