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
    /// Overlapping pending overlay reads share one task instead of rereading
    /// the push cache files concurrently.
    private var pendingOverlayTask: Task<Void, Never>?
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

    /// Wiring lives outside `init` so the initializer stays under the lint's
    /// complexity budget.
    private static func observePendingMirrors(_ coordinator: any CareActivityCoordinating, store: AppStore) {
        coordinator.pendingMirrorsDidChange = { [weak store] in
            Task { @MainActor [weak store] in
                guard let store, store.ready else { return }
                await store.refreshPendingPartnerEvents()
            }
        }
    }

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
        // A relay card transition is mirrored into the pending cache by the
        // coordinator run of a publication whose overlay read already happened.
        // One coalesced refresh keeps the projection and the widget snapshot in
        // the same cycle; the snapshot's semantic comparison suppresses no-op
        // writes and WidgetKit reloads.
        Self.observePendingMirrors(coordinator, store: store)
        (coordinator as? CareActivityCoordinator)?.sharedSleepBinding = { [weak store] event in
            guard let store, store.isSharedSleepEvent(event.id, babyID: event.babyID) else { return nil }
            return store.sharedSleepBinding(babyID: event.babyID)
        }
        (coordinator as? CareActivityCoordinator)?.allowsSleepPause = { [weak store] event in
            store?.canPauseSleep(event) == true
        }
        NotificationCenter.default.publisher(for: .NSPersistentStoreRemoteChange)
            .merge(with: NotificationCenter.default.publisher(for: .malyshSharingChanged))
            .map { @Sendable in (name: $0.name, sender: NotificationSender($0)) }
            .receive(on: RunLoop.main)
            .sink { [weak self] notice in
                guard let store = self?.store, store.persistence.isLoaded else { return }
                if notice.name == .malyshSharingChanged {
                    if store.persistence.cloudEnabled {
                        Task { await DiaryAutoExportRuntime.shared.invalidateRevokedDeliveries(in: store) }
                    }
                    guard store.cloudMirroringEnabled else { return }
                    store.syncStatus = "Доступ к дневнику изменён · ожидаем обновление iCloud"
                    store.perform { try store.refreshAccess() }
                    store.publishOutputsNow()
                    PartnerPushClient.shared?.accessDidChange()
                } else if store.ready, notice.sender.object === store.persistence.container.persistentStoreCoordinator {
                    store.scheduleRefresh(storeID: notice.sender.storeID)
                }
            }
            .store(in: &subscriptions)
        store.persistence.cloudAccountDidChange = { [weak store] in
            PartnerPushClient.shared?.accountDidChange()
            store?.handleCloudAccountChange()
        }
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
                guard let self, store.persistence.isLoaded,
                      notice.sender.object === store.persistence.container else { return }
                store.handleCloudEvent(notice.event)
                if store.persistence.cloudEnabled,
                   notice.event.type == .import, notice.event.succeeded, notice.event.endDate != nil
                {
                    Task { await DiaryAutoExportRuntime.shared.invalidateRevokedDeliveries(in: store) }
                    guard !store.ready else { return }
                    // A stores-only launch still publishes a completed CloudKit
                    // import to widgets, Watch and reminders through AppStore.
                    Task { [weak self] in await self?.ensureReady() }
                }
            }
            .store(in: &subscriptions)
        // The duplicate-start guard reads a background-loaded marker index;
        // warm it once so the first user action does not wait for a refresh.
        PartnerPushDelivery.refreshPartnerTimerIndex()
    }

    func dismissPartnerActivity(id: String) {
        coordinator.dismissRemoteActivity(id: id)
    }

    /// Waits for the scheduled coordinator run to finish. The card mirror it
    /// performs must land before the pending overlay is read again.
    func flushActivities() async {
        await coordinator.flush()
    }

    /// The same duplicate-start guard the store uses, exposed for the Watch bridge:
    /// an ActivityKit partner card, an alert marker or a pending overlay row
    /// outranks the not-yet-imported row.
    func hasActivePartnerTimer(babyID: UUID, kind: EventKind) -> Bool {
        coordinator.hasActivePartnerTimer(babyID: babyID, kind: kind)
            || PartnerPushDelivery.hasActivePartnerTimer(diaryID: babyID, kind: kind.rawValue)
            || store.hasPendingPartnerTimer(babyID: babyID, kind: kind)
    }

    /// Open the existing writer without building a UI history projection.
    /// AppStore's full load and store switching use the same exclusion.
    func ensureStoresOpen() async throws {
        guard !store.persistence.isLoaded else { return }
        try await store.photoGallery.withExclusiveAccess {
            try Task.checkCancellation()
            try await store.persistence.load()
        }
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
            // `load(checkCloudAccount: false)` refreshed the pending overlay.
            // The next readiness call on this loaded store reads it again.
        } else {
            await refreshPendingPartnerOverlay()
        }
        // An intent may have opened the local diary before the scene exists.
        // Finish the postponed account check when foreground code first asks,
        // including callers that awaited the same background load task.
        guard checkCloudAccount, store.ready else { return }
        if !store.persistence.cloudEnabled {
            store.resolveCurrentUserIdentityIfNeeded()
            return
        }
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

    /// Reads the pending partner overlay on every readiness call, so a partner
    /// push that lands without a store change is not missed. Only overlapping
    /// calls share one read. Runs before Watch receipts and widget or reminder
    /// commands consume the store.
    private func refreshPendingPartnerOverlay() async {
        guard store.ready else { return }
        if let pendingOverlayTask {
            await pendingOverlayTask.value
            return
        }
        let task = Task { await store.refreshPendingPartnerEvents() }
        pendingOverlayTask = task
        await task.value
        pendingOverlayTask = nil
    }

    func snoozeFeedingReminder(token: String, babyID: UUID) async {
        await snoozeFeedingReminder(token: token, babyID: babyID, channel: .notification)
    }

    func openFeedingReminder(token: String, babyID: UUID) async {
        guard await acceptFeedingReminderDelivery(token: token, babyID: babyID) else { return }
        WidgetRouteInbox.shared.receive(WidgetRoute(.breast, babyID: babyID))
    }

    func openPartnerEvent(_ route: WidgetRoute) async {
        // The tap follows a push that may have landed after the last overlay
        // read; `ensureReady` re-reads it so the route resolves against the
        // fresh pending event.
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
        await snoozeFeedingReminder(token: token, babyID: babyID, channel: .liveActivity)
    }

    private func snoozeFeedingReminder(token: String, babyID: UUID, channel: FeedingReminderDeliveryChannel) async {
        guard await acceptFeedingReminderDelivery(token: token, babyID: babyID, channel: channel)
        else { return }
        await store.feedingReminders.snooze(token: token)
        store.publishOutputsNow()
        await store.flushWidgetSnapshot()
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

    func performShortcutMutation(_ mutation: @MainActor () async throws -> Void) async throws {
        actionsInFlight += 1
        defer { actionsInFlight -= 1 }
        let result: Result<Void, Error>
        do {
            try await mutation()
            result = .success(())
        } catch {
            result = .failure(error)
        }
        await store.flushWidgetSnapshot()
        await coordinator.flush()
        await store.feedingReminders.flush()
        try result.get()
    }

    func recordWidgetAction(_ action: WidgetCareAction, babyID: UUID, commandID: UUID,
                            expectedSleepGeneration: Int? = nil, sharedSleepBinding: String? = nil) async throws
    {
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
            let sharedStart = if action != .startSleep {
                false
            } else if sharedSleepBinding != nil {
                true
            } else {
                try await store.verifySharedSleepStartMode(babyID: babyID)
            }
            if sharedStart {
                try await validateSharedSleepBinding(sharedSleepBinding, babyID: babyID)
                guard let expectedSleepGeneration else { throw SharedSleepError.conflict }
                let date = try sharedIntentDate(for: commandID)
                let event = CareEvent(id: commandID, babyID: babyID, kind: .sleep, start: date, createdAt: date)
                try await store.submitSharedSleep(.init(id: commandID, babyID: babyID, eventID: event.id,
                                                        expectedRevision: nil, action: .start(event),
                                                        expectedGeneration: expectedSleepGeneration))
            } else {
                try store.recordWidgetAction(action, babyID: babyID, commandID: commandID)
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

    func finish(eventID: UUID, babyID: UUID, expectedSleepRevision: UUID? = nil,
                commandID: UUID? = nil, sharedSleepBinding: String? = nil) async throws
    {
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
            if sharedSleepBinding != nil || store.isSharedSleepEvent(eventID, babyID: babyID)
                || (localEvent == nil && expectedSleepRevision != nil && store.usesSharedSleep(in: babyID))
            {
                try await validateSharedSleepBinding(sharedSleepBinding, babyID: babyID)
                guard let expectedSleepRevision, let commandID else { throw SharedSleepError.conflict }
                let date = try sharedIntentDate(for: commandID)
                try await store.submitSharedSleep(.init(id: commandID, babyID: babyID, eventID: eventID,
                                                        expectedRevision: expectedSleepRevision, action: .finish(date)))
            } else if localEvent != nil {
                try store.finish(eventID: eventID, babyID: babyID)
            } else {
                let ended = try await store.finishRemote(eventID: eventID, babyID: babyID)
                // The in-app pending row shows the final time before the import lands;
                // the overlay end reconciles the remote card through the output
                // coordinator, which stays the only ActivityKit writer.
                store.applyPendingPartnerEnd(ended)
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

    func setSleepPaused(eventID: UUID, babyID: UUID, paused: Bool, expectedRevision: UUID?,
                        commandID: UUID? = nil, sharedSleepBinding: String? = nil) async throws
    {
        await ensureReady(checkCloudAccount: false)
        if sharedSleepBinding != nil || store.isSharedSleepEvent(eventID, babyID: babyID) {
            try await validateSharedSleepBinding(sharedSleepBinding, babyID: babyID)
            guard let commandID, expectedRevision != nil else { throw SharedSleepError.conflict }
            let date = try sharedIntentDate(for: commandID)
            try await submitSharedSleep(.init(id: commandID, babyID: babyID, eventID: eventID,
                                              expectedRevision: expectedRevision,
                                              action: paused ? .pause(date) : .resume(date)))
            return
        }
        try await performShortcutMutation {
            try store.setSleepPaused(eventID: eventID, babyID: babyID, paused: paused,
                                     expectedRevision: expectedRevision, at: .now, transactionAuthor: nil)
        }
    }

    private func validateSharedSleepBinding(_ captured: String?, babyID: UUID) async throws {
        guard let captured else { throw SharedSleepError.conflict }
        if store.sharedSleepBinding(babyID: babyID) == nil {
            try await store.refreshSharedSleep(for: babyID)
        }
        guard captured == store.sharedSleepBinding(babyID: babyID) else { throw SharedSleepError.conflict }
    }

    /// Widget and Live Activity timelines can be rendered long before a tap.
    /// Stamp the first actual execution, then keep that stamp on redelivery.
    private func sharedIntentDate(for commandID: UUID) throws -> Date {
        let key = "Malysh.sharedSleepIntentActualExecution"
        let defaults = UserDefaults.standard
        let now = Date()
        var dates = try defaults.data(forKey: key).map {
            try JSONDecoder().decode([UUID: Date].self, from: $0)
        } ?? [:]
        if let date = dates[commandID] { return date }
        dates = Dictionary(uniqueKeysWithValues: dates.sorted { $0.value > $1.value }.prefix(511).map { ($0.key, $0.value) })
        dates[commandID] = now
        defaults.set(try JSONEncoder().encode(dates), forKey: key)
        return now
    }

    func submitSharedSleep(_ command: SharedSleepCommand) async throws {
        await ensureReady(checkCloudAccount: false)
        actionsInFlight += 1
        defer { actionsInFlight -= 1 }
        do {
            try await store.submitSharedSleep(command)
        } catch {
            await store.flushWidgetSnapshot()
            await coordinator.flush()
            await store.feedingReminders.flush()
            throw error
        }
        await store.flushWidgetSnapshot()
        await coordinator.flush()
        await store.feedingReminders.flush()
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
