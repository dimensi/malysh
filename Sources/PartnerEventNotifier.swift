import Foundation
import Observation
import UIKit
import UserNotifications

struct PartnerEventChange {
    enum Transition: String { case created, ended }

    let event: CareEvent
    let transition: Transition
    let role: ParentRole

    var identifier: String {
        "partner.\(event.id.uuidString).\(transition.rawValue)"
    }

    var isTimer: Bool {
        event.kind == .sleep || event.kind == .breast
    }

    var route: WidgetRoute {
        isTimer ? .init(.activity, babyID: event.babyID, eventID: event.id) : .init(.today, babyID: event.babyID)
    }

    static func detect(
        previous: CareEvent?, event: CareEvent, origin: DiaryRecord.EventOrigin?,
        family: FamilySnapshot?, profiles: [String: ParentProfile],
        currentUserRecordName: String? = nil
    ) -> Self? {
        guard let family, let current = family.members.first(where: \.isCurrentUser),
              current.id == "owner" || current.id.hasPrefix("user-") else { return nil }
        let timer = event.kind == .sleep || event.kind == .breast
        let transition: Transition
        if let previous {
            guard timer, previous.kind == event.kind, previous.babyID == event.babyID,
                  previous.end == nil, event.end != nil else { return nil }
            transition = .ended
        } else {
            transition = timer && event.end != nil ? .ended : .created
        }

        let creator = event.createdBy ?? origin.flatMap {
            FamilySnapshot.recoveredEventAuthor(
                creatorRecordName: $0.creator, zoneOwnerName: $0.zoneOwner, family: family,
                profiles: profiles, currentUserRecordName: currentUserRecordName
            )
        }
        let actor = transition == .ended ? event.endedBy ?? event.lastEditedBy ?? creator : creator
        guard let actor, isOtherParent(actor.id, in: family) else { return nil }

        return Self(event: event, transition: transition, role: profiles[actor.id]?.role ?? actor.role ?? .parent)
    }

    private static func isOtherParent(_ id: String, in family: FamilySnapshot) -> Bool {
        (id == "owner" || id.hasPrefix("user-")) && family.members.contains {
            $0.id == id && !$0.isCurrentUser && $0.status == "В семье"
        }
    }

    var text: String {
        let name = switch role {
        case .mother: "Мама"
        case .father: "Папа"
        case .parent: "Партнёр"
        }
        let action = switch (event.kind, transition) {
        case (.sleep, .created): "\(role == .mother ? "начала" : "начал") сон"
        case (.sleep, .ended): "\(role == .mother ? "завершила" : "завершил") сон"
        case (.breast, .created): "\(role == .mother ? "начала" : "начал") кормление грудью"
        case (.breast, .ended): "\(role == .mother ? "завершила" : "завершил") кормление грудью"
        case (.bottle, _): "\(role == .mother ? "записала" : "записал") бутылочку · \(event.volumeML) мл"
        case (.diaper, _): "\(role == .mother ? "сменила" : "сменил") подгузник"
        }
        let duration = event.end.flatMap { end in
            isTimer && transition == .ended ? sleepDurationText(from: event.start, to: end) : nil
        }
        return "\(name) \(action)" + (duration.map { " · \($0)" } ?? "")
    }
}

enum PartnerEventNotification {
    static let routeKey = "partnerEventRoute"

    nonisolated static func route(from request: UNNotificationRequest) -> WidgetRoute? {
        guard request.identifier.hasPrefix("partner."),
              let value = request.content.userInfo[routeKey] as? String,
              let url = URL(string: value) else { return nil }
        return WidgetRoute(url: url)
    }
}

@MainActor
protocol PartnerNotificationScheduling {
    func authorizationStatus() async -> UNAuthorizationStatus
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool
    func add(_ request: UNNotificationRequest) async throws
}

extension UNUserNotificationCenter: PartnerNotificationScheduling {
    func authorizationStatus() async -> UNAuthorizationStatus {
        await notificationSettings().authorizationStatus
    }
}

@MainActor @Observable
final class PartnerEventNotifier {
    private static let enabledKey = "partnerNotifications.enabled"
    private static let deliveredKey = "partnerNotifications.delivered"
    private let defaults: UserDefaults?
    private let scheduler: (any PartnerNotificationScheduling)?
    private var delivered: [String]
    private var baselines: [UUID: Date] = [:]
    @ObservationIgnored private var pending: [PartnerEventChange] = []
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var requestingAuthorization = false
    private(set) var enabled: Bool
    private(set) var authorization: UNAuthorizationStatus = .notDetermined

    convenience init(defaults: UserDefaults?, useSystemNotifications: Bool) {
        self.init(defaults: defaults, scheduler: useSystemNotifications ? UNUserNotificationCenter.current() : nil)
    }

    init(defaults: UserDefaults?, scheduler: (any PartnerNotificationScheduling)?) {
        self.defaults = defaults
        self.scheduler = scheduler
        enabled = defaults?.object(forKey: Self.enabledKey) as? Bool ?? true
        delivered = Array((defaults?.stringArray(forKey: Self.deliveredKey) ?? []).suffix(1000))
    }

    private func baselineKey(_ babyID: UUID) -> String {
        "partnerNotifications.baseline.\(babyID.uuidString)"
    }

    func claimDiary(_ babyID: UUID, at date: Date = Date()) {
        guard baselines[babyID] == nil else { return }
        let key = baselineKey(babyID)
        if let saved = defaults?.object(forKey: key) as? Date {
            baselines[babyID] = saved
        } else {
            baselines[babyID] = date
            defaults?.set(date, forKey: key)
        }
    }

    func isAfterBaseline(_ change: PartnerEventChange) -> Bool {
        let event = change.event
        guard let baseline = baselines[event.babyID] ?? defaults?.object(forKey: baselineKey(event.babyID)) as? Date
        else { return true }
        let date = change.transition == .created ? event.createdAt : event.end ?? event.modifiedAt
        return date > baseline
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        defaults?.set(value, forKey: Self.enabledKey)
        if !value {
            pending.removeAll()
        }
    }

    func refreshAuthorization() async {
        guard let scheduler else { return }
        authorization = await scheduler.authorizationStatus()
    }

    func requestAuthorizationIfNeeded() async {
        guard enabled, let scheduler, !requestingAuthorization,
              !ProcessInfo.processInfo.arguments.contains("--ui-testing"),
              UIApplication.shared.applicationState == .active else { return }
        requestingAuthorization = true
        defer { requestingAuthorization = false }
        await refreshAuthorization()
        guard authorization == .notDetermined, enabled, UIApplication.shared.applicationState == .active else {
            return
        }
        _ = try? await scheduler.requestAuthorization(options: [.alert, .sound])
        await refreshAuthorization()
    }

    func publish(_ changes: [PartnerEventChange]) {
        guard enabled, let scheduler, !changes.isEmpty else { return }
        pending += changes
        guard worker == nil else { return }
        worker = Task { [weak self] in
            await self?.drain(using: scheduler)
        }
    }

    #if DEBUG
        func flush() async {
            await worker?.value
        }
    #endif

    private func drain(using scheduler: any PartnerNotificationScheduling) async {
        defer { worker = nil }
        while enabled, !pending.isEmpty {
            await refreshAuthorization()
            var seen = Set(delivered)
            let batch = pending.filter { seen.insert($0.identifier).inserted }
            pending.removeAll()
            guard authorization == .authorized || authorization == .provisional,
                  enabled else { continue }
            for (babyID, changes) in Dictionary(grouping: batch, by: \.event.babyID) where enabled {
                await scheduleDiary(changes, babyID: babyID, using: scheduler)
            }
        }
    }

    private func scheduleDiary(_ changes: [PartnerEventChange], babyID: UUID,
                               using scheduler: any PartnerNotificationScheduling) async
    {
        let sorted = changes.sorted { lhs, rhs in
            if lhs.isTimer != rhs.isTimer {
                return lhs.isTimer
            }
            let lhsTime = lhs.transition == .ended ? lhs.event.end ?? lhs.event.start : lhs.event.start
            let rhsTime = rhs.transition == .ended ? rhs.event.end ?? rhs.event.start : rhs.event.start
            return lhsTime == rhsTime ? lhs.identifier < rhs.identifier : lhsTime < rhsTime
        }
        for change in sorted.prefix(sorted.count > 4 ? 3 : 4) where enabled {
            await schedule([change], route: change.route, using: scheduler)
        }
        if enabled, sorted.count > 4 {
            await schedule(Array(sorted.dropFirst(3)), route: .init(.today, babyID: babyID), using: scheduler)
        }
    }

    private func schedule(_ changes: [PartnerEventChange], route: WidgetRoute,
                          using scheduler: any PartnerNotificationScheduling) async
    {
        let content = UNMutableNotificationContent()
        content.title = changes.count == 1 ? "Событие партнёра" : "Другие события партнёра: \(changes.count)"
        content.body = changes.count == 1 ? changes[0].text :
            "Ещё \(changes.count) \(Self.eventNoun(for: changes.count)) партнёра. Откройте дневник, чтобы посмотреть."
        content.sound = .default
        content.userInfo = [PartnerEventNotification.routeKey: route.url.absoluteString]
        let identifiers = changes.map(\.identifier)
        let id = changes.count == 1 ? identifiers[0] : "\(identifiers[0]).summary"
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        guard await (try? scheduler.add(request)) != nil else { return }
        let known = Set(identifiers)
        delivered.removeAll { known.contains($0) }
        delivered = Array((delivered + identifiers).suffix(1000))
        defaults?.set(delivered, forKey: Self.deliveredKey)
    }

    private static func eventNoun(for count: Int) -> String {
        if (11 ... 14).contains(count % 100) {
            return "событий"
        }
        switch count % 10 {
        case 1: return "событие"
        case 2 ... 4: return "события"
        default: return "событий"
        }
    }
}
