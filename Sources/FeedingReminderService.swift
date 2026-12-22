@preconcurrency import ActivityKit
import Foundation
import Observation
import UserNotifications

enum FeedingReminderAuthorization: Equatable {
    case notDetermined, denied, allowed, unavailable
}

enum FeedingReminderStatus: Equatable {
    case off, noChild, noFeeding, feedingActive, overdue, scheduled(Date), unavailable
}

enum FeedingReminderNotification {
    static let requestID = "feeding-reminder"
    static let categoryID = "feeding-reminder"
    static let openActionID = "feeding-reminder.open"
    static let snoozeActionID = "feeding-reminder.snooze"
    static let tokenKey = "token"
    static let babyIDKey = "babyID"
    static let localizationVersionKey = "localizationVersion"
    static let localizationIdentifierKey = "localizationIdentifier"
    static let currentLocalizationVersion = 1

    static var currentLocalizationIdentifier: String {
        AppLocalizationIdentity.current
    }

    static func bodyText(minutes: Int) -> (key: String, arguments: [Any]) {
        let minutes = max(0, minutes)
        let hours = minutes / 60
        let remainder = minutes % 60
        if hours > 0, remainder > 0 {
            return (
                "notification.feeding.elapsed.hoursMinutes",
                [String(hours), String(remainder)]
            )
        }
        if hours > 0 {
            return ("notification.feeding.elapsed.hours", [String(hours)])
        }
        return ("notification.feeding.elapsed.minutes", [String(minutes)])
    }

    static func alertBody(minutes: Int) -> LocalizedStringResource {
        let minutes = max(0, minutes)
        let hours = minutes / 60
        let remainder = minutes % 60
        if hours > 0, remainder > 0 {
            return LocalizedStringResource(
                "notification.feeding.elapsed.hoursMinutes",
                defaultValue: "\(String(hours)) ч \(String(remainder)) мин"
            )
        }
        if hours > 0 {
            return LocalizedStringResource(
                "notification.feeding.elapsed.hours",
                defaultValue: "\(String(hours)) ч"
            )
        }
        return LocalizedStringResource(
            "notification.feeding.elapsed.minutes",
            defaultValue: "\(String(minutes)) мин"
        )
    }
}

enum FeedingReminderDeliveryChannel: String, Codable {
    case liveActivity, notification
}

struct FeedingReminderLiveActivity {
    enum State { case pending, shown, finished }
    let id: String
    let token: String
    let state: State
    var elapsedMinutes: Int?
}

struct FeedingReminderRequest: Equatable {
    let token: String
    let babyID: UUID
    let due: Date
    let babyName: String
    let elapsedLabel: String
    let elapsedMinutes: Int
}

struct FeedingReminderNotificationState {
    var pendingToken: String?
    var deliveredToken: String?
    var needsLocalizationRefresh = false
}

@MainActor
protocol FeedingReminderScheduling {
    var liveActivitiesEnabled: Bool { get }
    func liveActivities() -> [FeedingReminderLiveActivity]
    func scheduleLiveActivity(_ request: FeedingReminderRequest) throws
    func updateLiveActivity(id: String, request: FeedingReminderRequest) async
    func endLiveActivities(except activityID: String?) async
    func authorization() async -> FeedingReminderAuthorization
    func requestAuthorization() async throws
    func notificationState() async -> FeedingReminderNotificationState
    func schedule(_ request: FeedingReminderRequest) async throws
    func removePending()
    func removeDelivered()
}

extension FeedingReminderScheduling {
    var liveActivitiesEnabled: Bool {
        false
    }

    func liveActivities() -> [FeedingReminderLiveActivity] {
        []
    }

    func scheduleLiveActivity(_: FeedingReminderRequest) throws {}
    func updateLiveActivity(id _: String, request _: FeedingReminderRequest) async {}
    func endLiveActivities(except _: String?) async {}
}

@MainActor
struct SystemFeedingReminderScheduler: FeedingReminderScheduling {
    private enum ScheduleError: Error { case expired }
    private typealias ReminderActivity = Activity<FeedingReminderActivityAttributes>

    var liveActivitiesEnabled: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }

    func liveActivities() -> [FeedingReminderLiveActivity] {
        ReminderActivity.activities.compactMap { activity in
            let state: FeedingReminderLiveActivity.State
            switch activity.activityState {
            case .pending: state = .pending
            case .active, .stale: state = .shown
            case .ended, .dismissed: state = .finished
            @unknown default: return nil
            }
            return FeedingReminderLiveActivity(
                id: activity.id, token: activity.attributes.token, state: state,
                elapsedMinutes: activity.content.state.elapsedMinutes
            )
        }
    }

    func scheduleLiveActivity(_ request: FeedingReminderRequest) throws {
        guard request.due > Date() else { throw ScheduleError.expired }
        let attributes = FeedingReminderActivityAttributes(token: request.token, babyID: request.babyID)
        let content = ActivityContent(
            state: FeedingReminderActivityAttributes.ContentState(
                babyName: request.babyName, elapsedLabel: request.elapsedLabel,
                elapsedMinutes: request.elapsedMinutes
            ),
            staleDate: nil
        )
        _ = try ReminderActivity.request(
            attributes: attributes,
            content: content,
            pushType: nil,
            style: .standard,
            alertConfiguration: AlertConfiguration(
                title: "Кормление",
                body: FeedingReminderNotification.alertBody(minutes: request.elapsedMinutes),
                sound: .default
            ),
            start: request.due
        )
    }

    func updateLiveActivity(id: String, request: FeedingReminderRequest) async {
        guard let activity = ReminderActivity.activities.first(where: { $0.id == id }) else { return }
        let content = ActivityContent(
            state: FeedingReminderActivityAttributes.ContentState(
                babyName: request.babyName, elapsedLabel: request.elapsedLabel,
                elapsedMinutes: request.elapsedMinutes
            ),
            staleDate: nil
        )
        await activity.update(content)
    }

    func endLiveActivities(except activityID: String?) async {
        for activity in ReminderActivity.activities where activity.id != activityID {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    private var center: UNUserNotificationCenter {
        .current()
    }

    static func registerCategories() {
        let open = UNNotificationAction(
            identifier: FeedingReminderNotification.openActionID,
            title: String(localized: "Открыть кормление"),
            options: .foreground
        )
        let snooze = UNNotificationAction(identifier: FeedingReminderNotification.snoozeActionID,
                                          title: String(localized: "Через 15 минут"))
        let category = UNNotificationCategory(
            identifier: FeedingReminderNotification.categoryID,
            actions: [open, snooze],
            intentIdentifiers: []
        )
        UNUserNotificationCenter.current().setNotificationCategories([category])
    }

    func authorization() async -> FeedingReminderAuthorization {
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined: .notDetermined
        case .denied: .denied
        case .authorized, .provisional, .ephemeral: .allowed
        @unknown default: .unavailable
        }
    }

    func requestAuthorization() async throws {
        _ = try await center.requestAuthorization(options: [.alert, .sound])
    }

    func notificationState() async -> FeedingReminderNotificationState {
        let pending = await center.pendingNotificationRequests()
        let delivered = await center.deliveredNotifications()
        let identifier = FeedingReminderNotification.requestID
        let key = FeedingReminderNotification.tokenKey
        let pendingRequest = pending.first { $0.identifier == identifier }
        let version = pendingRequest?.content.userInfo[FeedingReminderNotification.localizationVersionKey] as? Int
        let localizedIdentifier = pendingRequest?.content.userInfo[
            FeedingReminderNotification.localizationIdentifierKey
        ] as? String
        return FeedingReminderNotificationState(
            pendingToken: pendingRequest?.content.userInfo[key] as? String,
            deliveredToken: delivered.first { $0.request.identifier == identifier }?.request.content
                .userInfo[key] as? String,
            needsLocalizationRefresh: pendingRequest != nil
                && (version != FeedingReminderNotification.currentLocalizationVersion
                    || localizedIdentifier != FeedingReminderNotification.currentLocalizationIdentifier)
        )
    }

    func schedule(_ request: FeedingReminderRequest) async throws {
        let content = UNMutableNotificationContent()
        content.title = NSString.localizedUserNotificationString(forKey: "Кормление", arguments: nil)
        let body = FeedingReminderNotification.bodyText(minutes: request.elapsedMinutes)
        content.body = NSString.localizedUserNotificationString(forKey: body.key, arguments: body.arguments)
        content.sound = .default
        content.categoryIdentifier = FeedingReminderNotification.categoryID
        content.userInfo = [
            FeedingReminderNotification.tokenKey: request.token,
            FeedingReminderNotification.babyIDKey: request.babyID.uuidString,
            FeedingReminderNotification.localizationVersionKey: FeedingReminderNotification.currentLocalizationVersion,
            FeedingReminderNotification.localizationIdentifierKey:
                FeedingReminderNotification.currentLocalizationIdentifier,
        ]
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? calendar.timeZone
        let roundedDue = Date(timeIntervalSince1970: ceil(request.due.timeIntervalSince1970))
        var components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: roundedDue)
        components.calendar = calendar
        components.timeZone = calendar.timeZone
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        guard let next = trigger.nextTriggerDate(), next > Date() else { throw ScheduleError.expired }
        try await center.add(UNNotificationRequest(identifier: FeedingReminderNotification.requestID,
                                                   content: content, trigger: trigger))
    }

    func removePending() {
        center.removePendingNotificationRequests(withIdentifiers: [FeedingReminderNotification.requestID])
    }

    func removeDelivered() {
        center.removeDeliveredNotifications(withIdentifiers: [FeedingReminderNotification.requestID])
    }
}

@MainActor
@Observable
final class FeedingReminderService {
    struct Feeding: Codable, Equatable {
        let babyID: UUID
        let eventID: UUID
        let kind: EventKind
        let completedAt: Date
        let modifiedAt: Date
    }

    private struct Plan: Codable, Equatable {
        let feeding: Feeding
        let interval: Int
        let token: String
        let due: Date
        var channel: FeedingReminderDeliveryChannel?
        var liveActivityFailed: Bool?
        var installed = false
        var delivered = false
        var localizationIdentifier: String?
    }

    private struct Snooze: Codable {
        let feeding: Feeding
        let interval: Int
        let due: Date
    }

    enum Target: Equatable {
        case inactive(FeedingReminderStatus)
        case feeding(Feeding)
    }

    private enum Key {
        static let enabled = "feedingReminder.enabled"
        static let showsInterval = "feedingReminder.showsInterval"
        static let includesBreastfeeding = "feedingReminder.includesBreastfeeding"
        static let interval = "feedingReminder.intervalMinutes"
        static let plan = "feedingReminder.plan"
        static let snooze = "feedingReminder.displaySnooze"
    }

    static let presets = [120, 150, 180, 240]
    static let customRange = 15 ... 1440
    static let customStep = 5

    private(set) var enabled: Bool
    private(set) var showsInterval: Bool
    private(set) var includesBreastfeeding: Bool
    private(set) var intervalMinutes: Int
    private(set) var authorization: FeedingReminderAuthorization = .notDetermined
    private(set) var status: FeedingReminderStatus = .off
    private(set) var liveActivitiesEnabled = false
    private(set) var deliveryChannel: FeedingReminderDeliveryChannel?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let scheduler: any FeedingReminderScheduling
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let localizationIdentifier: () -> String
    @ObservationIgnored private var babyID: UUID?
    @ObservationIgnored private var babyName: String?
    @ObservationIgnored private var events: [CareEvent] = []
    @ObservationIgnored private var hasSnapshot = false
    @ObservationIgnored var displayScheduleDidChange: (() -> Void)?
    private var displaySnooze: Snooze? {
        didSet { defaults.set(displaySnooze.flatMap { try? JSONEncoder().encode($0) }, forKey: Key.snooze) }
    }

    private var plan: Plan? {
        didSet { defaults.set(plan.flatMap { try? JSONEncoder().encode($0) }, forKey: Key.plan) }
    }

    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var shouldRequestAuthorization = false

    init(defaults: UserDefaults = .standard,
         scheduler: any FeedingReminderScheduling = SystemFeedingReminderScheduler(),
         now: @escaping () -> Date = Date.init,
         localizationIdentifier: @escaping () -> String = {
             FeedingReminderNotification.currentLocalizationIdentifier
         })
    {
        self.defaults = defaults
        self.scheduler = scheduler
        self.now = now
        self.localizationIdentifier = localizationIdentifier
        let savedEnabled = defaults.bool(forKey: Key.enabled)
        enabled = savedEnabled
        showsInterval = savedEnabled || defaults.bool(forKey: Key.showsInterval)
        includesBreastfeeding = defaults.object(forKey: Key.includesBreastfeeding) as? Bool ?? true
        if savedEnabled {
            defaults.set(true, forKey: Key.showsInterval)
        }
        let savedInterval = defaults.integer(forKey: Key.interval)
        intervalMinutes = Self.validInterval(savedInterval) ? savedInterval : 180
        plan = defaults.data(forKey: Key.plan).flatMap { try? JSONDecoder().decode(Plan.self, from: $0) }
        displaySnooze = defaults.data(forKey: Key.snooze).flatMap { try? JSONDecoder().decode(Snooze.self, from: $0) }
        if displaySnooze == nil, let plan,
           plan.due != plan.feeding.completedAt.addingTimeInterval(TimeInterval(plan.interval * 60))
        {
            displaySnooze = Snooze(feeding: plan.feeding, interval: plan.interval, due: plan.due)
        }
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != self.enabled else { return }
        self.enabled = enabled
        defaults.set(enabled, forKey: Key.enabled)
        if enabled {
            setShowsInterval(true)
        }
        shouldRequestAuthorization = enabled
        invalidateObsoletePlan()
        enqueueReconciliation()
    }

    func setShowsInterval(_ value: Bool) {
        guard value != showsInterval, value || !enabled else { return }
        showsInterval = value
        defaults.set(value, forKey: Key.showsInterval)
        displayScheduleDidChange?()
    }

    func setIncludesBreastfeeding(_ value: Bool) {
        guard value != includesBreastfeeding else { return }
        includesBreastfeeding = value
        defaults.set(value, forKey: Key.includesBreastfeeding)
        // The store refreshes the in-memory input here: changes to previously
        // excluded feeds may not have changed the old reminder target.
        displayScheduleDidChange?()
        if hasSnapshot, let displaySnooze, displaySnooze.feeding.babyID == babyID,
           displaySnooze.feeding != latestFeeding(babyID: displaySnooze.feeding.babyID, events: events, at: now())
        {
            self.displaySnooze = nil
        }
        invalidateObsoletePlan()
        enqueueReconciliation()
    }

    func setIntervalMinutes(_ minutes: Int) {
        guard Self.validInterval(minutes), minutes != intervalMinutes else { return }
        intervalMinutes = minutes
        defaults.set(minutes, forKey: Key.interval)
        displaySnooze = nil
        invalidateObsoletePlan()
        enqueueReconciliation()
        displayScheduleDidChange?()
    }

    func update(babyID: UUID?, events: [CareEvent], babyName: String? = nil) {
        self.babyID = babyID
        self.babyName = babyName
        self.events = events
        hasSnapshot = true
        if let displaySnooze, displaySnooze.feeding.babyID == babyID {
            switch target(babyID: babyID, events: events, at: now()) {
            case .inactive(.feedingActive):
                break
            case let .feeding(feeding) where feeding == displaySnooze.feeding:
                break
            default:
                self.displaySnooze = nil
            }
        }
        invalidateObsoletePlan()
        enqueueReconciliation()
    }

    func target(babyID: UUID?, events: [CareEvent]) -> Target {
        target(babyID: babyID, events: events, at: now())
    }

    func flush() async {
        while let work {
            await work.value
        }
    }

    /// A delegate callback confirms delivery even when iOS has removed the notification from its list.
    func recordDelivery(token: String, babyID: UUID) -> Bool {
        guard var plan, plan.token == token, plan.feeding.babyID == babyID,
              plan.channel != .liveActivity, isCurrent(plan)
        else { return false }
        if !plan.delivered {
            plan.delivered = true
            self.plan = plan
            enqueueReconciliation()
            if plan.due > now() {
                displayScheduleDidChange?()
            }
        }
        return true
    }

    func canOpen(token: String, babyID: UUID) -> Bool {
        guard let plan, plan.token == token, plan.feeding.babyID == babyID else { return false }
        return isCurrent(plan)
            && (plan.delivered || (plan.channel != .liveActivity && plan.installed && plan.due <= now()))
    }

    func inAppReminderDueAt(babyID: UUID?) -> Date? {
        let date = now()
        guard enabled, hasSnapshot, babyID == self.babyID,
              case let .feeding(feeding) = target(babyID: babyID, events: events, at: date)
        else { return nil }
        return displayDeadline(for: feeding, at: date)
    }

    func displayDueAt(for event: CareEvent) -> Date? {
        let date = now()
        guard showsInterval, event.isFeedingAnchor(at: date, includesBreastfeeding: includesBreastfeeding)
        else { return nil }
        let feeding = Feeding(babyID: event.babyID, eventID: event.id, kind: event.kind,
                              completedAt: event.feedingReferenceDate, modifiedAt: event.modifiedAt)
        return displayDeadline(for: feeding, at: date)
    }

    func snooze(token: String) async {
        await flush()
        guard let plan,
              canOpen(token: token, babyID: plan.feeding.babyID)
        else { return }
        let due = now().addingTimeInterval(15 * 60)
        displaySnooze = Snooze(feeding: plan.feeding, interval: plan.interval, due: due)
        self.plan = Plan(feeding: plan.feeding, interval: plan.interval, token: UUID().uuidString, due: due,
                         localizationIdentifier: localizationIdentifier())
        enqueueReconciliation()
        displayScheduleDidChange?()
        await flush()
    }

    static func intervalLabel(_ minutes: Int) -> String {
        Duration.seconds(max(0, minutes) * 60).formatted(
            .units(allowed: [.hours, .minutes], width: .wide)
        )
    }

    private static func validInterval(_ minutes: Int) -> Bool {
        customRange.contains(minutes) && minutes.isMultiple(of: customStep)
    }

    private func target(babyID: UUID?, events: [CareEvent], at date: Date) -> Target {
        guard let babyID else { return .inactive(.noChild) }
        if includesBreastfeeding,
           events.contains(where: { $0.babyID == babyID && $0.kind == .breast && $0.end == nil })
        {
            return .inactive(.feedingActive)
        }
        guard let latest = latestFeeding(babyID: babyID, events: events, at: date)
        else { return .inactive(.noFeeding) }
        return .feeding(latest)
    }

    private func latestFeeding(babyID: UUID, events: [CareEvent], at date: Date) -> Feeding? {
        CareEvent.latestFeedingAnchor(in: events.filter { $0.babyID == babyID }, at: date,
                                      includesBreastfeeding: includesBreastfeeding).map {
            Feeding(babyID: babyID, eventID: $0.id, kind: $0.kind,
                    completedAt: $0.feedingReferenceDate, modifiedAt: $0.modifiedAt)
        }
    }

    private func deadline(for feeding: Feeding) -> Date {
        if let displaySnooze, displaySnooze.feeding == feeding, displaySnooze.interval == intervalMinutes {
            return displaySnooze.due
        }
        return feeding.completedAt.addingTimeInterval(TimeInterval(intervalMinutes * 60))
    }

    private func displayDeadline(for feeding: Feeding, at date: Date) -> Date {
        if let plan, plan.feeding == feeding, plan.interval == intervalMinutes {
            return plan.delivered ? min(plan.due, date) : plan.due
        }
        return deadline(for: feeding)
    }

    private func isCurrent(_ plan: Plan) -> Bool {
        guard enabled, hasSnapshot, plan.interval == intervalMinutes,
              case let .feeding(feeding) = target(babyID: babyID, events: events, at: now())
        else { return false }
        return plan.feeding == feeding
    }

    private func invalidateObsoletePlan() {
        guard let plan else { return }
        if !enabled || plan.interval != intervalMinutes || (hasSnapshot && !isCurrent(plan)) {
            self.plan = nil
        }
    }

    private func enqueueReconciliation() {
        revision += 1
        guard work == nil else { return }
        work = Task {
            var processedRevision: Int
            repeat {
                processedRevision = revision
                await reconcile(revision: processedRevision)
            } while revision != processedRevision
            work = nil
        }
    }

    private func reconcile(revision: Int) async {
        var permission = await scheduler.authorization()
        guard revision == self.revision else { return }
        if shouldRequestAuthorization {
            shouldRequestAuthorization = false
            if enabled, permission == .notDetermined {
                do {
                    try await scheduler.requestAuthorization()
                    permission = await scheduler.authorization()
                } catch {
                    permission = .unavailable
                }
            }
        }
        guard revision == self.revision else { return }
        authorization = permission
        liveActivitiesEnabled = scheduler.liveActivitiesEnabled
        guard enabled else {
            await clearReminder(status: .off)
            return
        }
        guard hasSnapshot else { return }

        switch target(babyID: babyID, events: events, at: now()) {
        case let .inactive(status):
            await clearReminder(status: status)
        case let .feeding(feeding):
            await reconcile(feeding: feeding, revision: revision)
        }
    }

    private func clearReminder(status: FeedingReminderStatus) async {
        plan = nil
        scheduler.removePending()
        scheduler.removeDelivered()
        self.status = status
        deliveryChannel = nil
        await scheduler.endLiveActivities(except: nil)
    }

    private func reconcile(feeding: Feeding, revision: Int) async {
        let notification = await scheduler.notificationState()
        guard revision == self.revision else { return }
        let date = now()
        let due = deadline(for: feeding)
        guard var current = planForReconciliation(feeding: feeding, due: due, date: date) else {
            await clearReminder(status: .overdue)
            return
        }

        let activities = scheduler.liveActivities().filter { $0.token == current.token }
        let shown = activities.first { $0.state == .shown }
        let pending = activities.first { $0.state == .pending }
        if let shown, shown.elapsedMinutes == nil {
            await scheduler.updateLiveActivity(id: shown.id, request: reminderRequest(for: current))
            guard revision == self.revision else { return }
        }
        current = markedDeliveredIfNeeded(current, notification: notification,
                                          shown: shown, pending: pending, activities: activities)
        let pendingNotification = notification.pendingToken == current.token
        if current.delivered || current.due <= date {
            await keepDelivered(current, shown: shown, pending: pending, pendingNotification: pendingNotification)
            return
        }
        let localizationChanged = current.localizationIdentifier != localizationIdentifier()
        await scheduleFuture(current, notification: notification, pending: pending,
                             localizationChanged: localizationChanged, revision: revision)
    }

    private func planForReconciliation(feeding: Feeding, due: Date, date: Date) -> Plan? {
        if let plan, plan.feeding == feeding, plan.interval == intervalMinutes {
            return plan
        }
        return due > date ? Plan(feeding: feeding, interval: intervalMinutes, token: UUID().uuidString,
                                 due: due, localizationIdentifier: localizationIdentifier()) : nil
    }

    private func markedDeliveredIfNeeded(
        _ current: Plan,
        notification: FeedingReminderNotificationState,
        shown: FeedingReminderLiveActivity?,
        pending: FeedingReminderLiveActivity?,
        activities: [FeedingReminderLiveActivity]
    ) -> Plan {
        if let token = notification.deliveredToken, token != current.token || shown != nil {
            scheduler.removeDelivered()
        }
        let notificationDelivered = notification.deliveredToken == current.token
        let activityFinished = current.channel == .liveActivity && pending == nil
            && activities.contains { $0.state == .finished }
        guard shown != nil || notificationDelivered || activityFinished else { return current }
        var updated = current
        updated.delivered = true
        updated.channel = shown != nil ? .liveActivity : (notificationDelivered ? .notification : current.channel)
        return updated
    }

    private func scheduleFuture(
        _ current: Plan,
        notification: FeedingReminderNotificationState,
        pending: FeedingReminderLiveActivity?,
        localizationChanged: Bool,
        revision: Int
    ) async {
        let pendingNotification = notification.pendingToken == current.token
        let activePending = liveActivitiesEnabled ? pending : nil
        if let activePending {
            if localizationChanged {
                await replacePendingLiveActivity(current, old: activePending)
            } else {
                await scheduler.endLiveActivities(except: activePending.id)
                guard revision == self.revision else { return }
                scheduler.removePending()
                saveScheduled(current, channel: .liveActivity)
            }
            return
        }
        await scheduler.endLiveActivities(except: nil)
        guard revision == self.revision else { return }
        if pendingNotification, authorization == .allowed,
           !liveActivitiesEnabled || current.liveActivityFailed == true
        {
            if notification.needsLocalizationRefresh || localizationChanged {
                do {
                    try await scheduler.schedule(reminderRequest(for: current))
                    guard revision == self.revision else { return }
                } catch {
                    // Keep the old pending request; the next reconciliation retries.
                }
            }
            saveScheduled(current, channel: .notification)
        } else {
            await install(current, revision: revision)
        }
    }

    /// Replaces a pending Live Activity for the new language only after ActivityKit accepts
    /// the replacement, keeping the existing card when the OS rejects background scheduling.
    private func replacePendingLiveActivity(_ current: Plan, old: FeedingReminderLiveActivity) async {
        do {
            try scheduler.scheduleLiveActivity(reminderRequest(for: current))
        } catch {
            return
        }
        let activities = scheduler.liveActivities().filter { $0.token == current.token }
        if let replacement = activities.last(where: { $0.id != old.id }) {
            await scheduler.endLiveActivities(except: replacement.id)
        }
        scheduler.removePending()
        saveScheduled(current, channel: .liveActivity)
    }

    private func keepDelivered(
        _ current: Plan,
        shown: FeedingReminderLiveActivity?,
        pending: FeedingReminderLiveActivity?,
        pendingNotification: Bool
    ) async {
        var current = current
        if current.delivered || !pendingNotification {
            scheduler.removePending()
        }
        if current.installed, !pendingNotification, pending == nil {
            current.delivered = true
        }
        let deadlineChanged = plan?.delivered != true && current.delivered && current.due > now()
        plan = current
        if deadlineChanged {
            displayScheduleDidChange?()
        }
        status = .overdue
        deliveryChannel = current.channel
        // Keep an already shown activity, or a scheduled activity in its transition to active.
        await scheduler.endLiveActivities(except: shown?.id ?? (current.delivered ? nil : pending?.id))
    }

    private func saveScheduled(_ current: Plan, channel: FeedingReminderDeliveryChannel) {
        var installed = current
        installed.installed = true
        installed.channel = channel
        installed.localizationIdentifier = localizationIdentifier()
        plan = installed
        status = .scheduled(current.due)
        deliveryChannel = channel
    }

    private func reminderRequest(for current: Plan) -> FeedingReminderRequest {
        let minutes = Int(current.due.timeIntervalSince(current.feeding.completedAt) / 60)
        let elapsedLabel = Self.intervalLabel(minutes)
        return FeedingReminderRequest(
            token: current.token, babyID: current.feeding.babyID, due: current.due,
            babyName: babyName ?? String(localized: "app.name"), elapsedLabel: elapsedLabel,
            elapsedMinutes: minutes
        )
    }

    private func install(_ current: Plan, revision: Int) async {
        var current = current
        plan = current
        let request = reminderRequest(for: current)
        if liveActivitiesEnabled {
            scheduler.removePending()
            do {
                try scheduler.scheduleLiveActivity(request)
                saveScheduled(current, channel: .liveActivity)
                return
            } catch {
                // The OS may reject a local ActivityKit request while the app is in the background.
                current.liveActivityFailed = true
                plan = current
            }
        }
        guard authorization == .allowed else {
            scheduler.removePending()
            deliveryChannel = nil
            status = .unavailable
            return
        }
        do {
            try await scheduler.schedule(request)
            guard revision == self.revision, plan?.token == current.token else { return }
            saveScheduled(current, channel: .notification)
        } catch {
            // Same-identifier replacement only cancels the old request on success.
            scheduler.removePending()
            if revision == self.revision {
                deliveryChannel = nil
                status = .unavailable
            }
        }
    }
}
