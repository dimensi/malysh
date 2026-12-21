@preconcurrency import CloudKit
@preconcurrency import CoreData
import OSLog
import SwiftUI
import UIKit
import UserNotifications

@main
@MainActor
struct MalyshApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var store = CareActivityRuntime.shared.store
    @State private var healthOutputs = DiaryOutputCoordinator()
    @State private var didStartProSession = false
    @Environment(\.scenePhase) private var scenePhase
    private var healthReminderSettings = HealthReminderSettings()

    init() {
        _ = HoldingGuideCatalogLoader.bundled
        if Self.shouldBootstrapPro {
            CareActivityRuntime.shared.store.setHealthProAccess(MalyshPro.shared.access)
        }
    }

    private static var shouldBootstrapPro: Bool {
        let process = ProcessInfo.processInfo
        #if DEBUG
            if process.environment["MALYSH_STOREKIT_TESTS"] == "1" {
                return false
            }
        #endif
        return !process.arguments.contains("--initialize-cloudkit-schema")
    }

    var body: some Scene {
        WindowGroup {
            configuredContent
                .modifier(AppReviewPromptHost(store: store))
                .task {
                    await Task.detached(priority: .utility) {
                        MilestoneVideoFileStore.cleanupOrphans()
                    }.value
                    await CareActivityRuntime.shared.ensureReady(checkCloudAccount: false)
                    await store.resumeInvitation()
                    // The Live Activity card writer may populate the pending cache
                    // after the initial load.
                    await store.refreshPendingPartnerEvents()
                }
                .task { await CareActivityRuntime.shared.ensureReady() }
                .task(id: "\(scenePhase == .active)-\(store.selectedID?.uuidString ?? "-")-\(store.cloudMirroringEnabled)") {
                    guard scenePhase == .active, store.cloudMirroringEnabled else { return }
                    while !Task.isCancelled {
                        _ = await store.refreshSelectedSharedSleep()
                        try? await Task.sleep(for: .seconds(15))
                    }
                }
                // Warm at first appearance; becoming active from inactive isn't a new foreground session.
                .task(id: scenePhase == .background) {
                    guard scenePhase != .background, Self.shouldBootstrapPro else { return }
                    if didStartProSession {
                        await MalyshPro.shared.refreshAccess()
                    } else {
                        didStartProSession = true
                        _ = await MalyshPro.shared.sessionAccess()
                    }
                }
                .onChange(of: Self.shouldBootstrapPro ? MalyshPro.shared.access : nil, initial: true) { _, access in
                    guard Self.shouldBootstrapPro, let access else { return }
                    store.setHealthProAccess(access)
                }
                .onChange(of: store.cloudMirroringEnabled, initial: true) { _, enabled in
                    if enabled {
                        delegate.registerForCloudNotifications()
                    }
                }
                .onChange(of: store.launchState == .welcome && WidgetRouteInbox.shared.pendingMilestone != nil,
                          initial: true)
                { _, unavailable in
                    if unavailable {
                        _ = WidgetRouteInbox.shared.takeMilestone()
                    }
                }
                .onChange(of: healthReminderInput, initial: true) { _, input in
                    if let input {
                        healthOutputs.scheduleHealthReminders(input)
                    }
                }
                .onChange(of: store.health.isReady, initial: true) { _, _ in
                    store.updateHealthSyncBinding()
                }
                .onChange(of: store.health.epoch) { _, _ in
                    store.updateHealthSyncBinding()
                }
                .onChange(of: scenePhase, initial: true) { _, phase in
                    store.healthSync.setActive(phase == .active)
                    store.setHealthAccessUpdatesActive(phase == .active)
                }
                .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)
                    .merge(with: NotificationCenter.default
                        .publisher(for: UIApplication.significantTimeChangeNotification))
                    .merge(with: NotificationCenter.default
                        .publisher(for: HealthReminderNotification.authorizationChanged)))
                { _ in
                    refreshHealthReminders()
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        Task {
                            // A background load may still be in flight when the scene
                            // becomes active; wait for it, then retry a failed load.
                            await store.health.waitForLoad()
                            store.health.retry()
                        }
                        refreshHealthReminders()
                        delegate.clearWatchFallbackHints()
                        PartnerPushClient.shared?.refreshActivityAcknowledgements()
                        PartnerPushAcknowledgements.submit(scanFallbacks: true)
                        Task {
                            // The pending cache may have been written while the scene
                            // was inactive; the overlay must land before outputs are
                            // republished.
                            await store.refreshPendingPartnerEvents()
                            guard store.ready else { return }
                            Task { await store.partnerEventNotifier.refreshAuthorization() }
                            store.scheduleRefresh()
                            store.perform { try store.refreshAccess() }
                            store.resolveCurrentUserIdentityIfNeeded()
                            store.scheduleMilestoneRefresh(.foreground)
                            store.publishOutputsNow(forceReminder: true)
                        }
                    }
                }
        }
    }

    private var healthReminderInput: HealthReminderInput? {
        switch store.healthProAccess {
        case .checking:
            return nil
        case .locked, .revoked:
            return HealthReminderInput(
                baby: nil, records: nil, preferences: healthReminderSettings.preferences, timeZone: .current,
                accessPending: false
            )
        case .free, .purchased:
            break
        }

        // Do not erase the selected diary's notifications before its access is known on cold launch.
        guard store.ready || store.cloudSwitchInProgress else { return nil }
        let health = store.health
        let baby = store.baby.flatMap { $0.id == health.babyID ? $0 : nil }

        return HealthReminderInput(
            baby: baby, records: health.isReady ? health.records : nil,
            preferences: healthReminderSettings.preferences, timeZone: .current,
            accessPending: store.healthAccessPending
        )
    }

    private func refreshHealthReminders() {
        if let input = healthReminderInput {
            healthOutputs.scheduleHealthReminders(input)
        }
    }

    private var testColorScheme: ColorScheme? {
        guard ProcessInfo.processInfo.arguments.contains("--ui-testing") else { return nil }
        if ProcessInfo.processInfo.arguments.contains("--dark-mode") {
            return .dark
        }
        if ProcessInfo.processInfo.arguments.contains("--light-mode") {
            return .light
        }
        return nil
    }

    @ViewBuilder private var configuredContent: some View {
        #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--card-design-today") {
                CardDesignTodaySandbox()
                    .preferredColorScheme(testColorScheme)
            } else if ProcessInfo.processInfo.arguments.contains("--card-design-state-matrix") {
                CardDesignStateMatrix(initialAnchor: ProcessInfo.processInfo.arguments.contains(
                    "--card-design-state-matrix-bottom"
                ) ? .bottom : ProcessInfo.processInfo.arguments.contains(
                    "--card-design-state-matrix-middle"
                ) ? .center : ProcessInfo.processInfo.arguments.contains(
                    "--card-design-state-matrix-upper"
                ) ? .init(x: 0.5, y: 0.30) : cardDesignAnchor("card-design-state-matrix-anchor"))
                    .preferredColorScheme(testColorScheme)
            } else if ProcessInfo.processInfo.arguments.contains("--card-design-actions") {
                CardDesignActionSandbox(initialAnchor: cardDesignAnchor("card-design-actions-anchor"))
                    .preferredColorScheme(testColorScheme)
            } else if ProcessInfo.processInfo.arguments.contains("--card-design-gallery") {
                CardDesignGallery(initialAnchor: ProcessInfo.processInfo.arguments.contains(
                    "--card-design-gallery-bottom"
                ) ? .bottom : ProcessInfo.processInfo.arguments.contains(
                    "--card-design-gallery-middle"
                ) ? .center : ProcessInfo.processInfo.arguments.contains(
                    "--card-design-gallery-combo"
                ) ? .init(x: 0.5, y: 0.35) : cardDesignAnchor("card-design-gallery-anchor"))
                    .preferredColorScheme(testColorScheme)
            } else {
                diaryRootContent
            }
        #else
            diaryRootContent
        #endif
    }

    private func cardDesignAnchor(_ argumentName: String) -> UnitPoint? {
        let prefix = "--\(argumentName)="
        guard let argument = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix(prefix) }),
              let y = Double(argument.dropFirst(prefix.count))
        else { return nil }
        return UnitPoint(x: 0.5, y: y)
    }

    @ViewBuilder private var diaryRootContent: some View {
        if ProcessInfo.processInfo.arguments.contains("--large-text") {
            DiaryRootView(store: store)
                .dynamicTypeSize(.accessibility3)
                .preferredColorScheme(testColorScheme)
        } else {
            DiaryRootView(store: store)
                .preferredColorScheme(testColorScheme)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    private var watchBridge: WatchPhoneBridge?
    private var requestedCloudNotifications = false

    func application(
        _: UIApplication,
        didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        DiaryPDFFile.removeAbandonedFiles()
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        if !MilestoneFeature.isEnabled {
            Task { await DiaryOutputCoordinator.removeMilestoneNotifications() }
        }
        SystemFeedingReminderScheduler.registerCategories()
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--ui-testing") {
            UIView.setAnimationsEnabled(false)
        }
        if !arguments.contains("--ui-testing"), !arguments.contains("--initialize-cloudkit-schema") {
            let runtime = CareActivityRuntime.shared
            Task { await PartnerPushIdentity.revokeIfRelayDisabled() }
            Task.detached(priority: .utility) { PartnerPushAcknowledgements.cleanUpIfRelayDisabled() }
            PartnerPushAcknowledgements.submit(scanFallbacks: true)
            PartnerPushClient.shared?.startObserving(
                activityChanged: { [weak runtime] in
                    // A relay-started card can wake the app before the diary is
                    // ready; loading it lets the client report the ActivityKit
                    // token, which the relay needs to end the card later.
                    Task {
                        if runtime?.store.ready != true {
                            await runtime?.ensureReady(checkCloudAccount: false)
                        }
                        guard let store = runtime?.store, store.ready else { return }
                        // A relay-started card is mirrored into the pending cache by
                        // the coordinator run of the first publish. Flushing lets the
                        // mirror land before the overlay read, so the second publish
                        // includes the pending timer.
                        store.publishOutputsNow()
                        await runtime?.flushActivities()
                        await store.refreshPendingPartnerEvents()
                        store.publishOutputsNow()
                    }
                },
                dismissActivity: { [weak runtime] id in runtime?.dismissPartnerActivity(id: id) }
            )
            if runtime.store.cloudRequested {
                registerForCloudNotifications()
                // A background launch can be a Shortcut, with no scene to load.
                // CloudKit still needs its persistent stores for mirroring.
                Task { try? await runtime.ensureStoresOpen() }
            }
            watchBridge = WatchPhoneBridge(runtime: runtime)
            watchBridge?.activate()
        }
        return true
    }

    /// A partner alert can wake the app when the relay has no ActivityKit token
    /// for the card (it started while the app was not running). Applying the
    /// pushed state lets the output coordinator end the card without user action.
    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        guard let payload = PartnerPushDelivery.payload(userInfo) else {
            PartnerPushAcknowledgements.submit()
            let runtime = CareActivityRuntime.shared
            if runtime.store.cloudRequested,
               let notification = CKNotification(fromRemoteNotificationDictionary: userInfo),
               notification.containerIdentifier == nil || notification.containerIdentifier == Persistence
                   .containerIdentifier
            {
                let subscription = notification.subscriptionID
                if subscription == SharedSleepCloudHints.ownerSubscriptionID
                    || subscription == SharedSleepCloudHints.guestSubscriptionID {
                    Task {
                        await runtime.ensureReady()
                        if await runtime.store.refreshSelectedSharedSleep() {
                            await runtime.flushActivities()
                            completionHandler(.newData)
                        } else {
                            completionHandler(.noData)
                        }
                    }
                    return
                }
                Task { await runtime.ensureReady() }
            }
            completionHandler(.noData)
            return
        }
        let stage: PartnerPushAck.Stage? = switch application.applicationState {
        case .active: .appForeground
        case .background: .appBackground
        case .inactive: nil
        @unknown default: nil
        }
        let acknowledgement = stage.flatMap { payload.acknowledgement($0) }
        PartnerPushAcknowledgements.submit(acknowledgement.map { [$0] } ?? [])
        // The service extension may not have run yet: cache the pushed revision
        // here as well so the overlay is not empty when the store becomes ready.
        if let pending = PartnerPendingEvent.fromPush(userInfo) {
            if pending.deleted == true {
                PartnerPendingEventStore.confirmDeleted(eventID: pending.eventID)
            } else {
                PartnerPendingEventStore.upsert(pending)
            }
        }
        if payload.transition == "ended" {
            PartnerPushDelivery.forgetPartnerTimer(eventID: payload.eventID)
        }
        let runtime = CareActivityRuntime.shared
        Task {
            await runtime.ensureReady(checkCloudAccount: false)
            let store = runtime.store
            await store.refreshPendingPartnerEvents()
            store.publishOutputsNow()
            await runtime.flushActivities()
            completionHandler(store.ready ? .newData : .failed)
        }
    }

    func clearWatchFallbackHints() {
        watchBridge?.clearFallbackHints()
        Task { await SystemWatchTimerFallbackNotifier.clearDelivered() }
    }

    func registerForCloudNotifications() {
        guard !requestedCloudNotifications else { return }
        requestedCloudNotifications = true
        UIApplication.shared.registerForRemoteNotifications()
    }

    func application(_: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        PartnerPushClient.shared?.updateDeviceToken(token)
    }

    func application(_: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        requestedCloudNotifications = false
        let detail = error as NSError
        Logger(subsystem: Bundle.main.bundleIdentifier ?? "dev.dimensi.malysh", category: "CloudKit")
            .error("APNs registration failed: \(detail.domain, privacy: .public) \(detail.code)")
    }

    nonisolated func userNotificationCenter(
        _: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping @Sendable (UNNotificationPresentationOptions) -> Void
    ) {
        let request = notification.request
        if HealthReminderNotification.route(from: request) != nil {
            completionHandler([.banner, .list, .sound])
            return
        }
        if let payload = PartnerPushDelivery.payload(request.content.userInfo) {
            let acknowledgement = payload.acknowledgement(.appForeground)
            let identifier = PartnerPushDelivery.identifier(eventID: payload.eventID, transition: payload.transition)
            PartnerPushDelivery.record(identifier)
            let kind = payload.kind.flatMap(EventKind.init(rawValue:))
            Task { @MainActor in
                PartnerPushAcknowledgements.submit(acknowledgement.map { [$0] } ?? [])
                let notifier = CareActivityRuntime.shared.store.partnerEventNotifier
                let duplicate = await PartnerPushDelivery.alreadyPresentedLocally(identifier)
                let allowsKind = kind.map { notifier.kinds.contains($0) } ?? true
                // The push arrives before its CloudKit import: surface the pending
                // overlay without holding the presentation completion.
                Task { await CareActivityRuntime.shared.store.refreshPendingPartnerEvents() }
                completionHandler(notifier.enabled && allowsKind && !duplicate ? [.banner, .list, .sound] : [])
            }
            return
        }
        if let route = MilestoneNotification.route(from: request) {
            guard MilestoneFeature.isEnabled else {
                completionHandler([])
                return
            }
            Task { @MainActor in
                let show = CareActivityRuntime.shared.store.shouldPresentMilestoneNotification(for: route.id)
                completionHandler(show ? [.banner] : [])
            }
            return
        }
        if PartnerEventNotification.route(from: request) != nil {
            let duplicate = PartnerPushConfiguration.current != nil && PartnerPushDelivery.received(request.identifier)
            completionHandler(duplicate ? [] : [.banner, .list, .sound])
            return
        }
        let payload = Self.reminderPayload(notification.request)
        Task { @MainActor in
            guard let payload, await CareActivityRuntime.shared.acceptFeedingReminderDelivery(
                token: payload.token, babyID: payload.babyID
            ) else {
                completionHandler([])
                return
            }
            completionHandler([.banner, .list, .sound])
        }
    }

    nonisolated func userNotificationCenter(
        _: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping @Sendable () -> Void
    ) {
        let healthRoute = HealthReminderNotification.route(from: response.notification.request)
        let milestoneRoute = MilestoneFeature.isEnabled
            ? MilestoneNotification.route(from: response.notification.request) : nil
        let payload = Self.reminderPayload(response.notification.request)
        let partnerRoute = PartnerEventNotification.route(from: response.notification.request)
        let action = response.actionIdentifier
        let fallback = PartnerEventNotification.fallback(
            from: response.notification.request,
            at: response.notification.date
        )
        Task { @MainActor in
            // iOS can update scene restoration as part of this completion.
            defer { completionHandler() }
            if let milestoneRoute, action == UNNotificationDefaultActionIdentifier {
                WidgetRouteInbox.shared.receive(milestoneRoute)
                return
            }
            if let healthRoute, action == UNNotificationDefaultActionIdentifier {
                WidgetRouteInbox.shared.receive(healthRoute)
                return
            }
            if let partnerRoute, action == UNNotificationDefaultActionIdentifier {
                if let fallback {
                    PartnerPushAcknowledgements.submit(fallback.acks, fallbackGeneration: fallback.generation)
                }
                // The route needs the pending overlay before it can open the event.
                await CareActivityRuntime.shared.store.refreshPendingPartnerEvents()
                await CareActivityRuntime.shared.openPartnerEvent(partnerRoute)
                return
            }
            guard let (token, babyID) = payload else { return }
            switch action {
            case FeedingReminderNotification.snoozeActionID:
                await CareActivityRuntime.shared.snoozeFeedingReminder(token: token, babyID: babyID)
            case FeedingReminderNotification.openActionID, UNNotificationDefaultActionIdentifier:
                await CareActivityRuntime.shared.openFeedingReminder(token: token, babyID: babyID)
            default:
                break
            }
        }
    }

    private nonisolated static func reminderPayload(_ request: UNNotificationRequest)
        -> (token: String, babyID: UUID)?
    {
        guard request.identifier == FeedingReminderNotification.requestID,
              request.content.categoryIdentifier == FeedingReminderNotification.categoryID,
              let token = request.content.userInfo[FeedingReminderNotification.tokenKey] as? String,
              let rawBabyID = request.content.userInfo[FeedingReminderNotification.babyIDKey] as? String,
              let babyID = UUID(uuidString: rawBabyID) else { return nil }
        return (token, babyID)
    }

    func accept(_ metadata: CKShare.Metadata) {
        let runtime = CareActivityRuntime.shared
        runtime.store.receiveInvitation(metadata)
        Task { @MainActor in
            await runtime.ensureReady(checkCloudAccount: false)
            await runtime.store.resumeInvitation()
        }
    }

    func application(
        _: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options _: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        SceneDelegate.appDelegate = self
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }

    func application(_: UIApplication, userDidAcceptCloudKitShareWith cloudKitShareMetadata: CKShare.Metadata) {
        accept(cloudKitShareMetadata)
    }
}

@MainActor
final class SceneDelegate: NSObject, UIWindowSceneDelegate {
    weak static var appDelegate: AppDelegate?
    func scene(_: UIScene, willConnectTo _: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        for context in connectionOptions.urlContexts {
            WidgetRouteInbox.shared.receive(context.url)
        }
        if let metadata = connectionOptions.cloudKitShareMetadata {
            Self.appDelegate?.accept(metadata)
        }
    }

    func scene(_: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
        for context in contexts {
            WidgetRouteInbox.shared.receive(context.url)
        }
    }

    func windowScene(_: UIWindowScene, userDidAcceptCloudKitShareWith cloudKitShareMetadata: CKShare.Metadata) {
        Self.appDelegate?.accept(cloudKitShareMetadata)
    }
}
