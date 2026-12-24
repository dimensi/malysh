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
        PartnerPushDelivery.identifier(eventID: event.id, transition: transition.rawValue)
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
            $0.id == id && !$0.isCurrentUser && $0.acceptance == .accepted
        }
    }

    private var roleKey: String {
        switch role {
        case .mother: "mother"
        case .father: "father"
        case .parent: "parent"
        }
    }

    private var actionKey: String {
        switch (event.kind, transition) {
        case (.sleep, .created): "started"
        case (.sleep, .ended): "ended"
        case (.breast, .created): "started"
        case (.breast, .ended): "ended"
        case (.bottle, _): "recorded"
        case (.diaper, _): "changed"
        }
    }

    private var kindKey: String {
        switch event.kind {
        case .sleep: "sleep"
        case .breast: "breast"
        case .bottle: "bottle"
        case .diaper: "diaper"
        }
    }

    /// Stable keys match the relay wording and preserve local volume/duration detail.
    var notificationText: (key: String, arguments: [String]?) {
        if event.kind == .bottle {
            return (
                "notification.partner.local.\(roleKey).bottle.recordedWithVolume",
                [String(event.volumeML)]
            )
        }
        if isTimer, transition == .ended, let end = event.end {
            let prefix = "notification.partner.local.\(roleKey).\(kindKey)"
            let duration = PartnerEventNotification.timerDurationBody(
                prefix: prefix, from: event.start, to: end
            )
            return (duration.key, duration.arguments)
        }
        return ("notification.partner.\(roleKey).\(kindKey).\(actionKey)", nil)
    }

    var text: String {
        let localized = notificationText
        return PartnerEventNotification.localizedText(forKey: localized.key, arguments: localized.arguments)
    }
}

enum PartnerEventNotification {
    static let routeKey = "partnerEventRoute"
    static let fallbackGenerationKey = "partnerFallbackGeneration"
    static let fallbackBodyKey = "partnerFallbackBodyKey"
    static let fallbackVolumeKey = "partnerFallbackVolume"
    static let fallbackStartKey = "partnerFallbackStart"
    static let fallbackEndKey = "partnerFallbackEnd"
    static let fallbackDeadlineKey = "partnerFallbackDeadline"
    static let localizationIdentifierKey = "partnerFallbackLocalization"

    static var currentLocalizationIdentifier: String {
        AppLocalizationIdentity.current
    }

    /// Resolve text inside the app before handing it to iOS, whose notification
    /// localization can otherwise follow the device rather than the app language.
    static func localizedText(forKey key: String, arguments: [String]?, bundle: Bundle = .main) -> String {
        let format = bundle.localizedString(forKey: key, value: nil, table: nil)
        guard let arguments else { return format }
        return String(format: format, locale: Locale.current, arguments: arguments.map { $0 as CVarArg })
    }

    /// Complete templates keep duration units in the notification language.
    static func timerDurationBody(
        prefix: String, from start: Date, to end: Date
    ) -> (key: String, arguments: [String]) {
        let duration = sleepDurationParts(from: start, to: end)
        let hours = duration.minutes / 60
        let remainder = duration.minutes % 60
        let approximate = duration.approximate ? "≈" : ""
        if hours > 0, remainder > 0 {
            return (
                "\(prefix).endedWithHoursMinutes",
                ["\(approximate)\(hours)", String(remainder)]
            )
        }
        if hours > 0 {
            return ("\(prefix).endedWithHours", ["\(approximate)\(hours)"])
        }
        return ("\(prefix).endedWithMinutes", ["\(approximate)\(remainder)"])
    }

    nonisolated static func route(from request: UNNotificationRequest) -> WidgetRoute? {
        if let payload = PartnerPushDelivery.payload(request.content.userInfo) {
            return .init(.activity, babyID: payload.diaryID, eventID: payload.eventID)
        }
        guard request.identifier.hasPrefix("partner."),
              let value = request.content.userInfo[routeKey] as? String,
              let url = URL(string: value) else { return nil }
        return WidgetRoute(url: url)
    }

    nonisolated static func fallback(from request: UNNotificationRequest, at date: Date)
        -> (generation: UUID, acks: [PartnerPushAck])?
    {
        let info = request.content.userInfo
        guard request.trigger is UNTimeIntervalNotificationTrigger,
              let generation = (info[fallbackGenerationKey] as? String).flatMap(UUID.init(uuidString:)),
              let diaryID = route(from: request)?.babyID,
              let kinds = info[PartnerPushDelivery.kindsKey] as? [String: String] else { return nil }
        let identifiers = info[PartnerPushDelivery.summaryIdentifiersKey] as? [String] ?? [request.identifier]
        let acks = identifiers.compactMap { identifier -> PartnerPushAck? in
            let parts = identifier.split(separator: ".")
            guard kinds[identifier] != nil, parts.count == 3, parts[0] == "partner",
                  let eventID = UUID(uuidString: String(parts[1])),
                  let transition = PartnerPushAck.Transition(rawValue: String(parts[2])) else { return nil }
            return PartnerPushAck(eventID: eventID, diaryID: diaryID, stage: .fallbackDelivered,
                                  transition: transition, observedAt: date)
        }
        return (generation, acks)
    }
}

@MainActor
protocol PartnerNotificationScheduling {
    func authorizationStatus() async -> UNAuthorizationStatus
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool
    func add(_ request: UNNotificationRequest) async throws
    func pendingRequests() async -> [UNNotificationRequest]
    func removePendingRequests(withIdentifiers identifiers: [String])
}

extension PartnerNotificationScheduling {
    func pendingRequests() async -> [UNNotificationRequest] {
        []
    }

    func removePendingRequests(withIdentifiers _: [String]) {}
}

extension UNUserNotificationCenter: PartnerNotificationScheduling {
    func authorizationStatus() async -> UNAuthorizationStatus {
        await notificationSettings().authorizationStatus
    }

    func pendingRequests() async -> [UNNotificationRequest] {
        await pendingNotificationRequests()
    }

    func removePendingRequests(withIdentifiers identifiers: [String]) {
        removePendingNotificationRequests(withIdentifiers: identifiers)
    }
}

@MainActor @Observable
final class PartnerEventNotifier {
    private static let enabledKey = "partnerNotifications.enabled"
    private static let kindsKey = "partnerNotifications.kinds"
    private static let deliveredKey = "partnerNotifications.delivered"
    private let defaults: UserDefaults?
    private let scheduler: (any PartnerNotificationScheduling)?
    private var delivered: [String]
    private var baselines: [UUID: Date] = [:]
    @ObservationIgnored private var pending: [PartnerEventChange] = []
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var requestingAuthorization = false
    @ObservationIgnored private var preferenceUpdate: Task<Void, Never>?
    @ObservationIgnored private var pendingFallbackNeedsReconcile = false
    @ObservationIgnored private var pendingFallbackForceLocalization = false
    @ObservationIgnored private var pendingFallbackRemovals: [Set<UUID>] = []
    @ObservationIgnored var registrationChanged: (() -> Void)?
    private(set) var enabled: Bool
    private(set) var kinds: [EventKind]
    private(set) var authorizationKnown = false
    private(set) var authorization: UNAuthorizationStatus = .notDetermined

    convenience init(defaults: UserDefaults?, useSystemNotifications: Bool) {
        self.init(defaults: defaults, scheduler: useSystemNotifications ? UNUserNotificationCenter.current() : nil)
    }

    init(defaults: UserDefaults?, scheduler: (any PartnerNotificationScheduling)?) {
        self.defaults = defaults
        self.scheduler = scheduler
        enabled = defaults?.object(forKey: Self.enabledKey) as? Bool ?? true
        kinds = defaults?.stringArray(forKey: Self.kindsKey).map { $0.compactMap(EventKind.init(rawValue:)) }
            ?? EventKind.allCases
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
        reconcilePendingFallback()
        registrationChanged?()
    }

    func setKind(_ kind: EventKind, enabled: Bool) {
        kinds = EventKind.allCases.filter { $0 == kind ? enabled : kinds.contains($0) }
        defaults?.set(kinds.map(\.rawValue), forKey: Self.kindsKey)
        reconcilePendingFallback()
        registrationChanged?()
    }

    private func reconcilePendingFallback(forceLocalization: Bool = false) {
        guard let scheduler else { return }
        pendingFallbackForceLocalization = pendingFallbackForceLocalization || forceLocalization
        pendingFallbackNeedsReconcile = true
        guard preferenceUpdate == nil else { return }
        preferenceUpdate = Task { [weak self, scheduler] in
            await self?.drainPendingFallback(using: scheduler)
        }
    }

    /// Serializes pending fallback updates so preference changes and access removals that
    /// happen while an add is in flight are applied again after that add completes.
    private func drainPendingFallback(using scheduler: any PartnerNotificationScheduling) async {
        defer { preferenceUpdate = nil }
        while true {
            if !pendingFallbackRemovals.isEmpty {
                let diaries = pendingFallbackRemovals.removeFirst()
                await removePendingFallbacks(excluding: diaries, using: scheduler)
                continue
            }
            guard pendingFallbackNeedsReconcile else { break }
            pendingFallbackNeedsReconcile = false
            let forceLocalization = pendingFallbackForceLocalization
            pendingFallbackForceLocalization = false
            let requests = await scheduler.pendingRequests()
            if !pendingFallbackRemovals.isEmpty {
                pendingFallbackNeedsReconcile = true
                pendingFallbackForceLocalization = pendingFallbackForceLocalization || forceLocalization
                continue
            }
            var interrupted = false
            for request in requests where request.identifier.hasPrefix("partner.") {
                if !pendingFallbackRemovals.isEmpty {
                    interrupted = true
                    break
                }
                await updatePendingFallback(
                    request, using: scheduler, forceLocalization: forceLocalization
                )
            }
            if interrupted || !pendingFallbackRemovals.isEmpty {
                pendingFallbackNeedsReconcile = true
                pendingFallbackForceLocalization = pendingFallbackForceLocalization || forceLocalization
            }
        }
    }

    /// Re-renders pending partner fallback notifications after the app language changes.
    func refreshPendingFallback() {
        reconcilePendingFallback(forceLocalization: true)
    }

    /// Removes pending fallback notifications for diaries that are no longer visible.
    /// Serialized with fallback refreshes so an in-flight rebuild cannot resurrect a revoked request.
    func removePendingFallbacks(excluding diaries: Set<UUID>) {
        guard let scheduler else { return }
        pendingFallbackRemovals.append(diaries)
        guard preferenceUpdate == nil else { return }
        preferenceUpdate = Task { [weak self, scheduler] in
            await self?.drainPendingFallback(using: scheduler)
        }
    }

    private func removePendingFallbacks(
        excluding diaries: Set<UUID>, using scheduler: any PartnerNotificationScheduling
    ) async {
        let pending = await scheduler.pendingRequests()
        let invalid = pending.filter {
            guard $0.identifier.hasPrefix("partner."),
                  let diaryID = PartnerEventNotification.route(from: $0)?.babyID else { return false }
            return !diaries.contains(diaryID)
        }
        scheduler.removePendingRequests(withIdentifiers: invalid.map(\.identifier))
    }

    private func updatePendingFallback(
        _ request: UNNotificationRequest,
        using scheduler: any PartnerNotificationScheduling,
        forceLocalization: Bool
    ) async {
        guard enabled else {
            scheduler.removePendingRequests(withIdentifiers: [request.identifier])
            return
        }
        guard let eventKinds = request.content.userInfo[PartnerPushDelivery.kindsKey] as? [String: String],
              let remaining = remainingFallbackKinds(eventKinds)
        else { return }
        guard !remaining.isEmpty else {
            scheduler.removePendingRequests(withIdentifiers: [request.identifier])
            return
        }
        let countChanged = remaining.count != eventKinds.count
        let storedLocalization = request.content.userInfo[PartnerEventNotification.localizationIdentifierKey] as? String
        let localizationChanged = forceLocalization
            && storedLocalization != PartnerEventNotification.currentLocalizationIdentifier
        guard countChanged || localizationChanged else { return }
        let hasStoredDeadline = fallbackDeadline(for: request) != nil
        if !hasStoredDeadline, !countChanged {
            // Pre-PR requests have no absolute deadline. Localization-only refresh keeps their
            // original delivery schedule untouched.
            return
        }
        // Pre-PR summaries that need filtering are rebuilt with a fresh 60-second fallback
        // window and the absolute deadline is stored from then on.
        guard let replacement = replacementFallbackRequest(
            request, remaining: remaining, allowFreshDeadline: !hasStoredDeadline
        ) else {
            if hasDisallowedFallbackKind(eventKinds) {
                scheduler.removePendingRequests(withIdentifiers: [request.identifier])
            }
            return
        }
        do {
            try await scheduler.add(replacement)
        } catch {
            if hasDisallowedFallbackKind(eventKinds) {
                scheduler.removePendingRequests(withIdentifiers: [request.identifier])
            }
            return
        }
        settlePendingFallbackReplacement(
            request, remaining: remaining, using: scheduler, forceLocalization: forceLocalization
        )
    }

    private func settlePendingFallbackReplacement(
        _ request: UNNotificationRequest,
        remaining: [String: String],
        using scheduler: any PartnerNotificationScheduling,
        forceLocalization: Bool
    ) {
        if remaining.keys.allSatisfy(PartnerPushDelivery.received) {
            scheduler.removePendingRequests(withIdentifiers: [request.identifier])
        } else if remaining.keys.contains(where: PartnerPushDelivery.received) {
            reconcilePendingFallback(forceLocalization: forceLocalization)
        }
    }

    private func remainingFallbackKinds(_ eventKinds: [String: String]) -> [String: String]? {
        let allowed = Set(kinds.map(\.rawValue))
        return eventKinds.filter { allowed.contains($0.value) && !PartnerPushDelivery.received($0.key) }
    }

    private func hasDisallowedFallbackKind(_ eventKinds: [String: String]) -> Bool {
        let allowed = Set(kinds.map(\.rawValue))
        return eventKinds.contains { !allowed.contains($0.value) }
    }

    private func replacementFallbackRequest(
        _ request: UNNotificationRequest,
        remaining: [String: String],
        allowFreshDeadline: Bool = false
    ) -> UNNotificationRequest? {
        guard let content = request.content.mutableCopy() as? UNMutableNotificationContent else { return nil }
        let isSummary = request.content.userInfo[PartnerPushDelivery.summaryIdentifiersKey] != nil
            || remaining.count > 1
        if isSummary {
            updateSummaryFallbackContent(content, remaining: remaining)
            content.userInfo[PartnerPushDelivery.summaryIdentifiersKey] = remaining.keys.sorted()
        } else {
            guard updateSingleFallbackContent(content, remaining: remaining) else { return nil }
        }
        content.userInfo[PartnerPushDelivery.kindsKey] = remaining
        content.userInfo[PartnerEventNotification.localizationIdentifierKey] =
            PartnerEventNotification.currentLocalizationIdentifier
        let deadline = fallbackDeadline(for: request)
            ?? (allowFreshDeadline ? Date().addingTimeInterval(60) : nil)
        guard let deadline, deadline > Date() else { return nil }
        content.userInfo[PartnerEventNotification.fallbackDeadlineKey] = deadline.timeIntervalSince1970
        let trigger = UNTimeIntervalNotificationTrigger(
            timeInterval: max(1, deadline.timeIntervalSinceNow), repeats: false
        )
        return UNNotificationRequest(identifier: request.identifier, content: content, trigger: trigger)
    }

    private func fallbackDeadline(for request: UNNotificationRequest) -> Date? {
        // nextTriggerDate() is not a reliable absolute deadline for pending requests on iOS,
        // so the first scheduling stores the deadline explicitly in content.userInfo.
        if let stored = request.content.userInfo[PartnerEventNotification.fallbackDeadlineKey] as? NSNumber {
            return Date(timeIntervalSince1970: stored.doubleValue)
        }
        if let stored = request.content.userInfo[PartnerEventNotification.fallbackDeadlineKey] as? Double {
            return Date(timeIntervalSince1970: stored)
        }
        // Pre-PR pending requests have no absolute deadline. Replacing them would compute a
        // fresh trigger window from nextTriggerDate(), so leave their original schedule intact.
        return nil
    }

    private func updateSummaryFallbackContent(
        _ content: UNMutableNotificationContent, remaining: [String: String]
    ) {
        if remaining.count == 1 {
            content.title = PartnerEventNotification.localizedText(
                forKey: "notification.partner.shared.title", arguments: nil
            )
            content.body = PartnerEventNotification.localizedText(
                forKey: "notification.partner.shared.body", arguments: nil
            )
        } else {
            setSummaryText(content, count: remaining.count)
        }
    }

    private func updateSingleFallbackContent(
        _ content: UNMutableNotificationContent, remaining: [String: String]
    ) -> Bool {
        content.title = PartnerEventNotification.localizedText(
            forKey: "notification.partner.event.title", arguments: nil
        )
        if let bodyKey = content.userInfo[PartnerEventNotification.fallbackBodyKey] as? String {
            if let volume = content.userInfo[PartnerEventNotification.fallbackVolumeKey] as? Int {
                content.body = PartnerEventNotification.localizedText(
                    forKey: bodyKey, arguments: [String(volume)]
                )
            } else if let start = content.userInfo[PartnerEventNotification.fallbackStartKey] as? Double,
                      let end = content.userInfo[PartnerEventNotification.fallbackEndKey] as? Double
            {
                let prefix = bodyKey.split(separator: ".", omittingEmptySubsequences: false)
                    .dropLast().joined(separator: ".")
                let duration = PartnerEventNotification.timerDurationBody(
                    prefix: String(prefix),
                    from: Date(timeIntervalSince1970: start),
                    to: Date(timeIntervalSince1970: end)
                )
                content.body = PartnerEventNotification.localizedText(
                    forKey: duration.key, arguments: duration.arguments
                )
            } else {
                content.body = PartnerEventNotification.localizedText(forKey: bodyKey, arguments: nil)
            }
            return true
        }
        // Pending requests scheduled before fallbackBodyKey was stored carry only the event
        // identifier and kind. Re-render them with the generic localized key for the same event.
        guard remaining.count == 1, let (identifier, kind) = remaining.first,
              let bodyKey = Self.legacyBodyKey(identifier: identifier, kind: kind)
        else { return false }
        content.body = PartnerEventNotification.localizedText(forKey: bodyKey, arguments: nil)
        return true
    }

    private static func legacyBodyKey(identifier: String, kind: String) -> String? {
        let parts = identifier.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "partner", let transition = parts.last else { return nil }
        let kindKey: String
        switch kind {
        case "sleep", "breast", "bottle", "diaper":
            kindKey = kind
        default:
            return nil
        }
        let action = switch kind {
        case "sleep", "breast": transition == "ended" ? "ended" : "started"
        case "bottle": "recorded"
        default: "changed"
        }
        return "notification.partner.generic.\(kindKey).\(action)"
    }

    func refreshAuthorization() async {
        guard let scheduler else { return }
        let status = await scheduler.authorizationStatus()
        guard !authorizationKnown || authorization != status else { return }
        authorization = status
        authorizationKnown = true
        registrationChanged?()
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

        func flushPendingFallback() async {
            await preferenceUpdate?.value
        }
    #endif

    private func drain(using scheduler: any PartnerNotificationScheduling) async {
        defer { worker = nil }
        while enabled, !pending.isEmpty {
            await refreshAuthorization()
            var seen = Set(delivered)
            let batch = pending.filter { change in
                kinds.contains(change.event.kind) && seen.insert(change.identifier).inserted
                    && (PartnerPushConfiguration.current == nil || !PartnerPushDelivery.received(change.identifier))
            }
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
        let waitsForRelay = PartnerPushConfiguration.current != nil
        let generation = waitsForRelay ? await PartnerPushAcknowledgements.shared?.fallbackGeneration() : nil
        let changes = changes.filter {
            kinds.contains($0.event.kind) && (!waitsForRelay || !PartnerPushDelivery.received($0.identifier))
        }
        guard enabled, let first = changes.first else { return }
        let content = UNMutableNotificationContent()
        if changes.count == 1 {
            content.title = PartnerEventNotification.localizedText(
                forKey: "notification.partner.event.title", arguments: nil
            )
            let localized = first.notificationText
            content.body = PartnerEventNotification.localizedText(
                forKey: localized.key, arguments: localized.arguments
            )
        } else {
            setSummaryText(content, count: changes.count)
        }
        content.sound = .default
        let target = changes.count == 1 ? first.route : route
        content.userInfo = [PartnerEventNotification.routeKey: target.url.absoluteString]
        let identifiers = changes.map(\.identifier)
        let id = changes.count == 1 ? first.identifier : "\(first.identifier).summary"
        let fallbackDeadline = waitsForRelay ? Date().addingTimeInterval(60) : nil
        if waitsForRelay {
            content.userInfo[PartnerPushDelivery.kindsKey] = Dictionary(uniqueKeysWithValues:
                changes.map { ($0.identifier, $0.event.kind.rawValue) })
            content.userInfo[PartnerEventNotification.localizationIdentifierKey] =
                PartnerEventNotification.currentLocalizationIdentifier
            if let fallbackDeadline {
                content.userInfo[PartnerEventNotification.fallbackDeadlineKey] =
                    fallbackDeadline.timeIntervalSince1970
            }
            if let generation {
                content.userInfo[PartnerEventNotification.fallbackGenerationKey] = generation.uuidString
            }
            if changes.count > 1 {
                content.userInfo[PartnerPushDelivery.summaryIdentifiersKey] = identifiers
            } else {
                content.userInfo[PartnerEventNotification.fallbackBodyKey] = first.notificationText.key
                if first.event.kind == .bottle {
                    content.userInfo[PartnerEventNotification.fallbackVolumeKey] = first.event.volumeML
                }
                if first.isTimer, first.transition == .ended, let end = first.event.end {
                    content.userInfo[PartnerEventNotification.fallbackStartKey] =
                        first.event.start.timeIntervalSince1970
                    content.userInfo[PartnerEventNotification.fallbackEndKey] = end.timeIntervalSince1970
                }
            }
        }
        let trigger = fallbackDeadline.map {
            UNTimeIntervalNotificationTrigger(timeInterval: max(1, $0.timeIntervalSinceNow), repeats: false)
        }
        let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        guard await (try? scheduler.add(request)) != nil else { return }
        if waitsForRelay, identifiers.contains(where: PartnerPushDelivery.received) || !enabled
            || changes.contains(where: { !kinds.contains($0.event.kind) })
        {
            reconcilePendingFallback()
        }
        let known = Set(identifiers)
        delivered.removeAll { known.contains($0) }
        delivered = Array((delivered + identifiers).suffix(1000))
        defaults?.set(delivered, forKey: Self.deliveredKey)
    }

    private func setSummaryText(_ content: UNMutableNotificationContent, count: Int) {
        content.title = PartnerEventNotification.localizedText(
            forKey: "notification.partner.summary.title", arguments: [String(count)]
        )
        content.body = PartnerEventNotification.localizedText(
            forKey: "notification.partner.summary.body", arguments: [String(count)]
        )
    }
}
