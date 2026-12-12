@preconcurrency import ActivityKit
@preconcurrency import CloudKit
import Combine
@preconcurrency import CoreData
import UIKit

/// One app-process diary, shared by the scene and Live Activity actions.
@MainActor
final class CareActivityRuntime {
    static let shared = CareActivityRuntime()
    @TaskLocal static var actionRuntime: CareActivityRuntime?
    static var current: CareActivityRuntime {
        actionRuntime ?? shared
    }

    let store: AppStore
    private let coordinator: any CareActivityCoordinating
    private var readiness: Task<Void, Never>?
    private var deferredCloudAccountCheck = false
    private var cloudAccountReadiness: Task<Void, Never>?
    /// Pending overlay reads are coalesced per store generation: a burst of
    /// intents awaits one task instead of rereading the push cache files.
    private var pendingOverlayTask: Task<Void, Never>?
    private var pendingOverlayGeneration: UUID?
    private var subscriptions: Set<AnyCancellable> = []
    private var actionsInFlight = 0
    private var reminderStartsInFlight = 0
    /// ActivityKit starts a new Live Activity only in the foreground or from a
    /// `LiveActivityIntent`. WatchConnectivity wakes the app in the background and must
    /// not raise `actionsInFlight`; its card starts on the next foreground publish.
    private let applicationActive: () -> Bool
    var isApplicationActive: Bool {
        applicationActive()
    }

    var activeTimersDidChange: ((Set<UUID>) -> Void)?

    init(persistence: Persistence? = nil,
         coordinator: any CareActivityCoordinating = CareActivityCoordinator(),
         widgetSnapshotStore: WidgetSnapshotStore? = nil,
         feedingReminders: FeedingReminderService? = nil,
         isApplicationActive: @escaping () -> Bool = { UIApplication.shared.applicationState == .active })
    {
        applicationActive = isApplicationActive
        self.coordinator = coordinator
        store = AppStore(persistence: persistence, activityCoordinator: coordinator,
                         widgetSnapshotStore: widgetSnapshotStore, feedingReminders: feedingReminders)
        store.activeTimersDidChange = { [weak self] active in self?.activeTimersDidChange?(active) }
        store.allowsActivityStart = { [weak self] in
            guard let self, reminderStartsInFlight == 0 else { return false }
            return actionsInFlight > 0 || applicationActive()
        }
        store.activePartnerTimer = { [weak self] babyID, kind in
            self?.hasActivePartnerTimer(babyID: babyID, kind: kind) ?? false
        }
        NotificationCenter.default.publisher(for: .NSPersistentStoreRemoteChange)
            .merge(with: NotificationCenter.default.publisher(for: .malyshSharingChanged))
            .map { @Sendable in (name: $0.name, sender: NotificationSender($0)) }
            .receive(on: RunLoop.main)
            .sink { [weak self] notice in
                guard let store = self?.store, store.ready, store.persistence.isLoaded else { return }
                if notice.name == .malyshSharingChanged {
                    guard store.cloudMirroringEnabled else { return }
                    store.syncStatus = "Доступ к дневнику изменён · ожидаем обновление iCloud"
                    store.perform { try store.refreshAccess() }
                    store.publishOutputsNow()
                    PartnerPushClient.shared?.accessDidChange()
                } else if notice.sender.object === store.persistence.container.persistentStoreCoordinator {
                    store.scheduleRefresh(storeID: notice.sender.storeID)
                }
            }
            .store(in: &subscriptions)
        NotificationCenter.default.publisher(for: .CKAccountChanged)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                PartnerPushClient.shared?.accountDidChange()
                self?.store.publishPartnerPushRegistration()
            }
            .store(in: &subscriptions)
        NotificationCenter.default.publisher(for: NSPersistentCloudKitContainer.eventChangedNotification)
            .compactMap { @Sendable notification -> (
                sender: NotificationSender,
                event: NSPersistentCloudKitContainer.Event
            )? in
                let key = NSPersistentCloudKitContainer.eventNotificationUserInfoKey
                guard let event = notification.userInfo?[key] as? NSPersistentCloudKitContainer.Event
                else { return nil }
                return (sender: NotificationSender(notification), event: event)
            }
            .receive(on: RunLoop.main)
            .sink { [weak self] notice in
                guard let store = self?.store, store.persistence.isLoaded,
                      notice.sender.object === store.persistence.container else { return }
                store.handleCloudEvent(notice.event)
            }
            .store(in: &subscriptions)
    }

    func dismissPartnerActivity(id: String) {
        coordinator.dismissRemoteActivity(id: id)
    }

    /// The same duplicate-start guard the store uses, exposed for the Watch bridge:
    /// an ActivityKit partner card, an alert marker or a pending overlay row
    /// outranks the not-yet-imported row.
    func hasActivePartnerTimer(babyID: UUID, kind: EventKind) -> Bool {
        coordinator.hasActivePartnerTimer(babyID: babyID, kind: kind)
            || PartnerPushDelivery.hasActivePartnerTimer(diaryID: babyID, kind: kind.rawValue)
            || store.hasPendingPartnerTimer(babyID: babyID, kind: kind)
    }

    func ensureReady(checkCloudAccount: Bool = true) async {
        if !store.ready {
            if let readiness {
                await readiness.value
            } else {
                deferredCloudAccountCheck = true
                // Share only local readiness; foreground account work has its own task.
                let task = Task { await store.load(checkCloudAccount: false) }
                readiness = task
                await task.value
                readiness = nil
            }
            // `load` refreshed the pending overlay for this store generation.
            if store.ready {
                pendingOverlayGeneration = store.persistence.generation
            }
        } else {
            await refreshPendingPartnerOverlay()
        }
        // An intent may have opened the local diary before the scene exists.
        // Finish the postponed account check when foreground code first asks,
        // including callers that awaited the same background load task.
        guard checkCloudAccount, store.ready, store.persistence.cloudEnabled else { return }
        if let cloudAccountReadiness {
            await cloudAccountReadiness.value
        } else if deferredCloudAccountCheck {
            deferredCloudAccountCheck = false
            let task = Task { await store.checkAccount() }
            cloudAccountReadiness = task
            await task.value
            cloudAccountReadiness = nil
        }
    }

    /// Reads the pending partner overlay once per store generation, so repeated
    /// intents share one push-cache read. Runs before Watch receipts and widget
    /// or reminder commands consume the store.
    private func refreshPendingPartnerOverlay() async {
        guard store.ready, pendingOverlayGeneration != store.persistence.generation else { return }
        if let pendingOverlayTask {
            await pendingOverlayTask.value
            return
        }
        let generation = store.persistence.generation
        let task = Task { await store.refreshPendingPartnerEvents() }
        pendingOverlayTask = task
        await task.value
        pendingOverlayTask = nil
        pendingOverlayGeneration = generation
    }

    func snoozeFeedingReminder(token: String, babyID: UUID) async {
        guard await acceptFeedingReminderDelivery(token: token, babyID: babyID) else { return }
        await store.feedingReminders.snooze(token: token)
    }

    func openFeedingReminder(token: String, babyID: UUID) async {
        guard await acceptFeedingReminderDelivery(token: token, babyID: babyID) else { return }
        WidgetRouteInbox.shared.receive(WidgetRoute(.breast, babyID: babyID))
    }

    func openPartnerEvent(_ route: WidgetRoute) async {
        // The tap follows a push that may have landed after the last overlay
        // read; the route must resolve against the fresh pending event.
        pendingOverlayGeneration = nil
        await ensureReady(checkCloudAccount: false)
        let unavailable = "Дневник недоступен. Проверьте доступ к нему и попробуйте ещё раз."
        guard store.ready, let babyID = route.babyID,
              store.visibleBabies.contains(where: { $0.id == babyID })
        else {
            store.errorMessage = unavailable
            return
        }
        if store.selectedID != babyID, (try? store.selectAndReload(babyID)) == nil || store.selectedID != babyID {
            store.errorMessage = unavailable
            return
        }
        WidgetRouteInbox.shared.receive(route)
    }

    func startFeedingFromReminder(token: String, babyID: UUID, side: BreastSide) async throws {
        guard let commandID = UUID(uuidString: token),
              await acceptFeedingReminderDelivery(token: token, babyID: babyID, channel: .liveActivity)
        else { return }
        actionsInFlight += 1
        defer { actionsInFlight -= 1 }
        // Release the reminder's ActivityKit slot before requesting the running timer.
        reminderStartsInFlight += 1
        let action: WidgetCareAction = side == .left ? .startBreastLeft : .startBreastRight
        let mutation = Result { try store.recordWidgetAction(
            action,
            babyID: babyID,
            commandID: commandID,
            reminderToken: token
        ) }
        await store.feedingReminders.flush()
        reminderStartsInFlight -= 1
        store.publishOutputsNow()
        await store.flushWidgetSnapshot()
        await coordinator.flush()
        await store.feedingReminders.flush()
        try mutation.get()
    }

    func snoozeFeedingReminderActivity(token: String, babyID: UUID) async {
        guard await acceptFeedingReminderDelivery(token: token, babyID: babyID, channel: .liveActivity)
        else { return }
        await store.feedingReminders.snooze(token: token)
    }

    func acceptFeedingReminderDelivery(
        token: String, babyID: UUID, channel: FeedingReminderDeliveryChannel = .notification
    ) async -> Bool {
        await ensureReady(checkCloudAccount: false)
        guard store.ready, !store.diaryRemovalInProgress, await (try? store.refresh()) != nil else { return false }
        store.publishOutputsNow(forceReminder: true)
        let recorded = channel == .liveActivity || store.feedingReminders.recordDelivery(token: token, babyID: babyID)
        await store.feedingReminders.flush()
        return recorded && !store.diaryRemovalInProgress && store.selectedID == babyID &&
            store.feedingReminders.deliveryChannel == channel && store.feedingReminders.canOpen(
                token: token,
                babyID: babyID
            )
    }

    func recordWidgetAction(_ action: WidgetCareAction, babyID: UUID, commandID: UUID) async throws {
        #if DEBUG
            WidgetCommandTiming.current?.mark("beforeLocalReady")
        #endif
        await ensureReady(checkCloudAccount: false)
        #if DEBUG
            WidgetCommandTiming.current?.mark("localReady")
        #endif
        try await store.refresh()
        actionsInFlight += 1
        defer { actionsInFlight -= 1 }
        do {
            try store.recordWidgetAction(action, babyID: babyID, commandID: commandID)
        } catch {
            #if DEBUG
                WidgetCommandTiming.current?.mark("mutationFailed")
            #endif
            await store.flushWidgetSnapshot()
            await coordinator.flush()
            await store.feedingReminders.flush()
            throw error
        }
        #if DEBUG
            WidgetCommandTiming.current?.mark("storeMutationCommitted")
        #endif
        await store.flushWidgetSnapshot()
        await coordinator.flush()
        #if DEBUG
            WidgetCommandTiming.current?.mark("coordinatorFlushComplete")
        #endif
        await store.feedingReminders.flush()
    }

    func finish(eventID: UUID, babyID: UUID) async throws {
        #if DEBUG
            WidgetCommandTiming.current?.mark("beforeLocalReady")
        #endif
        await ensureReady(checkCloudAccount: false)
        #if DEBUG
            WidgetCommandTiming.current?.mark("localReady")
        #endif
        actionsInFlight += 1
        defer { actionsInFlight -= 1 }
        // A relay-started partner card can be stopped before the diary import
        // writes the event row; that stop finishes the mirrored CloudKit record.
        let localEvent = (try? store.persistence.event(id: eventID, babyID: babyID)) ?? nil
        do {
            if localEvent != nil {
                try store.finish(eventID: eventID, babyID: babyID)
            } else {
                let ended = try await store.finishRemote(eventID: eventID, babyID: babyID)
                // The in-app pending row shows the final time before the import lands.
                store.applyPendingPartnerEnd(ended)
                await endActivityCard(eventID: eventID, babyID: babyID, ended: ended)
            }
        } catch {
            #if DEBUG
                WidgetCommandTiming.current?.mark("mutationFailed")
            #endif
            await store.flushWidgetSnapshot()
            await coordinator.flush()
            await store.feedingReminders.flush()
            throw error
        }
        #if DEBUG
            WidgetCommandTiming.current?.mark("storeMutationCommitted")
        #endif
        await store.flushWidgetSnapshot()
        await coordinator.flush()
        #if DEBUG
            WidgetCommandTiming.current?.mark("coordinatorFlushComplete")
        #endif
        await store.feedingReminders.flush()
    }

    /// Ends the matching Live Activity cards with the committed final state, so
    /// the stop is visible immediately instead of waiting for the CloudKit import.
    private func endActivityCard(eventID: UUID, babyID: UUID, ended: CareEvent) async {
        let end = ended.end ?? Date()
        let matches = Activity<CareActivityAttributes>.activities.filter {
            $0.attributes.eventID == eventID && $0.attributes.babyID == babyID
        }
        for activity in matches {
            var state = activity.content.state
            state.end = end
            state.modifiedAt = ended.modifiedAt
            // Show the final time for the usual 30 seconds even when the fetched
            // end is older than the stop that just confirmed it.
            await activity.end(
                ActivityContent(state: state, staleDate: nil),
                dismissalPolicy: .after(max(end, Date()).addingTimeInterval(30))
            )
        }
    }

    func switchSide(eventID: UUID, babyID: UUID, to side: BreastSide) async throws {
        #if DEBUG
            WidgetCommandTiming.current?.mark("beforeLocalReady")
        #endif
        await ensureReady(checkCloudAccount: false)
        #if DEBUG
            WidgetCommandTiming.current?.mark("localReady")
        #endif
        actionsInFlight += 1
        defer { actionsInFlight -= 1 }
        do {
            try store.switchSide(eventID: eventID, babyID: babyID, to: side)
        } catch {
            #if DEBUG
                WidgetCommandTiming.current?.mark("mutationFailed")
            #endif
            await store.flushWidgetSnapshot()
            await coordinator.flush()
            await store.feedingReminders.flush()
            throw error
        }
        #if DEBUG
            WidgetCommandTiming.current?.mark("storeMutationCommitted")
        #endif
        await store.flushWidgetSnapshot()
        await coordinator.flush()
        #if DEBUG
            WidgetCommandTiming.current?.mark("coordinatorFlushComplete")
        #endif
        await store.feedingReminders.flush()
    }
}

/// Queued notifications must not keep the previous Core Data stack alive.
private struct NotificationSender {
    weak var object: AnyObject?
    let storeID: String?

    init(_ notification: Notification) {
        object = notification.object as AnyObject?
        storeID = notification.userInfo?[NSStoreUUIDKey] as? String
    }
}
