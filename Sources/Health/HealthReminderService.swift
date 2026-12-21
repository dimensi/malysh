import CryptoKit
import Foundation
import OSLog
import UserNotifications

struct HealthReminderInput: Equatable, Sendable {
    let baby: Baby?
    let records: [HealthRecord]?
    let preferences: HealthReminderPreferences
    let timeZone: TimeZone
    var accessPending = false
}

enum HealthReminderNotification {
    static let prefix = "health.reminder."
    static let authorizationChanged = Notification.Name("health.reminders.authorizationChanged")
    static let localizationVersionKey = "localizationVersion"
    static let currentLocalizationVersion = 1
    private static let routeKey = "healthRoute"

    static func route(from request: UNNotificationRequest) -> URL? {
        guard request.identifier.hasPrefix(prefix),
              let route = request.content.userInfo[routeKey] as? String
        else { return nil }

        return URL(string: route)
    }

    static func request(id: String, components: DateComponents, babyID: UUID, visitID: UUID?) -> UNNotificationRequest {
        let route = visitID.map { HealthLink.visitURL(babyID: babyID, visitID: $0).absoluteString }
            ?? "\(AppConfiguration.widgetURLScheme)://health/?baby=\(babyID.uuidString)"

        let content = UNMutableNotificationContent()
        content.title = NSString.localizedUserNotificationString(forKey: "Напоминание", arguments: nil)
        content.body = NSString.localizedUserNotificationString(
            forKey: "Откройте приложение, чтобы посмотреть подробности.", arguments: nil
        )
        content.sound = .default
        content.userInfo = [
            routeKey: route,
            localizationVersionKey: currentLocalizationVersion,
        ]

        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)

        return UNNotificationRequest(identifier: id, content: content, trigger: trigger)
    }

    static func staleLocalization(in pending: [UNNotificationRequest]) -> Set<String> {
        let expectedTitle = NSString.localizedUserNotificationString(
            forKey: "Напоминание", arguments: nil
        )
        let expectedBody = NSString.localizedUserNotificationString(
            forKey: "Откройте приложение, чтобы посмотреть подробности.", arguments: nil
        )
        return Set(pending.filter { request in
            guard request.identifier.hasPrefix(prefix) else { return false }
            let version = request.content.userInfo[localizationVersionKey] as? Int
            return version != currentLocalizationVersion
                || request.content.title != expectedTitle
                || request.content.body != expectedBody
        }.map(\.identifier))
    }
}

actor HealthReminderService {
    private static let maximumHealthRequests = 16
    private static let maximumCombinedRequests = 60 // Leave room for feeding and other immediate requests.
    private let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "dev.dimensi.malysh",
        category: "HealthReminder"
    )

    private struct Entry {
        let kind: String
        let key: String
        let date: Date
        var visitID: UUID?
        var civilDay: CivilDay?

        var components: DateComponents {
            if let civilDay {
                return DateComponents(year: civilDay.year, month: civilDay.month, day: civilDay.day, hour: 9, minute: 0)
            }
            let calendar = CivilDay.healthCalendar
            var parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
            parts.calendar = calendar
            parts.timeZone = calendar.timeZone

            return parts
        }

        func identifier(babyID: UUID) -> String {
            let time = civilDay.map { "\($0.year)-\($0.month)-\($0.day)" }
                ?? String(date.timeIntervalSince1970.rounded(.down))

            return "\(HealthReminderNotification.prefix)\(babyID.uuidString).\(kind).\(key).\(time)"
        }
    }

    struct Changes {
        var removePending: Set<String> = []
        var removeDelivered: Set<String> = []
        var add: [UNNotificationRequest] = []
    }

    func reconcile(_ input: HealthReminderInput) async {
        let center = UNUserNotificationCenter.current()
        let authorized = if input.preferences.enabled, input.baby != nil || input.accessPending {
            switch await center.notificationSettings().authorizationStatus {
            case .authorized, .provisional, .ephemeral: true
            default: false
            }
        } else {
            false
        }

        let pending = await center.pendingNotificationRequests()
        let delivered = await center.deliveredNotifications()
        guard !Task.isCancelled else { return }

        let stale = HealthReminderNotification.staleLocalization(in: pending)
        let changes = Self.changes(
            for: input, authorized: authorized, pending: pending.map(\.identifier),
            delivered: delivered.map(\.request.identifier), now: Date(), staleLocalization: stale
        )
        center.removePendingNotificationRequests(withIdentifiers: Array(changes.removePending))
        center.removeDeliveredNotifications(withIdentifiers: Array(changes.removeDelivered))
        for request in changes.add {
            guard !Task.isCancelled else { return }
            do {
                try await center.add(request)
            } catch {
                logger.error("Could not schedule a local notification")
            }
        }
    }

    static func changes(
        for input: HealthReminderInput, authorized: Bool, pending: [String], delivered: [String], now: Date,
        staleLocalization: Set<String> = []
    ) -> Changes {
        let prefix = HealthReminderNotification.prefix
        let existing = Set(pending.filter { $0.hasPrefix(prefix) })
        let allHealthIDs = existing.union(delivered.filter { $0.hasPrefix(prefix) })
        if input.preferences.enabled, authorized, input.accessPending {
            return Changes()
        }
        guard input.preferences.enabled, authorized, let baby = input.baby else {
            return Changes(removePending: existing, removeDelivered: allHealthIDs)
        }
        guard let records = input.records else {
            // During bootstrap keep valid requests for the loading diary until its
            // snapshot is known; requests for other diaries must not survive a switch.
            let diaryPrefix = prefix + baby.id.uuidString + "."
            return Changes(
                removePending: existing.filter { !$0.hasPrefix(diaryPrefix) },
                removeDelivered: allHealthIDs.filter { !$0.hasPrefix(diaryPrefix) }
            )
        }

        let entries = Self.entries(input, baby: baby, records: records, now: now)
        let budget = min(
            Self.maximumHealthRequests,
            max(0, Self.maximumCombinedRequests - (pending.count - existing.count))
        )
        let upcoming = entries.lazy.filter { $0.date > now }.prefix(budget)
        let desiredPending = Set(upcoming.map { $0.identifier(babyID: baby.id) })
        let desiredDelivered = Set(entries.map { $0.identifier(babyID: baby.id) })
        let additions = upcoming.compactMap { entry -> UNNotificationRequest? in
            let id = entry.identifier(babyID: baby.id)
            guard !existing.contains(id) || staleLocalization.contains(id) else { return nil }

            return HealthReminderNotification.request(
                id: id, components: entry.components, babyID: baby.id, visitID: entry.visitID
            )
        }

        return Changes(
            removePending: existing.subtracting(desiredPending),
            removeDelivered: allHealthIDs.subtracting(desiredDelivered),
            add: Array(additions)
        )
    }

    private static func entries(_ input: HealthReminderInput, baby: Baby, records: [HealthRecord],
                                now: Date) -> [Entry]
    {
        let preferences = input.preferences
        let projection = HealthProjection(baby: baby, records: records, now: now, timeZone: input.timeZone)
        var entries: [Entry] = []
        var booked = Set<String>()

        for record in projection.visits {
            guard case let .visit(visit) = record.body else { continue }
            let key = record.id.uuidString
            if visit.status.hasScheduledTime || visit.status == .awaiting {
                booked.formUnion(visit.items.compactMap {
                    bookedKey($0, visit: visit, projection: projection, timeZone: input.timeZone)
                })
            }
            if visit.status.hasScheduledTime {
                var offsets = Set<Int>()
                if preferences.dayBefore {
                    offsets.insert(1440)
                }
                if preferences.hourBefore {
                    offsets.insert(60)
                }
                if let custom = visit.reminderMinutes, custom > 0 {
                    offsets.insert(custom)
                }
                for minutes in offsets {
                    entries.append(Entry(
                        kind: "before",
                        key: key,
                        date: visit.start.addingTimeInterval(-60 * Double(minutes)),
                        visitID: record.id
                    ))
                }
            }
            if preferences.afterVisit, visit.status.hasScheduledTime || visit.status == .awaiting {
                let date = max(visit.end, visit.snoozeUntil ?? visit.end)
                entries.append(Entry(kind: "after", key: key, date: date, visitID: record.id))
            }
        }

        entries += planEntries(projection, excluding: booked, input: input)

        return entries.sorted {
            if $0.date != $1.date {
                return $0.date < $1.date
            }

            return $0.identifier(babyID: baby.id) < $1.identifier(babyID: baby.id)
        }
    }

    private static func bookedKey(
        _ item: HealthPlanItem, visit: MedicalVisit, projection: HealthProjection, timeZone: TimeZone
    ) -> String? {
        guard item.vaccineDose != nil || item.key.hasPrefix("optional-vaccine:") else { return item.key }
        let zone = TimeZone(identifier: visit.timeZoneID) ?? timeZone
        return projection.healthOptionalDoseIsActionable(item, visitDate: visit.start, timeZone: zone)
            ? item.key : nil
    }

    private static func planEntries(
        _ projection: HealthProjection, excluding booked: Set<String>, input: HealthReminderInput
    ) -> [Entry] {
        let preferences = input.preferences
        guard preferences.booking || preferences.deadline else { return [] }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = input.timeZone
        var entries: [Entry] = []

        for item in projection.planItems
            where (item.isAutomaticBookingCandidate || projection.explicitlyDeferredKeys.contains(item.key)) && item
            .condition == nil
            && item.approximate != true && !projection.completedKeys.contains(item.key) && !booked.contains(item.key)
        {
            let key = SHA256.hash(data: Data(item.key.utf8)).description
            if preferences.booking, let start = reminderDate(for: item.recommended, calendar: calendar),
               let date = calendar.date(byAdding: .day, value: -preferences.bookingDays, to: start)
            {
                entries.append(Entry(kind: "booking", key: key, date: date, civilDay: CivilDay(
                    date: date, timeZone: input.timeZone
                )))
            }
            if preferences.deadline,
               let date = reminderDate(for: item.recommendedUntil ?? item.recommended, calendar: calendar)
            {
                entries.append(Entry(kind: "deadline", key: key, date: date, civilDay: CivilDay(
                    date: date, timeZone: input.timeZone
                )))
            }
        }

        return entries
    }

    private static func reminderDate(for day: CivilDay?, calendar: Calendar) -> Date? {
        guard let day, day.healthDate != nil, let date = day.date(calendar: calendar) else { return nil }

        return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: date)
    }
}
