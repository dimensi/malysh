import Foundation
import UserNotifications

@MainActor
protocol WatchTimerFallbackNotifying {
    func timerStarted(eventID: UUID, kind: EventKind) async
    func timerStopped(eventID: UUID)
    /// Reads the active set after the asynchronous notification lookup, so an older
    /// reconciliation cannot delete a hint posted for a newer active timer.
    func retain(activeEventIDs: @escaping () -> Set<UUID>)
}

/// ActivityKit starts a new Live Activity only in the foreground or from a
/// `LiveActivityIntent`. WatchConnectivity can wake the app in the background, so this
/// path keeps the timer saved and leaves a local notification that opens the app.
@MainActor
struct SystemWatchTimerFallbackNotifier: WatchTimerFallbackNotifying {
    static let identifierPrefix = "watch.timer."
    static let eventIDKey = "watchTimerEventID"

    private let center: UNUserNotificationCenter

    init(center: UNUserNotificationCenter = .current()) {
        self.center = center
    }

    func timerStarted(eventID: UUID, kind: EventKind) async {
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            break
        case .denied, .notDetermined:
            return
        @unknown default:
            return
        }
        let identifier = identifier(for: eventID)
        // A process restart can replay the stored success before the Watch gets its
        // receipt; do not re-alert while the same hint is still visible.
        let delivered = await center.deliveredNotifications()
        let pending = await center.pendingNotificationRequests()
        guard !delivered.contains(where: { $0.request.identifier == identifier }),
              !pending.contains(where: { $0.identifier == identifier })
        else { return }
        let content = UNMutableNotificationContent()
        content.title = NSString.localizedUserNotificationString(
            forKey: "Таймер запущен на Apple Watch", arguments: nil
        )
        let bodyKey = switch kind {
        case .breast:
            "Кормление уже идёт. Откройте «Малыш», чтобы показать его на экране блокировки."
        case .sleep:
            "Сон уже идёт. Откройте «Малыш», чтобы показать его на экране блокировки."
        default:
            "Откройте «Малыш», чтобы показать таймер на экране блокировки."
        }
        content.body = NSString.localizedUserNotificationString(forKey: bodyKey, arguments: nil)
        content.sound = nil
        content.interruptionLevel = .passive
        content.userInfo = [Self.eventIDKey: eventID.uuidString]
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        try? await center.add(request)
    }

    func timerStopped(eventID: UUID) {
        let identifiers = [identifier(for: eventID)]
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    func retain(activeEventIDs: @escaping () -> Set<UUID>) {
        Task { [center] in
            let delivered = await center.deliveredNotifications()
            let pending = await center.pendingNotificationRequests()
            let identifiers = (delivered.map(\.request.identifier) + pending.map(\.identifier))
                .filter { $0.hasPrefix(Self.identifierPrefix) }
            let active = activeEventIDs()
            let stale = identifiers.filter { identifier in
                guard let eventID = Self.eventID(from: identifier) else { return true }
                return !active.contains(eventID)
            }
            guard !stale.isEmpty else { return }
            center.removeDeliveredNotifications(withIdentifiers: stale)
            center.removePendingNotificationRequests(withIdentifiers: stale)
        }
    }

    /// Opening the app fulfils the hint; the foreground publish starts the deferred card.
    static func clearDelivered() async {
        let center = UNUserNotificationCenter.current()
        let delivered = await center.deliveredNotifications()
        let pending = await center.pendingNotificationRequests()
        let identifiers = (delivered.map(\.request.identifier) + pending.map(\.identifier))
            .filter { $0.hasPrefix(identifierPrefix) }
        guard !identifiers.isEmpty else { return }
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    private func identifier(for eventID: UUID) -> String {
        Self.identifierPrefix + eventID.uuidString
    }

    private static func eventID(from identifier: String) -> UUID? {
        guard identifier.hasPrefix(identifierPrefix) else { return nil }
        return UUID(uuidString: String(identifier.dropFirst(identifierPrefix.count)))
    }
}
