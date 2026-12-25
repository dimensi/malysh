import CloudKit
import Combine
import CoreData
import Observation
import OSLog
import SwiftUI
import UIKit
import UserNotifications
import WidgetKit

private extension DiaryOutputCoordinator {
    func removeMilestoneNotifications(for babyID: UUID) {
        let ids = MilestoneKind.allCases.map {
            MilestoneNotification.identifier(for: MilestoneID(babyID: babyID, kind: $0))
        }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }
}

@MainActor @Observable
final class AppStore {
    @ObservationIgnored private var storedPhotoGallery: PhotoGalleryStore?
    var photoGallery: PhotoGalleryStore {
        if let storedPhotoGallery {
            return storedPhotoGallery
        }
        let arguments = ProcessInfo.processInfo.arguments
        let directory = arguments.contains("--ui-testing") ? FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        )[0].appendingPathComponent("UITesting/PhotoWorkflow", isDirectory: true) : nil
        let gallery = PhotoGalleryStore(persistence: persistence, directory: directory)
        storedPhotoGallery = gallery
        return gallery
    }

    let persistence: Persistence
    let health: HealthStore
    let healthSync = HealthSyncController()
    @ObservationIgnored private let diaryDeletionDirectoryOverride: URL?
    @ObservationIgnored private lazy var diaryDeletionJournal = DiaryDeletionJournalStore(
        directory: diaryDeletionDirectoryOverride ?? persistence.diaryDeletionDirectory
    )
    private var pendingDiaryDeletion = false
    var hasPendingDiaryDeletion: Bool {
        pendingDiaryDeletion
    }

    /// The same durable intent is consulted by cold background entry points
    /// that open stores without first bootstrapping the UI.
    func diaryDeletionBlocks(_ id: UUID) -> Bool {
        do {
            guard let journal = try diaryDeletionJournal.load() else { return false }
            return journal.targets.contains { $0.diaryID == id }
        } catch {
            return true
        }
    }

    #if DEBUG
        @ObservationIgnored var afterLocalDiaryDeletion: (() throws -> Void)?
        struct CloudDeletionTestHooks {
            let validate: (CloudDiaryRemovalIdentity) throws -> Void
            let observe: (DiaryDeletionJournal.Target) async throws -> DiaryDeletionJournal.TargetObservation
            let cancellation: (DiaryDeletionJournal.Target) async throws -> DiaryDeletionJournal.TargetObservation
            let purge: (DiaryDeletionJournal.Target) async throws -> Void
            let healthStatus: (DiaryDeletionJournal.Target) async throws -> HealthDiaryDeletionStatus
            let healthAbandon: (DiaryDeletionJournal.Target) async throws -> Void
            let cancellationCompleted: (DiaryDeletionJournal.Target) async throws -> Bool
            let healthProtocol: (DiaryDeletionJournal.Target) async throws -> Void
            let healthPrepare: (DiaryDeletionJournal.Target) async throws -> Void
            let healthResolve: (DiaryDeletionJournal.Target, Bool) async throws -> Void
            let roster: (DiaryDeletionJournal.Target) async throws -> Void
            let relay: (DiaryDeletionJournal.Target) async throws -> PartnerPushWorker.DeletionRegistrationOutcome
            let resetComplete: () async throws -> Bool
        }

        @ObservationIgnored var cloudDeletionTestHooks: CloudDeletionTestHooks?
    #endif
    @ObservationIgnored private lazy var healthAccessUpdates: HealthAccessUpdates? = {
        guard storesPreferences, let configuration = Self.healthSyncConfiguration else { return nil }
        return HealthAccessUpdates(configuration: configuration)
    }()

    private(set) var healthProAccess: MalyshPro.Access = .free
    private var healthSyncAccount: String?
    private(set) var healthSyncRevision = UUID()
    @ObservationIgnored private var healthSyncMembership: PartnerPushMembership?
    @ObservationIgnored private var healthAccountBlocked = false
    private var verifiedHealthAccount: String?
    @ObservationIgnored private var hadHealthAccount = false
    private static let hadHealthAccountKey = "health.hadAppleAccount"
    private var healthAccountResolutionFinished = false
    @ObservationIgnored private var healthCandidateIDs: Set<UUID> = []
    @ObservationIgnored private var emptyHealthCandidateIDs: Set<UUID> = []
    @ObservationIgnored private var healthCandidateTask: Task<Void, Never>?
    private struct HealthDeletion: Hashable {
        let babyID: UUID
        let scopes: Set<String>
    }

    @ObservationIgnored private var pendingHealthRevocations: Set<HealthDeletion> = []
    @ObservationIgnored private var healthRevocationTask: Task<Void, Never>?

    var healthAccessPending: Bool {
        if !ready || cloudSwitchInProgress || diaryRemovalInProgress {
            return true
        }
        return !healthAccountResolutionFinished
            && (persistence.cloudEnabled || (storesPreferences && !health.isReady))
    }

    let feedingReminders: FeedingReminderService
    let partnerEventNotifier: PartnerEventNotifier
    let appReview: AppReview
    private let activityCoordinator: (any CareActivityCoordinating)?
    private var activityProjectionReady = false
    private let widgetSnapshotWriter: WidgetSnapshotWriter
    private let projectsWidgetSnapshot: Bool
    private let partnerDiaryNameWriter: PartnerDiaryNameWriter
    private let reloadsWidgetTimelines: Bool
    private let selectionPreferenceKey: String
    private let careObservationDefaults: UserDefaults?
    private let careObservationPreferenceKey: String
    @ObservationIgnored private(set) var lastBottleVolume: LastBottleVolume?
    private let lastBottleVolumeDefaults: UserDefaults?
    private let lastBottleVolumeKey: String
    private var careObservationPreferencesByBaby: [UUID: CareObservationPreferences] = [:]
    private var observationSnapshot = CareObservationSnapshot()
    @ObservationIgnored private var observationMidnightTask: Task<Void, Never>?
    private var widgetRefreshObservers: Set<AnyCancellable> = []
    @ObservationIgnored private var widgetSnapshotBatchDepth = 0
    @ObservationIgnored private var widgetSnapshotRefreshPending = false
    /// Last throttled stale-widget housekeeping pass (see `widgetHousekeepingDue`).
    /// Internal for the recovery regression test.
    @ObservationIgnored var lastWidgetHousekeepingAt: Date?
    private static let widgetHousekeepingInterval: TimeInterval = 600
    @ObservationIgnored var watchSnapshotDidChange: (() -> Void)?
    @ObservationIgnored var activeTimersDidChange: ((Set<UUID>) -> Void)?
    /// Blocks starting a timer kind that a partner runs before its CloudKit import.
    @ObservationIgnored var activePartnerTimer: ((UUID, EventKind) -> Bool)?
    /// Test hook: replaces the app-group pending cache read in `refreshPendingPartnerEvents`.
    @ObservationIgnored var pendingPartnerEventsLoader: (() async -> [CareEvent])?
    var allowsActivityStart: () -> Bool = { false }
    private var loading = false
    var babies: [Baby] = []
    var visibleBabies: [Baby] = []
    var redundantBabies: [Baby] = []
    var family: FamilySnapshot?
    private var familyRosterCache: FamilyRosterCache?
    private var familyRosterAccount: String?
    @ObservationIgnored private var familyRosterImportCutover: Date?
    @ObservationIgnored private var familyRosterImportedStores: Set<String> = []

    var cachedSettingsFamilyMembers: [FamilyMember]? {
        guard persistence.cloudEnabled, !cloudSwitchInProgress else { return nil }
        return familyRosterCache?.fallback(account: familyRosterAccount, diaryID: selectedID, live: family)
    }

    var selectedID: UUID?
    var events: [CareEvent] = [] {
        didSet { eventsRevision &+= 1 }
    }

    private(set) var eventsRevision = 0
    var measurements: [ChildMeasurement] = []
    private(set) var eventsByID: [UUID: CareEvent] = [:]
    private(set) var activeEvents: [UUID: CareEvent] = [:]
    var recentEvents: ArraySlice<CareEvent> {
        events.prefix(8)
    }

    private(set) var daySections: [Date: [CareEvent]] = [:]
    @ObservationIgnored private var eventsByBaby: [UUID: [CareEvent]] = [:]
    @ObservationIgnored private var eventOrigins: [UUID: DiaryRecord.EventOrigin] = [:]
    /// Canonical rows delivered by the mirrored store, before the pending overlay
    /// chooses the effective projection row for an id.
    @ObservationIgnored private var canonicalEventsByID: [UUID: CareEvent] = [:]
    /// Partner events delivered by push before their CloudKit import.
    @ObservationIgnored private var pendingPartnerEventsByID: [UUID: CareEvent] = [:]
    /// Ids whose effective projection row currently comes from the pending overlay.
    @ObservationIgnored private var overlaidPendingEventIDs: Set<UUID> = []
    /// Monotonic id of the last started pending-overlay cache read.
    @ObservationIgnored private var pendingOverlayReadSeq = 0
    /// The read id whose snapshot was last applied to the overlay.
    @ObservationIgnored private var appliedPendingOverlayReadSeq = 0
    /// Bumped by every in-memory overlay mutation a stale read must not lose.
    @ObservationIgnored private var pendingOverlayMutationSeq = 0
    /// Chained off-main-actor task retiring superseded pending bodies in order.
    @ObservationIgnored private var pendingRetirementTask: Task<Void, Never>?
    private(set) var pendingPartnerEventIDs: Set<UUID> = []
    @ObservationIgnored private var measurementsByID: [UUID: ChildMeasurement] = [:]
    @ObservationIgnored private var photosByID: [UUID: BabyPhoto] = [:]
    private struct MilestoneRevocationCleanup {
        let accountHint: String?
        var cleanedViewers: Set<MilestoneViewerID> = []
    }

    @ObservationIgnored private var sharedDiaryIDs: Set<UUID> = []
    @ObservationIgnored private var accessBlockedDiaryIDs: Set<UUID> = []
    @ObservationIgnored private(set) var accessBlockedSelectionID: UUID?
    @ObservationIgnored private var accessVisibilityChanged = false
    var resolvingDiaryIDs: Set<UUID> {
        // Permission may recover before refresh restores the hidden projection.
        accessBlockedDiaryIDs.filter { (try? persistence.diaryAccess(babyID: $0)) != .unavailable }
    }

    @ObservationIgnored private var revokedDiaryIDs: Set<UUID> = []
    @ObservationIgnored private var milestoneRevocationCleanups: [UUID: MilestoneRevocationCleanup] = [:]
    @ObservationIgnored private var milestoneDeletedSharedCleanupHints: [UUID: MilestoneViewerID] = [:]
    @ObservationIgnored private var refreshTask: Task<Void, Error>?
    @ObservationIgnored private var scheduledRefresh: Task<Void, Never>?
    @ObservationIgnored private var eventScalarBackfillTask: Task<Void, Never>?
    @ObservationIgnored private var eventScalarBackfillPending = false
    @ObservationIgnored private var pendingEventScalarRepairs: Set<UUID> = []
    @ObservationIgnored private var dirtyStores: Set<String> = []
    @ObservationIgnored private var allStoresDirty = false
    @ObservationIgnored private var importAccessDirty = false
    @ObservationIgnored private var milestoneInitialImportDirty = false
    @ObservationIgnored private var milestoneImportedStores: Set<String> = []
    @ObservationIgnored private var outputCoordinator = DiaryOutputCoordinator()
    let milestonesEnabled: Bool
    @ObservationIgnored private let milestoneLifecycle: MilestoneLifecycle?
    @ObservationIgnored private var lastMilestoneNotificationInput: MilestoneNotificationInput?
    @ObservationIgnored private var milestoneCloudAccountDenied = false
    private(set) var milestoneNotificationsEnabled: Bool
    @ObservationIgnored private var pendingPartnerNotifications: [PartnerEventChange] = []
    @ObservationIgnored private var localWriteKeys: Set<DiaryRecord.Key> = []
    @ObservationIgnored private var pendingWidgetInput = false
    @ObservationIgnored private var widgetSnapshotTask: Task<Void, Never>?
    @ObservationIgnored private var widgetProjectionGeneration: UUID?
    @ObservationIgnored private var widgetAvatarRevision = 0
    @ObservationIgnored private var widgetAvatarCache: (key: WidgetAvatarKey, jpeg: Data?)?
    @ObservationIgnored private var widgetAvatarRequest: (key: WidgetAvatarKey, task: Task<Void, Never>)?
    @ObservationIgnored private var pendingForceWidgetReload = false
    @ObservationIgnored private var partnerDiaryNameTask: Task<Void, Never>?
    @ObservationIgnored private var verifiedPartnerAccount: String?
    @ObservationIgnored private var partnerCatalogue = PartnerDiaryCatalogue()
    private static let partnerCatalogueKey = "partnerDiaryCatalogue"
    @ObservationIgnored private var partnerDiaryNameRevision = 0
    @ObservationIgnored private var reminderTarget: FeedingReminderService.Target?
    @ObservationIgnored private var reminderIncludesBreastfeeding: Bool?
    @ObservationIgnored private var reminderName: String?
    @ObservationIgnored private var needsProjectionReplacement = false
    #if DEBUG
        @ObservationIgnored var didReadDiary: ((Bool) -> Void)?
        @ObservationIgnored var beforeInitialHealthWait: (@MainActor () async -> Void)?
        @ObservationIgnored var afterPairedDiaryWrite: (@MainActor () throws -> Void)?
        @ObservationIgnored var afterPairedHealthWrite: (@MainActor () throws -> Void)?

        func flushScheduledRefresh() async {
            await scheduledRefresh?.value
        }

        func flushScheduledOutputs() async {
            await outputCoordinator.flush()
            await flushWidgetSnapshot()
        }
    #endif
    private(set) var readFailure: String?
    var ready = false
    var loadFailed = false
    var errorMessage: String?
    private var cloudStatus = String(localized: "Записи сохраняются на этом iPhone")
    var syncStatus: String {
        get { readFailure ?? cloudStatus }
        set { cloudStatus = newValue }
    }

    var cloudBusy = false
    private var acceptingInvitation = false
    private var cloudAccountCheckID: UUID?
    @ObservationIgnored private var cloudSwitchTask: Task<Void, Never>?
    private(set) var cloudSwitchInProgress = false
    private(set) var autoExportAccessRevision = UUID()
    private(set) var cloudSwitchFailure: String?
    private var failedCloudTarget: Bool?
    private var cloudAccountFailure: String?
    private var cloudImport = CloudSetupState()
    private let storesPreferences: Bool
    private(set) var cloudRequested = false
    private var cloudRequestRevision = UUID()
    private var hasRuntimeCloudRequest = false
    private(set) var invitation: PendingFamilyInvitation?
    #if DEBUG
        var pendingInvitationForTesting = false
    #endif
    private(set) var invitationFailure: String?
    private(set) var joinedDiaryID: UUID?
    private(set) var inviteSuggestionID: UUID?
    private(set) var diaryRemovalInProgress = false
    private var importingDiary = false
    private(set) var pairedRecoveryInProgress = false
    @ObservationIgnored var pairedReceiptCleanupTask: Task<Void, Never>?
    #if DEBUG
        @ObservationIgnored var beforePairedReceiptCleanupWait: (() -> Void)?
    #endif
    private(set) var replacingDiaryID: UUID?
    private var cloudSwitchDeferredByImport = false
    private var cloudSetup = CloudSetupState()
    private var cloudAccountAvailable = false
    @ObservationIgnored private var didRecoverAuthors = false
    @ObservationIgnored private var authorBackfillAccountToken: UUID?
    var pendingShare: CKShare? {
        didSet {
            if pendingShare == nil {
                pendingHealthShareContext = nil
            }
        }
    }

    private(set) var pendingHealthShareContext: HealthSyncContext?
    #if DEBUG
        var testingFamily: FamilySnapshot?
    #endif
    var baby: Baby? {
        babies.first { $0.id == selectedID }
    }

    var isSharedDiary: Bool {
        guard let selectedID else { return false }
        if family != nil {
            return true
        }
        return sharedDiaryIDs.contains(selectedID)
    }

    var localParent: FamilyMember? {
        guard family == nil, let baby, !sharedDiaryIDs.contains(baby.id) else { return nil }
        let profile = baby.parentProfiles["owner"]
        let role = profile?.role ?? .parent
        return FamilyMember(id: "owner", name: profile?.name ?? "",
                            role: role.label, parentRole: role, acceptance: nil,
                            isCurrentUser: true, isOwner: true,
                            hasCustomName: !(profile?.name.isEmpty ?? true))
    }

    var active: [CareEvent] {
        activeEvents.values.filter { $0.babyID == selectedID }.sorted(by: Self.newestEventFirst)
    }

    enum LaunchState: Equatable {
        case loading, loadFailed, welcome, restoring, restoreFailed(String), joining, diary
    }

    var launchState: LaunchState {
        if !ready {
            return loadFailed ? .loadFailed : .loading
        }
        if pendingDiaryDeletion, visibleBabies.isEmpty {
            return .restoreFailed(
                String(localized: "Удаление дневника не завершено. Повторите проверку перед созданием нового.")
            )
        }
        if baby != nil, !hasPendingInvitation || hasOpenedDiary || !cloudRequested {
            return .diary
        }
        if babies.isEmpty, !accessBlockedDiaryIDs.isEmpty {
            return .restoreFailed(String(localized: "Доступ к дневнику пока не подтверждён. Данные сохранены."))
        }
        if hasPendingInvitation || invitationFailure != nil {
            return .joining
        }
        if cloudSwitchInProgress {
            return .restoring
        }
        if let cloudSwitchFailure {
            return .restoreFailed(cloudSwitchFailure)
        }
        if !cloudRequested {
            return .welcome
        }
        if let restorationFailure {
            return .restoreFailed(restorationFailure)
        }
        return cloudImport.isReady(expected: expectedCloudStores) && cloudSharingReady ? .welcome : .restoring
    }

    private var hasOpenedDiary = false

    private var hasPendingInvitation: Bool {
        #if DEBUG
            if pendingInvitationForTesting {
                return true
            }
        #endif
        return invitation != nil
    }

    var canChangeCloudMode: Bool {
        canBeginDiaryOperation && !pairedRecoveryInProgress && !persistence.hasPendingPairedRecovery
    }

    var canImportDiary: Bool {
        canBeginDiaryOperation && !pairedRecoveryInProgress
    }

    private var canBeginDiaryOperation: Bool {
        ready && !cloudSwitchInProgress && !cloudBusy && !acceptingInvitation && !diaryRemovalInProgress
            && pendingShare == nil && !importingDiary && !pendingDiaryDeletion
    }

    var canReplaceSelectedDiary: Bool {
        guard canImportDiary, persistence.isLoaded, let selectedID,
              visibleBabies.contains(where: { $0.id == selectedID }),
              !photoGallery.hasPendingImport(babyID: selectedID)
        else { return false }
        return (try? persistence.replaceableDiaryObjectID(selectedID)) != nil
    }

    func canUseCareShortcuts(for id: UUID, generation: UUID, writing: Bool = false) -> Bool {
        guard canExportDiary(id, generation: generation), selectedID == id,
              !revokedDiaryIDs.contains(id), replacingDiaryID != id,
              let access = try? persistence.diaryAccess(babyID: id)
        else { return false }
        return writing ? access.canWrite : access.canRead
    }

    var canRetryCloud: Bool {
        cloudSwitchFailure != nil || (cloudRequested && restorationFailure != nil)
    }

    private var restorationFailure: String? {
        persistence.cloudStartupError.map(CloudFailure.message(for:))
            ?? cloudAccountFailure
            ?? cloudSetup.failure(expected: expectedCloudStores)
            ?? cloudImport.failure(expected: expectedCloudStores)
    }

    var familyConnectionFailure: String? {
        if let invitationFailure {
            return invitationFailure
        }
        if cloudSwitchInProgress || acceptingInvitation {
            return nil
        }
        if let cloudSwitchFailure {
            return cloudSwitchFailure
        }
        if let cloudError = persistence.cloudStartupError {
            return CloudFailure.message(for: cloudError)
        }
        if let cloudAccountFailure {
            return cloudAccountFailure
        }
        guard let sharedStore = persistence.sharedStore else { return nil }
        let shared: Set<String> = [sharedStore.identifier]
        return cloudSetup.failure(expected: shared) ?? cloudImport.failure(expected: shared)
    }

    var invitationNotice: String? {
        invitation == nil ? invitationFailure : nil
    }

    var isConnectingFamily: Bool {
        acceptingInvitation
    }

    var isImportingFamily: Bool {
        invitation?.accepted == true
    }

    private var expectedCloudStores: Set<String> {
        guard persistence.isLoaded else { return [] }
        return Set(persistence.container.persistentStoreCoordinator.persistentStores.map(\.identifier))
    }

    var cloudMirroringEnabled: Bool {
        ready && !cloudSwitchInProgress && persistence.cloudEnabled
    }

    var cloudSharingReady: Bool {
        cloudMirroringEnabled && cloudAccountAvailable && cloudSetup.isReady(expected: expectedCloudStores)
    }

    private func updateCloudStatus() {
        if let cloudSwitchFailure {
            syncStatus = cloudSwitchFailure
        } else if let error = persistence.cloudStartupError {
            syncStatus = CloudFailure.message(for: error)
        } else if !persistence.cloudEnabled {
            syncStatus = String(localized: "Записи сохраняются на этом iPhone")
        } else if let failure = cloudSetup.failure(expected: expectedCloudStores) {
            syncStatus = failure
        } else if let cloudAccountFailure {
            syncStatus = cloudAccountFailure
        } else if !cloudAccountAvailable {
            syncStatus = String(localized: "Проверяем доступ к iCloud · записи доступны локально")
        } else if !cloudSharingReady {
            syncStatus = String(localized: "Подготавливаем iCloud · записи доступны локально")
        } else {
            syncStatus = String(localized: "iCloud готов · доставка изменений может занять время")
        }
    }

    func handleCloudEvent(_ event: NSPersistentCloudKitContainer.Event) {
        guard persistence.cloudEnabled else { return }
        if event.type == .setup {
            handleCloudSetup(event)
            return
        }
        if event.type == .import {
            recordCloudImport(event)
        }
        if let error = event.error, cloudSwitchFailure == nil {
            syncStatus = CloudFailure.message(for: error)
            // Unreachable CloudKit can also hang `record(for:)`; suspend the
            // per-event origin lookups until the next confirmed account check.
            if let reader = persistence.diaryReader {
                Task { await reader.setAuthorRecoveryEnabled(false) }
            }
        } else if event.endDate != nil, event.succeeded {
            if cloudSharingReady, cloudSwitchFailure == nil {
                syncStatus =
                    String(
                        localized: "Последняя синхронизация: \((event.endDate ?? Date()).formatted(date: .omitted, time: .shortened))"
                    )
            }
            if event.type == .export {
                // Export may have assigned CloudKit record IDs to rows previously
                // cached as absent; retry those on the next recovery pass.
                refreshMissingAuthorBackfillOrigins()
            }
            if ready, event.type == .import {
                scheduleRefresh(storeID: event.storeIdentifier, refreshImportAccess: true)
            }
        }
    }

    private func recordCloudImport(_ event: NSPersistentCloudKitContainer.Event) {
        cloudImport.record(event)
        guard event.succeeded, event.endDate != nil else { return }
        if familyRosterImportCutover.map({ event.startDate >= $0 }) ?? true {
            familyRosterImportedStores.insert(event.storeIdentifier)
        }
        if milestonesEnabled, milestoneImportedStores.insert(event.storeIdentifier).inserted {
            milestoneInitialImportDirty = true
        }
    }

    private func handleCloudSetup(_ event: NSPersistentCloudKitContainer.Event) {
        cloudSetup.record(event)
        updateCloudStatus()
        if event.endDate != nil, event.succeeded {
            // Bootstrap can already be reading when setup completes. Keep the
            // access refresh dirty until the scheduled pass can run.
            scheduleRefresh(storeID: event.storeIdentifier, refreshImportAccess: true)
        }
        if cloudSharingReady, invitation != nil {
            Task { await resumeInvitation() }
        }
    }

    private func refreshMissingAuthorBackfillOrigins() {
        persistence.removeAuthorBackfillMissingOrigins()
        guard let reader = persistence.diaryReader else { return }
        Task { await reader.setAuthorBackfillAttempts(persistence.authorBackfillAttempts()) }
    }

    init(persistence injectedPersistence: Persistence? = nil,
         activityCoordinator: (any CareActivityCoordinating)? = nil,
         widgetSnapshotStore: WidgetSnapshotStore? = nil,
         feedingReminders: FeedingReminderService? = nil,
         careObservationDefaults: UserDefaults? = nil,
         lastBottleVolumeDefaults: UserDefaults? = nil,
         photoGallery: PhotoGalleryStore? = nil,
         healthStore: HealthStore? = nil,
         diaryDeletionDirectory: URL? = nil,
         milestonesEnabled: Bool = MilestoneFeature.isEnabled,
         milestoneRepository: (any MilestoneRepository)? = nil,
         milestonePersonalStore: (any MilestonePersonalStoring)? = nil)
    {
        self.activityCoordinator = activityCoordinator
        self.milestonesEnabled = milestonesEnabled
        diaryDeletionDirectoryOverride = diaryDeletionDirectory ?? (injectedPersistence == nil ? nil :
            FileManager.default.temporaryDirectory.appendingPathComponent("DiaryDeletionTests-" + UUID().uuidString))
        let arguments = ProcessInfo.processInfo.arguments
        var testing = arguments.contains("--ui-testing")
        var widgetTesting = false
        #if DEBUG
            if injectedPersistence == nil {
                widgetTesting = Self.configureWidgetTesting(arguments: arguments, testing: testing)
                testing = testing || widgetTesting
            }
        #endif
        selectionPreferenceKey = testing ? "debug.selectedBabyUITesting" : "selectedBaby"
        health = healthStore ?? HealthStore(inMemory: injectedPersistence != nil, testing: testing)
        let observationKey = testing ? "debug.careObservationPreferences" : "careObservationPreferences"
        let observationDefaults = careObservationDefaults ?? (injectedPersistence == nil ? .standard : nil)
        Self.resetCareObservationTestingPreferences(
            observationDefaults, key: observationKey, reset: testing && arguments.contains("--reset-data")
        )
        self.careObservationDefaults = observationDefaults
        careObservationPreferenceKey = observationKey
        if let data = observationDefaults?.data(forKey: observationKey) {
            careObservationPreferencesByBaby = (try? JSONDecoder().decode(
                [UUID: CareObservationPreferences].self, from: data
            )) ?? [:]
        }
        let bottleVolumeKey = testing ? "debug.lastBottleVolume" : "lastBottleVolume"
        let bottleVolumeDefaults = lastBottleVolumeDefaults ?? (injectedPersistence == nil ? .standard : nil)
        if testing, arguments.contains("--reset-data") {
            bottleVolumeDefaults?.removeObject(forKey: bottleVolumeKey)
        }
        self.lastBottleVolumeDefaults = bottleVolumeDefaults
        lastBottleVolumeKey = bottleVolumeKey
        if let data = bottleVolumeDefaults?.data(forKey: bottleVolumeKey) {
            lastBottleVolume = try? JSONDecoder().decode(LastBottleVolume.self, from: data)
        }
        storesPreferences = injectedPersistence == nil && !testing
        milestoneNotificationsEnabled = milestonesEnabled
            && (UserDefaults.standard.object(forKey: MilestoneNotification.preferenceKey) as? Bool ?? true)
        partnerEventNotifier = PartnerEventNotifier(defaults: storesPreferences ? .standard : nil,
                                                    useSystemNotifications: storesPreferences)
        self.feedingReminders = feedingReminders ?? Self.makeFeedingReminders(
            usesAppPreferences: storesPreferences, testing: testing, arguments: arguments
        )
        let publishesWidgets = injectedPersistence == nil && (!testing || widgetTesting)
        reloadsWidgetTimelines = publishesWidgets
        projectsWidgetSnapshot = publishesWidgets || widgetSnapshotStore != nil
        widgetSnapshotWriter = WidgetSnapshotWriter(store: widgetSnapshotStore ?? (publishesWidgets
                ? WidgetSnapshotStore() : WidgetSnapshotStore(directory: nil)))
        partnerDiaryNameWriter = PartnerDiaryNameWriter(store: PartnerDiaryNameStore(
            directory: publishesWidgets ? WidgetSnapshotStore.defaultDirectory : nil
        ))
        if let injectedPersistence {
            persistence = injectedPersistence
            milestoneLifecycle = milestonesEnabled
                ? MilestoneLifecycle(repository: milestoneRepository, personal: milestonePersonalStore) : nil
            hadHealthAccount = persistence.currentUserRecordName != nil
            appReview = AppReview(defaults: nil,
                                  firstLaunchEvidence: injectedPersistence.earliestStoreCreationDate)
            appReview.hasActiveTimers = { [weak self] in self?.activeEvents.isEmpty == false }
            cloudRequested = injectedPersistence.cloudEnabled
            storedPhotoGallery = photoGallery ?? PhotoGalleryStore(
                persistence: injectedPersistence,
                directory: FileManager.default.temporaryDirectory
                    .appendingPathComponent("PhotoWorkflowTests-" + UUID().uuidString)
            )
            observeHealthWrites()
            observeCalendarChanges()
            observeFeedingIntervalChanges()
            return
        }
        var directory: URL?
        if testing {
            directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("UITesting", isDirectory: true)
            if ProcessInfo.processInfo.arguments.contains("--reset-data"), let directory {
                try? FileManager.default.removeItem(at: directory)
            }
        }
        let savedInvitation = testing ? nil : Self.savedInvitation()
        let cachedFamilyFixture = testing && arguments.contains("--cached-family-fixture")
        let requested = cachedFamilyFixture || (!testing &&
            (UserDefaults.standard.bool(forKey: "cloudEnabled") || (try? savedInvitation?.get()) != nil))
        let productionPersistence = Persistence(
            directory: directory,
            cloudEnabled: requested,
            configureStoreDescription: testing ? { $0.cloudKitContainerOptions = nil } : nil
        )
        Self.configureUIFamilyAccess(productionPersistence, testing: testing,
                                     enabled: cachedFamilyFixture || arguments.contains("--family-fixture"))
        persistence = productionPersistence
        milestoneLifecycle = milestonesEnabled ? MilestoneLifecycle.production(
            persistence: productionPersistence, repository: milestoneRepository, personal: milestonePersonalStore,
            testing: testing, reset: arguments.contains("--reset-data")
        ) : nil
        hadHealthAccount = persistence.currentUserRecordName != nil
            || (storesPreferences && UserDefaults.standard.bool(forKey: Self.hadHealthAccountKey))
        if storesPreferences, hadHealthAccount {
            UserDefaults.standard.set(true, forKey: Self.hadHealthAccountKey)
        }
        appReview = AppReview(defaults: Self.appReviewDefaults(testing: testing, arguments: arguments),
                              firstLaunchEvidence: persistence.earliestStoreCreationDate)
        appReview.hasActiveTimers = { [weak self] in self?.activeEvents.isEmpty == false }
        cloudRequested = requested
        configureFamilyRosterCache(testDirectory: cachedFamilyFixture ? directory : nil)
        if storesPreferences, let data = UserDefaults.standard.data(forKey: Self.partnerCatalogueKey),
           let catalogue = try? JSONDecoder().decode(PartnerDiaryCatalogue.self, from: data)
        {
            partnerCatalogue = catalogue
        } else {
            partnerCatalogue.account = persistence.currentUserRecordName
        }
        refreshPartnerDiaryNames()
        if storesPreferences {
            restoreLaunchPreferences(savedInvitation)
        }
        observeHealthWrites()
        observeCalendarChanges()
        observeFeedingIntervalChanges()
        partnerEventNotifier.registrationChanged = { [weak self] in self?.publishPartnerPushRegistration() }
        PartnerPushClient.shared?.pendingFallbackNotifier = partnerEventNotifier
    }

    private static func configureUIFamilyAccess(_ persistence: Persistence, testing: Bool, enabled: Bool) {
        #if DEBUG
            if testing {
                // Mirroring is disabled for all UI-test descriptions. Keep
                // their store identity isolated from the host Apple account.
                persistence.storeAccountProvider = { "ui-fixture-account" }
                if enabled {
                    persistence.sharedAccessOverride = { _ in .readWrite }
                }
            }
        #endif
    }

    private static func resetCareObservationTestingPreferences(_ defaults: UserDefaults?, key: String, reset: Bool) {
        guard reset else { return }
        defaults?.removeObject(forKey: key)
        UserDefaults.standard.set(false, forKey: "health.separateTab")
        UserDefaults.standard.set(true, forKey: "health.showToday")
        UserDefaults.standard.removeObject(forKey: healthOnboardingCompletedKey)
    }

    private static func appReviewDefaults(testing: Bool, arguments: [String]) -> UserDefaults {
        guard testing else { return .standard }
        let suite = "dev.dimensi.malysh.app-review.ui-testing"
        let defaults = UserDefaults(suiteName: suite)!
        if arguments.contains("--reset-data") {
            defaults.removePersistentDomain(forName: suite)
        }
        return defaults
    }

    private func configureFamilyRosterCache(testDirectory: URL?) {
        guard storesPreferences || testDirectory != nil else { return }
        let support = testDirectory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        familyRosterCache = FamilyRosterCache(directory: support.appendingPathComponent("FamilyRoster"))
        if !cloudRequested {
            familyRosterCache?.replace(with: nil)
        }
    }

    private static func makeFeedingReminders(usesAppPreferences: Bool, testing: Bool,
                                             arguments: [String]) -> FeedingReminderService
    {
        if usesAppPreferences {
            return FeedingReminderService()
        }
        let suite = testing ? "dev.dimensi.malysh.feeding-reminders.ui-testing" :
            "dev.dimensi.malysh.feeding-reminders.injected-persistence"
        let defaults = UserDefaults(suiteName: suite)!
        if testing, arguments.contains("--reset-data") {
            defaults.removePersistentDomain(forName: suite)
        }
        #if DEBUG
            let authorization: FeedingReminderAuthorization = if testing,
                                                                 arguments.contains("--feeding-reminders-authorized")
            {
                .allowed
            } else if testing, arguments.contains("--feeding-reminders-denied") {
                .denied
            } else {
                .unavailable
            }
        #else
            let authorization = FeedingReminderAuthorization.unavailable
        #endif
        return FeedingReminderService(defaults: defaults, scheduler: IsolatedFeedingReminderScheduler(
            authorization: authorization, liveActivitiesEnabled: authorization == .denied
        ))
    }

    #if DEBUG
        private static func configureWidgetTesting(arguments: [String], testing: Bool) -> Bool {
            // App intents can cold-launch without the UI runner's arguments. Retain only the isolated test session.
            let key = "debug.widgetTestingSession"
            if arguments.contains("--end-widget-testing") || (testing && !arguments.contains("--widget-testing")) {
                UserDefaults.standard.removeObject(forKey: key)
            } else if testing, arguments.contains("--widget-testing") {
                UserDefaults.standard.set(true, forKey: key)
            }
            let enabled = UserDefaults.standard.bool(forKey: key)
            UserDefaults(suiteName: WidgetSnapshotStore.appGroupIdentifier)?.set(enabled, forKey: key)
            return enabled
        }
    #endif

    private static func savedInvitation() -> Result<PendingFamilyInvitation, Error>? {
        guard let data = UserDefaults.standard.data(forKey: PendingFamilyInvitation.preferenceKey) else { return nil }
        return Result { try PendingFamilyInvitation(data: data) }
    }

    private func restoreLaunchPreferences(_ savedInvitation: Result<PendingFamilyInvitation, Error>?) {
        switch savedInvitation {
        case let .success(value): invitation = value
        case .failure: invitationFailure = Self.invalidInvitationMessage
        case nil: break
        }
        inviteSuggestionID = UserDefaults.standard.string(forKey: "onboarding.inviteSuggestion")
            .flatMap(UUID.init(uuidString:))
    }

    private func observeCalendarChanges() {
        NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)
            .merge(with: NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange))
            .merge(with: NotificationCenter.default.publisher(for: .NSCalendarDayChanged))
            .merge(with: NotificationCenter.default.publisher(for: NSLocale.currentLocaleDidChangeNotification))
            // Foundation can post midnight/time-zone notifications off the main
            // thread. Hop before entering this MainActor-inferred sink closure.
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, ready else { return }
                    rebuildDaySections()
                    scheduleMilestoneRefresh(.calendar)
                    publishOutputsNow(forceReminder: true, forceWidgetReload: true)
                    partnerEventNotifier.refreshPendingFallback()
                    if !diaryRemovalInProgress {
                        refreshCareObservations()
                    }
                }
            }.store(in: &widgetRefreshObservers)
    }

    private func observeFeedingIntervalChanges() {
        feedingReminders.displayScheduleDidChange = { [weak self] in
            guard let self else { return }
            if reminderIncludesBreastfeeding != feedingReminders.includesBreastfeeding {
                refreshFeedingReminder(force: true)
            }
            scheduleOutputs()
        }
    }

    private var widgetBaby: Baby? {
        guard persistence.isLoaded, widgetProjectionGeneration == persistence.generation,
              let baby, !revokedDiaryIDs.contains(baby.id) else { return nil }
        return baby
    }

    private var widgetAvatarKey: WidgetAvatarKey? {
        guard let baby = widgetBaby else { return nil }
        let pinned = baby.pinnedPhotoID.flatMap { photosByID[$0] }
        // BabyPhoto.avatar's pinned-first/newest fallback, without sorting on MainActor.
        let photo = pinned?.babyID == baby.id ? pinned :
            photosByID.values.lazy.filter { $0.babyID == baby.id }.min(by: BabyPhoto.newestFirst)
        return photo.map {
            WidgetAvatarKey(generation: persistence.generation, revision: widgetAvatarRevision,
                            babyID: baby.id, photoID: $0.id)
        }
    }

    private func refreshWidgetSnapshot(forceTimelineReload: Bool = false) {
        guard projectsWidgetSnapshot else { return }
        pendingForceWidgetReload = pendingForceWidgetReload || forceTimelineReload
        guard widgetSnapshotBatchDepth == 0 else {
            widgetSnapshotRefreshPending = true
            return
        }
        pendingWidgetInput = true
        guard widgetSnapshotTask == nil else { return }
        // One producer awaits each write; intermediate inputs collapse to the latest one.
        widgetSnapshotTask = Task {
            defer { widgetSnapshotTask = nil }
            while pendingWidgetInput {
                pendingWidgetInput = false
                if widgetSnapshotBatchDepth > 0 {
                    widgetSnapshotRefreshPending = true
                    return
                }
                guard !diaryRemovalInProgress else { return }
                let avatarKey = widgetAvatarKey
                refreshWidgetAvatar(for: avatarKey)
                let baby = widgetBaby
                let events = baby.flatMap { eventsByBaby[$0.id] } ?? []
                let cachedAvatar = widgetAvatarCache.flatMap { $0.key == avatarKey ? $0 : nil }
                let avatar = avatarKey.map {
                    WidgetAvatarInput(key: $0, jpeg: cachedAvatar?.jpeg, awaitsLoad: cachedAvatar == nil)
                }
                let feeding = (dueAt: widgetFeedingDeadline(babyID: baby?.id),
                               includesBreastfeeding: feedingReminders.includesBreastfeeding)
                let housekeepingDue = widgetHousekeepingDue
                let forceReload = pendingForceWidgetReload
                pendingForceWidgetReload = false
                let outcome = await widgetSnapshotWriter.publish(
                    baby: baby, events: events, feeding: feeding, avatar: avatar,
                    pendingPartnerEventIDs: pendingPartnerEventIDs,
                    verifyCachedFile: housekeepingDue, forceTimelineReload: forceReload
                )
                if outcome == .published {
                    #if DEBUG
                        WidgetCommandTiming.current?.mark("snapshotPublished")
                    #endif
                }
                // Timeline contract: a verified file or a real write re-requests the
                // timeline and consumes the throttle window; a failed write must do
                // neither, so the next foreground retries it.
                if outcome.needsTimelineReload {
                    lastWidgetHousekeepingAt = Date()
                    if reloadsWidgetTimelines {
                        WidgetCenter.shared.reloadAllTimelines()
                        ControlCenter.shared.reloadAllControls()
                    }
                }
            }
        }
    }

    /// While a timer runs on the selected diary, a foreground publication that
    /// changed nothing still verifies the shared snapshot and re-requests the
    /// widget timeline — at most once per interval, so repeated openings do not
    /// spam WidgetKit.
    private var widgetHousekeepingDue: Bool {
        guard ready, persistence.isLoaded, !active.isEmpty else { return false }
        guard let last = lastWidgetHousekeepingAt else { return true }
        return Date().timeIntervalSince(last) >= Self.widgetHousekeepingInterval
    }

    private func widgetFeedingDeadline(babyID: UUID?) -> Date? {
        guard case let .feeding(feed) = reminderTarget, feed.babyID == babyID,
              let event = eventsByID[feed.eventID], event.babyID == feed.babyID,
              event.modifiedAt == feed.modifiedAt, event.feedingReferenceDate == feed.completedAt
        else { return nil }
        return feedingReminders.displayDueAt(for: event)
    }

    private func refreshWidgetAvatar(for key: WidgetAvatarKey?) {
        if widgetAvatarRequest?.key != key {
            widgetAvatarRequest?.task.cancel()
            widgetAvatarRequest = nil
        }
        guard let key else {
            widgetAvatarCache = nil
            return
        }
        guard widgetAvatarCache?.key != key, widgetAvatarRequest == nil,
              let reader = persistence.diaryReader else { return }
        widgetAvatarRequest = (key, Task { [weak self] in
            let result: Result<Data?, Error>
            do {
                try Task.checkCancellation()
                let jpeg = try await reader.widgetAvatarJPEG(babyID: key.babyID, photoID: key.photoID)
                result = .success(jpeg)
            } catch {
                result = .failure(error)
            }
            guard !Task.isCancelled, let self, widgetAvatarRequest?.key == key else { return }
            widgetAvatarRequest = nil
            guard widgetAvatarKey == key, case let .success(jpeg) = result else { return }
            // Successful absence is stable for this key; thrown reads may retry on later outputs.
            widgetAvatarCache = (key, jpeg)
            refreshWidgetSnapshot()
        })
    }

    func flushWidgetSnapshot() async {
        await widgetSnapshotTask?.value
    }

    #if DEBUG
        func flushWidgetAvatar() async {
            await flushWidgetSnapshot()
            await widgetAvatarRequest?.task.value
            await flushWidgetSnapshot()
        }
    #endif

    /// Test hook: waits for a scheduled backfill pass without starting one. The
    /// completing pass can schedule a rerun, so keep awaiting until the slot is free.
    func flushEventScalarBackfill() async {
        while let task = eventScalarBackfillTask {
            await task.value
        }
    }

    private func finishWidgetSnapshotBatch() {
        widgetSnapshotBatchDepth -= 1
        guard widgetSnapshotBatchDepth == 0, widgetSnapshotRefreshPending else { return }
        widgetSnapshotRefreshPending = false
        refreshWidgetSnapshot()
    }

    func load(checkCloudAccount: Bool = true) async {
        guard !ready, !loading else { return }
        loading = true
        activityProjectionReady = false
        defer { loading = false }
        if loadFailed {
            errorMessage = nil
        }
        loadFailed = false
        #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--initialize-cloudkit-schema") {
                // Maintenance mode must never open or mirror the user's diary stores.
                do {
                    try await persistence.prepareDevelopmentSchema()
                    exit(0)
                } catch {
                    let detail = error as NSError
                    print("SCHEMA_INITIALIZATION_FAILED: \(detail.domain) \(detail.code)")
                    exit(1)
                }
            }
        #endif
        prepareLaunchPreferences()
        do {
            try await photoGallery.withExclusiveAccess {
                try await persistence
                    .load(cloudRequestOverride: hasRuntimeCloudRequest && !cloudRequested ? false : nil)
            }
            try restoreDurableCloudRequest()
            try await resumeDeletionBeforeBootstrap()
            #if DEBUG
                try await prepareLaunchFixtures()
            #endif
            guard let reader = persistence.diaryReader else { throw Persistence.Failure.missingStore }
            let snapshot = try await reader.bootstrap()
            try requireCurrentStore(generation: snapshot.generation)
            let saved = UserDefaults.standard.string(forKey: selectionPreferenceKey).flatMap(UUID.init(uuidString:))
            selectedID = saved
            try apply(snapshot)
            #if DEBUG
                await beforeInitialHealthWait?()
            #endif
            await waitForHealthCandidateCheck()
            try requireCurrentStore(generation: snapshot.generation)
            ready = true
            scheduleMilestoneRefresh(.bootstrap)
            bindHealth()
            #if DEBUG
                prepareFamilyRosterFixture()
            #endif
            if storesPreferences {
                PartnerPushClient.shared?.recover(using: reader)
            }
            if PartnerPushConfiguration.current != nil {
                Task { await partnerEventNotifier.refreshAuthorization() }
            }
            await refreshPendingPartnerEvents()
            try requireCurrentStore(generation: snapshot.generation)
            // A language switch can relaunch the app into an in-flight bootstrap; apply the
            // stored localization identifier once pending requests become available here too.
            partnerEventNotifier.refreshPendingFallback()
            activityProjectionReady = true
            publishOutputsNow()
            scheduleEventScalarBackfill()
            scheduleRefresh()
            updateCloudStatus()
            if cloudRequested != persistence.cloudEnabled, persistence.cloudStartupError == nil {
                scheduleCloudSwitch()
            } else if checkCloudAccount, persistence.cloudEnabled || storesPreferences {
                await checkAccount()
            }
        } catch {
            handleStoreLaunchFailure(error)
            await flushWidgetSnapshot()
        }
    }

    private func handleStoreLaunchFailure(_ error: Error) {
        if !persistence.isLoaded {
            outputCoordinator.immediately { refreshWidgetSnapshot(forceTimelineReload: true) }
        }
        if persistence.isStoreAuthorizationUnavailable {
            cloudRequestRevision = UUID()
            hasRuntimeCloudRequest = false
            cloudRequested = false
        }
        loadFailed = true
        errorMessage = launchFailureMessage(error)
    }

    private func resumePendingDiaryDeletion() async throws {
        pendingDiaryDeletion = diaryDeletionJournal.hasPendingFile
        if let journal = try diaryDeletionJournal.load() {
            if journal.identity == nil {
                try await resumeLocalDiaryDeletion(journal)
            } else {
                try await resumeCloudDiaryDeletion(journal)
            }
        }
    }

    private func resumeDeletionBeforeBootstrap() async throws {
        do {
            try await resumePendingDiaryDeletion()
        } catch {
            guard diaryDeletionJournal.hasPendingFile else { throw error }
            pendingDiaryDeletion = true
            errorMessage = launchFailureMessage(error)
        }
    }

    private func launchFailureMessage(_ error: Error) -> String {
        if diaryDeletionJournal.hasPendingFile {
            return String(
                localized: "Удаление дневника не завершено: \(error.localizedDescription). Часть данных могла быть удалена. Попробуйте снова."
            )
        }
        return String(
            localized: "Не удалось открыть дневник: \(error.localizedDescription). Данные не удалены. Попробуйте снова."
        )
    }

    private func requireCurrentStore(generation: UUID) throws {
        guard persistence.isLoaded, generation == persistence.generation else {
            throw Persistence.Failure.accountUnavailable
        }
    }

    private func prepareLaunchPreferences() {
        guard storesPreferences else { return }
        MilestonePostcardDraft.sweepOrphanedLibraryPhotos()
    }

    #if DEBUG
        private func prepareFamilyRosterFixture() {
            guard ProcessInfo.processInfo.arguments.contains("--cached-family-fixture"), familyRosterCache != nil else {
                return
            }
            familyRosterAccount = "fixture-account"
            if testingFamily != nil, let identifier = persistence.sharedStore?.identifier {
                familyRosterImportedStores.insert(identifier)
                reconcileSettingsFamily(.success(family))
            }
        }

        private func prepareLaunchFixtures() async throws {
            let arguments = ProcessInfo.processInfo.arguments
            if arguments.contains("--milestone-year-demo-data") {
                guard !persistence.cloudEnabled else {
                    print("MILESTONE_YEAR_DEMO_SKIPPED: CloudKit-enabled store")
                    return
                }
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = .current
                try prepareMilestoneYearDemoData(calendar: calendar, now: Date())
                return
            }
            guard arguments.contains("--ui-testing") else { return }
            if arguments.contains("--reset-data"), arguments.contains("--milestone-fixture") {
                try prepareMilestoneLaunchFixture()
                return
            }
            if arguments.contains("--reset-data"), arguments.contains("--health-navigation-fixture") {
                try await prepareHealthNavigationFixture()
                return
            }
            if arguments.contains("--reset-data"), arguments.contains("--health-no-birthday-fixture") {
                try await prepareHealthNoBirthdayFixture()
                return
            }
            guard !arguments.contains("--test-onboarding") else { return }
            if arguments.contains("--reset-data"), try persistence.babies().isEmpty {
                try persistence.saveBaby(Baby(name: "Малыш"))
            }
            try prepareOptionalLaunchFixtures(arguments: arguments)
        }

        private func prepareOptionalLaunchFixtures(arguments: [String]) throws {
            if arguments.contains("--family-fixture") {
                try prepareFamilyFixture()
            }
            if arguments.contains("--observations-fixture") {
                try prepareCareObservationFixture(arguments: arguments)
            }
            if arguments.contains("--localization-fixture") {
                try prepareLocalizationFixture()
            }
        }

        private func prepareLocalizationFixture() throws {
            guard let baby = try persistence.babies().first else { return }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .current
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: Date())),
                  let afternoon = calendar.date(bySettingHour: 14, minute: 5, second: 0, of: yesterday)
            else { return }
            try persistence.saveEvent(CareEvent(
                babyID: baby.id, kind: .diaper, start: afternoon, end: afternoon, diaperType: .wet
            ))
        }

        private func prepareMilestoneLaunchFixture() throws {
            let date = Date()
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .current
            if ProcessInfo.processInfo.arguments.contains("--milestone-year-demo-data") {
                try prepareMilestoneYearDemoData(calendar: calendar, now: date)
                return
            }
            if ProcessInfo.processInfo.arguments.contains("--milestone-demo-data") {
                try prepareMilestoneDemoData(calendar: calendar, now: date)
                return
            }
            let birthday = if ProcessInfo.processInfo.arguments.contains("--milestone-year-fixture") {
                calendar.date(byAdding: .year, value: -1, to: calendar.startOfDay(for: date))!
            } else {
                calendar.date(byAdding: .day, value: -7, to: calendar.startOfDay(for: date))!
            }
            var child = Baby(name: "Малыш", birthDate: birthday, birthDateConfirmed: true)
            child.birthDay = CivilDay(date: birthday, timeZone: calendar.timeZone)
            child.birthTimeZoneIdentifier = calendar.timeZone.identifier
            try persistence.saveBaby(child)
            UserDefaults.standard.set(child.id.uuidString, forKey: selectionPreferenceKey)
        }

        /// DEBUG-only local QA fixture: one year-old diary with a full year of daily sample events.
        private func prepareMilestoneYearDemoData(calendar: Calendar, now: Date) throws {
            let today = calendar.startOfDay(for: now)
            let birthday = calendar.date(byAdding: .year, value: -1, to: today)!
            let birthDay = CivilDay(date: birthday, timeZone: calendar.timeZone)
            if let existing = try persistence.babies().first(where: {
                $0.birthDateConfirmed && $0.birthDay == birthDay
            }) {
                UserDefaults.standard.set(existing.id.uuidString, forKey: selectionPreferenceKey)
                UserDefaults.standard.set(existing.id.uuidString, forKey: "selectedBaby")
                return
            }
            var child = Baby(name: "Малыш", birthDate: birthday, birthDateConfirmed: true)
            child.birthDay = CivilDay(date: birthday, timeZone: calendar.timeZone)
            child.birthTimeZoneIdentifier = calendar.timeZone.identifier
            try persistence.saveBaby(child)
            UserDefaults.standard.set(child.id.uuidString, forKey: selectionPreferenceKey)
            UserDefaults.standard.set(child.id.uuidString, forKey: "selectedBaby")
            for offset in 1 ... 365 {
                guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { continue }
                let variation = offset % 5
                let events = [
                    CareEvent(
                        babyID: child.id, kind: .bottle,
                        start: calendar.date(bySettingHour: 8, minute: 30, second: 0, of: day)!,
                        end: calendar.date(bySettingHour: 8, minute: 45, second: 0, of: day)!,
                        volumeML: 120 + variation * 15
                    ),
                    CareEvent(
                        babyID: child.id, kind: .diaper,
                        start: calendar.date(bySettingHour: 11, minute: 0, second: 0, of: day)!,
                        end: calendar.date(bySettingHour: 11, minute: 0, second: 0, of: day)!
                    ),
                    CareEvent(
                        babyID: child.id, kind: .sleep,
                        start: calendar.date(bySettingHour: 13, minute: 0, second: 0, of: day)!,
                        end: calendar.date(bySettingHour: 15, minute: variation * 10, second: 0, of: day)!
                    ),
                ]
                for event in events {
                    try persistence.saveEvent(event)
                }
            }
            for month in 0 ..< 12 {
                guard let measuredAt = calendar.date(byAdding: .month, value: month, to: birthday) else { continue }
                for measurement in [
                    ChildMeasurement(
                        babyID: child.id, type: .weight, measuredAt: measuredAt,
                        value: 3200 + Double(month) * 620
                    ),
                    ChildMeasurement(
                        babyID: child.id, type: .height, measuredAt: measuredAt,
                        value: 50 + Double(month) * 2.1
                    ),
                ] {
                    try persistence.saveMeasurement(measurement)
                }
            }
        }

        /// DEBUG-only local audio QA fixture: three isolated diaries with daily sample events.
        private func prepareMilestoneDemoData(calendar: Calendar, now: Date) throws {
            let today = calendar.startOfDay(for: now)
            let fixtures: [(name: String, birthday: Date)] = [
                ("Неделя", calendar.date(byAdding: .day, value: -7, to: today)!),
                ("Месяц", calendar.date(byAdding: .month, value: -1, to: today)!),
                ("Год", calendar.date(byAdding: .year, value: -1, to: today)!),
            ]
            var selectedID: UUID?
            for fixture in fixtures {
                var child = Baby(name: fixture.name, birthDate: fixture.birthday, birthDateConfirmed: true)
                child.birthDay = CivilDay(date: fixture.birthday, timeZone: calendar.timeZone)
                child.birthTimeZoneIdentifier = calendar.timeZone.identifier
                try persistence.saveBaby(child)
                if fixture.name == "Месяц" {
                    selectedID = child.id
                }
                let firstDay = calendar.startOfDay(for: fixture.birthday)
                let availableDays = calendar.dateComponents([.day], from: firstDay, to: today).day ?? 0
                let seededDays = min(31, max(1, availableDays))
                for offset in 1 ... seededDays {
                    guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { continue }
                    let events = [
                        CareEvent(babyID: child.id, kind: .bottle,
                                  start: calendar.date(bySettingHour: 8, minute: 30, second: 0, of: day)!,
                                  end: calendar.date(bySettingHour: 8, minute: 45, second: 0, of: day)!,
                                  volumeML: 120),
                        CareEvent(babyID: child.id, kind: .diaper,
                                  start: calendar.date(bySettingHour: 11, minute: 0, second: 0, of: day)!,
                                  end: calendar.date(bySettingHour: 11, minute: 0, second: 0, of: day)!),
                        CareEvent(babyID: child.id, kind: .sleep,
                                  start: calendar.date(bySettingHour: 13, minute: 0, second: 0, of: day)!,
                                  end: calendar.date(bySettingHour: 15, minute: 0, second: 0, of: day)!),
                        CareEvent(babyID: child.id, kind: .bottle,
                                  start: calendar.date(bySettingHour: 17, minute: 0, second: 0, of: day)!,
                                  end: calendar.date(bySettingHour: 17, minute: 15, second: 0, of: day)!,
                                  volumeML: 120),
                    ]
                    for event in events {
                        try persistence.saveEvent(event)
                    }
                }
            }
            if let selectedID {
                UserDefaults.standard.set(selectedID.uuidString, forKey: selectionPreferenceKey)
            }
        }

        private func prepareHealthNavigationFixture() async throws {
            UserDefaults.standard.set(true, forKey: healthOnboardingCompletedKey)
            let id = UUID(uuidString: "22222222-2222-4222-8222-222222222222")!
            let calendar = Calendar.current
            let today = calendar.startOfDay(for: Date())
            let birthday = calendar.date(byAdding: .month, value: -1, to: today)!
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: today)!
            let appointment = calendar.date(bySettingHour: 10, minute: 0, second: 0, of: tomorrow)!
            let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!
            let pastAppointment = calendar.date(bySettingHour: 10, minute: 0, second: 0, of: yesterday)!
            if try persistence.baby(id: id) == nil {
                try persistence.saveBaby(Baby(id: id, name: "Малыш", birthDate: birthday, birthDateConfirmed: true))
            }
            UserDefaults.standard.set(id.uuidString, forKey: selectionPreferenceKey)
            let facilityID = UUID(uuidString: "44444444-4444-4444-8444-444444444444")!
            let clinic = MedicalFacility(name: "Северный сад")
            let place = HealthFacilitySnapshot(id: facilityID, facility: clinic)
            let visit = MedicalVisit(title: "Контрольный визит", start: appointment, facility: place)
            let pastVisit = MedicalVisit(
                title: "Прививочный приём", start: pastAppointment, durationMinutes: 60,
                doctor: "Петрова", facility: place, items: [
                    HealthPlanItem(key: "doctor-pediatrician-1m", title: "Педиатр", kind: .doctor,
                                   source: "ru-checkups", age: "1 месяц"),
                    HealthPlanItem(key: "doctor-neurologist-3m", title: "Невролог", kind: .doctor,
                                   source: "ru-checkups", age: "3 месяца"),
                    HealthPlanItem(key: "fixture-vaccine-hb-d2", title: "Вакцинация против вирусного гепатита B",
                                   kind: .vaccine, infections: ["Вирусный гепатит B"], dose: "2-я доза",
                                   source: "ru-vaccines", age: "1 месяц"),
                ]
            )
            let twelveDaysAgo = calendar.date(byAdding: .day, value: -12, to: today)!
            let fact = HealthFact(title: "Демонстрационная прививка", kind: .vaccine,
                                  day: CivilDay(date: twelveDaysAgo), facility: place)
            try await health.seedNavigationFixture([
                HealthRecord(id: UUID(uuidString: "11111111-1111-4111-8111-111111111111")!,
                             babyID: id, createdAt: today, body: .visit(visit)),
                HealthRecord(id: UUID(uuidString: "66666666-6666-4666-8666-666666666666")!,
                             babyID: id, createdAt: today, body: .visit(pastVisit)),
                HealthRecord(id: facilityID, babyID: id, createdAt: today, body: .facility(clinic)),
                HealthRecord(id: UUID(uuidString: "55555555-5555-4555-8555-555555555555")!,
                             babyID: id, createdAt: today, body: .fact(fact)),
            ], babyID: id)
        }

        private func prepareHealthNoBirthdayFixture() async throws {
            UserDefaults.standard.set(true, forKey: healthOnboardingCompletedKey)
            let id = UUID(uuidString: "22222222-2222-4222-8222-222222222222")!
            if try persistence.baby(id: id) == nil {
                try persistence.saveBaby(Baby(id: id, name: "Малыш"))
            }
            UserDefaults.standard.set(id.uuidString, forKey: selectionPreferenceKey)
            let facilityID = UUID(uuidString: "44444444-4444-4444-8444-444444444444")!
            try await health.seedNavigationFixture([
                HealthRecord(id: facilityID, babyID: id, createdAt: Date(),
                             body: .facility(MedicalFacility(name: "Северный сад"))),
            ], babyID: id)
        }
    #endif

    func scheduleRefresh(storeID: String? = nil, refreshImportAccess: Bool = false) {
        if let storeID {
            dirtyStores.insert(storeID)
        } else {
            allStoresDirty = true
        }
        importAccessDirty = importAccessDirty || refreshImportAccess
        guard scheduledRefresh == nil else { return }
        scheduledRefresh = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self else { return }
            defer { scheduledRefresh = nil }
            while allStoresDirty || !dirtyStores.isEmpty {
                guard ready, !diaryRemovalInProgress, !cloudSwitchInProgress else { return }
                let stores = allStoresDirty ? nil : dirtyStores
                let finishesMilestoneImport = milestoneInitialImportDirty
                milestoneInitialImportDirty = false
                allStoresDirty = false
                dirtyStores.removeAll()
                defer {
                    if importAccessDirty, ready, !diaryRemovalInProgress, !cloudSwitchInProgress {
                        perform {
                            try refreshAccess()
                            importAccessDirty = false
                        }
                        publishOutputsNow()
                    }
                }
                do {
                    try await refresh(changedStores: stores)
                    if finishesMilestoneImport {
                        // A drain can have no event delta when an initial import completes.
                        // Revisit preliminary snapshots even in that case.
                        scheduleMilestoneRefresh(.diary)
                    }
                } catch {
                    milestoneInitialImportDirty = milestoneInitialImportDirty || finishesMilestoneImport
                    let signalledDuringDrain = allStoresDirty || !dirtyStores.isEmpty
                    allStoresDirty = true
                    guard signalledDuringDrain else { return }
                }
            }
        }
    }

    func refresh(changedStores: Set<String>? = nil) async throws {
        if let refreshTask {
            try await refreshTask.value
            // A previous barrier may have started before this request.
            try await refresh(changedStores: changedStores)
            return
        }
        guard let reader = persistence.diaryReader, !diaryRemovalInProgress else {
            throw Persistence.Failure.missingStore
        }
        let task = Task {
            defer {
                localWriteKeys.removeAll()
                refreshTask = nil
            }
            do {
                let result = if needsProjectionReplacement {
                    try await reader.bootstrap()
                } else {
                    try await reader.drain(changedStores: changedStores)
                }
                #if DEBUG
                    didReadDiary?(true)
                #endif
                guard result.generation == persistence.generation, persistence.isLoaded,
                      !diaryRemovalInProgress
                else {
                    needsProjectionReplacement = true
                    return
                }
                needsProjectionReplacement = true
                // Re-read any addresses that were committed while the read was in flight.
                var upserts = Dictionary(uniqueKeysWithValues: result.upserts.map { ($0.key, $0) })
                var removals = result.removals
                var importedEventIDs = result.importedEventIDs
                for record in try await restoredCachedRecords(reader: reader, generation: result.generation) {
                    upserts[record.key] = record
                    removals.remove(record.key)
                }
                while !localWriteKeys.isEmpty {
                    let keys = localWriteKeys
                    localWriteKeys.removeAll()
                    let update = try await reader.materialize(keys)
                    guard result.generation == persistence.generation, persistence.isLoaded,
                          !diaryRemovalInProgress else { return }
                    for key in keys {
                        importedEventIDs.remove(key.id)
                        upserts[key] = update[key]
                        if update[key] == nil {
                            removals.insert(key)
                        }
                    }
                }
                try apply(DiaryRead(generation: result.generation, revision: result.revision,
                                    replacesProjection: result.replacesProjection,
                                    upserts: Array(upserts.values), removals: removals,
                                    importedEventIDs: importedEventIDs,
                                    scalarRepairIDs: result.scalarRepairIDs))
                scheduleMilestoneRefresh(.remote)
                await waitForHealthCandidateCheck()
                readFailure = nil
                needsProjectionReplacement = false
            } catch {
                readFailure = String(localized: "Не удалось обновить дневник: \(error.localizedDescription)")
                #if DEBUG
                    didReadDiary?(false)
                #endif
                throw error
            }
        }
        refreshTask = task
        try await task.value
    }

    private func restoredCachedRecords(reader: DiaryReader, generation: UUID) async throws -> [DiaryRecord] {
        let restored = Set(accessBlockedDiaryIDs.filter {
            (try? persistence.diaryAccess(babyID: $0).canRead) == true
        })
        guard !restored.isEmpty else { return [] }
        let cached = try await reader.cachedRecords(babyIDs: restored)
        guard generation == persistence.generation, persistence.isLoaded, !diaryRemovalInProgress
        else { throw Persistence.Failure.diaryChanged }
        let permitted = Set(restored.filter {
            (try? persistence.diaryAccess(babyID: $0).canRead) == true
        })
        accessBlockedDiaryIDs.subtract(permitted)
        if let selection = accessBlockedSelectionID, permitted.contains(selection) {
            accessBlockedSelectionID = nil
        }
        return cached.filter { permitted.contains($0.babyID) }
    }

    private func invalidateAutoExport(for id: UUID? = nil) {
        guard storesPreferences else { return }
        let service = DiaryAutoExportRuntime.shared.service
        service.invalidateDeliveryStart(for: id)
        Task {
            if let id {
                await service.invalidateInFlight(for: id)
            } else {
                await service.invalidateInFlight()
            }
        }
    }

    /// Hide a diary whose permission is unresolved without treating that loss
    /// of visibility as a delete or revocation of its Health and media data.
    private func hideAccessBlockedDiaries(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        if babies.contains(where: { ids.contains($0.id) }) {
            accessVisibilityChanged = true
        }
        accessBlockedDiaryIDs.formUnion(ids)
        for id in ids {
            invalidateAutoExport(for: id)
            babies.removeAll { $0.id == id }
            visibleBabies.removeAll { $0.id == id }
            redundantBabies.removeAll { $0.id == id }
            sharedDiaryIDs.remove(id)
            eventsByBaby.removeValue(forKey: id)
        }
        let eventIDs = Set(eventsByID.values.filter { ids.contains($0.babyID) }.map(\.id))
        for id in eventIDs {
            eventsByID.removeValue(forKey: id)
            canonicalEventsByID.removeValue(forKey: id)
            pendingPartnerEventsByID.removeValue(forKey: id)
            pendingPartnerEventIDs.remove(id)
            overlaidPendingEventIDs.remove(id)
            activeEvents.removeValue(forKey: id)
            eventOrigins.removeValue(forKey: id)
        }
        pendingOverlayMutationSeq += 1
        measurementsByID = measurementsByID.filter { !ids.contains($0.value.babyID) }
        photosByID = photosByID.filter { !ids.contains($0.value.babyID) }
        pendingPartnerNotifications.removeAll { ids.contains($0.event.babyID) }
        widgetAvatarRevision += 1
        if let selectedID, ids.contains(selectedID) {
            accessBlockedSelectionID = selectedID
            self.selectedID = nil
            events = []
            measurements = []
            daySections = [:]
            family = nil
        }
    }

    func refreshAccess(reproject: Bool = false) throws {
        guard persistence.isLoaded else { throw Persistence.Failure.missingStore }
        let previousSelection = selectedID
        let denied = hideDeniedDiaries()
        defer {
            bindHealth()
            if let milestoneLifecycle {
                if milestoneLifecycle.scope != milestoneScope {
                    scheduleMilestoneRefresh(.selection)
                } else {
                    reconcileMilestoneNotifications()
                }
            }
        }
        let previousFamily = family
        try updateVisibleBabiesAndSelection()
        let joinedID = try importedDiaryForInvitation()
        if let joinedID {
            selectedID = joinedID
        }
        var familyRead = Result { try selectedID.flatMap { try persistence.familySnapshot(babyID: $0) } }
        let loadedFamily = try? familyRead.get()
        family = loadedFamily
        if loadedFamily != nil {
            Task { await partnerEventNotifier.requestAuthorizationIfNeeded() }
        }
        #if DEBUG
            if let testingFamily {
                family = FamilySnapshot(isOwner: testingFamily.isOwner, members: testingFamily.members.map { member in
                    let profile = baby?.parentProfiles[member.id]
                    let hasCustomName = profile.map { !$0.name.isEmpty } ?? member.hasCustomName
                    return FamilyMember(id: member.id, name: profile?.name ?? member.name,
                                        role: profile?.role.label ?? member.role,
                                        parentRole: profile?.role ?? member.parentRole,
                                        acceptance: member.acceptance,
                                        isCurrentUser: member.isCurrentUser, isOwner: member.isOwner,
                                        canEdit: member.canEdit, hasCustomName: hasCustomName)
                })
                familyRead = .success(family)
            }
        #endif
        reconcileSettingsFamily(familyRead)
        if reproject || previousSelection != selectedID || previousFamily != family {
            projectSelectedEvents()
        }
        if reproject || previousSelection != selectedID {
            projectSelectedMeasurements()
        }
        if let joinedID {
            UserDefaults.standard.set(joinedID.uuidString, forKey: selectionPreferenceKey)
            joinedDiaryID = joinedID
            cancelInvitation()
        }
        if selectedID != nil, invitation == nil {
            hasOpenedDiary = true
        }
        refreshSwitchedPartnerAccess()
        scheduleEventScalarBackfillAfterAccessRefresh()
        publishAccessIsolationIfNeeded(denied)
    }

    private func hideDeniedDiaries() -> Set<UUID> {
        updateResolvedRevocations()
        let denied = Set(babies.map(\.id).filter {
            (try? persistence.diaryAccess(babyID: $0).canRead) != true
        })
        hideAccessBlockedDiaries(denied)
        return denied
    }

    private func publishAccessIsolationIfNeeded(_ denied: Set<UUID>) {
        guard ready, !denied.isEmpty else { return }
        activeTimersDidChange?(Set(activeEvents.keys))
        publishOutputsNow(forceReminder: true, forceWidgetReload: true)
    }

    private func updateResolvedRevocations() {
        let resolved = persistence.resolvedRevocations(sharedDiaryIDs)
        for (id, revoked) in resolved {
            if revoked {
                if revokedDiaryIDs.insert(id).inserted {
                    if milestonesEnabled, storesPreferences {
                        outputCoordinator.removeMilestoneNotifications(for: id)
                    }
                    invalidateAutoExport(for: id)
                    queueHealthDeletion(id, shared: true)
                }
                if milestoneRevocationCleanups[id] == nil {
                    milestoneRevocationCleanups[id] = MilestoneRevocationCleanup(
                        accountHint: persistence.currentUserRecordName
                    )
                }
            } else {
                revokedDiaryIDs.remove(id)
                milestoneRevocationCleanups.removeValue(forKey: id)
            }
        }
        cleanUpRevokedMilestoneMedia(resolved: resolved)
        scheduleHealthRevocationCleanup()
    }

    private func cleanUpRevokedMilestoneMedia(resolved: [UUID: Bool]) {
        guard storesPreferences, let viewer = verifiedCloudMilestoneViewer else { return }
        let deletedIDs = milestoneDeletedSharedCleanupHints.compactMap { $0.value == viewer ? $0.key : nil }
        for id in deletedIDs {
            MilestonePostcardDraft.removeDrafts(for: id, viewer: viewer)
            MilestonePhotoOverrideStore.removeOverrides(for: id, viewer: viewer)
            milestoneDeletedSharedCleanupHints.removeValue(forKey: id)
        }
        for id in revokedDiaryIDs {
            guard var cleanup = milestoneRevocationCleanups[id],
                  !cleanup.cleanedViewers.contains(viewer)
            else { continue }
            let matchesHint = cleanup.accountHint.map { viewer.rawValue == "icloud:\($0)" } ?? false
            guard matchesHint || resolved[id] == true else { continue }
            MilestonePostcardDraft.removeDrafts(for: id, viewer: viewer)
            MilestonePhotoOverrideStore.removeOverrides(for: id, viewer: viewer)
            cleanup.cleanedViewers.insert(viewer)
            milestoneRevocationCleanups[id] = cleanup
        }
    }

    private func reconcileSettingsFamily(_ read: Result<FamilySnapshot?, Error>) {
        guard familyRosterCache != nil, persistence.cloudEnabled else { return }
        if let entry = familyRosterCache?.entry {
            let store = entry.sharedStore ? persistence.sharedStore : persistence.privateStore
            let imported = store.map { familyRosterImportedStores.contains($0.identifier) } ?? false
            if revokedDiaryIDs.contains(entry.diaryID) || (imported && !babies.contains { $0.id == entry.diaryID }) {
                familyRosterCache?.replace(with: nil)
            }
        }
        guard let account = familyRosterAccount, let selectedID, !revokedDiaryIDs.contains(selectedID) else { return }
        let shared = sharedDiaryIDs.contains(selectedID)
        let store = shared ? persistence.sharedStore : persistence.privateStore
        let imported = store.map { familyRosterImportedStores.contains($0.identifier) } ?? false
        familyRosterCache?.reconcile(account: account, diaryID: selectedID, sharedStore: shared,
                                     read: read, imported: imported)
    }

    func publishOutputsNow(forceReminder: Bool = false, forceWidgetReload: Bool = false) {
        outputCoordinator.immediately {
            publishOutputs(forceReminder: forceReminder, forceWidgetReload: forceWidgetReload)
        }
    }

    private static let diaryLog = Logger(subsystem: "dev.dimensi.malysh", category: "DiaryProjection")

    private func apply(_ result: DiaryRead, reconcileProfiles: Bool = true) throws {
        guard result.generation == persistence.generation else { return }
        let permittedRecords = permittedProjectionRecords(result)
        let milestoneReason: MilestoneRefreshReason? = selectedMilestoneInputsChanged(in: result) ? .diary : nil
        // Mixed-version rows detected by the reader wait for the repair pass;
        // collected before the ready gate so the initial bootstrap is included.
        pendingEventScalarRepairs.formUnion(result.scalarRepairIDs)
        let upserts = try permittedRecords.map { record in
            guard reconcileProfiles, case let .baby(baby, shared) = record else { return record }
            return try DiaryRecord.baby(persistence.reconcileParentProfiles(baby), shared: shared)
        }
        let permittedRead = DiaryRead(generation: result.generation, revision: result.revision,
                                      replacesProjection: result.replacesProjection, upserts: permittedRecords,
                                      removals: result.removals, importedEventIDs: result.importedEventIDs,
                                      scalarRepairIDs: result.scalarRepairIDs)
        claimPartnerDiaries(in: permittedRead)
        let partnerCandidates = partnerEventCandidates(in: permittedRead)
        if result.replacesProjection {
            invalidateAutoExportForDroppedRoots(replacingWith: upserts)
            cleanUpMilestoneMediaForDroppedRoots(replacingWith: upserts)
            widgetAvatarRevision += 1
            pendingPartnerNotifications.removeAll()
            babies = []
            eventsByID = [:]
            canonicalEventsByID = [:]
            activeEvents = [:]
            eventsByBaby = [:]
            eventOrigins = [:]
            measurementsByID = [:]
            photosByID = [:]
            sharedDiaryIDs = []
        }
        let eventKeys = Set(upserts.map(\.key)).union(result.removals).filter { $0.entity == "EventRecord" }
        let bulk = result.replacesProjection || eventKeys.count > 32
        var affectedDiaries: Set<UUID> = []
        if bulk {
            for key in eventKeys {
                if let old = eventsByID[key.id] {
                    affectedDiaries.insert(old.babyID)
                }
            }
            for case let .event(event, _) in upserts {
                affectedDiaries.insert(event.babyID)
            }
        }
        var changedEntities = reduce(upserts, removing: result.removals, bulk: bulk)
        if bulk {
            let grouped = Dictionary(grouping: eventsByID.values.filter { affectedDiaries.contains($0.babyID) },
                                     by: \.babyID)
            for id in affectedDiaries {
                eventsByBaby[id] = grouped[id]?.sorted(by: Self.newestEventFirst)
            }
            if !result.replacesProjection, let selectedID, affectedDiaries.contains(selectedID) {
                projectSelectedEvents()
            }
        }
        // The overlay survives a projection replacement in the same application:
        // no intermediate publish without pending rows.
        changedEntities.formUnion(reconcilePendingPartnerEvents())
        pendingPartnerNotifications += partnerEventChanges(partnerCandidates)
            .filter(partnerEventNotifier.isAfterBaseline)
        widgetProjectionGeneration = result.generation
        finishApplying(changedEntities, replacing: result.replacesProjection, bulk: bulk)
        milestoneReason.map(scheduleMilestoneRefresh)
        Self.diaryLog.debug("Applied diary revision \(result.revision), rows \(upserts.count + result.removals.count)")
        scheduleEventScalarBackfillAfterApply(result)
    }

    private func permittedProjectionRecords(_ result: DiaryRead) -> [DiaryRecord] {
        let diaryIDs = Set(result.upserts.map(\.babyID))
        let allowed = Set(diaryIDs.filter {
            (try? persistence.diaryAccess(babyID: $0).canRead) == true
        })
        let denied = diaryIDs.subtracting(allowed).filter { id in
            if case .success(nil) = Result(catching: { try persistence.babyObject(id: id) }) {
                return false
            }
            return true
        }
        hideAccessBlockedDiaries(Set(denied))
        let replacementRoots = Set(result.upserts.compactMap { record -> UUID? in
            if case let .baby(baby, _) = record {
                return baby.id
            }
            return nil
        })
        for key in result.removals where key.entity == "BabyRecord" && !replacementRoots.contains(key.id) {
            accessBlockedDiaryIDs.remove(key.id)
        }
        return result.upserts.filter {
            allowed.contains($0.babyID) && !accessBlockedDiaryIDs.contains($0.babyID)
        }
    }

    private func invalidateAutoExportForDroppedRoots(replacingWith upserts: [DiaryRecord]) {
        guard storesPreferences else { return }
        let replacementKeys = Set(upserts.map(\.key))
        for baby in babies where !replacementKeys.contains(DiaryRecord.Key(entity: "BabyRecord", id: baby.id)) {
            invalidateAutoExport(for: baby.id)
        }
    }

    private func cleanUpMilestoneMediaForDroppedRoots(replacingWith upserts: [DiaryRecord]) {
        guard storesPreferences else { return }
        let replacementKeys = Set(upserts.map(\.key))
        for baby in babies where !replacementKeys.contains(DiaryRecord.Key(entity: "BabyRecord", id: baby.id))
            && !accessBlockedDiaryIDs.contains(baby.id)
        {
            cleanUpMilestoneMediaForRemovedRoot(baby.id, wasShared: sharedDiaryIDs.contains(baby.id))
        }
    }

    /// A projection replacement, a CloudKit import or a mixed-version scalar
    /// mismatch can surface rows the index pass must handle; it runs off the
    /// critical path. The initial load schedules its own pass after `ready`;
    /// gating here avoids a duplicate pass from the bootstrap apply.
    private func scheduleEventScalarBackfillAfterApply(_ result: DiaryRead) {
        guard ready,
              result.replacesProjection || !result.importedEventIDs.isEmpty || !result.scalarRepairIDs.isEmpty
        else { return }
        scheduleEventScalarBackfill()
    }

    /// Runs the scalar index backfill off the critical path: legacy rows keep
    /// the payload-only fallback until it completes, and its failures are only
    /// logged, never shown as a diary read failure.
    private func scheduleEventScalarBackfill() {
        if eventScalarBackfillTask != nil {
            eventScalarBackfillPending = true
            return
        }
        let generation = persistence.generation
        eventScalarBackfillTask = Task { [weak self] in
            await self?.runEventScalarBackfill(generation: generation)
            guard let self else { return }
            eventScalarBackfillTask = nil
            if eventScalarBackfillPending {
                eventScalarBackfillPending = false
                scheduleEventScalarBackfill()
            }
        }
    }

    private func runEventScalarBackfill(generation: UUID) async {
        guard persistence.isLoaded, generation == persistence.generation else { return }
        // Repairs first: mixed-version rows can hide an active timer until corrected.
        let repairs = pendingEventScalarRepairs
        pendingEventScalarRepairs.removeAll()
        if !repairs.isEmpty {
            do {
                try await persistence.reconcileEventScalars(ids: repairs)
            } catch {
                Self.diaryLog.error("Event scalar repair failed: \(error.localizedDescription)")
            }
        }
        do {
            try await persistence.backfillEventScalars()
        } catch {
            Self.diaryLog.error("Event scalar backfill failed: \(error.localizedDescription)")
        }
    }

    /// A permission upgrade need not change the family snapshot (`canEdit` is
    /// identity-based) or import any row: this cheap zero-row pass recomputes the
    /// access snapshot so a newly writable shared diary leaves the legacy
    /// fallback without waiting for an import or relaunch. It coalesces through
    /// the pending flag.
    private func scheduleEventScalarBackfillAfterAccessRefresh() {
        guard ready, persistence.cloudEnabled, !sharedDiaryIDs.isEmpty else { return }
        scheduleEventScalarBackfill()
    }

    private struct PartnerEventCandidate {
        let event: CareEvent
        let origin: DiaryRecord.EventOrigin?
        let previous: CareEvent?
    }

    private func claimPartnerDiaries(in result: DiaryRead) {
        for case let .baby(diary, _) in result.upserts {
            partnerEventNotifier.claimDiary(diary.id)
        }
    }

    private func partnerEventCandidates(in result: DiaryRead) -> [PartnerEventCandidate] {
        guard partnerEventNotifier.enabled else { return [] }
        return result.partnerEventCandidates.compactMap { record in
            guard case let .event(event, origin) = record else { return nil }
            // The canonical previous keeps a pending overlay from turning an
            // import into a false transition.
            return PartnerEventCandidate(event: event, origin: origin ?? eventOrigins[event.id],
                                         previous: canonicalEventsByID[event.id])
        }
    }

    private func partnerEventChanges(_ candidates: [PartnerEventCandidate]) -> [PartnerEventChange] {
        guard !candidates.isEmpty else { return [] }
        let catalog = Dictionary(uniqueKeysWithValues: babies.map { ($0.id, $0) })
        var checkedDiaries: Set<UUID> = []
        var families: [UUID: FamilySnapshot] = [:]
        return candidates.compactMap { candidate in
            let event = candidate.event
            guard !revokedDiaryIDs.contains(event.babyID), let diary = catalog[event.babyID] else { return nil }
            if checkedDiaries.insert(diary.id).inserted {
                families[diary.id] = try? persistence.familySnapshot(babyID: diary.id)
            }
            return PartnerEventChange.detect(
                previous: candidate.previous, event: event, origin: candidate.origin,
                family: families[diary.id], profiles: diary.parentProfiles,
                currentUserRecordName: persistence.currentUserRecordName
            )
        }
    }

    private func reduce(_ upserts: [DiaryRecord], removing: Set<DiaryRecord.Key>, bulk: Bool) -> Set<String> {
        var changed: Set<String> = []
        let replacedKeys = Set(upserts.map(\.key))
        for key in removing where removeRecord(key, replacing: replacedKeys.contains(key), bulk: bulk) {
            changed.insert(key.entity)
        }
        for record in upserts where upsertRecord(record, bulk: bulk) {
            changed.insert(record.key.entity)
        }
        return changed
    }

    private func removeRecord(_ key: DiaryRecord.Key, replacing: Bool, bulk: Bool) -> Bool {
        switch key.entity {
        case "BabyRecord":
            return removeBabyRecord(key.id, replacing: replacing)
        case "MeasurementRecord": return measurementsByID.removeValue(forKey: key.id) != nil
        case "PhotoRecord":
            guard photosByID.removeValue(forKey: key.id) != nil else { return false }
            widgetAvatarRevision += 1
            return true
        case "EventRecord":
            let canonical = canonicalEventsByID.removeValue(forKey: key.id)
            // Only a canonical deletion retires the partner timer marker and
            // tombstones the pending cache; a removed pending overlay is not
            // a deletion and must stay cacheable. A history identity
            // replacement (removal plus upsert of the same key) is not a
            // deletion either: the surviving row must accept later pushes.
            if canonical != nil, !replacing {
                // The canonical row is gone: tombstone the durable cache, drop
                // the in-memory overlay and invalidate in-flight overlay reads,
                // so reconciliation cannot reinstall the deleted row.
                PartnerPushDelivery.forgetPartnerTimer(eventID: key.id)
                PartnerPendingEventStore.confirmDeleted(eventID: key.id)
                pendingPartnerEventsByID.removeValue(forKey: key.id)
                pendingOverlayMutationSeq += 1
            }
            guard let old = eventsByID[key.id] else { return false }
            updateEvent(nil, origin: nil, replacing: old, bulk: bulk)
            return true
        default: return false
        }
    }

    private func removeBabyRecord(_ id: UUID, replacing: Bool) -> Bool {
        guard babies.contains(where: { $0.id == id }) else { return false }
        let wasShared = sharedDiaryIDs.contains(id)
        if !replacing, replacingDiaryID != id, !diaryDeletionBlocks(id) {
            queueHealthDeletion(id, shared: wasShared)
            cleanUpMilestoneMediaForRemovedRoot(id, wasShared: wasShared)
        }
        babies.removeAll { $0.id == id }
        sharedDiaryIDs.remove(id)
        if !replacing {
            invalidateAutoExport(for: id)
        }
        return true
    }

    private func cleanUpMilestoneMediaForRemovedRoot(_ id: UUID, wasShared: Bool) {
        if wasShared {
            if let viewer = verifiedCloudMilestoneViewer {
                MilestonePostcardDraft.removeDrafts(for: id, viewer: viewer)
                MilestonePhotoOverrideStore.removeOverrides(for: id, viewer: viewer)
            } else if let account = persistence.currentUserRecordName {
                milestoneDeletedSharedCleanupHints[id] = MilestoneViewerID(rawValue: "icloud:\(account)")
            }
            return
        }
        removeMilestonePostcardDrafts(for: [id])
        revokedDiaryIDs.remove(id)
        milestoneRevocationCleanups.removeValue(forKey: id)
        milestoneDeletedSharedCleanupHints.removeValue(forKey: id)
    }

    private func upsertRecord(_ record: DiaryRecord, bulk: Bool) -> Bool {
        switch record {
        case let .baby(baby, shared):
            let old = babies.first { $0.id == baby.id }
            guard old != baby || sharedDiaryIDs.contains(baby.id) != shared else { return false }
            babies.removeAll { $0.id == baby.id }
            babies.append(baby)
            if shared {
                sharedDiaryIDs.insert(baby.id)
            } else {
                sharedDiaryIDs.remove(baby.id)
            }
        case let .measurement(value):
            guard measurementsByID[value.id] != value else { return false }
            measurementsByID[value.id] = value
        case let .photo(value):
            guard photosByID[value.id] != value else { return false }
            photosByID[value.id] = value
        case let .event(event, origin):
            let old = eventsByID[event.id]
            canonicalEventsByID[event.id] = event
            // A canonical end retires the partner timer marker even when the
            // alert push that recorded it was the only trace of the event.
            if event.end != nil {
                PartnerPushDelivery.forgetPartnerTimer(eventID: event.id)
            }
            guard old != event || eventOrigins[event.id] != origin else { return false }
            updateEvent(event, origin: origin, replacing: old, bulk: bulk)
        }
        return true
    }

    private func finishApplying(_ changed: Set<String>, replacing: Bool, bulk: Bool) {
        let accessChanged = accessVisibilityChanged
        accessVisibilityChanged = false
        guard replacing || !changed.isEmpty || invitation != nil || accessChanged else { return }
        let catalogChanged = replacing || changed.contains("BabyRecord") || accessChanged
        let photosChanged = replacing || changed.contains("PhotoRecord")
        let measurementsChanged = replacing || changed.contains("MeasurementRecord")
        if catalogChanged {
            babies
                .sort {
                    $0.birthDate == $1.birthDate ? $0.id.uuidString < $1.id.uuidString : $0.birthDate < $1.birthDate
                }
            let knownIDs = Set(babies.map(\.id)).union(accessBlockedDiaryIDs)
            persistence.retainEventAuthors(babyIDs: knownIDs)
            persistence.retainAuthorBackfillAttempts(babyIDs: knownIDs)
        }
        if catalogChanged || invitation != nil || (!sharedDiaryIDs.isEmpty && (photosChanged || measurementsChanged)) {
            perform { try refreshAccess(reproject: catalogChanged) }
        }
        if measurementsChanged, !catalogChanged {
            projectSelectedMeasurements()
        }
        // Observations are pure UI-derived state over the selected projection; they
        // recompute synchronously with the projection, not through the output scheduler.
        // Bulk paths already reprojected via projectSelectedEvents.
        if !bulk, changed.contains("EventRecord") {
            refreshCareObservations()
        }
        if photosChanged {
            photoGallery.revision += 1
            Task { await photoGallery.saveReceivedIfEnabled() }
        }
        activeTimersDidChange?(Set(activeEvents.keys))
        scheduleOutputs()
    }

    private func scheduleOutputs() {
        outputCoordinator.schedule { [weak self] in self?.publishOutputs() }
    }

    private func selectedMilestoneInputsChanged(in result: DiaryRead) -> Bool {
        guard let milestoneLifecycle, let id = selectedID else { return false }
        let now = Date()
        let ranges: [Range<Date>]? = if milestoneLifecycle.loaded, milestoneLifecycle.scope == milestoneScope {
            milestoneLifecycle.snapshots.compactMap {
                guard $0.payload.status == .preliminary else { return nil }
                let window = $0.payload.window
                return (window.monthPeriods.first?.start ?? window.period.start) ..< window.period.endExclusive
            }
        } else {
            nil
        }
        return milestoneWindowReached(since: milestoneLifecycle.generatedDay, at: now)
            || milestoneDeltaChangesInputs(result, babyID: id, profile: milestoneLifecycle.scope?.profile,
                                           ranges: ranges, now: now)
    }

    private func milestoneWindowReached(since generatedDay: CivilDay?, at now: Date) -> Bool {
        let day = CivilDay(date: now)
        guard day != generatedDay, let baby else { return false }
        let today = (day.year, day.month, day.day)
        return MilestoneCalendar.windows(for: baby).contains {
            let end = $0.period.endDayExclusive
            let boundary = (end.year, end.month, end.day)
            guard boundary <= today else { return false }
            return generatedDay.map { boundary > ($0.year, $0.month, $0.day) } ?? true
        }
    }

    private func milestoneDeltaChangesInputs(_ result: DiaryRead, babyID id: UUID, profile: MilestoneLifecycle.Profile?,
                                             ranges: [Range<Date>]?, now: Date) -> Bool
    {
        func affectsEvent(_ event: CareEvent?) -> Bool {
            guard let event, event.babyID == id else { return false }
            guard let ranges else { return true }
            return ranges.contains { range in
                switch event.kind {
                case .sleep:
                    event.start < range.upperBound && (event.end ?? now) > range.lowerBound
                case .breast where event.end == nil:
                    // An open feeding can keep the snapshot preliminary even if it began before the range.
                    event.start < range.upperBound && event.start < now
                default:
                    range.contains(event.start)
                }
            }
        }

        func affectsMeasurement(_ measurement: ChildMeasurement?) -> Bool {
            guard let measurement, measurement.babyID == id else { return false }
            return ranges?.contains { $0.contains(measurement.measuredAt) } ?? true
        }

        return result.replacesProjection || result.upserts.contains {
            switch $0 {
            case let .baby(baby, _):
                baby.id == id && profile != MilestoneLifecycle.Profile(baby)
            case let .event(event, _):
                affectsEvent(event) || affectsEvent(canonicalEventsByID[event.id])
            case let .measurement(measurement):
                affectsMeasurement(measurement) || affectsMeasurement(measurementsByID[measurement.id])
            default:
                false
            }
        } || result.removals.contains {
            switch $0.entity {
            case "BabyRecord": $0.id == id
            case "EventRecord": affectsEvent(canonicalEventsByID[$0.id])
            case "MeasurementRecord": affectsMeasurement(measurementsByID[$0.id])
            default: false
            }
        }
    }

    var milestoneViewer: MilestoneViewerID? {
        guard milestonesEnabled, !cloudSwitchInProgress else { return nil }
        if !persistence.cloudEnabled, !persistence.milestoneCloudFallback {
            return MilestoneViewerID(rawValue: "local")
        }
        return verifiedCloudMilestoneViewer
    }

    private var verifiedCloudMilestoneViewer: MilestoneViewerID? {
        guard !healthAccountBlocked, let account = verifiedHealthAccount,
              !storesPreferences || account == persistence.currentUserRecordName else { return nil }
        return MilestoneViewerID(rawValue: "icloud:\(account)")
    }

    var milestoneRouteAccessPending: Bool {
        milestonesEnabled && (persistence.cloudEnabled || persistence.milestoneCloudFallback)
            && milestoneViewer == nil && !healthAccountResolutionFinished
    }

    func canOpenMilestones(for id: UUID) -> Bool {
        milestoneViewer != nil && !persistence.milestoneCloudFallback && milestoneDiaryAccess(id)
            && canExportDiary(id, generation: persistence.generation)
    }

    func shouldPresentMilestoneNotification(for id: MilestoneID) -> Bool {
        guard let milestoneLifecycle, canOpenMilestones(for: id.babyID), let viewer = milestoneViewer else {
            return false
        }
        return todayMilestone?.id != id && !milestoneLifecycle.isViewed(id, viewer: viewer)
    }

    private func milestoneDiaryAccess(_ id: UUID) -> Bool {
        replacingDiaryID != id && !revokedDiaryIDs.contains(id)
            && (!sharedDiaryIDs.contains(id) || !partnerCatalogue.restrictedIDs.contains(id))
    }

    var milestoneScope: MilestoneLifecycle.Scope? {
        guard let baby, canOpenMilestones(for: baby.id) else { return nil }
        return .init(babyID: baby.id, generation: persistence.generation, viewer: milestoneViewer,
                     profile: .init(baby))
    }

    var milestones: [MilestoneSnapshot] {
        guard let milestoneLifecycle, milestoneScope == milestoneLifecycle.scope else { return [] }
        return milestoneLifecycle.snapshots
    }

    var todayMilestone: MilestoneSnapshot? {
        guard let milestoneLifecycle, milestoneScope == milestoneLifecycle.scope else { return nil }
        return milestoneLifecycle.today
    }

    var milestonesLoaded: Bool {
        guard let milestoneLifecycle, let scope = milestoneScope else { return false }
        return scope == milestoneLifecycle.scope && milestoneLifecycle.loaded
    }

    func milestonesGenerated(on day: CivilDay) -> Bool {
        milestonesLoaded && milestoneLifecycle?.generatedDay == day
    }

    func milestoneSnapshot(for id: MilestoneID) -> MilestoneSnapshot? {
        guard id.babyID == selectedID else { return nil }
        return milestones.first { $0.id == id }
    }

    func markMilestoneViewed(_ id: MilestoneID) {
        guard milestoneSnapshot(for: id) != nil else { return }
        milestoneLifecycle?.viewed(id, at: Date())
        reconcileMilestoneNotifications()
    }

    func dismissTodayMilestone(_ id: MilestoneID) {
        milestoneLifecycle?.dismiss(id)
    }

    func refreshMilestone(_ id: MilestoneID) async throws {
        guard let milestoneLifecycle else { throw MilestoneLifecycleError.unavailable }
        try await milestoneLifecycle.refresh(id, store: self)
    }

    func scheduleMilestoneRefresh(_ reason: MilestoneRefreshReason) {
        guard let milestoneLifecycle else { return }
        milestoneLifecycle.schedule(reason, store: self)
        if reason != .diary, reason != .remote {
            reconcileMilestoneNotifications(force: reason == .bootstrap || reason == .foreground || reason == .calendar)
        }
    }

    func setMilestoneNotificationsEnabled(_ enabled: Bool) {
        guard milestonesEnabled else { return }
        milestoneNotificationsEnabled = enabled
        if storesPreferences {
            UserDefaults.standard.set(enabled, forKey: MilestoneNotification.preferenceKey)
        }
        reconcileMilestoneNotifications()
    }

    private func reconcileMilestoneNotifications(force: Bool = false) {
        guard let milestoneLifecycle, storesPreferences, ready else { return }
        let usesCloud = persistence.cloudEnabled || persistence.milestoneCloudFallback
        let turningOffCloud = cloudSwitchInProgress && !cloudRequested && usesCloud
        let accountDenied = usesCloud && milestoneCloudAccountDenied
        let viewer = accountDenied ? nil : milestoneViewer
        let previous = milestoneLifecycle.notificationViewer
        let waitingForAccess = cloudSwitchInProgress || persistence
            .milestoneCloudFallback || (usesCloud && viewer == nil)
        if waitingForAccess, milestoneNotificationsEnabled, !turningOffCloud, !accountDenied {
            return
        }
        let windows: [MilestoneWindow] = if milestoneNotificationsEnabled, !cloudSwitchInProgress,
                                            !persistence.milestoneCloudFallback,
                                            persistence.isLoaded, let viewer
        {
            visibleBabies.filter { milestoneDiaryAccess($0.id) }
                .flatMap { MilestoneCalendar.windows(for: $0) }
                .filter { !milestoneLifecycle.isViewed($0.id, viewer: viewer) }
        } else {
            []
        }
        let input = MilestoneNotificationInput(viewer: viewer, windows: windows, timeZone: .current)
        guard force || input != lastMilestoneNotificationInput else { return }
        lastMilestoneNotificationInput = input
        milestoneLifecycle.notificationViewer = viewer
        if viewer != previous {
            UserDefaults.standard.set(viewer?.rawValue, forKey: MilestoneNotification.ownerKey)
        }
        let reset = previous != nil && viewer != previous
        outputCoordinator.scheduleMilestoneReminders(input, reset: reset) { [weak self] id, viewer in
            if let self, revokedDiaryIDs.contains(id.babyID) {
                outputCoordinator.removeMilestoneNotifications(for: id.babyID)
                return
            }
            self?.milestoneLifecycle?.offered(id, viewer: viewer)
        }
    }

    private func commitProjection(_ records: [DiaryRecord] = [], removing: Set<DiaryRecord.Key> = []) {
        if refreshTask != nil {
            localWriteKeys.formUnion(records.map(\.key))
            localWriteKeys.formUnion(removing)
        }
        do {
            try apply(DiaryRead(generation: persistence.generation, revision: 0, replacesProjection: false,
                                upserts: records, removals: removing), reconcileProfiles: false)
            publishOutputsNow()
        } catch {
            readFailure =
                String(localized: "Запись сохранена, но не удалось обновить дневник: \(error.localizedDescription)")
            scheduleRefresh()
        }
    }

    /// Overlays partner events delivered by push before their CloudKit import:
    /// the app-group cache is the input, the projection is the output, and the
    /// mirrored Core Data store is never written. The loader replaces the cache
    /// read for tests. A read is applied only when no in-memory overlay
    /// mutation committed meanwhile and no newer read was applied first, so an
    /// overlapping refresh cannot roll a committed end back with a stale
    /// snapshot.
    func refreshPendingPartnerEvents() async {
        guard persistence.isLoaded, !diaryRemovalInProgress, !cloudSwitchInProgress else { return }
        // The same triggers reload the timer-marker index off the main actor;
        // the schedule call never waits.
        PartnerPushDelivery.refreshPartnerTimerIndex()
        pendingOverlayReadSeq += 1
        let readSeq = pendingOverlayReadSeq
        let mutationSeq = pendingOverlayMutationSeq
        let generation = persistence.generation
        let loaded = if let pendingPartnerEventsLoader {
            await pendingPartnerEventsLoader()
        } else {
            // The cache is file I/O; the main actor only applies the result.
            await Task.detached(priority: .utility) {
                PartnerPendingEventStore.all().compactMap { $0.careEvent() }
            }.value
        }
        guard generation == persistence.generation, persistence.isLoaded,
              !diaryRemovalInProgress, !cloudSwitchInProgress,
              mutationSeq == pendingOverlayMutationSeq, readSeq > appliedPendingOverlayReadSeq
        else { return }
        appliedPendingOverlayReadSeq = readSeq
        let diaries = Set(visibleBabies.map(\.id)).subtracting(revokedDiaryIDs)
        applyPendingPartnerEvents(loaded.filter { diaries.contains($0.babyID) })
    }

    private func applyPendingPartnerEvents(_ events: [CareEvent]) {
        var pending = Dictionary(uniqueKeysWithValues: events.map { ($0.id, $0) })
        for (id, committed) in pendingPartnerEventsByID {
            // A read that raced an in-memory overlay mutation keeps the
            // committed row per shared id: only a strictly newer revision, or
            // a terminal state at an equal revision, replaces it — the shared
            // cache's revision rule. Ids absent from the snapshot still
            // disappear, so a tombstoned or retired row does not return.
            if let loaded = pending[id], !Self.shouldReplaceOverlay(existing: committed, with: loaded) {
                pending[id] = committed
            }
        }
        pendingPartnerEventsByID = pending
        pendingPartnerEventIDs = Set(pending.keys)
        finishApplying(reconcilePendingPartnerEvents(), replacing: false, bulk: false)
    }

    /// The `PartnerPendingEventStore.shouldReplace` revision rule for the
    /// overlay: a loaded snapshot row replaces the committed in-memory one
    /// only when strictly newer, or terminal at an equal revision.
    private static func shouldReplaceOverlay(existing: CareEvent, with loaded: CareEvent) -> Bool {
        if loaded.modifiedAt != existing.modifiedAt {
            return loaded.modifiedAt > existing.modifiedAt
        }
        return loaded.end != nil && existing.end == nil
    }

    /// Applies the ended state of a partner timer finished before its import:
    /// the overlay keeps the end visible and the shared cache mirrors it
    /// best-effort until CloudKit writes the row. A cold-launch Stop can
    /// commit before the pending cache was read, so no previously loaded
    /// pending row is required.
    func applyPendingPartnerEnd(_ event: CareEvent) {
        pendingPartnerEventsByID[event.id] = event
        pendingPartnerEventIDs.insert(event.id)
        PartnerPendingEventStore.upsert(PartnerPendingEvent.from(event))
        // The durable cache mirrors the end before the bump, so a read that
        // starts afterwards sees the ended body instead of discarding.
        pendingOverlayMutationSeq += 1
        // The remote stop ended the timer: the marker must not block a local
        // start of the same kind for the rest of its lifetime.
        PartnerPushDelivery.forgetPartnerTimer(eventID: event.id)
        finishApplying(reconcilePendingPartnerEvents(), replacing: false, bulk: false)
    }

    func isPendingPartnerEvent(_ id: UUID) -> Bool {
        pendingPartnerEventIDs.contains(id)
    }

    /// A partner timer known only from the pending overlay: active and started
    /// within the last 24 hours, measured from the event's start.
    func hasPendingPartnerTimer(babyID: UUID, kind: EventKind, now: Date = Date()) -> Bool {
        pendingPartnerEventsByID.values.contains { event in
            event.babyID == babyID && event.kind == kind && event.end == nil
                && now.timeIntervalSince(event.start) < 24 * 60 * 60
        }
    }

    /// Chooses the effective row for every pending overlay: pending wins until
    /// the canonical import lands, an ended overlay keeps a just-finished timer
    /// from visibly restarting, and neither removes the row. The caller merges
    /// the changed entities into one `finishApplying`; rows are never published
    /// individually.
    private func reconcilePendingPartnerEvents() -> Set<String> {
        var ids = Set(pendingPartnerEventsByID.keys)
        ids.formUnion(overlaidPendingEventIDs)
        guard !ids.isEmpty else { return [] }

        var changed: Set<String> = []
        var overlaid: Set<UUID> = []
        var retirements: [(id: UUID, occurredAt: Int64)] = []
        for id in ids {
            let canonical = canonicalEventsByID[id]
            let pending = pendingPartnerEventsByID[id]
            let effective: CareEvent?
            let isOverlay: Bool
            if let canonical, let pending, pending.end != nil, canonical.end == nil {
                // The push already delivered the end; keep it over the stale start import.
                effective = pending
                isOverlay = true
            } else if let canonical {
                // The import caught up or disagrees: the canonical row is authoritative.
                if let pending {
                    pendingPartnerEventsByID.removeValue(forKey: id)
                    // The in-memory drop stays synchronous; the durable cache
                    // retires off the main actor in reconciliation order, or a
                    // restart would reload the superseded row as a read-only
                    // pending entry. The canonical row replaced the pending body
                    // without deleting the event, so the supersede marker rejects
                    // only older/equal revisions: a later ending push still lands
                    // until its import, while a late relay `created` replay stays
                    // ignored.
                    retirements.append((id, PartnerPendingEvent.milliseconds(pending.modifiedAt)))
                }
                effective = canonical
                isOverlay = false
            } else if let pending {
                effective = pending
                isOverlay = true
            } else {
                effective = nil
                isOverlay = false
            }
            if isOverlay {
                overlaid.insert(id)
            }
            guard eventsByID[id] != effective else { continue }
            // An overlay keeps the canonical origin so a later canonical restore
            // preserves its author; without a canonical row there is no origin.
            updateEvent(effective, origin: isOverlay && canonical == nil ? nil : eventOrigins[id],
                        replacing: eventsByID[id], bulk: false)
            changed.insert("EventRecord")
        }
        // Outputs track whether the row is pending even when the imported event is identical.
        if overlaid != overlaidPendingEventIDs {
            changed.insert("EventRecord")
        }
        overlaidPendingEventIDs = overlaid
        pendingPartnerEventIDs = Set(pendingPartnerEventsByID.keys)
        if !retirements.isEmpty {
            scheduleDurablePendingRetirement(retirements)
        }
        return changed
    }

    /// Retires superseded pending bodies off the main actor: a CloudKit backlog
    /// import must not block the UI on cache file I/O. Each batch awaits the
    /// previous one, so retirements for the same event land in reconciliation
    /// order.
    private func scheduleDurablePendingRetirement(_ batch: [(id: UUID, occurredAt: Int64)]) {
        let previous = pendingRetirementTask
        pendingRetirementTask = Task.detached(priority: .utility) {
            await previous?.value
            for (id, occurredAt) in batch {
                PartnerPendingEventStore.supersede(eventID: id, occurredAt: occurredAt)
            }
        }
    }

    private static func newestEventFirst(_ lhs: CareEvent, _ rhs: CareEvent) -> Bool {
        lhs.start == rhs.start ? lhs.id.uuidString < rhs.id.uuidString : lhs.start > rhs.start
    }

    private static func insertEvent(_ event: CareEvent, into list: inout [CareEvent]) {
        var lower = 0
        var upper = list.count
        while lower < upper {
            let index = (lower + upper) / 2
            if newestEventFirst(list[index], event) {
                lower = index + 1
            } else {
                upper = index
            }
        }
        list.insert(event, at: lower)
    }

    private func updateEvent(_ event: CareEvent?, origin: DiaryRecord.EventOrigin?, replacing old: CareEvent?,
                             bulk: Bool)
    {
        let calendar = Calendar.current
        if let old {
            eventsByID.removeValue(forKey: old.id)
            activeEvents.removeValue(forKey: old.id)
            eventOrigins.removeValue(forKey: old.id)
            if !bulk {
                eventsByBaby[old.babyID]?.removeAll { $0.id == old.id }
            }
            if !bulk, old.babyID == selectedID {
                events.removeAll { $0.id == old.id }
                let day = calendar.startOfDay(for: old.start)
                daySections[day]?.removeAll { $0.id == old.id }
                if daySections[day]?.isEmpty == true {
                    daySections.removeValue(forKey: day)
                }
            }
        }
        guard let event else { return }
        eventsByID[event.id] = event
        eventOrigins[event.id] = origin
        if event.end == nil, event.kind == .breast || event.kind == .sleep {
            activeEvents[event.id] = event
        }
        if !bulk {
            Self.insertEvent(event, into: &eventsByBaby[event.babyID, default: []])
            if event.babyID == selectedID {
                let displayed = displayedEvent(event)
                Self.insertEvent(displayed, into: &events)
                Self.insertEvent(displayed, into: &daySections[calendar.startOfDay(for: event.start), default: []])
            }
        }
    }

    func projectedEvents(babyID: UUID) -> [CareEvent] {
        eventsByBaby[babyID] ?? []
    }

    func selectedEvent(id: UUID) -> CareEvent? {
        guard let event = eventsByID[id], event.babyID == selectedID else { return nil }
        return displayedEvent(event)
    }

    private func displayedEvent(_ event: CareEvent) -> CareEvent {
        guard event.createdBy == nil, let origin = eventOrigins[event.id] else { return event }
        var displayed = event
        displayed.createdBy = FamilySnapshot.recoveredEventAuthor(
            creatorRecordName: origin.creator, zoneOwnerName: origin.zoneOwner, family: family,
            profiles: baby?.parentProfiles ?? [:],
            currentUserRecordName: persistence.currentUserRecordName
        )

        return displayed
    }

    private func projectSelectedEvents() {
        events = selectedID.map(projectedEvents(babyID:))?.map(displayedEvent) ?? []
        rebuildDaySections()
        refreshCareObservations()
    }

    private func rebuildDaySections() {
        let calendar = Calendar.current
        daySections = Dictionary(grouping: events) { calendar.startOfDay(for: $0.start) }
    }

    private func projectSelectedMeasurements() {
        measurements = measurementsByID.values.filter { $0.babyID == selectedID }
            .sorted(by: ChildMeasurement.newestFirst)
    }

    private func publishOutputs(forceReminder: Bool = false, forceWidgetReload: Bool = false) {
        guard !diaryRemovalInProgress else { return }
        Self.diaryLog.debug("Publishing diary outputs")
        let partnerChanges = pendingPartnerNotifications.filter {
            !revokedDiaryIDs.contains($0.event.babyID) && eventsByID[$0.event.id] != nil
        }
        pendingPartnerNotifications.removeAll()
        partnerEventNotifier.publish(partnerChanges)
        publishPartnerPushRegistration()
        // A pending partner event is already delivered by its relay card or alert:
        // its desired state still updates and finishes a remote card, while the
        // suppressed local start keeps the app from requesting a second card.
        // Bootstrap can schedule outputs while the initial overlay read is
        // suspended. An empty overlay at that point is not a loaded snapshot.
        if activityProjectionReady {
            activityCoordinator?.setPendingPartnerEvents(pendingPartnerEventIDs)
            activityCoordinator?.reconcile(events: Array(eventsByID.values), babies: visibleBabies,
                                           allowStart: allowsActivityStart())
        }
        refreshPartnerDiaryNames()
        refreshFeedingReminder(force: forceReminder)
        refreshWidgetSnapshot(forceTimelineReload: forceWidgetReload)
        watchSnapshotDidChange?()
    }

    private func refreshFeedingReminder(force: Bool) {
        let target = feedingReminders.target(babyID: selectedID, events: events)
        if force || target != reminderTarget || baby?.name != reminderName {
            reminderTarget = target
            reminderIncludesBreastfeeding = feedingReminders.includesBreastfeeding
            reminderName = baby?.name
            feedingReminders.update(babyID: selectedID, events: events, babyName: baby?.name)
        }
    }

    /// Replaces the permitted diary names used by partner Live Activity cards. Revoked diaries,
    /// renames and leaving iCloud are reflected by replacing the whole projection. After an
    /// account change the invalidated catalogue is not republished until CloudKit confirms the
    /// new account, so an old diary name never returns through the next outputs.
    private func refreshPartnerDiaryNames() {
        guard persistence.cloudEnabled, let account = verifiedPartnerAccount,
              account == persistence.currentUserRecordName
        else {
            clearPartnerDiaryNames()
            return
        }
        let visibleIDs = Set(visibleBabies.map(\.id)).subtracting(revokedDiaryIDs)
        // Only rows present at an unowned startup or an account cutover need
        // stronger evidence than the ordinary access projection.
        let permitted = partnerCatalogue.permitted(visibleIDs)
        let names = Dictionary(visibleBabies.compactMap { baby in
            permitted.contains(baby.id) ? (baby.id, baby.name) : nil
        }, uniquingKeysWith: { _, latest in latest })
        publishPartnerDiaryNames(names)
    }

    private func refreshSwitchedPartnerAccess() {
        guard let account = verifiedPartnerAccount, account == persistence.currentUserRecordName,
              !partnerCatalogue.restrictedIDs.isEmpty else { return }
        let restricted = partnerCatalogue.restrictedIDs
        partnerCatalogue.restrictedIDs.formIntersection(Set(babies.map(\.id)))
        let candidates = partnerCatalogue.restrictedIDs.intersection(visibleBabies.map(\.id))
        if let confirmed = try? persistence.partnerDiaryIDs(candidates, verifiedAccount: account) {
            partnerCatalogue.restrictedIDs.subtract(confirmed)
        }
        if restricted != partnerCatalogue.restrictedIDs {
            persistPartnerCatalogue()
        }
    }

    private func persistPartnerCatalogue() {
        if storesPreferences, let data = try? JSONEncoder().encode(partnerCatalogue) {
            UserDefaults.standard.set(data, forKey: Self.partnerCatalogueKey)
        }
    }

    private func clearPartnerDiaryNames() {
        verifiedPartnerAccount = nil
        publishPartnerDiaryNames([:])
    }

    func handleCloudAccountChange() {
        cloudRequestRevision = UUID()
        if hasRuntimeCloudRequest {
            hasRuntimeCloudRequest = false
            cloudRequested = persistence.durableCloudRequest ?? false
        }
        if persistence.isStoreAccessSuspended {
            // A raw account signal is not a confirmed sign-out. Hide the old
            // projection without deleting data while the store is reverified.
            ready = false
            loadFailed = true
            errorMessage = Persistence.Failure.accountUnavailable.localizedDescription
            babies = []
            visibleBabies = []
            redundantBabies = []
            family = nil
            selectedID = nil
            events = []
            measurements = []
            eventsByID = [:]
            canonicalEventsByID = [:]
            pendingPartnerEventsByID = [:]
            pendingPartnerEventIDs = []
            overlaidPendingEventIDs = []
            pendingOverlayMutationSeq += 1
            activeEvents = [:]
            eventsByBaby = [:]
            eventOrigins = [:]
            measurementsByID = [:]
            photosByID = [:]
            sharedDiaryIDs = []
            accessBlockedDiaryIDs = []
            accessBlockedSelectionID = nil
            daySections = [:]
            pendingPartnerNotifications = []
            activeTimersDidChange?([])
            publishOutputsNow(forceReminder: true, forceWidgetReload: true)
        }
        healthAccessUpdates?.setAccount(nil)
        healthSyncAccount = nil
        healthAccountBlocked = persistence.cloudEnabled
        verifiedHealthAccount = nil
        healthAccountResolutionFinished = false
        milestoneCloudAccountDenied = false
        health.bind(babyID: nil, scope: nil)
        clearPartnerDiaryNames()
        scheduleMilestoneRefresh(.access)
        if storesPreferences {
            autoExportAccessRevision = UUID()
            if !persistence.cloudEnabled {
                DiaryAutoExportRuntime.invalidateLocalBindings()
            }
            invalidateAutoExport()
        }
        familyRosterAccount = nil
        familyRosterImportCutover = Date()
        familyRosterImportedStores.removeAll()
        milestoneImportedStores.removeAll()
        milestoneInitialImportDirty = false
        cloudAccountCheckID = nil
        cloudAccountAvailable = false
        updateCloudStatus()
        bindHealth()
        publishPartnerPushRegistration()
        Task { [weak self] in await self?.checkAccount() }
    }

    private func publishPartnerDiaryNames(_ names: [UUID: String]) {
        // Unordered tasks could publish an older catalogue after a revocation, so the
        // writes are chained in call order.
        partnerDiaryNameRevision += 1
        let revision = partnerDiaryNameRevision
        let previous = partnerDiaryNameTask
        let writer = partnerDiaryNameWriter
        partnerDiaryNameTask = Task { [weak self] in
            await previous?.value
            guard names.isEmpty || self?.partnerDiaryNameRevision == revision,
                  let projection = await writer.publish(names) else { return }
            self?.activityCoordinator?.refreshPartnerDiaryNames(projection)
        }
    }

    func publishPartnerPushRegistration() {
        guard storesPreferences, let client = PartnerPushClient.shared, ready, persistence.isLoaded,
              !diaryRemovalInProgress, !cloudSwitchInProgress,
              persistence.cloudStartupError == nil || !cloudRequested,
              !persistence.cloudEnabled || partnerEventNotifier.authorizationKnown else { return }
        let ids = Set(visibleBabies.map(\.id)).subtracting(revokedDiaryIDs)
        let authorized = [.authorized, .provisional, .ephemeral].contains(partnerEventNotifier.authorization)
        let kinds = authorized && partnerEventNotifier.enabled ? partnerEventNotifier.kinds : []
        client.update(cloudEnabled: persistence.cloudEnabled, visibleDiaries: ids,
                      memberships: persistence.partnerPushMemberships(ids),
                      preferences: .init(kinds: kinds))
    }

    func createFirstDiary(name: String, birthDate: Date?) throws {
        guard launchState == .welcome, !diaryRemovalInProgress, !pendingDiaryDeletion else { return }
        // Re-read the store before writing in case a CloudKit import just committed.
        guard try !persistence.hasDiaries() else {
            scheduleRefresh()
            return
        }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let now = Date()
        if let birthDate, Calendar.current.startOfDay(for: birthDate) > now {
            throw ChildProfileError.futureBirthday
        }
        var diary = Baby(
            name: name.isEmpty ? String(localized: "app.name") : name,
            birthDate: birthDate.map { Calendar.current.startOfDay(for: $0) } ?? now,
            birthDateConfirmed: birthDate != nil
        )
        diary.explicitlyCreated = true
        try persistence.saveBaby(diary)
        inviteSuggestionID = diary.id
        if storesPreferences {
            UserDefaults.standard.set(diary.id.uuidString, forKey: "onboarding.inviteSuggestion")
        }
        commitProjection([.baby(diary, shared: false)])
    }

    func dismissInviteSuggestion() {
        inviteSuggestionID = nil
        if storesPreferences {
            UserDefaults.standard.removeObject(forKey: "onboarding.inviteSuggestion")
        }
    }

    enum DiaryReplacementFailure: LocalizedError {
        case containsHealthRecords

        var errorDescription: String? {
            String(
                localized: "В этом дневнике есть записи „Здоровья“. Импортируйте архив как новый дневник, чтобы сохранить их."
            )
        }
    }

    func importDiary(_ snapshot: DiarySnapshot, replacing target: UUID? = nil) async throws {
        try await importDiary(snapshot, replacing: target, pairedRecovery: false)
    }

    func beginPairedRecovery() throws {
        guard canBeginDiaryOperation, !pairedRecoveryInProgress, healthProAccess.allowsHealth,
              persistence.supportsDurablePairedRecovery
        else {
            throw ActivityActionFailure.unavailable
        }
        pairedRecoveryInProgress = true
    }

    func finishPairedRecovery() {
        pairedRecoveryInProgress = false
        if hasRuntimeCloudRequest || cloudRequested != persistence.cloudEnabled {
            scheduleCloudSwitch()
        }
    }

    func importPairedDiary(_ snapshot: DiarySnapshot) async throws {
        guard pairedRecoveryInProgress else { throw ActivityActionFailure.unavailable }
        try await importDiary(snapshot, replacing: nil, pairedRecovery: true)
    }

    private func importDiary(
        _ snapshot: DiarySnapshot, replacing target: UUID?, pairedRecovery: Bool
    ) async throws {
        appReview.cancelScheduledRequest()
        // Receipt cleanup may suspend. Resolve the confirmed physical target
        // before the wait, never from a replacement that inherited its UUID.
        let targetObjectID = try target.map { try persistence.replaceableDiaryObjectID($0) }
        try await waitForPairedReceiptCleanup(unlessPaired: pairedRecovery)
        guard canBeginDiaryOperation,
              pairedRecovery || !pairedRecoveryInProgress,
              persistence.isLoaded
        else { throw ActivityActionFailure.unavailable }
        if let target, target != selectedID || !canReplaceSelectedDiary {
            throw Persistence.Failure.diaryChanged
        }
        importingDiary = true
        replacingDiaryID = target
        defer { finishDiaryImport() }
        try await checkIndependentDiaryImport(snapshotID: snapshot.baby.id, replacing: target, paired: pairedRecovery)
        if target != nil {
            bindHealth()
            reconcileMilestoneNotifications()
            await milestoneLifecycle?.suspend()
        }
        let generation = persistence.generation
        let accessRevision = autoExportAccessRevision
        let accountToken = persistence.authorBackfillAccountToken
        if let target, storesPreferences {
            let service = DiaryAutoExportRuntime.shared.service
            service.invalidateDeliveryStart(for: target)
            await service.invalidateInFlight(for: target)
        }
        let imported: (Baby, [BabyPhoto]) = if let target {
            try await photoGallery.withExclusiveAccess {
                try await requireEmptyHealthForReplacement(target)
                guard selectedID == target, generation == persistence.generation,
                      accessRevision == autoExportAccessRevision,
                      accountToken == persistence.authorBackfillAccountToken,
                      cloudRequested == persistence.cloudEnabled,
                      !photoGallery.hasPendingImport(babyID: target),
                      try persistence.replaceableDiaryObjectID(target) == targetObjectID
                else { throw Persistence.Failure.diaryChanged }
                let imported = try await persistence.importDiary(snapshot, replacing: target)
                removeMilestonePostcardDrafts(for: Set([target]).subtracting([imported.0.id]))
                photoGallery.moveImportKeys(from: target, to: imported.0.id, preserving: Set(imported.1.map(\.id)))
                return imported
            }
        } else {
            try await persistence.importDiary(snapshot)
        }
        guard generation == persistence.generation, persistence.isLoaded else { return }

        let (baby, photos) = imported
        // History can publish the transaction before the writer resumes.
        let alreadyProjected = visibleBabies.contains(where: { $0.id == baby.id })
        var records: [DiaryRecord] = [.baby(baby, shared: false)]
        records += snapshot.events.map { .event($0) }
        records += snapshot.measurements.map { .measurement($0) }
        records += photos.map { .photo($0) }
        selectedID = baby.id
        if let target {
            invalidateAutoExport(for: target)
            commitRemovedDiaries([target], upserting: records)
        } else {
            commitProjection(records)
        }
        if alreadyProjected {
            select(baby.id)
        }
        if let target {
            await cleanUpAutoExportProfiles(for: [target])
        }
    }

    private func requireEmptyHealthForReplacement(_ target: UUID) async throws {
        // With the old epoch invalidated, the serialized read sees any write
        // that passed its final access check before the replacement began.
        guard try await health.occupiedDiaries([target]).isEmpty else {
            throw DiaryReplacementFailure.containsHealthRecords
        }
    }

    private func finishDiaryImport() {
        let wasReplacing = replacingDiaryID != nil
        replacingDiaryID = nil
        importingDiary = false
        Task { await cleanupOrphanedPairedReceipt() }
        if wasReplacing {
            bindHealth()
        }
        scheduleMilestoneRefresh(.selection)

        let shouldSwitchCloud = cloudSwitchDeferredByImport && cloudRequested != persistence.cloudEnabled
        cloudSwitchDeferredByImport = false
        if shouldSwitchCloud {
            scheduleCloudSwitch()
        }
    }

    func requestCloud(_ enabled: Bool) {
        guard !persistence.isStoreAuthorizationUnavailable else {
            cloudSwitchFailure = Persistence.Failure.accountUnavailable.localizedDescription
            return
        }
        cloudRequested = enabled
        cloudRequestRevision = UUID()
        hasRuntimeCloudRequest = true
        do {
            if !pairedRecoveryInProgress {
                try persistence.recordCloudRequest(enabled)
            }
        } catch {
            cloudRequested = persistence.cloudEnabled
            failedCloudTarget = enabled
            cloudSwitchFailure = error.localizedDescription
            return
        }
        cloudSwitchFailure = nil
        failedCloudTarget = nil
        if importingDiary, enabled != persistence.cloudEnabled {
            cloudSwitchDeferredByImport = true
            return
        }
        scheduleCloudSwitch()
    }

    private func scheduleCloudSwitch(reopen: Bool = false) {
        guard ready, cloudSwitchTask == nil else { return }
        if !reopen, cloudRequested == persistence.cloudEnabled, persistence.cloudStartupError == nil {
            do {
                try persistence.recordCloudRequest(cloudRequested)
            } catch {
                cloudSwitchFailure = error.localizedDescription
                return
            }
            saveCloudPreference()
            updateCloudStatus()
            return
        }
        guard canChangeCloudMode else { return }
        cloudSwitchFailure = nil
        failedCloudTarget = nil
        cloudSwitchInProgress = true
        bindHealth()
        scheduleMilestoneRefresh(.access)
        if storesPreferences {
            autoExportAccessRevision = UUID()
            DiaryAutoExportRuntime.invalidateLocalBindings()
            invalidateAutoExport()
        }
        cloudSwitchTask = Task {
            var appliedRevision: UUID?
            await photoGallery.withExclusiveAccess {
                // Onboarding can choose local mode while a photo operation is finishing.
                if reopen || cloudRequested != persistence.cloudEnabled || persistence.cloudStartupError != nil {
                    appliedRevision = cloudRequestRevision
                    await applyCloudMode(cloudRequested, reopen: reopen, revision: cloudRequestRevision)
                } else {
                    saveCloudPreference()
                }
            }
            cloudSwitchInProgress = false
            bindHealth()
            scheduleMilestoneRefresh(.bootstrap)
            cloudSwitchTask = nil
            publishPartnerPushRegistration()
            if ready {
                scheduleRefresh()
            }
            updateCloudStatus()
            watchSnapshotDidChange?()
            if let appliedRevision, appliedRevision != cloudRequestRevision {
                scheduleCloudSwitch()
                return
            }
            if ready, persistence.cloudEnabled || storesPreferences {
                await checkAccount()
            }
        }
    }

    private func applyCloudMode(_ enabled: Bool, reopen: Bool, revision: UUID) async {
        let previousGeneration = persistence.generation
        let previousHealthAccount = confirmedHealthAccount
        if let refreshTask {
            _ = try? await refreshTask.value
        }
        await milestoneLifecycle?.suspend()
        guard revision == cloudRequestRevision else { return }
        persistence.shouldCommitCloudSwitch = { [weak self] in self?.cloudRequested == true }
        persistence.isCloudSwitchCurrent = { [weak self] in self?.cloudRequestRevision == revision }
        defer {
            persistence.shouldCommitCloudSwitch = nil
            persistence.isCloudSwitchCurrent = nil
        }
        do {
            try persistence.recordCloudRequest(enabled)
            try await persistence.switchCloud(to: enabled, reopen: reopen)
            saveCloudPreference()
        } catch {
            if cloudRequestRevision != revision {
                failedCloudTarget = nil
                cloudSwitchFailure = nil
            } else {
                applyCloudSwitchFailure(error, enabled: enabled)
            }
        }
        if persistence.generation != previousGeneration || !persistence.isLoaded {
            healthAccessUpdates?.setAccount(nil)
            healthSyncAccount = nil
            if !persistence.cloudEnabled {
                healthAccountBlocked = false
            }
            healthAccountResolutionFinished = false
            milestoneCloudAccountDenied = false
            cloudSetup = CloudSetupState()
            cloudImport = CloudSetupState()
            cloudAccountCheckID = nil
            clearPartnerDiaryNames()
            verifiedHealthAccount = !persistence.cloudEnabled && previousHealthAccount == persistence
                .currentUserRecordName
                ? previousHealthAccount : nil
            familyRosterAccount = nil
            familyRosterImportedStores.removeAll()
            milestoneImportedStores.removeAll()
            milestoneInitialImportDirty = false
            cloudAccountAvailable = false
            cloudAccountFailure = nil
            didRecoverAuthors = false
            authorBackfillAccountToken = nil
        }
        if persistence.isLoaded {
            do {
                try await refresh()
                publishOutputsNow(forceReminder: true)
            } catch {
                errorMessage = readFailure
            }
        } else {
            ready = false
            loadFailed = true
            errorMessage = cloudSwitchFailure
        }
        if widgetProjectionGeneration != persistence.generation || !persistence.isLoaded {
            scheduleOutputs()
        }
    }

    private func restoreDurableCloudRequest() throws {
        if hasRuntimeCloudRequest {
            try persistence.recordCloudRequest(cloudRequested)
            return
        }
        guard let requested = persistence.durableCloudRequest else { return }
        cloudRequested = requested
        if invitation != nil, !requested {
            return
        }
        saveCloudPreference()
    }

    private func applyCloudSwitchFailure(_ error: Error, enabled: Bool) {
        failedCloudTarget = enabled
        if enabled, persistence.hasCloudStoreOwnership, persistence.durableCloudRequest == true {
            cloudRequested = true
            saveCloudPreference()
        } else {
            cloudRequested = persistence.cloudEnabled
        }
        if case Persistence.Failure.noAccount = error {
            cloudSwitchFailure = error.localizedDescription
        } else if persistence.isLoaded {
            cloudSwitchFailure = enabled
                ? String(localized: "Не удалось включить iCloud. Повторите попытку.")
                : String(localized: "Не удалось отключить iCloud. Повторите попытку.")
        } else {
            cloudSwitchFailure = error.localizedDescription
        }
    }

    private func saveCloudPreference() {
        if !cloudRequested {
            cancelInvitation()
            familyRosterAccount = nil
            familyRosterCache?.replace(with: nil)
        }
        if storesPreferences {
            UserDefaults.standard.set(cloudRequested, forKey: "cloudEnabled")
        }
    }

    func updateChildProfile(
        babyID: UUID,
        name: String,
        birthDate: Date,
        birthDateConfirmed: Bool,
        birthTime: CivilTime? = nil,
        replacing original: Baby,
        birthMeasurements: [MeasurementType: Double] = [:],
        skipBirthMeasurements: Bool = false
    ) throws {
        appReview.cancelScheduledRequest()
        try requireWritableProjection(babyID: babyID)
        guard var latest = try persistence.baby(id: babyID)
        else { throw Persistence.Failure.missingBaby }
        guard latest.id == original.id, latest.name == original.name, latest.birthDate == original.birthDate,
              latest.birthDateConfirmed == original.birthDateConfirmed, latest.birthDay == original.birthDay,
              latest.birthTime == original.birthTime, latest.birthTimeZoneIdentifier == original.birthTimeZoneIdentifier
        else { throw ChildProfileError.conflict }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ChildProfileError.emptyName }
        let now = Date()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let birthDay = CivilDay(date: birthDate, timeZone: calendar.timeZone)
        var birthday = birthDay.date(calendar: calendar).map { calendar.startOfDay(for: $0) }
        let birthTimeChanged = !latest.birthDateConfirmed || birthDay != latest.birthDay || birthTime != latest
            .birthTime
        var birthTimeZoneIdentifier = birthTimeChanged ? nil : latest.birthTimeZoneIdentifier
        if birthDateConfirmed, let birthTime, birthTimeChanged || !birthMeasurements.isEmpty {
            let timeZone = birthTimeZoneIdentifier.flatMap(TimeZone.init(identifier:)) ?? calendar.timeZone
            guard let date = birthTime.date(on: birthDay, calendar: calendar, recordedTimeZone: timeZone.identifier)
            else {
                throw ChildProfileError.invalidBirthTime
            }
            birthday = date
            birthTimeZoneIdentifier = timeZone.identifier
        }
        guard !birthDateConfirmed || (birthday ?? birthDate) <= now else { throw ChildProfileError.futureBirthday }
        latest.name = trimmed
        // Never rewrite an automatically generated legacy date until the user confirms one.
        if birthDateConfirmed {
            latest.birthDate = birthDate
            latest.birthDay = birthDay
        }
        latest.birthDateConfirmed = birthDateConfirmed
        latest.birthTime = birthDateConfirmed ? birthTime : nil
        latest.birthTimeZoneIdentifier = latest.birthTime == nil ? nil : birthTimeZoneIdentifier
        var initialMeasurements: [ChildMeasurement]?
        if !birthMeasurements.isEmpty {
            guard birthDateConfirmed, let birthday else { throw ChildProfileError.missingConfirmedBirthday }
            initialMeasurements = MeasurementType.allCases.compactMap { type in
                birthMeasurements[type].map {
                    ChildMeasurement(babyID: babyID, type: type, measuredAt: birthday, value: $0,
                                     createdAt: now, modifiedAt: now)
                }
            }
        } else if skipBirthMeasurements {
            initialMeasurements = []
        }
        try persistence.saveChildProfile(latest, initialMeasurements: initialMeasurements)
        latest.birthMeasurementsCompleted = latest.birthMeasurementsCompleted || initialMeasurements != nil
        commitProjection([.baby(latest, shared: sharedDiaryIDs.contains(babyID))]
            + (initialMeasurements ?? []).map(DiaryRecord.measurement))
    }

    func saveMeasurement(_ measurement: ChildMeasurement, replacing original: ChildMeasurement? = nil) throws {
        appReview.cancelScheduledRequest()
        try requireWritableProjection(babyID: measurement.babyID)
        var value = measurement
        let existing = try persistence.measurement(id: value.id)
        guard existing == original else { throw ChildProfileError.conflict }
        value.createdAt = existing?.createdAt ?? Date()
        value.modifiedAt = Date()
        try persistence.saveMeasurement(value)
        commitProjection([.measurement(value)])
    }

    func deleteMeasurement(id: UUID) throws {
        appReview.cancelScheduledRequest()
        try requireWritableProjection()
        try persistence.deleteMeasurement(id: id)
        commitProjection(removing: [.init(entity: "MeasurementRecord", id: id)])
    }

    func saveFamilyProfile(babyID: UUID, memberID: String, name: String, role: ParentRole) throws {
        appReview.cancelScheduledRequest()
        try requireWritableProjection(babyID: babyID)
        let canEditMember = family?.members.first { $0.id == memberID }?.canEdit == true
        guard selectedID == babyID, canEditMember || localParent?.id == memberID,
              var latest = try persistence.baby(id: babyID)
        else {
            throw ParentProfileError.memberUnavailable
        }
        let profile = ParentProfile(name: name, role: role)
        guard !profile.name.isEmpty else { throw ParentProfileError.emptyName }
        latest.parentProfiles[memberID] = profile
        latest.parentProfiles = try persistence.saveBaby(latest)
        commitProjection([.baby(latest, shared: sharedDiaryIDs.contains(babyID))])
    }

    #if DEBUG
        private func prepareCareObservationFixture(arguments: [String]) throws {
            guard arguments.contains("--reset-data"), let babyID = try persistence.babies().first?.id else { return }
            let calendar = Calendar.current
            let today = calendar.startOfDay(for: Date())
            for offset in 1 ... 16 {
                guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { continue }
                for hour in 1 ... (offset <= 2 ? 11 : 8) {
                    guard let start = calendar.date(bySettingHour: hour, minute: 30, second: 0, of: day)
                    else { continue }
                    try persistence.saveEvent(CareEvent(babyID: babyID, kind: .breast, start: start,
                                                        end: start.addingTimeInterval(300)))
                }
            }
            if let yesterday = calendar.date(byAdding: .day, value: -1, to: today) {
                try persistence.saveEvent(CareEvent(babyID: babyID, kind: .bottle, start: yesterday, end: yesterday))
            }
        }

        /// Uses only the isolated UI-testing store; no iCloud connection or real identities.
        private func prepareFamilyFixture() throws {
            guard let sharedStore = persistence.sharedStore else { throw Persistence.Failure.missingStore }
            let existing = try persistence.babies().contains { baby in
                try persistence.babyObject(id: baby.id)?.objectID.persistentStore == sharedStore
            }
            if !existing {
                let baby = Baby(name: "Семейный малыш")
                let context = persistence.container.viewContext
                let object = NSEntityDescription.insertNewObject(forEntityName: "BabyRecord", into: context)
                context.assign(object, to: sharedStore)
                object.setValue(baby.id, forKey: "id")
                object.setValue(baby.name, forKey: "name")
                object.setValue(baby.birthDate, forKey: "birthDate")
                try object.setValue(JSONEncoder().encode(baby), forKey: "payload")
                try context.save()
            }
            if ProcessInfo.processInfo.arguments.contains("--redundant-fixture"),
               let starter = try persistence.babies().first(where: { $0.name == Baby.legacyStarterName }),
               try persistence.events(babyID: starter.id).isEmpty
            {
                let date = Date().addingTimeInterval(-3600)
                try persistence.saveEvent(CareEvent(babyID: starter.id, kind: .diaper, start: date,
                                                    end: date, note: "Запись до семьи"))
            }
            if ProcessInfo.processInfo.arguments.contains("--redundant-fixture"),
               let shared = try persistence.babies().first(where: { baby in
                   try persistence.babyObject(id: baby.id)?.objectID.persistentStore == sharedStore
               }), try persistence.events(babyID: shared.id).isEmpty
            {
                let date = Date().addingTimeInterval(-1800)
                try persistence.saveEvent(CareEvent(babyID: shared.id, kind: .bottle, start: date,
                                                    end: date, note: "Семейная запись"))
            }
            testingFamily = FamilySnapshot(isOwner: false, members: [
                FamilyMember(id: "owner", name: "Алексей", role: ParentRole.father.label,
                             parentRole: .father, acceptance: .accepted, isCurrentUser: false, isOwner: true),
                FamilyMember(id: "participant-1", name: "Анна", role: ParentRole.mother.label,
                             parentRole: .mother, acceptance: .accepted, isCurrentUser: true),
            ])
        }
    #endif

    func setHealthProAccess(_ access: MalyshPro.Access) {
        guard healthProAccess != access else { return }
        healthProAccess = access
        bindHealth()
    }

    private func bindHealth() {
        defer { updateHealthSyncBinding() }
        guard healthProAccess.allowsHealth,
              ready, persistence.isLoaded, !cloudSwitchInProgress, !diaryRemovalInProgress,
              !healthAccountBlocked, let selectedID, selectedID != replacingDiaryID,
              !diaryDeletionBlocks(selectedID),
              !revokedDiaryIDs.contains(selectedID),
              !pendingHealthRevocations.contains(where: { $0.babyID == selectedID }),
              visibleBabies.contains(where: { $0.id == selectedID })
        else {
            health.currentAuthor = nil
            health.bind(babyID: nil, scope: nil)
            return
        }
        let account = confirmedHealthAccount
        guard let diaryAccess = try? persistence.diaryAccess(babyID: selectedID), diaryAccess.canRead,
              let root = try? persistence.babyObject(id: selectedID)
        else {
            health.currentAuthor = nil
            health.bind(babyID: nil, scope: nil)
            return
        }
        let shared = sharedDiaryIDs.contains(selectedID)
        let requiresAccount = persistence.cloudEnabled || shared
        guard !requiresAccount || account != nil else {
            health.currentAuthor = nil
            health.bind(babyID: nil, scope: nil)
            return
        }
        health.currentAuthor = { [weak self] in
            guard let self, self.selectedID == selectedID, health.babyID == selectedID,
                  let author = try? persistence.currentEventAuthor(babyID: selectedID) else { return nil }
            return resolvedAuthorLabel(for: author, babyID: selectedID)
        }
        health.bind(
            babyID: selectedID, scope: account.map { "account:\($0)" } ?? "local",
            promoteLocal: persistence.cloudEnabled && !shared, localMode: !requiresAccount,
            writable: diaryAccess.canWrite, rootURI: root.objectID.uriRepresentation()
        )
    }

    private static let healthSyncConfiguration: PartnerPushConfiguration? = {
        #if targetEnvironment(simulator)
            return nil
        #else
            let bundle = Bundle.main
            let arguments = ProcessInfo.processInfo.arguments
            guard !arguments.contains("--ui-testing"), !arguments.contains("--initialize-cloudkit-schema")
            else { return nil }

            return HealthSyncConfiguration.resolve(
                bundleID: bundle.bundleIdentifier,
                container: bundle.object(forInfoDictionaryKey: "MalyshCloudKitContainer") as? String,
                appGroup: bundle.object(forInfoDictionaryKey: "MalyshAppGroup") as? String,
                environment: bundle.object(forInfoDictionaryKey: "MalyshHealthSyncEnvironment") as? String,
                endpoint: bundle.object(forInfoDictionaryKey: "MalyshHealthSyncURL") as? String,
                relayEndpoint: bundle.object(forInfoDictionaryKey: "MalyshPartnerRelayURL") as? String
            )
        #endif
    }()

    var showsHealthSyncSettings: Bool {
        #if DEBUG && targetEnvironment(simulator)
            true
        #else
            Self.healthSyncConfiguration != nil
        #endif
    }

    var healthSyncUnavailableReason: String? {
        #if targetEnvironment(simulator)
            return String(
                localized: "Семейная синхронизация здоровья недоступна в симуляторе. Откройте приложение на iPhone."
            )
        #else
            guard storesPreferences, Self.healthSyncConfiguration != nil else {
                return String(localized: "Семейная синхронизация здоровья недоступна в этой версии приложения.")
            }
            guard ready, persistence.isLoaded, !cloudSwitchInProgress, !diaryRemovalInProgress else {
                return String(localized: "Дождитесь завершения загрузки или изменения дневника.")
            }
            guard persistence.cloudEnabled else {
                return String(localized: "Включите «Синхронизация через iCloud» в настройках «Малыша».")
            }
            guard cloudAccountAvailable else {
                return String(
                    localized: "Проверьте вход в iCloud в настройках iPhone и подключение к интернету, затем вернитесь в приложение."
                )
            }
            guard let account = healthSyncAccount, account == confirmedHealthAccount else {
                return String(
                    localized: "Аккаунт iCloud ещё не подтверждён. Проверьте подключение к интернету и заново откройте приложение."
                )
            }
            guard let selectedID else {
                return String(localized: "Выберите дневник малыша, который хотите синхронизировать.")
            }
            guard !revokedDiaryIDs.contains(selectedID),
                  !pendingHealthRevocations.contains(where: { $0.babyID == selectedID }),
                  visibleBabies.contains(where: { $0.id == selectedID })
            else {
                return String(localized: "Выберите дневник, к которому у вас есть доступ.")
            }
            guard health.isReady, health.babyID == selectedID else {
                return String(localized: "Дождитесь загрузки данных здоровья для выбранного дневника.")
            }
            guard healthSync.available else {
                return String(
                    localized: """
                    Не удалось подтвердить доступ к общему дневнику. Если вы владелец и ещё не открывали общий доступ, \
                    выберите «Настройки» → «Семья и доступ» → «Пригласить второго родителя». Для включения синхронизации \
                    не нужно ждать принятия приглашения. Если доступ уже открыт, проверьте его в разделе «Семья и \
                    доступ». Если вас пригласили, примите приглашение и выберите общий дневник.
                    """
                )
            }
            return nil
        #endif
    }

    func updateHealthSyncBinding() {
        updateHealthSyncBinding { id in
            persistence.cloudShareMemberships([id], includeOwnerRoster: false)[id]
        }
    }

    func setHealthAccessUpdatesActive(_ active: Bool) {
        healthAccessUpdates?.setActive(active)
    }

    private func healthAccessContext(_ membership: PartnerPushMembership) -> HealthSyncContext? {
        guard storesPreferences, persistence.cloudEnabled, let configuration = Self.healthSyncConfiguration,
              membership.diary.isOwner,
              membership.diary.ownerRecordName == membership.account
        else { return nil }
        return HealthSyncContext(
            membership: membership, configuration: configuration,
            container: CKContainer(identifier: AppConfiguration.cloudKitContainer)
        )
    }

    func enqueueHealthAccessUpdate(_ context: HealthSyncContext?, revoke: Bool) {
        guard let context else { return }
        healthAccessUpdates?.enqueue([context], revoke: revoke)
    }

    private func updateHealthSyncBinding(resolveMembership: (UUID) -> PartnerPushMembership?) {
        guard healthProAccess.allowsHealth, storesPreferences, let configuration = Self.healthSyncConfiguration,
              persistence.cloudEnabled, cloudAccountAvailable,
              ready, persistence.isLoaded, !cloudSwitchInProgress, !diaryRemovalInProgress,
              let account = confirmedHealthAccount, account == healthSyncAccount,
              let selectedID, selectedID != replacingDiaryID, !revokedDiaryIDs.contains(selectedID),
              !diaryDeletionBlocks(selectedID),
              !pendingHealthRevocations.contains(where: { $0.babyID == selectedID }),
              visibleBabies.contains(where: { $0.id == selectedID }),
              health.isReady, health.babyID == selectedID,
              let membership = resolveMembership(selectedID),
              membership.account == account
        else {
            guard healthSyncMembership != nil else { return }
            healthSyncMembership = nil
            healthSyncRevision = UUID()
            healthSync.bind(store: health, context: nil)
            return
        }
        guard membership != healthSyncMembership else { return }
        if healthSyncMembership?.diary != membership.diary || healthSyncMembership?.account != account {
            healthSyncRevision = UUID()
        }
        healthSyncMembership = membership
        healthSync.bind(store: health, context: HealthSyncContext(
            membership: membership, configuration: configuration,
            container: CKContainer(identifier: AppConfiguration.cloudKitContainer)
        ))
    }

    private var confirmedHealthAccount: String? {
        guard !healthAccountBlocked, verifiedHealthAccount == persistence.currentUserRecordName else { return nil }
        return verifiedHealthAccount
    }

    private func healthPurgeScopes(shared: Bool) -> Set<String> {
        var scopes: Set<String> = !persistence.cloudEnabled && !shared ? ["local"] : []
        if let account = confirmedHealthAccount {
            scopes.formUnion(["account:\(account)", "offline:account:\(account)"])
        }
        return scopes
    }

    private func queueHealthDeletion(_ id: UUID, shared: Bool) {
        // Keep a separately observed revocation even while the journal owns
        // the UUID; it must be retried after the journal is finished.
        pendingHealthRevocations.insert(HealthDeletion(babyID: id, scopes: healthPurgeScopes(shared: shared)))
        scheduleHealthRevocationCleanup()
    }

    #if DEBUG
        func queueHealthDeletionForTesting(_ id: UUID, shared: Bool) {
            queueHealthDeletion(id, shared: shared)
        }

        func healthDeletionPendingForTesting(_ id: UUID) -> Bool {
            pendingHealthRevocations.contains { $0.babyID == id }
        }

        func waitForHealthDeletionForTesting() async {
            await healthRevocationTask?.value
        }
    #endif

    private func scheduleHealthRevocationCleanup() {
        let pending = Set(pendingHealthRevocations.filter { !diaryDeletionBlocks($0.babyID) })
        guard healthRevocationTask == nil, !pending.isEmpty else { return }
        healthRevocationTask = Task { [weak self] in
            guard let self else { return }
            let groups = Dictionary(grouping: pending, by: \.scopes)
            for (scopes, entries) in groups {
                let blocked = Set(entries.filter { diaryDeletionBlocks($0.babyID) })
                let eligible = Set(entries).subtracting(blocked)
                guard !eligible.isEmpty else { continue }
                let result = await cleanupHealth(Set(eligible.map(\.babyID)), scopes: scopes)
                switch result {
                case let .success(result):
                    pendingHealthRevocations.subtract(eligible)
                    if !result.preserved.isEmpty {
                        errorMessage = String(localized: "Удаление завершено частично. Проверьте оставшиеся данные.")
                    }
                case let .failure(error):
                    errorMessage = error.localizedDescription
                }
            }
            healthRevocationTask = nil
            bindHealth()
            if pendingHealthRevocations.subtracting(pending).contains(where: { !diaryDeletionBlocks($0.babyID) }) {
                scheduleHealthRevocationCleanup()
            }
        }
    }

    private func observeHealthWrites() {
        health.didLoad = { [weak self] in
            Task { await self?.cleanupOrphanedPairedReceipt() }
        }
        health.didWrite = { [weak self] in
            guard let self, let id = health.babyID, healthCandidateIDs.contains(id) else { return }
            scheduleHealthCandidateCheck(healthCandidateIDs, force: true)
        }
    }

    private func scheduleHealthCandidateCheck(_ ids: Set<UUID>, force: Bool = false) {
        guard force || ids != healthCandidateIDs else { return }
        healthCandidateIDs = ids
        emptyHealthCandidateIDs.formIntersection(ids)
        healthCandidateTask?.cancel()
        healthCandidateTask = nil
        guard !ids.isEmpty else { return }
        let health = health
        healthCandidateTask = Task { [weak self] in
            let occupied = try? await health.occupiedDiaries(ids)
            guard !Task.isCancelled, let self else { return }
            healthCandidateTask = nil
            guard let occupied else { return }
            let empty = ids.subtracting(occupied)
            guard empty != emptyHealthCandidateIDs else { return }
            let previousVisible = visibleBabies.map(\.id)
            let previousSelection = selectedID
            emptyHealthCandidateIDs = empty
            perform { try refreshAccess() }
            if ready, previousSelection != selectedID || previousVisible != visibleBabies.map(\.id) {
                publishOutputsNow()
            }
        }
    }

    private func waitForHealthCandidateCheck() async {
        while let healthCandidateTask {
            await healthCandidateTask.value
        }
    }

    private func updateVisibleBabiesAndSelection() throws {
        let sharedIDs = sharedDiaryIDs
        var visible: [Baby] = []
        var redundant: [Baby] = []
        var healthCandidates: Set<UUID> = []
        for baby in babies where !revokedDiaryIDs.contains(baby.id) {
            let hasMeasurements = measurementsByID.values.contains { $0.babyID == baby.id }
            let hasPhotos = photosByID.values.contains { $0.babyID == baby.id }
            let isDefaultCandidate = !sharedIDs.isEmpty && !sharedIDs.contains(baby.id) && baby
                .name == Baby.legacyStarterName && baby.explicitlyCreated != true
                && !hasMeasurements && !hasPhotos
            let family: FamilySnapshot?
            do {
                family = isDefaultCandidate ? try persistence.familySnapshot(babyID: baby.id) : nil
            } catch {
                // Unavailable sharing metadata must never authorize deletion.
                visible.append(baby)
                continue
            }
            if !hasMeasurements, !hasPhotos, Self.isPreSharedDefault(baby, isShared: sharedIDs.contains(baby.id),
                                                                     hasSharedDiary: !sharedIDs.isEmpty, family: family)
            {
                healthCandidates.insert(baby.id)
                if emptyHealthCandidateIDs.contains(baby.id) {
                    redundant.append(baby)
                } else {
                    visible.append(baby)
                }
            } else {
                visible.append(baby)
            }
        }
        scheduleHealthCandidateCheck(healthCandidates)
        visibleBabies = visible
        redundantBabies = redundant
        if !visibleBabies.contains(where: { $0.id == selectedID }) {
            selectedID = visibleBabies.first(where: { sharedIDs.contains($0.id) })?.id ?? visibleBabies.first?.id
        }
        if let selectedID {
            UserDefaults.standard.set(selectedID.uuidString, forKey: selectionPreferenceKey)
        }
    }

    var redundantEventCount: Int {
        redundantBabies.reduce(0) { $0 + projectedEvents(babyID: $1.id).count }
    }

    func removeRedundantDiaries() async throws {
        appReview.cancelScheduledRequest()
        // Re-read profiles, sharing metadata and records after the confirmation.
        // If the shared diary vanished or another parent accepted, nothing is removed.
        try await refresh()
        guard !diaryRemovalInProgress, !cloudSwitchInProgress, !importingDiary else {
            throw Persistence.Failure.diaryChanged
        }
        try refreshAccess()
        let ids = Set(redundantBabies.map(\.id))
        guard !ids.isEmpty else { return }
        diaryRemovalInProgress = true
        bindHealth()
        scheduleMilestoneRefresh(.access)
        defer {
            diaryRemovalInProgress = false
            bindHealth()
            scheduleMilestoneRefresh(.access)
            scheduleRefresh()
        }
        await milestoneLifecycle?.suspend()
        let occupied = try await health.occupiedDiaries(ids)
        try refreshAccess()
        let removable = Set(redundantBabies.map(\.id)).intersection(ids).subtracting(occupied)
        guard !removable.isEmpty else { return }
        try persistence.deleteBabyAndEvents(ids: removable)
        removeMilestonePostcardDrafts(for: removable)
        diaryRemovalInProgress = false
        commitRemovedDiaries(removable)
        await cleanUpAutoExportProfiles(for: removable)
    }

    private func removeMilestonePostcardDrafts(for ids: Set<UUID>) {
        guard storesPreferences else { return }
        for id in ids {
            MilestonePostcardDraft.removeDrafts(for: id)
            MilestonePhotoOverrideStore.removeOverrides(for: id)
        }
    }

    private func cleanUpAutoExportProfiles(for ids: Set<UUID>? = nil) async {
        guard storesPreferences else { return }
        do {
            let service = DiaryAutoExportRuntime.shared.service
            if let ids {
                try await service.removeProfiles(for: ids)
            } else {
                try await service.removeAllProfiles()
            }
        } catch {
            Self.diaryLog.error("Auto-export profile cleanup failed")
        }
    }

    private func commitRemovedDiaries(_ ids: Set<UUID>, upserting records: [DiaryRecord] = []) {
        if let cachedID = familyRosterCache?.entry?.diaryID, ids.contains(cachedID) {
            familyRosterCache?.replace(with: nil)
        }
        for id in ids {
            careObservationPreferencesByBaby.removeValue(forKey: id)
            milestoneRevocationCleanups.removeValue(forKey: id)
            milestoneDeletedSharedCleanupHints.removeValue(forKey: id)
        }
        // Pending overlays of removed diaries must not re-enter the projection.
        pendingPartnerEventsByID = pendingPartnerEventsByID.filter { !ids.contains($0.value.babyID) }
        pendingPartnerEventIDs = Set(pendingPartnerEventsByID.keys)
        // The durable cleanup enumerates and JSON-decodes the whole shared cache;
        // it runs off the main actor, the in-memory drop above is synchronous.
        Task.detached(priority: .utility) {
            for id in ids {
                PartnerPendingEventStore.removeAll(diaryID: id)
            }
        }
        saveCareObservationPreferences()
        var keys = Set(ids.map { DiaryRecord.Key(entity: "BabyRecord", id: $0) })
        for id in ids {
            keys.formUnion(projectedEvents(babyID: id).map { DiaryRecord.event($0).key })
        }
        keys
            .formUnion(measurementsByID.values.filter { ids.contains($0.babyID) }
                .map { DiaryRecord.measurement($0).key })
        keys.formUnion(photosByID.values.filter { ids.contains($0.babyID) }.map { DiaryRecord.photo($0).key })
        commitProjection(records, removing: keys)
    }

    enum DiaryRemoval {
        case one(UUID, invited: Bool)
        case all

        var isInvitedOne: Bool {
            if case let .one(_, invited) = self {
                invited
            } else {
                false
            }
        }

        var isFullReset: Bool {
            if case .all = self {
                true
            } else {
                false
            }
        }
    }

    struct CloudDiaryRemovalPreviewItem {
        let target: DiaryDeletionJournal.Target
        let membership: PartnerPushMembership?
        let relayRegistration: DiaryDeletionJournal.RelayRegistration?
        let health: HealthCopyInspection?
        let autoExportBinding: DiaryAutoExportBinding?

        init(
            target: DiaryDeletionJournal.Target, membership: PartnerPushMembership?,
            relayRegistration: DiaryDeletionJournal.RelayRegistration?, health: HealthCopyInspection?,
            autoExportBinding: DiaryAutoExportBinding? = nil
        ) {
            self.target = target
            self.membership = membership
            self.relayRegistration = relayRegistration
            self.health = health
            self.autoExportBinding = autoExportBinding
        }
    }

    struct CloudDiaryRemovalIdentity {
        let identity: DiaryDeletionJournal.Identity
        let generation: UUID
        let accountToken: UUID
    }

    struct CloudDiaryRemovalPreview {
        let owner: CloudDiaryRemovalIdentity
        let fullReset: Bool
        let items: [CloudDiaryRemovalPreviewItem]

        var hasMissingHealthKey: Bool {
            items.contains { $0.health == .missingKey }
        }
    }

    #if DEBUG
        func cloudDeletionRiskPreviewForUITesting(_ removal: DiaryRemoval) -> CloudDiaryRemovalPreview? {
            let arguments = ProcessInfo.processInfo.arguments
            guard arguments.contains("--ui-testing"), arguments.contains("--diary-health-risk-fixture"),
                  let id = babies.first?.id else { return nil }
            let identity = DiaryDeletionJournal.Identity(
                account: "_synthetic-owner", container: "synthetic-container", environment: "synthetic"
            )
            let diary = PartnerPushDiary(
                id: id.uuidString, shareRecordName: "synthetic-share", zoneName: "synthetic-zone",
                ownerRecordName: identity.account, isOwner: true
            )
            let target = DiaryDeletionJournal.Target(
                diaryID: id, scope: .privateCloud, zoneName: diary.zoneName, zoneOwner: identity.account,
                shareRecordName: diary.shareRecordName, shareChangeTag: "synthetic-tag", externalDiary: diary
            )
            return CloudDiaryRemovalPreview(
                owner: CloudDiaryRemovalIdentity(
                    identity: identity, generation: persistence.generation,
                    accountToken: persistence.authorBackfillAccountToken
                ),
                fullReset: removal.isFullReset,
                items: [.init(target: target, membership: .init(diary: diary, account: identity.account, roster: nil),
                              relayRegistration: nil, health: .missingKey)]
            )
        }
    #endif

    /// Read-only preflight: it captures exact shares and checks Health keys
    /// without revoking a roster, changing a key, or modifying a diary.
    func prepareCloudDiaryRemoval(_ removal: DiaryRemoval) async throws -> CloudDiaryRemovalPreview {
        guard canChangeCloudMode, persistence.cloudEnabled, cloudSharingReady,
              let ownership = persistence.confirmedStoreOwnership, ownership.scope == .cloud,
              let account = ownership.account, let container = ownership.container,
              let environment = ownership.environment, confirmedHealthAccount == account
        else { throw Persistence.Failure.diaryChanged }
        let identity = DiaryDeletionJournal.Identity(account: account, container: container, environment: environment)
        let owner = CloudDiaryRemovalIdentity(
            identity: identity, generation: persistence.generation, accountToken: persistence.authorBackfillAccountToken
        )
        let client = PartnerPushClient.shared
        let selections: [(UUID, Bool)] = switch removal {
        case let .one(id, invited): [(id, invited)]
        case .all: babies.map { ($0.id, persistence.isInvitedDiary(id: $0.id)) }
        }
        guard !selections.isEmpty else { throw Persistence.Failure.diaryChanged }
        var items: [CloudDiaryRemovalPreviewItem] = []
        for (id, invited) in selections {
            try await items.append(cloudDeletionPreviewItem(
                id: id, invited: invited, owner: owner, client: client
            ))
        }
        if case .all = removal {
            try await validateCloudResetTargets(items, owner: owner)
        }
        let fullReset = if case .all = removal {
            true
        } else {
            false
        }
        return CloudDiaryRemovalPreview(owner: owner, fullReset: fullReset, items: items)
    }

    private func validateCloudResetTargets(
        _ items: [CloudDiaryRemovalPreviewItem], owner: CloudDiaryRemovalIdentity
    ) async throws {
        let capturedIDs = items.compactMap(\.target.diaryID)
        guard capturedIDs.count == items.count, Set(capturedIDs).count == capturedIDs.count,
              Set(capturedIDs) == Set(babies.map(\.id))
        else { throw Persistence.Failure.diaryChanged }
        let remote = try await persistence.cloudDeletionZones()
        try validateDeletionIdentity(owner)
        guard Set(capturedIDs) == Set(babies.map(\.id)) else { throw Persistence.Failure.diaryChanged }
        let shared = items.filter { $0.target.scope != .privateCloudRoot }
        let capturedZones = Set(shared.compactMap { item -> Persistence.DiaryDeletionZone? in
            guard let name = item.target.zoneName, let zoneOwner = item.target.zoneOwner else { return nil }
            return Persistence.DiaryDeletionZone(scope: item.target.scope, name: name, owner: zoneOwner)
        })
        let roots = items.filter { $0.target.scope == .privateCloudRoot }
        let capturedRoots = Set(roots.compactMap { item -> CKRecord.ID? in
            guard let name = item.target.zoneName, let zoneOwner = item.target.zoneOwner,
                  let record = item.target.rootRecordName else { return nil }
            return CKRecord.ID(recordName: record, zoneID: CKRecordZone.ID(zoneName: name, ownerName: zoneOwner))
        })
        guard capturedZones.count == shared.count, capturedZones == remote.zones,
              capturedRoots.count == roots.count, capturedRoots == remote.privateRoots
        else { throw Persistence.Failure.diarySyncPending }
    }

    private func cloudDeletionPreviewItem(
        id: UUID, invited: Bool, owner: CloudDiaryRemovalIdentity, client: PartnerPushClient?
    ) async throws -> CloudDiaryRemovalPreviewItem {
        let (target, membership) = try await persistence.cloudDeletionTarget(id: id, invited: invited)
        try validateDeletionIdentity(owner)
        let autoExportBinding: DiaryAutoExportBinding?
        if storesPreferences, try await DiaryAutoExportRuntime.shared.service.hasLocalProfile(for: id) {
            // A profile's own stored scope is not evidence that it belongs to
            // this root and account. Resolve a fresh native binding instead.
            let binding = try? await DiaryAutoExportRuntime.shared.binding(for: id)
            try Task.checkCancellation()
            try validateDeletionIdentity(owner)
            autoExportBinding = binding?.expectedRecordURI == target.rootURI ? binding : nil
        } else {
            autoExportBinding = nil
        }
        guard let membership else {
            return .init(target: target, membership: nil, relayRegistration: nil, health: nil,
                         autoExportBinding: autoExportBinding)
        }
        guard let client else { throw Persistence.Failure.diaryChanged }
        try await client.verifyDeletionProtocol()
        try validateDeletionIdentity(owner)
        let relay = try await client.deletionRegistration(
            for: membership.diary, account: owner.identity.account, operationID: UUID()
        )
        try validateDeletionIdentity(owner)
        var inspection: HealthCopyInspection?
        if !invited {
            guard !pendingHealthRevocations.contains(where: { $0.babyID == id }),
                  let context = healthAccessContext(membership) else { throw Persistence.Failure.diaryChanged }
            try await HealthSyncTransport(context: context).verifyDeletionProtocol()
            try validateDeletionIdentity(owner)
            inspection = try await healthSync.inspectCopyForDiaryRemoval(context)
            guard inspection != .keyReadFailed else { throw HealthSyncError.storage }
            try validateDeletionIdentity(owner)
        }
        return .init(target: target, membership: membership, relayRegistration: relay, health: inspection,
                     autoExportBinding: autoExportBinding)
    }

    private func validateDeletionIdentity(_ owner: CloudDiaryRemovalIdentity) throws {
        #if DEBUG
            if let hooks = cloudDeletionTestHooks {
                try hooks.validate(owner)
                return
            }
        #endif
        let identity = owner.identity
        try requireCurrentStore(generation: owner.generation)
        guard owner.accountToken == persistence.authorBackfillAccountToken,
              let ownership = persistence.confirmedStoreOwnership,
              ownership.scope == .cloud, ownership.account == identity.account,
              ownership.container == identity.container, ownership.environment == identity.environment
        else { throw Persistence.Failure.diaryChanged }
    }

    /// Builds the durable intent only after all missing-key warnings have been
    /// explicitly accepted. The resulting operation still has no installed fence.
    private func cloudDeletionJournal(
        _ preview: CloudDiaryRemovalPreview, healthRiskAccepted: Bool
    ) async throws -> DiaryDeletionJournal {
        guard !preview.hasMissingHealthKey || healthRiskAccepted else { throw Persistence.Failure.diaryChanged }
        try validateDeletionIdentity(preview.owner)
        let client = PartnerPushClient.shared
        if preview.items.contains(where: { $0.membership != nil }) {
            guard let client else { throw Persistence.Failure.diaryChanged }
            try await client.verifyDeletionProtocol()
            try validateDeletionIdentity(preview.owner)
        }
        var targets: [DiaryDeletionJournal.Target] = []
        for item in preview.items {
            let target = try await cloudDeletionJournalTarget(
                item, owner: preview.owner, healthRiskAccepted: healthRiskAccepted, client: client
            )
            targets.append(target)
        }
        if preview.fullReset {
            try await validateCloudResetTargets(preview.items, owner: preview.owner)
        }
        try validateDeletionIdentity(preview.owner)
        return try DiaryDeletionJournal(
            identity: preview.owner.identity, fullReset: preview.fullReset, targets: targets
        )
    }

    private struct CloudHealthDeletionPlan {
        let channel: String?
        let endpoint: URL?
        let version: Int64?
        let keySuffix: String?
        let mode: HealthDiaryDeletionMode?
        let revision: UInt64?
        let fingerprint: String?
        let missingKey: Bool
        let riskAccepted: Bool
        let effect: DiaryDeletionJournal.TargetEffect
        let final: DiaryDeletionJournal.TargetEffect
        let keyCleanup: DiaryDeletionJournal.TargetEffect

        static let none = Self(channel: nil, endpoint: nil, version: nil, keySuffix: nil, mode: nil,
                               revision: nil, fingerprint: nil, missingKey: false, riskAccepted: false,
                               effect: .notRequired, final: .notRequired, keyCleanup: .notRequired)
    }

    private func cloudDeletionAutoExportProfile(
        _ item: CloudDiaryRemovalPreviewItem, owner: CloudDiaryRemovalIdentity
    ) async throws -> (scope: String, revision: UUID)? {
        guard storesPreferences else { return nil }
        let target = item.target
        guard let id = target.diaryID, let uri = target.rootURI else { throw Persistence.Failure.diaryChanged }
        guard let binding = item.autoExportBinding, binding.diaryID == id, binding.expectedRecordURI == uri
        else { return nil }
        let profile = try await DiaryAutoExportRuntime.shared.service.deletionProfile(
            diaryID: id, expectedRecordURI: uri, expectedScope: binding.scope
        )
        try validateDeletionIdentity(owner)
        return profile
    }

    private func cloudDeletionJournalTarget(
        _ item: CloudDiaryRemovalPreviewItem, owner: CloudDiaryRemovalIdentity, healthRiskAccepted: Bool,
        client: PartnerPushClient?
    ) async throws -> DiaryDeletionJournal.Target {
        try validateDeletionIdentity(owner)
        let autoExport = try await cloudDeletionAutoExportProfile(item, owner: owner)
        try validateDeletionIdentity(owner)
        if item.target.scope == .privateCloudRoot {
            guard item.membership == nil, item.relayRegistration == nil, item.health == nil,
                  try persistence.observeCloudPrivateRootDeletionTarget(item.target) == .sameTargetPresent
            else { throw Persistence.Failure.diaryChanged }
            guard try await persistence.observeCloudPrivateRootRemote(item.target)
            else { throw Persistence.Failure.diarySyncPending }
            try validateDeletionIdentity(owner)
            guard try persistence.observeCloudPrivateRootDeletionTarget(item.target) == .sameTargetPresent
            else { throw Persistence.Failure.diaryChanged }
            return DiaryDeletionJournal.Target(
                id: item.target.id, diaryID: item.target.diaryID, scope: .privateCloudRoot,
                zoneName: item.target.zoneName, zoneOwner: item.target.zoneOwner, rootURI: item.target.rootURI,
                rootRecordName: item.target.rootRecordName,
                autoExportScope: autoExport?.scope, autoExportRevision: autoExport?.revision,
                localHealthScopes: ["account:\(owner.identity.account)", "offline:account:\(owner.identity.account)"],
                cleanUnboundLocalHealth: true, localHealthCleanup: .pending
            )
        }
        guard let membership = item.membership, let client,
              try await observeCloudDeletionTarget(item.target) == .sameTargetPresent
        else { throw Persistence.Failure.diaryChanged }
        try validateDeletionIdentity(owner)
        let operationID = item.relayRegistration?.operationID ?? UUID()
        let currentRelay = try await client.deletionRegistration(
            for: membership.diary, account: owner.identity.account, operationID: operationID
        )
        try validateDeletionIdentity(owner)
        guard currentRelay == item.relayRegistration else { throw Persistence.Failure.diaryChanged }
        let roster: (Int64, URL)?
        if membership.diary.isOwner {
            roster = try await client.deletionRoster(for: membership.diary, account: owner.identity.account)
            try validateDeletionIdentity(owner)
        } else {
            roster = nil
        }
        let healthPlan = try await cloudHealthDeletionPlan(item, owner: owner, healthRiskAccepted: healthRiskAccepted)
        let scopes = ["account:\(owner.identity.account)", "offline:account:\(owner.identity.account)"]
        return DiaryDeletionJournal.Target(
            id: item.target.id, diaryID: item.target.diaryID, scope: item.target.scope,
            zoneName: item.target.zoneName, zoneOwner: item.target.zoneOwner,
            shareRecordName: item.target.shareRecordName, shareChangeTag: item.target.shareChangeTag,
            rootURI: item.target.rootURI, autoExportScope: autoExport?.scope, autoExportRevision: autoExport?.revision,
            externalDiary: membership.diary, relayRegistration: currentRelay,
            rosterIssuedAt: roster?.0, rosterEndpoint: roster?.1,
            healthChannel: healthPlan.channel, healthEndpoint: healthPlan.endpoint, healthVersion: healthPlan.version,
            healthKeySuffix: healthPlan.keySuffix, healthMode: healthPlan.mode, healthRevision: healthPlan.revision,
            healthKeyFingerprint: healthPlan.fingerprint, healthKeyMissing: healthPlan.missingKey,
            healthRiskAccepted: healthPlan.riskAccepted, localHealthScopes: scopes,
            cleanUnboundLocalHealth: membership.diary.isOwner,
            relay: currentRelay == nil ? .notRequired : .pending, roster: roster == nil ? .notRequired : .pending,
            health: healthPlan.effect, healthFinal: healthPlan.final, healthKeyCleanup: healthPlan.keyCleanup,
            localHealthCleanup: .pending
        )
    }

    private func cloudHealthDeletionPlan(
        _ item: CloudDiaryRemovalPreviewItem, owner: CloudDiaryRemovalIdentity, healthRiskAccepted: Bool
    ) async throws -> CloudHealthDeletionPlan {
        guard let inspection = item.health else { return .none }
        guard let membership = item.membership, let context = healthAccessContext(membership)
        else { throw Persistence.Failure.diaryChanged }
        try await HealthSyncTransport(context: context).verifyDeletionProtocol()
        try validateDeletionIdentity(owner)
        let version: Int64
        let suffix: String?
        let mode: HealthDiaryDeletionMode
        let revision: UInt64
        let fingerprint: String?
        switch inspection {
        case .missingKey:
            guard healthRiskAccepted else { throw Persistence.Failure.diaryChanged }
            mode = .accessOnly
            version = 0
            suffix = nil
            fingerprint = nil
            var status = try await healthSync.accessOnlyDeletionStatus(
                context, operationID: item.target.id, revision: 0, riskAccepted: true
            ) { try self.validateDeletionIdentity(owner) }
            if status.status == .unknown {
                status = try await healthSync.accessOnlyDeletionStatus(
                    context, operationID: item.target.id, revision: status.revision, riskAccepted: true
                ) { try self.validateDeletionIdentity(owner) }
            }
            guard status.status == .notApplied else { throw Persistence.Failure.diaryChanged }
            revision = status.revision
        case let .present(foundVersion, keySuffix, keyFingerprint, deletionRevision),
             let .absent(foundVersion, keySuffix, keyFingerprint, deletionRevision):
            mode = if case .present = inspection {
                .present
            } else {
                .absent
            }
            version = foundVersion
            suffix = keySuffix
            fingerprint = keyFingerprint
            revision = deletionRevision
        case .keyReadFailed:
            throw HealthSyncError.storage
        }
        try validateDeletionIdentity(owner)
        return CloudHealthDeletionPlan(
            channel: context.channel, endpoint: context.configuration.endpoint, version: version, keySuffix: suffix,
            mode: mode, revision: revision, fingerprint: fingerprint, missingKey: mode == .accessOnly,
            riskAccepted: mode == .accessOnly && healthRiskAccepted, effect: .pending, final: .pending,
            keyCleanup: mode == .accessOnly ? .notRequired : .pending
        )
    }

    func performCloudDiaryRemoval(
        _ preview: CloudDiaryRemovalPreview, healthRiskAccepted: Bool
    ) async throws {
        guard canChangeCloudMode, !preview.hasMissingHealthKey || healthRiskAccepted
        else { throw Persistence.Failure.diaryChanged }
        diaryRemovalInProgress = true
        let targets = preview.items.map(\.target)
        let blockedExports = blockCloudAutoExport(targets)
        bindHealth()
        scheduleMilestoneRefresh(.access)
        defer {
            unblockCloudAutoExportIfFinished(blockedExports)
            diaryRemovalInProgress = false
            bindHealth()
            scheduleMilestoneRefresh(.access)
            refreshWidgetSnapshot()
            scheduleRefresh()
        }
        await stopCloudAutoExport(targets)
        let journal = try await cloudDeletionJournal(preview, healthRiskAccepted: healthRiskAccepted)
        try validateDeletionIdentity(preview.owner)
        // Existing revocation cleanups use UUID-only addressing. Do not start
        // a durable exact-root operation while one of them can still run.
        guard !journal.targets.contains(where: { target in
            pendingHealthRevocations.contains { $0.babyID == target.diaryID }
        }) else { throw Persistence.Failure.diaryChanged }
        pendingDiaryDeletion = true
        do {
            try diaryDeletionJournal.create(journal)
        } catch {
            pendingDiaryDeletion = diaryDeletionJournal.hasPendingFile
            throw error
        }
        await milestoneLifecycle?.suspend()
        try await runCloudDiaryDeletion(journal, owner: preview.owner)
    }

    func retryPendingDiaryDeletion() async throws {
        guard ready, !diaryRemovalInProgress, !cloudSwitchInProgress,
              let journal = try diaryDeletionJournal.load() else { throw Persistence.Failure.diaryChanged }
        diaryRemovalInProgress = true
        bindHealth()
        scheduleMilestoneRefresh(.access)
        defer {
            diaryRemovalInProgress = false
            bindHealth()
            scheduleMilestoneRefresh(.access)
            refreshWidgetSnapshot()
            scheduleRefresh()
        }
        await milestoneLifecycle?.suspend()
        if journal.identity == nil {
            try await resumeLocalDiaryDeletion(journal)
        } else {
            try await resumeCloudDiaryDeletion(journal)
        }
    }

    private func resumeCloudDiaryDeletion(_ journal: DiaryDeletionJournal) async throws {
        let blockedExports = blockCloudAutoExport(journal.targets)
        defer { unblockCloudAutoExportIfFinished(blockedExports) }
        guard let identity = journal.identity, persistence.cloudEnabled,
              let ownership = persistence.confirmedStoreOwnership, ownership.scope == .cloud,
              ownership.account == identity.account, ownership.container == identity.container,
              ownership.environment == identity.environment else { throw Persistence.Failure.diaryChanged }
        let owner = CloudDiaryRemovalIdentity(
            identity: identity, generation: persistence.generation, accountToken: persistence.authorBackfillAccountToken
        )
        let current = try await persistence.storeAccountProvider()
        try validateDeletionIdentity(owner)
        try persistence.requireLiveStoreAccount(current, generation: owner.generation)
        try await runCloudDiaryDeletion(journal, owner: owner)
    }

    private func cloudDeletionContext(
        _ target: DiaryDeletionJournal.Target, owner: CloudDiaryRemovalIdentity
    ) throws -> HealthSyncContext {
        guard let diary = target.externalDiary, diary.isOwner, diary.ownerRecordName == owner.identity.account,
              let configuration = Self.healthSyncConfiguration, configuration.endpoint == target.healthEndpoint
        else { throw Persistence.Failure.diaryChanged }
        let context = HealthSyncContext(
            membership: PartnerPushMembership(diary: diary, account: owner.identity.account, roster: nil),
            configuration: configuration, container: CKContainer(identifier: owner.identity.container)
        )
        guard context.channel == target.healthChannel else { throw Persistence.Failure.diaryChanged }
        return context
    }

    private func observeCloudDeletionTarget(
        _ target: DiaryDeletionJournal.Target
    ) async throws -> DiaryDeletionJournal.TargetObservation {
        #if DEBUG
            if let hooks = cloudDeletionTestHooks {
                return try await hooks.observe(target)
            }
        #endif
        return try await persistence.observeCloudDeletionTarget(target)
    }

    private func purgeCloudDeletionTarget(_ target: DiaryDeletionJournal.Target) async throws {
        #if DEBUG
            if let hooks = cloudDeletionTestHooks {
                try await hooks.purge(target)
                return
            }
        #endif
        try await persistence.purgeCloudDeletionTarget(target)
    }

    private func observeCloudDeletionCancellation(
        _ target: DiaryDeletionJournal.Target
    ) async throws -> DiaryDeletionJournal.TargetObservation {
        #if DEBUG
            if let hooks = cloudDeletionTestHooks {
                return try await hooks.cancellation(target)
            }
        #endif
        return try await persistence.observeCloudDeletionCancellation(target)
    }

    private enum CloudBarrierCheck {
        case installed, notApplied, abandoned
    }

    private func cloudBarrierStatus(
        _ target: DiaryDeletionJournal.Target, owner: CloudDiaryRemovalIdentity
    ) async throws -> CloudBarrierCheck {
        #if DEBUG
            if let hooks = cloudDeletionTestHooks {
                return try await cloudBarrierCheck(hooks.healthStatus(target))
            }
        #endif
        let context = try cloudDeletionContext(target, owner: owner)
        guard let mode = target.healthMode, let version = target.healthVersion, let revision = target.healthRevision
        else { throw Persistence.Failure.diaryChanged }
        let status: HealthDiaryDeletionStatus
        if mode == .accessOnly {
            let result = try await healthSync.accessOnlyDeletionStatus(
                context, operationID: target.id, revision: revision, riskAccepted: target.healthRiskAccepted
            ) { try self.validateDeletionIdentity(owner) }
            if result.status == .pending {
                let (expected, overflow) = revision.addingReportingOverflow(1)
                guard !overflow, result.revision == expected else { throw Persistence.Failure.diaryChanged }
            }
            status = result.status
        } else {
            guard let fingerprint = target.healthKeyFingerprint else { throw Persistence.Failure.diaryChanged }
            let intent = HealthDeletionStatusIntent(
                operationID: target.id, mode: mode, version: version, revision: revision, keyFingerprint: fingerprint
            )
            switch try await healthSync.diaryDeletionStatus(context, intent: intent, validate: {
                try self.validateDeletionIdentity(owner)
            }) {
            case let .status(value): status = value.status
            case .missingKey, .keyReadFailed, .changed: throw Persistence.Failure.diaryChanged
            }
        }
        return try cloudBarrierCheck(status)
    }

    private func cloudBarrierCheck(_ status: HealthDiaryDeletionStatus) throws -> CloudBarrierCheck {
        switch status {
        case .pending: .installed
        case .notApplied: .notApplied
        case .abandoned: .abandoned
        case .cancelled, .committed, .unknown: throw Persistence.Failure.diaryChanged
        }
    }

    private func changeCloudHealthIntent(
        _ target: DiaryDeletionJournal.Target, owner: CloudDiaryRemovalIdentity, abandon: Bool
    ) async throws {
        #if DEBUG
            if let hooks = cloudDeletionTestHooks {
                if abandon {
                    try await hooks.healthAbandon(target)
                } else {
                    try await hooks.healthPrepare(target)
                }
                return
            }
        #endif
        let context = try cloudDeletionContext(target, owner: owner)
        guard let mode = target.healthMode, let version = target.healthVersion, let revision = target.healthRevision
        else { throw Persistence.Failure.diaryChanged }
        let command: HealthDeletionCommand = abandon
            ? .abandon(operationID: target.id, mode: mode, version: version, revision: revision)
            : .prepare(operationID: target.id, mode: mode, version: version, revision: revision)
        let result: HealthDeletionBarrierResult
        if mode == .accessOnly {
            result = try await healthSync.changeAccessOnlyDeletionBarrier(
                context, command: command, riskAccepted: target.healthRiskAccepted
            ) { try self.validateDeletionIdentity(owner) }
        } else {
            guard let suffix = target.healthKeySuffix, let fingerprint = target.healthKeyFingerprint
            else { throw Persistence.Failure.diaryChanged }
            result = try await healthSync.changeDiaryDeletionBarrier(
                context, command: command, keySuffix: suffix, keyFingerprint: fingerprint
            ) { try self.validateDeletionIdentity(owner) }
        }
        guard case .applied = result else { throw Persistence.Failure.diaryChanged }
    }

    private func pinCloudHealthKey(
        _ target: DiaryDeletionJournal.Target, owner: CloudDiaryRemovalIdentity
    ) throws {
        #if DEBUG
            if cloudDeletionTestHooks != nil {
                return
            }
        #endif
        guard target.healthMode != .accessOnly else { return }
        guard let mode = target.healthMode, let version = target.healthVersion, let revision = target.healthRevision,
              let suffix = target.healthKeySuffix, let fingerprint = target.healthKeyFingerprint
        else { throw Persistence.Failure.diaryChanged }
        let intent = HealthDeletionStatusIntent(
            operationID: target.id, mode: mode, version: version, revision: revision, keyFingerprint: fingerprint
        )
        try healthSync.pinDiaryDeletionKey(cloudDeletionContext(target, owner: owner), intent: intent, suffix: suffix)
    }

    private func advanceCloudHealth(
        _ targetID: UUID, journal: inout DiaryDeletionJournal, owner: CloudDiaryRemovalIdentity
    ) async throws {
        guard var target = journal.targets.first(where: { $0.id == targetID }) else {
            throw Persistence.Failure.diaryChanged
        }
        if target.health == .notRequired || target.health == .completed {
            return
        }
        if target.health == .pending {
            do {
                guard try await observeCloudDeletionTarget(target) == .sameTargetPresent
                else { throw Persistence.Failure.diaryChanged }
                try validateDeletionIdentity(owner)
                try pinCloudHealthKey(target, owner: owner)
            } catch HealthSyncError.stale, Persistence.Failure.diaryChanged {
                let observation = try await observeCloudDeletionCancellation(target)
                try validateDeletionIdentity(owner)
                var next = journal
                try next.cancelUnstarted(targetID, observation: observation, actor: owner.identity)
                try diaryDeletionJournal.save(next, expecting: journal)
                journal = next
                return
            }
            var next = journal
            try next.beginHealth(targetID, actor: owner.identity)
            try diaryDeletionJournal.save(next, expecting: journal)
            journal = next
            guard let updated = journal.targets.first(where: { $0.id == targetID }) else {
                throw Persistence.Failure.diaryChanged
            }
            target = updated
            try await changeCloudHealthIntent(target, owner: owner, abandon: false)
        } else {
            guard target.health == .inFlight else { throw Persistence.Failure.diaryChanged }
            let status = try await cloudBarrierStatus(target, owner: owner)
            if status != .installed {
                // A read alone cannot exclude a delayed prepare. Retire this
                // intent instead of silently retrying a stale confirmation.
                let observation = try await observeCloudDeletionCancellation(target)
                guard observation == .sameTargetPresent else { throw Persistence.Failure.diaryChanged }
                try validateDeletionIdentity(owner)
                if status == .notApplied {
                    try await changeCloudHealthIntent(target, owner: owner, abandon: true)
                    try validateDeletionIdentity(owner)
                }
                var next = journal
                try next.abandonRejectedHealth(
                    targetID, barrier: .notApplied, target: observation, actor: owner.identity
                )
                try diaryDeletionJournal.save(next, expecting: journal)
                journal = next
                return
            }
        }
        try validateDeletionIdentity(owner)
        var next = journal
        try next.resolveHealth(targetID, observation: .installed, actor: owner.identity)
        try diaryDeletionJournal.save(next, expecting: journal)
        journal = next
    }

    private func advanceCloudTarget(
        _ targetID: UUID, journal: inout DiaryDeletionJournal, owner: CloudDiaryRemovalIdentity
    ) async throws {
        guard let target = journal.targets.first(where: { $0.id == targetID }) else {
            throw Persistence.Failure.diaryChanged
        }
        if target.scope == .privateCloudRoot {
            try await advanceCloudPrivateRoot(target, journal: &journal, owner: owner)
            return
        }
        if target.phase == .prepared {
            try await submitCloudTarget(targetID, journal: &journal, owner: owner)
        }
        guard let current = journal.targets.first(where: { $0.id == targetID }) else {
            throw Persistence.Failure.diaryChanged
        }
        guard current.phase == .inFlight else { return }
        // A still-present zone cannot prove that an earlier purge stopped.
        guard try await observeCloudDeletionTarget(current) == .targetAbsent
        else { throw Persistence.Failure.diaryChanged }
        try validateDeletionIdentity(owner)
        var next = journal
        try next.resolve(targetID, observation: .targetAbsent, actor: owner.identity)
        try diaryDeletionJournal.save(next, expecting: journal)
        journal = next
    }

    private func submitCloudTarget(
        _ targetID: UUID, journal: inout DiaryDeletionJournal, owner: CloudDiaryRemovalIdentity
    ) async throws {
        guard let original = journal.targets.first(where: { $0.id == targetID }) else {
            throw Persistence.Failure.diaryChanged
        }
        // A failed version check says nothing about an earlier Health request:
        // it may already have installed a barrier before its ACK was lost.
        try await verifyCloudHealthDeletionProtocol(original, owner: owner)
        try await advanceCloudHealth(targetID, journal: &journal, owner: owner)
        guard journal.targets.first(where: { $0.id == targetID })?.phase == .prepared else { return }
        do {
            try await verifyCloudDeletionRelay(owner, target: original)
            // Leave the journal prepared across all network preflight waits.
            // Only the actual purge can have an indeterminate outcome.
            guard try await observeCloudDeletionTarget(original) == .sameTargetPresent
            else { throw Persistence.Failure.diaryChanged }
            try validateDeletionIdentity(owner)
        } catch {
            try await rejectUnsentCloudTarget(targetID, journal: &journal, owner: owner)
            if journal.targets.first(where: { $0.id == targetID })?.phase == .confirmed {
                return
            }
            throw error
        }
        guard let target = journal.targets.first(where: { $0.id == targetID }) else {
            throw Persistence.Failure.diaryChanged
        }
        var next = journal
        try next.begin(targetID, actor: owner.identity)
        try diaryDeletionJournal.save(next, expecting: journal)
        journal = next
        do {
            try await purgeCloudDeletionTarget(target)
        } catch let notSent as Persistence.CloudDeletionNotSent {
            try await rejectUnsentCloudTarget(targetID, journal: &journal, owner: owner)
            if journal.targets.first(where: { $0.id == targetID })?.phase == .confirmed {
                return
            }
            throw notSent.underlying
        }
        try validateDeletionIdentity(owner)
    }

    private func rejectUnsentCloudTarget(
        _ targetID: UUID, journal: inout DiaryDeletionJournal, owner: CloudDiaryRemovalIdentity
    ) async throws {
        try validateDeletionIdentity(owner)
        var rejected = journal
        try rejected.markNotSent(targetID, actor: owner.identity)
        try diaryDeletionJournal.save(rejected, expecting: journal)
        journal = rejected
        try await resolveUnsentCloudTarget(targetID, journal: &journal, owner: owner)
    }

    private func resolveUnsentCloudTarget(
        _ targetID: UUID, journal: inout DiaryDeletionJournal, owner: CloudDiaryRemovalIdentity
    ) async throws {
        guard let target = journal.targets.first(where: { $0.id == targetID }), target.phase == .rejected
        else { throw Persistence.Failure.diaryChanged }
        let observation = try await observeCloudDeletionCancellation(target)
        try validateDeletionIdentity(owner)
        var next = journal
        switch observation {
        case .targetAbsent:
            try next.resolve(targetID, observation: .targetAbsent, actor: owner.identity)
        case .sameTargetPresent:
            if target.health == .completed {
                try next.beginCancellation(targetID, observation: observation, actor: owner.identity)
            } else {
                try next.cancelUnstarted(targetID, observation: observation, actor: owner.identity)
            }
        case .definitivelyNotApplied:
            throw Persistence.Failure.diaryChanged
        }
        try diaryDeletionJournal.save(next, expecting: journal)
        journal = next
        try await finishCloudHealth(targetID, journal: &journal, owner: owner)
    }

    private func advanceCloudPrivateRoot(
        _ target: DiaryDeletionJournal.Target, journal: inout DiaryDeletionJournal, owner: CloudDiaryRemovalIdentity
    ) async throws {
        try validateDeletionIdentity(owner)
        if target.phase == .prepared {
            let local = try persistence.observeCloudPrivateRootDeletionTarget(target)
            let remoteExists = try await persistence.observeCloudPrivateRootRemote(target)
            try validateDeletionIdentity(owner)
            guard try persistence.observeCloudPrivateRootDeletionTarget(target) == local
            else { throw Persistence.Failure.diaryChanged }
            guard (local == .sameTargetPresent && remoteExists) || (local == .targetAbsent && !remoteExists)
            else { throw Persistence.Failure.diarySyncPending }
            var next = journal
            try next.begin(target.id, actor: owner.identity)
            try diaryDeletionJournal.save(next, expecting: journal)
            journal = next
        }
        guard let current = journal.targets.first(where: { $0.id == target.id }), current.phase == .inFlight
        else { return }
        if try persistence.observeCloudPrivateRootDeletionTarget(current) == .sameTargetPresent {
            try persistence.removeCloudPrivateRootDeletionTarget(current)
        }
        guard try await !persistence.observeCloudPrivateRootRemote(current)
        else { throw Persistence.Failure.diarySyncPending }
        try validateDeletionIdentity(owner)
        guard try persistence.observeCloudPrivateRootDeletionTarget(current) == .targetAbsent
        else { throw Persistence.Failure.diaryChanged }
        var next = journal
        try next.resolve(target.id, observation: .targetAbsent, actor: owner.identity)
        try diaryDeletionJournal.save(next, expecting: journal)
        journal = next
    }

    private func verifyCloudDeletionRelay(
        _ owner: CloudDiaryRemovalIdentity, target: DiaryDeletionJournal.Target
    ) async throws {
        #if DEBUG
            if cloudDeletionTestHooks != nil {
                try validateDeletionIdentity(owner)
                return
            }
        #endif
        guard let client = PartnerPushClient.shared, let endpoint = PartnerPushConfiguration.current?.endpoint,
              target.relayRegistration.map({ $0.endpoint == endpoint }) != false,
              target.rosterEndpoint.map({ $0 == endpoint }) != false else { throw Persistence.Failure.diaryChanged }
        try await client.verifyDeletionProtocol()
        try validateDeletionIdentity(owner)
    }

    private func verifyCloudHealthDeletionProtocol(
        _ target: DiaryDeletionJournal.Target, owner: CloudDiaryRemovalIdentity
    ) async throws {
        guard target.health != .notRequired else { return }
        #if DEBUG
            if let hooks = cloudDeletionTestHooks {
                try await hooks.healthProtocol(target)
                try validateDeletionIdentity(owner)
                return
            }
        #endif
        try await HealthSyncTransport(context: cloudDeletionContext(target, owner: owner)).verifyDeletionProtocol()
        try validateDeletionIdentity(owner)
    }

    private func resolveCloudHealth(
        _ target: DiaryDeletionJournal.Target, owner: CloudDiaryRemovalIdentity, commit: Bool
    ) async throws {
        #if DEBUG
            if let hooks = cloudDeletionTestHooks {
                try await hooks.healthResolve(target, commit)
                return
            }
        #endif
        let context = try cloudDeletionContext(target, owner: owner)
        let command = HealthDeletionCommand.resolve(operationID: target.id, commit: commit)
        let result: HealthDeletionBarrierResult
        if target.healthMode == .accessOnly {
            result = try await healthSync.changeAccessOnlyDeletionBarrier(
                context, command: command, riskAccepted: target.healthRiskAccepted
            ) { try self.validateDeletionIdentity(owner) }
        } else {
            guard let suffix = target.healthKeySuffix, let fingerprint = target.healthKeyFingerprint
            else { throw Persistence.Failure.diaryChanged }
            result = try await healthSync.changeDiaryDeletionBarrier(
                context, command: command, keySuffix: suffix, keyFingerprint: fingerprint
            ) { try self.validateDeletionIdentity(owner) }
        }
        guard case .applied = result else { throw Persistence.Failure.diaryChanged }
    }

    private func cloudCancellationCompleted(
        _ target: DiaryDeletionJournal.Target, owner: CloudDiaryRemovalIdentity
    ) async throws -> Bool {
        #if DEBUG
            if let hooks = cloudDeletionTestHooks {
                return try await hooks.cancellationCompleted(target)
            }
        #endif
        let context = try cloudDeletionContext(target, owner: owner)
        guard let mode = target.healthMode, let version = target.healthVersion, let revision = target.healthRevision
        else { throw Persistence.Failure.diaryChanged }
        let status: HealthDeletionRemoteStatus
        if mode == .accessOnly {
            status = try await healthSync.accessOnlyDeletionStatus(
                context, operationID: target.id, revision: revision, riskAccepted: target.healthRiskAccepted
            ) { try self.validateDeletionIdentity(owner) }
        } else {
            guard let fingerprint = target.healthKeyFingerprint else { throw Persistence.Failure.diaryChanged }
            let intent = HealthDeletionStatusIntent(
                operationID: target.id, mode: mode, version: version, revision: revision, keyFingerprint: fingerprint
            )
            switch try await healthSync.diaryDeletionStatus(context, intent: intent, validate: {
                try self.validateDeletionIdentity(owner)
            }) {
            case let .status(value): status = value
            case .missingKey, .keyReadFailed, .changed: throw Persistence.Failure.diaryChanged
            }
        }
        switch status.status {
        case .cancelled: return true
        case .pending: return false
        case .notApplied, .abandoned, .committed, .unknown: throw Persistence.Failure.diaryChanged
        }
    }

    private func finishCloudHealth(
        _ targetID: UUID, journal: inout DiaryDeletionJournal, owner: CloudDiaryRemovalIdentity
    ) async throws {
        guard var target = journal.targets.first(where: { $0.id == targetID }) else {
            throw Persistence.Failure.diaryChanged
        }
        if target.phase == .cancelling {
            try await verifyCloudHealthDeletionProtocol(target, owner: owner)
            // The server expired the old roster in the cancellation transaction.
            // A receipt closes this operation even if the share has since gone.
            if try await !cloudCancellationCompleted(target, owner: owner) {
                guard try await observeCloudDeletionCancellation(target) == .sameTargetPresent
                else { throw Persistence.Failure.diaryChanged }
                try validateDeletionIdentity(owner)
                try await resolveCloudHealth(target, owner: owner, commit: false)
            }
            try validateDeletionIdentity(owner)
            var next = journal
            try next.completeCancellation(targetID, actor: owner.identity)
            try diaryDeletionJournal.save(next, expecting: journal)
            journal = next
            guard let updated = journal.targets.first(where: { $0.id == targetID }) else {
                throw Persistence.Failure.diaryChanged
            }
            target = updated
        } else if target.phase == .confirmed, target.healthFinal == .pending || target.healthFinal == .inFlight {
            if target.healthFinal == .pending {
                var next = journal
                try next.beginHealthFinal(targetID, actor: owner.identity)
                try diaryDeletionJournal.save(next, expecting: journal)
                journal = next
            }
            try await resolveCloudHealth(target, owner: owner, commit: true)
            try validateDeletionIdentity(owner)
            var next = journal
            try next.completeHealthFinal(targetID, actor: owner.identity)
            try diaryDeletionJournal.save(next, expecting: journal)
            journal = next
            guard let updated = journal.targets.first(where: { $0.id == targetID }) else {
                throw Persistence.Failure.diaryChanged
            }
            target = updated
        }
        if target.healthKeyCleanup == .pending, target.healthFinal == .completed {
            try healthSync.removeDiaryDeletionKey(cloudDeletionContext(target, owner: owner), operationID: target.id)
            var next = journal
            try next.completeHealthKeyCleanup(targetID, actor: owner.identity)
            try diaryDeletionJournal.save(next, expecting: journal)
            journal = next
        }
    }

    private func finishCloudRelay(
        _ targetID: UUID, journal: inout DiaryDeletionJournal, owner: CloudDiaryRemovalIdentity
    ) async throws {
        guard let target = journal.targets.first(where: { $0.id == targetID }), target.phase == .confirmed,
              let diary = target.externalDiary else { throw Persistence.Failure.diaryChanged }
        if target.roster == .pending {
            try await publishCloudDeletionRoster(target, diary: diary, owner: owner)
            try validateDeletionIdentity(owner)
            var next = journal
            try next.completeRoster(targetID, actor: owner.identity)
            try diaryDeletionJournal.save(next, expecting: journal)
            journal = next
        }
        if target.relay == .pending {
            let outcome = try await retireCloudDeletionRegistration(target, diary: diary, owner: owner)
            try validateDeletionIdentity(owner)
            var next = journal
            try next.completeRelay(targetID, actor: owner.identity, outcome: outcome)
            try diaryDeletionJournal.save(next, expecting: journal)
            journal = next
        }
    }

    /// Also run on restart for an already complete target: the process can
    /// stop between saving the journal and releasing the worker's receipt.
    private func acknowledgeCloudRegistration(
        _ target: DiaryDeletionJournal.Target, owner: CloudDiaryRemovalIdentity
    ) async throws {
        guard let outcome = target.registrationOutcome else { return }
        #if DEBUG
            if cloudDeletionTestHooks != nil {
                return
            }
        #endif
        guard let client = PartnerPushClient.shared, let diary = target.externalDiary,
              let registration = target.relayRegistration else { throw Persistence.Failure.diaryChanged }
        try validateDeletionIdentity(owner)
        try await client.acknowledgeDeletionRegistration(
            for: diary, account: owner.identity.account, captured: registration, outcome: outcome
        )
        try validateDeletionIdentity(owner)
    }

    private func publishCloudDeletionRoster(
        _ target: DiaryDeletionJournal.Target, diary: PartnerPushDiary, owner: CloudDiaryRemovalIdentity
    ) async throws {
        #if DEBUG
            if let hooks = cloudDeletionTestHooks {
                try await hooks.roster(target)
                return
            }
        #endif
        guard let client = PartnerPushClient.shared, let issuedAt = target.rosterIssuedAt,
              let endpoint = target.rosterEndpoint else { throw Persistence.Failure.diaryChanged }
        try await client.completeDeletionRoster(
            for: diary, account: owner.identity.account, issuedAt: issuedAt, endpoint: endpoint
        )
    }

    private func retireCloudDeletionRegistration(
        _ target: DiaryDeletionJournal.Target, diary: PartnerPushDiary, owner: CloudDiaryRemovalIdentity
    ) async throws -> PartnerPushWorker.DeletionRegistrationOutcome {
        #if DEBUG
            if let hooks = cloudDeletionTestHooks {
                return try await hooks.relay(target)
            }
        #endif
        guard let client = PartnerPushClient.shared, let registration = target.relayRegistration
        else { throw Persistence.Failure.diaryChanged }
        return try await client.completeDeletionRegistration(
            for: diary, account: owner.identity.account, captured: registration
        )
    }

    private enum CloudLocalCleanupError: Error {
        case replacement
    }

    private func finishCloudLocalCleanup(
        _ targetID: UUID, journal: inout DiaryDeletionJournal, owner: CloudDiaryRemovalIdentity
    ) async throws {
        guard let target = journal.targets.first(where: { $0.id == targetID }), target.phase == .confirmed,
              let diaryID = target.diaryID else { throw Persistence.Failure.diaryChanged }
        guard target.localHealthCleanup != .completed && target.localHealthCleanup != .notApplied else { return }
        let replacement = try cloudDeletionHasReplacement(target)
        let profileConflict = try await cloudAutoExportProfileConflicts(target)
        if replacement || profileConflict {
            try await preserveCloudLocalData(targetID, journal: &journal, owner: owner)
            return
        }
        try validateDeletionIdentity(owner)
        if try cloudDeletionHasReplacement(target) {
            try await preserveCloudLocalData(targetID, journal: &journal, owner: owner)
            return
        }
        removeCloudLocalProjections(target, diaryID: diaryID, owner: owner)
        guard target.localHealthCleanup == .pending else { return }
        if try await !purgeCloudLocalHealth(target, diaryID: diaryID, owner: owner) {
            try await preserveCloudLocalData(targetID, journal: &journal, owner: owner)
            return
        }
        try validateDeletionIdentity(owner)
        if try cloudDeletionHasReplacement(target) {
            try await preserveCloudLocalData(targetID, journal: &journal, owner: owner)
            return
        }
        if try await !removeCloudAutoExportProfile(target, diaryID: diaryID, owner: owner) {
            try await preserveCloudLocalData(targetID, journal: &journal, owner: owner)
            return
        }
        try validateDeletionIdentity(owner)
        if try cloudDeletionHasReplacement(target) {
            try await preserveCloudLocalData(targetID, journal: &journal, owner: owner)
            return
        }
        var next = journal
        try next.completeLocalHealthCleanup(targetID, actor: owner.identity)
        try diaryDeletionJournal.save(next, expecting: journal)
        journal = next
    }

    private func removeCloudLocalProjections(
        _ target: DiaryDeletionJournal.Target, diaryID: UUID, owner: CloudDiaryRemovalIdentity
    ) {
        persistence.forgetConfirmedDeletedDiary(diaryID)
        if ready {
            commitRemovedDiaries([diaryID])
        } else {
            careObservationPreferencesByBaby.removeValue(forKey: diaryID)
            saveCareObservationPreferences()
        }
        if target.scope == .sharedCloud, storesPreferences {
            let viewer = MilestoneViewerID(rawValue: "icloud:\(owner.identity.account)")
            MilestonePostcardDraft.removeDrafts(for: diaryID, viewer: viewer)
            MilestonePhotoOverrideStore.removeOverrides(for: diaryID, viewer: viewer)
        } else {
            removeMilestonePostcardDrafts(for: [diaryID])
        }
    }

    private func purgeCloudLocalHealth(
        _ target: DiaryDeletionJournal.Target, diaryID: UUID, owner: CloudDiaryRemovalIdentity
    ) async throws -> Bool {
        let unbound: Set<UUID> = target.cleanUnboundLocalHealth ? [diaryID] : []
        do {
            let result = try await health.purge(
                [diaryID], scopes: Set(target.localHealthScopes), unboundLocalDiaries: unbound,
                expectedRoot: target.rootURI,
                validate: {
                    try self.validateDeletionIdentity(owner)
                    if try self.cloudDeletionHasReplacement(target) {
                        throw CloudLocalCleanupError.replacement
                    }
                }
            )
            return !result.preserved.contains(diaryID)
        } catch CloudLocalCleanupError.replacement {
            return false
        }
    }

    private func removeCloudAutoExportProfile(
        _ target: DiaryDeletionJournal.Target, diaryID: UUID, owner: CloudDiaryRemovalIdentity
    ) async throws -> Bool {
        guard storesPreferences, let uri = target.rootURI else { return true }
        do {
            try await DiaryAutoExportRuntime.shared.service.removeProfile(
                diaryID: diaryID, expectedRecordURI: uri, scope: target.autoExportScope,
                revision: target.autoExportRevision
            )
            return true
        } catch DiaryAutoExportError.diaryUnavailable {
            try validateDeletionIdentity(owner)
            return false
        }
    }

    private func cloudDeletionHasReplacement(_ target: DiaryDeletionJournal.Target) throws -> Bool {
        guard target.rootURI != nil else {
            #if DEBUG
                if cloudDeletionTestHooks != nil {
                    return false
                }
            #endif
            throw Persistence.Failure.diaryChanged
        }
        return try persistence.cloudDeletionHasReplacement(target)
    }

    private func cloudAutoExportProfileConflicts(_ target: DiaryDeletionJournal.Target) async throws -> Bool {
        guard storesPreferences else { return false }
        guard let id = target.diaryID, let uri = target.rootURI else { throw Persistence.Failure.diaryChanged }
        return try await DiaryAutoExportRuntime.shared.service.hasConflictingProfile(
            diaryID: id, expectedRecordURI: uri, scope: target.autoExportScope, revision: target.autoExportRevision
        )
    }

    private func preserveCloudLocalData(
        _ targetID: UUID, journal: inout DiaryDeletionJournal, owner: CloudDiaryRemovalIdentity
    ) async throws {
        guard let target = journal.targets.first(where: { $0.id == targetID }), let diaryID = target.diaryID
        else { throw Persistence.Failure.diaryChanged }
        // The marker must survive a crash before the journal is removed.
        // Until it is durable, the existing journal keeps the UUID blocked.
        try await health.preserveAmbiguousDiary(diaryID)
        try validateDeletionIdentity(owner)
        var next = journal
        try next.preserveReplacementLocalData(targetID, actor: owner.identity)
        try diaryDeletionJournal.save(next, expecting: journal)
        journal = next
    }

    private func runCloudDiaryDeletion(
        _ initial: DiaryDeletionJournal, owner: CloudDiaryRemovalIdentity
    ) async throws {
        guard initial.identity == owner.identity else { throw Persistence.Failure.diaryChanged }
        await stopCloudAutoExport(initial.targets)
        var journal = initial
        for targetID in journal.targets.map(\.id) {
            try await runCloudDeletionTarget(targetID, journal: &journal, owner: owner)
            if let saved = journal.targets.first(where: { $0.id == targetID }) {
                try await acknowledgeCloudRegistration(saved, owner: owner)
            }
        }
        var partial = journal.targets.contains {
            $0.phase == .cancelled || $0.localHealthCleanup == .notApplied
        }
        if journal.fullReset, !partial, journal.targets.allSatisfy({
            $0.phase == .confirmed && $0.localHealthCleanup != .notApplied
        }) {
            if try await cloudResetIsComplete(owner) {
                familyRosterCache?.replace(with: nil)
                cancelInvitation()
            } else {
                partial = true
            }
        }
        try diaryDeletionJournal.removeCompleted(journal)
        pendingDiaryDeletion = false
        scheduleHealthRevocationCleanup()
        // A final roster stops the family, but unregister acknowledges only
        // this installation's cards. No operation here closes the guests' cards.
        let unconfirmed = journal.targets.contains {
            $0.roster == .completed || $0.relay == .expired || $0.relay == .fenced
        }
        guard partial || unconfirmed else { return }
        // A cancelled or newly discovered diary may still deliver notifications.
        let failure: Persistence.Failure = partial ? .diaryDeletionPartial : .diaryDeletionCardsUnconfirmed
        if ready {
            throw failure
        }
        errorMessage = failure.localizedDescription
    }

    private func runCloudDeletionTarget(
        _ targetID: UUID, journal: inout DiaryDeletionJournal, owner: CloudDiaryRemovalIdentity
    ) async throws {
        try validateDeletionIdentity(owner)
        guard let target = journal.targets.first(where: { $0.id == targetID }),
              let diaryID = target.diaryID else { throw Persistence.Failure.diaryChanged }
        if target.isComplete {
            return
        }
        if target.phase == .rejected {
            try await resolveUnsentCloudTarget(targetID, journal: &journal, owner: owner)
        } else if target.phase != .cancelled, target.phase != .cancelling {
            if try !cloudDeletionHasReplacement(target) {
                try await stopAutoExportForRemoval(.one(diaryID, invited: target.scope == .sharedCloud))
            }
            try validateDeletionIdentity(owner)
            try await advanceCloudTarget(targetID, journal: &journal, owner: owner)
        }
        try await finishCloudHealth(targetID, journal: &journal, owner: owner)
        guard let current = journal.targets.first(where: { $0.id == targetID }) else {
            throw Persistence.Failure.diaryChanged
        }
        if current.phase == .confirmed {
            if current.scope != .privateCloudRoot {
                try await finishCloudRelay(targetID, journal: &journal, owner: owner)
            }
            try await finishCloudLocalCleanup(targetID, journal: &journal, owner: owner)
        }
    }

    private func cloudResetIsComplete(_ owner: CloudDiaryRemovalIdentity) async throws -> Bool {
        #if DEBUG
            if let hooks = cloudDeletionTestHooks {
                return try await hooks.resetComplete()
            }
        #endif
        try validateDeletionIdentity(owner)
        guard try persistence.babies().isEmpty else { return false }
        let remaining = try await persistence.cloudDeletionZones()
        try validateDeletionIdentity(owner)
        return try remaining.zones.isEmpty && remaining.privateRoots.isEmpty && persistence.babies().isEmpty
    }

    #if DEBUG
        func runCloudDiaryDeletionForTesting(
            _ journal: DiaryDeletionJournal, owner: CloudDiaryRemovalIdentity, create: Bool
        ) async throws {
            let blockedExports = blockCloudAutoExport(journal.targets)
            defer { unblockCloudAutoExportIfFinished(blockedExports) }
            if create {
                try diaryDeletionJournal.create(journal)
            }
            pendingDiaryDeletion = true
            try await runCloudDiaryDeletion(journal, owner: owner)
        }
    #endif

    func removeDiaries(_ removal: DiaryRemoval) async throws {
        appReview.cancelScheduledRequest()
        // Cloud removal must go through the preview and exact durable intent;
        // this entry point remains only for local diaries.
        guard canChangeCloudMode, !persistence.cloudEnabled, persistence.cloudStartupError == nil,
              !removal.isInvitedOne || verifiedCloudMilestoneViewer != nil
        else {
            throw Persistence.Failure.diaryChanged
        }
        diaryRemovalInProgress = true
        let localIDs: Set<UUID> = switch removal {
        case let .one(id, _): [id]
        case .all: Set(babies.map(\.id))
        }
        if storesPreferences {
            DiaryAutoExportRuntime.shared.service.blockDeletionTargets(localIDs.map { (id: $0, uri: nil) })
        }
        bindHealth()
        scheduleMilestoneRefresh(.access)
        defer {
            unblockCloudAutoExportIfFinished(localIDs)
            diaryRemovalInProgress = false
            bindHealth()
            scheduleMilestoneRefresh(.access)
            refreshWidgetSnapshot()
            scheduleRefresh()
            if cloudRequested != persistence.cloudEnabled {
                scheduleCloudSwitch()
            }
        }
        await milestoneLifecycle?.suspend()
        try await removeLocalDiaries(removal)
    }

    /// Local deletion uses the same durable per-target intent as cloud
    /// deletion. Each exact root and its Health scopes survive interruption.
    private func removeLocalDiaries(_ removal: DiaryRemoval) async throws {
        guard persistence.confirmedStoreOwnership?.scope == .local,
              !removal.isFullReset || accessBlockedDiaryIDs.isEmpty else { throw Persistence.Failure.diaryChanged }
        let ids: Set<UUID>
        switch removal {
        case let .one(id, invited):
            guard !invited else { throw Persistence.Failure.cloudDisabled }
            ids = [id]
        case .all:
            ids = Set(babies.map(\.id))
        }
        guard !ids.isEmpty, !ids.contains(where: { persistence.isInvitedDiary(id: $0) })
        else { throw Persistence.Failure.diaryChanged }
        let scopes = healthPurgeScopes(shared: false)
        var targets: [DiaryDeletionJournal.Target] = []
        for id in ids.sorted(by: { $0.uuidString < $1.uuidString }) {
            let target = try persistence.localDeletionTarget(id: id, healthScopes: scopes)
            try await targets.append(localDeletionTargetWithAutoExport(target))
        }
        let journal = try DiaryDeletionJournal(identity: nil, fullReset: removal.isFullReset, targets: targets)
        pendingDiaryDeletion = true
        do {
            try diaryDeletionJournal.create(journal)
        } catch {
            pendingDiaryDeletion = diaryDeletionJournal.hasPendingFile
            throw error
        }
        try await runLocalDiaryDeletion(journal, recovering: false)
    }

    /// An in-flight synchronous local transaction cannot still be executing
    /// after a process restart. A present exact root then permits a retry;
    /// an absent root proves the local deletion committed.
    private func resumeLocalDiaryDeletion(_ journal: DiaryDeletionJournal) async throws {
        let blockedExports = blockCloudAutoExport(journal.targets)
        defer { unblockCloudAutoExportIfFinished(blockedExports) }
        guard journal.identity == nil, journal.targets.allSatisfy({ $0.scope == .local }),
              !persistence.cloudEnabled, persistence.confirmedStoreOwnership?.scope == .local
        else { throw Persistence.Failure.diaryChanged }
        try await runLocalDiaryDeletion(journal, recovering: true)
    }

    private func runLocalDiaryDeletion(_ initial: DiaryDeletionJournal, recovering: Bool) async throws {
        let generation = persistence.generation
        let accountToken = persistence.authorBackfillAccountToken
        var journal = initial
        for targetID in journal.targets.map(\.id) {
            try requireCurrentStore(generation: generation)
            guard accountToken == persistence.authorBackfillAccountToken,
                  let target = journal.targets.first(where: { $0.id == targetID }),
                  let diaryID = target.diaryID else { throw Persistence.Failure.diaryChanged }
            try await stopAutoExportForRemoval(.one(diaryID, invited: false))
            try requireCurrentStore(generation: generation)
            guard accountToken == persistence.authorBackfillAccountToken else { throw Persistence.Failure.diaryChanged }
            try advanceLocalDeletion(target, in: &journal, recovering: recovering)
            try await finishLocalDeletion(
                targetID, diaryID: diaryID, journal: &journal, generation: generation, accountToken: accountToken
            )
        }
        let partial = journal.targets.contains { $0.localHealthCleanup == .notApplied }
        if journal.fullReset, !partial {
            familyRosterCache?.replace(with: nil)
            careObservationPreferencesByBaby.removeAll()
            saveCareObservationPreferences()
            cancelInvitation()
            try requireCurrentStore(generation: generation)
            guard accountToken == persistence.authorBackfillAccountToken else { throw Persistence.Failure.diaryChanged }
        }
        try diaryDeletionJournal.removeCompleted(journal)
        pendingDiaryDeletion = false
        scheduleHealthRevocationCleanup()
        if partial {
            if !ready {
                errorMessage = String(localized: "Удаление завершено частично. Проверьте оставшиеся данные.")
                return
            }
            throw Persistence.Failure.diaryDeletionPartial
        }
    }

    private func advanceLocalDeletion(
        _ target: DiaryDeletionJournal.Target, in journal: inout DiaryDeletionJournal, recovering: Bool
    ) throws {
        if target.phase == .inFlight {
            let observed = try persistence.observeLocalDeletionTarget(target)
            var next = journal
            switch observed {
            case .targetAbsent:
                try next.resolve(target.id, observation: .targetAbsent, actor: nil)
            case .sameTargetPresent:
                guard recovering else { throw Persistence.Failure.diaryChanged }
                try next.resolve(target.id, observation: .definitivelyNotApplied, actor: nil)
            case .definitivelyNotApplied:
                throw Persistence.Failure.diaryChanged
            }
            try diaryDeletionJournal.save(next, expecting: journal)
            journal = next
        }
        guard let current = journal.targets.first(where: { $0.id == target.id }), current.phase == .prepared else {
            return
        }
        var next = journal
        try next.begin(target.id, actor: nil)
        try diaryDeletionJournal.save(next, expecting: journal)
        journal = next
        switch try persistence.observeLocalDeletionTarget(current) {
        case .sameTargetPresent:
            try persistence.removeLocalDeletionTarget(current)
            #if DEBUG
                try afterLocalDiaryDeletion?()
            #endif
        case .targetAbsent:
            break
        case .definitivelyNotApplied:
            throw Persistence.Failure.diaryChanged
        }
        next = journal
        try next.resolve(target.id, observation: .targetAbsent, actor: nil)
        try diaryDeletionJournal.save(next, expecting: journal)
        journal = next
    }

    private func finishLocalDeletion(
        _ targetID: UUID, diaryID: UUID, journal: inout DiaryDeletionJournal, generation: UUID, accountToken: UUID
    ) async throws {
        guard let current = journal.targets.first(where: { $0.id == targetID }), current.phase == .confirmed
        else { throw Persistence.Failure.diaryChanged }
        if ready {
            commitRemovedDiaries([diaryID])
        }
        removeMilestonePostcardDrafts(for: [diaryID])
        guard current.localHealthCleanup == .pending else { return }
        if try await cloudAutoExportProfileConflicts(current) {
            try await preserveLocalDeletionData(targetID, journal: &journal, generation: generation,
                                                accountToken: accountToken)
            return
        }
        let cleanup = try await health.purge(
            [diaryID], scopes: Set(current.localHealthScopes), expectedRoot: current.rootURI
        )
        try requireCurrentStore(generation: generation)
        guard accountToken == persistence.authorBackfillAccountToken else { throw Persistence.Failure.diaryChanged }
        if cleanup.preserved.contains(diaryID) {
            try await preserveLocalDeletionData(targetID, journal: &journal, generation: generation,
                                                accountToken: accountToken)
            return
        }
        if storesPreferences, let uri = current.rootURI {
            do {
                try await DiaryAutoExportRuntime.shared.service.removeProfile(
                    diaryID: diaryID, expectedRecordURI: uri, scope: current.autoExportScope,
                    revision: current.autoExportRevision
                )
            } catch DiaryAutoExportError.diaryUnavailable {
                try await preserveLocalDeletionData(targetID, journal: &journal, generation: generation,
                                                    accountToken: accountToken)
                return
            }
        }
        try requireCurrentStore(generation: generation)
        guard accountToken == persistence.authorBackfillAccountToken else { throw Persistence.Failure.diaryChanged }
        var next = journal
        try next.completeLocalHealthCleanup(targetID, actor: nil)
        try diaryDeletionJournal.save(next, expecting: journal)
        journal = next
    }

    private func preserveLocalDeletionData(
        _ id: UUID, journal: inout DiaryDeletionJournal, generation: UUID, accountToken: UUID
    ) async throws {
        guard let diaryID = journal.targets.first(where: { $0.id == id })?.diaryID
        else { throw Persistence.Failure.diaryChanged }
        try await health.preserveAmbiguousDiary(diaryID)
        try requireCurrentStore(generation: generation)
        guard accountToken == persistence.authorBackfillAccountToken else { throw Persistence.Failure.diaryChanged }
        var next = journal
        try next.preserveReplacementLocalData(id, actor: nil)
        try diaryDeletionJournal.save(next, expecting: journal)
        journal = next
    }

    private func localDeletionTargetWithAutoExport(
        _ target: DiaryDeletionJournal.Target
    ) async throws -> DiaryDeletionJournal.Target {
        guard storesPreferences, let id = target.diaryID, let uri = target.rootURI else { return target }
        let service = DiaryAutoExportRuntime.shared.service
        guard try await service.hasLocalProfile(for: id) else { return target }
        let binding = try? await DiaryAutoExportRuntime.shared.bindingForLocalDeletion(id, in: self)
        try Task.checkCancellation()
        guard try persistence.observeLocalDeletionTarget(target) == .sameTargetPresent else {
            throw Persistence.Failure.diaryChanged
        }
        let profile: (scope: String, revision: UUID)? = if let binding, binding.expectedRecordURI == uri {
            try await service.deletionProfile(
                diaryID: id, expectedRecordURI: uri, expectedScope: binding.scope
            )
        } else {
            nil
        }
        return DiaryDeletionJournal.Target(
            id: target.id, diaryID: id, scope: .local, rootURI: uri, autoExportScope: profile?.scope,
            autoExportRevision: profile?.revision, localHealthScopes: target.localHealthScopes,
            localHealthCleanup: target.localHealthCleanup
        )
    }

    private func stopAutoExportForRemoval(_ removal: DiaryRemoval) async throws {
        guard storesPreferences else { return }
        let accountToken = persistence.authorBackfillAccountToken
        let service = DiaryAutoExportRuntime.shared.service
        switch removal {
        case let .one(id, _):
            service.invalidateDeliveryStart(for: id)
            await service.invalidateInFlight(for: id)
        case .all:
            service.invalidateDeliveryStart()
            await service.invalidateInFlight()
        }
        guard accountToken == persistence.authorBackfillAccountToken else { throw Persistence.Failure.diaryChanged }
    }

    private func blockCloudAutoExport(_ targets: [DiaryDeletionJournal.Target]) -> Set<UUID> {
        guard storesPreferences else { return [] }
        let captured = targets.compactMap { target -> (id: UUID, uri: URL?)? in
            target.diaryID.map { (id: $0, uri: target.rootURI) }
        }
        DiaryAutoExportRuntime.shared.service.blockDeletionTargets(captured)
        return Set(captured.map(\.id))
    }

    private func unblockCloudAutoExportIfFinished(_ ids: Set<UUID>) {
        guard storesPreferences, !diaryDeletionJournal.hasPendingFile else { return }
        DiaryAutoExportRuntime.shared.service.unblockDeletionTargets(ids)
    }

    private func stopCloudAutoExport(_ targets: [DiaryDeletionJournal.Target]) async {
        guard storesPreferences else { return }
        let service = DiaryAutoExportRuntime.shared.service
        for target in targets {
            if let id = target.diaryID {
                await service.invalidateInFlight(for: id, expectedRecordURI: target.rootURI)
            }
        }
    }

    private func cleanupHealth(
        _ ids: Set<UUID>?, scopes: Set<String>, unboundLocalDiaries: Set<UUID> = []
    ) async -> Result<HealthPurgeResult, Error> {
        do {
            return try await .success(health.purge(ids, scopes: scopes, unboundLocalDiaries: unboundLocalDiaries))
        } catch {
            return .failure(error)
        }
    }

    static func isPreSharedDefault(_ baby: Baby, isShared: Bool, hasSharedDiary: Bool,
                                   family: FamilySnapshot?) -> Bool
    {
        guard hasSharedDiary, !isShared, baby.name == Baby.legacyStarterName, !baby.birthDateConfirmed,
              !baby.birthMeasurementsCompleted, baby.explicitlyCreated != true,
              baby.parentProfiles.isEmpty else { return false }
        let hasAcceptedOtherParent = family?.members.contains {
            !$0.isOwner && !$0.isCurrentUser && $0.acceptance == .accepted
        } ?? false
        return !hasAcceptedOtherParent
    }

    private func importedDiaryForInvitation() throws -> UUID? {
        guard persistence.cloudEnabled, let invitation, let sharedStore = persistence.sharedStore else { return nil }
        let acceptedShareID = invitation.metadata.share.recordID
        var candidates: [NSManagedObjectID: UUID] = [:]
        for baby in babies {
            if let object = try persistence.babyObject(id: baby.id), object.objectID.persistentStore == sharedStore {
                candidates[object.objectID] = baby.id
            }
        }
        guard !candidates.isEmpty,
              let shares = try? persistence.container.fetchShares(matching: Array(candidates.keys)),
              let objectID = shares.first(where: { $0.value.recordID == acceptedShareID })?.key,
              let babyID = candidates[objectID] else { return nil }
        return babyID
    }

    func select(_ id: UUID) {
        perform { try selectAndReload(id) }
    }

    func selectAndReload(_ id: UUID) throws {
        appReview.cancelScheduledRequest()
        guard !diaryRemovalInProgress, !cloudSwitchInProgress,
              replacingDiaryID == nil || selectedID == id,
              visibleBabies.contains(where: { $0.id == id }) else { throw ActivityActionFailure.unavailable }
        selectedID = id
        accessBlockedSelectionID = nil
        scheduleMilestoneRefresh(.selection)
        try refreshAccess(reproject: true)
        publishOutputsNow()
    }

    /// A Watch command passes the time Save was pressed there, so a delayed delivery
    /// cannot replace a newer choice made on the phone.
    func save(_ event: CareEvent, transactionAuthor: String? = nil, replacing original: CareEvent? = nil,
              chosenAt: Date? = nil) throws
    {
        appReview.cancelScheduledRequest()
        try requireWritableProjection(babyID: event.babyID)
        var normalized = event
        if normalized.kind == .bottle || normalized.kind == .diaper {
            normalized.end = normalized.start
        }
        try normalized.validate()
        let existing = try persistence.event(id: normalized.id, babyID: normalized.babyID)
        var expected = original
        // The displayed copy can have a recovered creator absent from the payload.
        expected?.createdBy = existing?.createdBy
        let author = try? persistence.currentEventAuthor(babyID: normalized.babyID)
        if normalized.kind == .sleep || normalized.kind == .breast {
            normalized.endedBy = normalized.end != nil && existing?.end == nil ? author : existing?.endedBy
        } else {
            normalized.endedBy = nil
        }
        let now = Date()
        if let existing {
            normalized.createdAt = existing.createdAt
            normalized.createdBy = existing.createdBy
            normalized.lastEditedBy = author
        } else {
            // Editing an overlay must not insert a mirrored row with the pushed
            // event id: the CloudKit import would duplicate it.
            if isPendingPartnerEvent(normalized.id) {
                throw ActivityActionFailure.pendingPartnerEvent
            }
            normalized.createdAt = now
            normalized.createdBy = author
            normalized.lastEditedBy = nil
        }
        normalized.modifiedAt = now
        let mutation = PartnerPushMutation(event: normalized, previous: existing, date: now, actorRole: author?.role)
        try commitPartnerMutation(mutation, babyID: normalized.babyID, originalAuthor: transactionAuthor) {
            try persistence.saveEvent(normalized, transactionAuthor: $0, replacing: expected)
        }
        if existing == nil, normalized.kind == .bottle {
            rememberBottleVolume(normalized.volumeML, chosenAt: chosenAt)
        }
        commitProjection([.event(normalized, origin: eventOrigins[normalized.id])])
        if existing == nil {
            appReview.recordCreatedEntry()
        }
        appReview.noteSuccessfulUserAction()
    }

    var lastBottleVolumeML: Int? {
        lastBottleVolume?.volumeML
    }

    /// A choice made on this device is always the latest one; a Watch save keeps the time
    /// it was made there.
    private func rememberBottleVolume(_ volumeML: Int, chosenAt: Date? = nil) {
        let previous = lastBottleVolume
        let next = if let chosenAt {
            LastBottleVolume.newest(.init(volumeML: volumeML, updatedAt: chosenAt), previous)
        } else {
            LastBottleVolume.local(volumeML: volumeML, replacing: previous)
        }
        guard let next, next != previous else { return }
        lastBottleVolume = next
        if let lastBottleVolumeDefaults, let data = try? JSONEncoder().encode(next) {
            lastBottleVolumeDefaults.set(data, forKey: lastBottleVolumeKey)
        }
    }

    func authorLabel(for author: EventAuthor?, babyID: UUID) -> String {
        guard let author else { return String(localized: "Автор не указан") }
        return resolvedAuthorLabel(for: author, babyID: babyID) ?? String(localized: "Родитель")
    }

    private func resolvedAuthorLabel(for author: EventAuthor, babyID: UUID) -> String? {
        let profile = babies.first { $0.id == babyID }?.parentProfiles[author.id]
        let name = (profile?.name ?? author.nameSnapshot ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let role = profile?.role ?? author.role
        if !name.isEmpty, let role {
            return String(localized: "\(name) · \(role.label)")
        }
        if !name.isEmpty {
            return name
        }
        return role?.label
    }

    func eventAuthorLabel(for event: CareEvent) -> String? {
        event.createdBy.map { authorLabel(for: $0, babyID: event.babyID) }
    }

    func delete(_ event: CareEvent) throws {
        appReview.cancelScheduledRequest()
        try requireWritableProjection(babyID: event.babyID)
        if isPendingPartnerEvent(event.id) {
            throw ActivityActionFailure.pendingPartnerEvent
        }
        let current = try persistence.event(id: event.id, babyID: event.babyID)
        let mutation = current.flatMap { PartnerPushMutation(event: $0, previous: nil, deleting: true) }
        try commitPartnerMutation(mutation, babyID: event.babyID) {
            try persistence.deleteEvent(id: event.id, transactionAuthor: $0)
        }
        // A deleted timer must not keep blocking a new local start of the same kind.
        PartnerPushDelivery.forgetPartnerTimer(eventID: event.id)
        commitProjection(removing: [DiaryRecord.event(event).key])
    }

    private func commitPartnerMutation(_ mutation: PartnerPushMutation?, babyID: UUID, originalAuthor: String? = nil,
                                       save: (String?) throws -> Void) throws
    {
        guard storesPreferences, persistence.cloudEnabled, let mutation, let client = PartnerPushClient.shared else {
            try save(originalAuthor)
            return
        }
        let membership = persistence.partnerPushMemberships([babyID])[babyID]
        let invitedAuthor = (try? persistence.currentEventAuthor(babyID: babyID))
            .flatMap { $0.id.hasPrefix("user-") ? String($0.id.dropFirst(5)) : nil }
        guard let prepared = client.prepare(mutation, diaryID: babyID, membership: membership,
                                            invitedAuthor: invitedAuthor, originalAuthor: originalAuthor)
        else {
            try save(originalAuthor)
            return
        }
        do {
            try save(prepared.author)
        } catch {
            PartnerPushOutbox.shared.remove(prepared.url)
            throw error
        }
        client.commit(prepared.url)
    }

    /// Queues the relay mutation for a change committed straight in CloudKit:
    /// there is no local row to save, so a missing client or a failed prepare
    /// only skips the push while the CloudKit import stays the fallback.
    private func enqueuePartnerMutation(_ mutation: PartnerPushMutation?, babyID: UUID) {
        guard storesPreferences, persistence.cloudEnabled, let mutation, let client = PartnerPushClient.shared
        else { return }
        let membership = persistence.partnerPushMemberships([babyID])[babyID]
        let invitedAuthor = (try? persistence.currentEventAuthor(babyID: babyID))
            .flatMap { $0.id.hasPrefix("user-") ? String($0.id.dropFirst(5)) : nil }
        guard let prepared = client.prepare(mutation, diaryID: babyID, membership: membership,
                                            invitedAuthor: invitedAuthor, originalAuthor: nil)
        else { return }
        client.commit(prepared.url)
    }

    private func requireWritableProjection(babyID: UUID? = nil) throws {
        guard persistence.isLoaded, !cloudSwitchInProgress, !diaryRemovalInProgress else {
            throw ActivityActionFailure.unavailable
        }
        if let babyID, revokedDiaryIDs.contains(babyID) || replacingDiaryID == babyID ||
            diaryDeletionBlocks(babyID)
        {
            throw ActivityActionFailure.unavailable
        }
        if let babyID, try !persistence.diaryAccess(babyID: babyID).canWrite {
            throw ActivityActionFailure.unavailable
        }
    }

    func perform(_ action: () throws -> Void) {
        do { try action() } catch { errorMessage = error.localizedDescription }
    }

    func start(_ kind: EventKind, side: BreastSide = .left) async {
        appReview.cancelScheduledRequest()
        await refreshPendingPartnerEvents()
        guard let baby else { return }
        let refreshed = await (try? refresh()) != nil
        guard !Task.isCancelled, selectedID == baby.id else { return }
        // After a successful history barrier the projection is a verified
        // payload-based view: it catches a mixed-version active timer whose stale
        // scalar hides it from the SQL index, which remains the direct store
        // authority. If the barrier failed, the projection is not trusted.
        // Pending partner timers enter `activeEvents` through the overlay.
        let projectedActive = refreshed && activeEvents.values.contains {
            $0.babyID == baby.id && $0.kind == kind
        }
        perform {
            // A partner timer can be active before its row is imported; the card or
            // alert marker, not the local projection, is the authority then.
            guard !projectedActive, try !persistence.hasActiveEvent(babyID: baby.id, kind: kind),
                  activePartnerTimer?(baby.id, kind) != true
            else {
                errorMessage = String(localized: "Этот таймер уже запущен. Завершите его на карточке выше.")
                return
            }
            try save(CareEvent(babyID: baby.id, kind: kind, side: side))
        }
    }

    @discardableResult
    func diaper(_ type: DiaperType) -> CareEvent? {
        guard let baby else { return nil }
        let now = Date()
        let event = CareEvent(babyID: baby.id, kind: .diaper, start: now, end: now, diaperType: type)
        var saved = false
        perform {
            try save(event)
            saved = true
        }
        return saved ? event : nil
    }

    func finish(_ event: CareEvent) {
        perform { try finish(eventID: event.id, babyID: event.babyID) }
    }

    func switchSide(_ event: CareEvent) {
        let desiredSide: BreastSide = event.side == .left ? .right : .left
        perform { try switchSide(eventID: event.id, babyID: event.babyID, to: desiredSide) }
    }

    enum ActivityActionFailure: LocalizedError {
        case unavailable, wrongKind, pendingPartnerEvent

        var errorDescription: String? {
            switch self {
            case .unavailable: String(
                    localized: "Запись больше недоступна. Откройте дневник и проверьте синхронизацию."
                )
            case .wrongKind: String(localized: "Это действие недоступно для выбранной записи.")
            case .pendingPartnerEvent:
                String(localized: "Запись ещё синхронизируется с iCloud. Действие станет доступно после обновления.")
            }
        }
    }

    private func latestActivityEvent(eventID: UUID, babyID: UUID) throws -> CareEvent {
        guard ready, !diaryRemovalInProgress else { throw ActivityActionFailure.unavailable }
        try requireWritableProjection(babyID: babyID)
        // Reconcile removals and remote edits before acting on a potentially stale card.
        guard try persistence.babyObject(id: babyID) != nil else {
            commitRemovedDiaries([babyID])
            throw ActivityActionFailure.unavailable
        }
        guard let event = try persistence.event(id: eventID, babyID: babyID) else {
            // A pending overlay has no local row by design; its absence is not a
            // stale projection and must not drop the overlay.
            if isPendingPartnerEvent(eventID) {
                throw ActivityActionFailure.pendingPartnerEvent
            }
            if let projected = eventsByID[eventID], projected.babyID == babyID {
                commitProjection(removing: [DiaryRecord.event(projected).key])
            }
            throw ActivityActionFailure.unavailable
        }
        guard event.kind == .breast || event.kind == .sleep else { throw ActivityActionFailure.wrongKind }
        return event
    }

    /// Read the requested diary again: widget selection and cached event state are not authority.
    func recordWidgetAction(_ action: WidgetCareAction, babyID: UUID, commandID: UUID,
                            at date: Date = Date(), reminderToken: String? = nil) throws
    {
        appReview.cancelScheduledRequest()
        widgetSnapshotBatchDepth += 1
        defer { finishWidgetSnapshotBatch() }
        guard ready, !diaryRemovalInProgress,
              try persistence.babyObject(id: babyID) != nil else { throw ActivityActionFailure.unavailable }
        try requireWritableProjection(babyID: babyID)
        if let reminderToken {
            guard selectedID == babyID, feedingReminders.deliveryChannel == .liveActivity,
                  feedingReminders.canOpen(token: reminderToken, babyID: babyID) else { return }
        }
        let receiptKey = "widgetCommands.\(babyID.uuidString)"
        let receipts = UserDefaults.standard.stringArray(forKey: receiptKey) ?? []
        guard !receipts.contains(commandID.uuidString),
              try persistence.event(id: commandID, babyID: babyID) == nil
        else {
            // The diary commit may have succeeded even if the previous cache write failed.
            // Republish outputs so a cold retry can reconcile ActivityKit with starts enabled.
            publishOutputsNow()
            return
        }
        let kind: EventKind = switch action {
        case .startBreastLeft, .startBreastRight: .breast
        case .startSleep: .sleep
        case .wetDiaper, .dirtyDiaper: .diaper
        }
        // A stale start cannot create a second timer or switch a newer timer's side.
        // A partner timer before its import is the same conflict — from a card, an
        // alert marker or the pending overlay: record the receipt so a retry
        // cannot create the duplicate after the import either.
        if kind != .diaper, try persistence.hasActiveEvent(babyID: babyID, kind: kind)
            || activePartnerTimer?(babyID, kind) == true
            || hasPendingPartnerTimer(babyID: babyID, kind: kind)
        {
            UserDefaults.standard.set(Array(([commandID.uuidString] + receipts).prefix(512)), forKey: receiptKey)
            // A stale duplicate is still a committed command for this baby; reconcile outputs
            // so ActivityKit can see the persisted active timer.
            publishOutputsNow()
            return
        }
        let event = CareEvent(id: commandID, babyID: babyID, kind: kind, start: date,
                              end: kind == .diaper ? date : nil,
                              side: action == .startBreastRight ? .right : .left,
                              diaperType: action == .dirtyDiaper ? .dirty : .wet)
        try save(event)
        // Record success only after Core Data save; projection publication follows at batch exit.
        UserDefaults.standard.set(Array(([commandID.uuidString] + receipts).prefix(512)), forKey: receiptKey)
    }

    func finish(eventID: UUID, babyID: UUID, at date: Date = Date()) throws {
        widgetSnapshotBatchDepth += 1
        defer { finishWidgetSnapshotBatch() }
        var event = try latestActivityEvent(eventID: eventID, babyID: babyID)
        guard event.end == nil else {
            commitProjection([.event(event, origin: eventOrigins[event.id])])
            return
        }
        event.finish(at: date)
        try save(event)
        // The finished timer releases the partner marker even if the projection
        // apply fails: the store mutation is the authority.
        PartnerPushDelivery.forgetPartnerTimer(eventID: eventID)
    }

    /// Finishes a partner timer whose row has not been imported yet: reads the
    /// mirrored record from CloudKit, ends that record in place and queues the
    /// relay mutation without inserting a local row. The returned event is the
    /// committed final state for the card; the regular import stays the
    /// fallback for the persisted diary.
    func finishRemote(eventID: UUID, babyID: UUID, at date: Date = Date()) async throws -> CareEvent {
        appReview.cancelScheduledRequest()
        guard ready, !diaryRemovalInProgress else { throw ActivityActionFailure.unavailable }
        try requireWritableProjection(babyID: babyID)
        let generation = persistence.generation
        guard let rootURI = try persistence.babyObject(id: babyID)?.objectID.uriRepresentation() else {
            commitRemovedDiaries([babyID])
            throw ActivityActionFailure.unavailable
        }
        let fetched = try await persistence.remoteEventRecord(id: eventID, babyID: babyID) {
            try self.requireWritableProjection(babyID: babyID)
        }
        try persistence.requireRemoteDiaryTarget(babyID: babyID, generation: generation, rootURI: rootURI)
        try requireWritableProjection(babyID: babyID)
        guard let remote = fetched else {
            if let projected = eventsByID[eventID], projected.babyID == babyID {
                commitProjection(removing: [DiaryRecord.event(projected).key])
            }
            throw ActivityActionFailure.unavailable
        }
        try await persistence.requireRemoteDiaryAccess(babyID: babyID, generation: generation, rootURI: rootURI)
        try requireCurrentStore(generation: generation)
        try requireWritableProjection(babyID: babyID)
        guard remote.event.end == nil else { return remote.event }
        let author = try? persistence.currentEventAuthor(babyID: babyID)
        do {
            let ended = endedEvent(remote.event, author: author, at: date)
            try applyEnd(ended, to: remote.record)
            _ = try await remote.database.save(remote.record)
            try persistence.requireRemoteDiaryTarget(babyID: babyID, generation: generation, rootURI: rootURI)
            try requireWritableProjection(babyID: babyID)
            enqueuePartnerMutation(
                PartnerPushMutation(event: ended, previous: remote.event, date: date, actorRole: author?.role),
                babyID: babyID
            )
            return ended
        } catch let error as CKError where error.code == .serverRecordChanged {
            // The server record moved on: re-apply the end to its newer version once.
            try requireCurrentStore(generation: generation)
            try requireWritableProjection(babyID: babyID)
            try await persistence.requireRemoteDiaryAccess(babyID: babyID, generation: generation, rootURI: rootURI)
            try requireCurrentStore(generation: generation)
            try requireWritableProjection(babyID: babyID)
            guard let record = error.serverRecord, record.recordID == remote.record.recordID,
                  let event = try? RemoteEventRecord.event(from: record),
                  event.id == eventID, event.babyID == babyID
            else { throw error }
            guard event.end == nil else { return event }
            let ended = endedEvent(event, author: author, at: date)
            try applyEnd(ended, to: record)
            _ = try await remote.database.save(record)
            try persistence.requireRemoteDiaryTarget(babyID: babyID, generation: generation, rootURI: rootURI)
            try requireWritableProjection(babyID: babyID)
            enqueuePartnerMutation(
                PartnerPushMutation(event: ended, previous: event, date: date, actorRole: author?.role),
                babyID: babyID
            )
            return ended
        }
    }

    /// The remote end keeps the fetched origin fields; the current author signs
    /// the finish and the last edit, and `finish` stamps the end date.
    private func endedEvent(_ event: CareEvent, author: EventAuthor?, at date: Date) -> CareEvent {
        var ended = event
        ended.finish(at: date)
        ended.endedBy = author
        ended.lastEditedBy = author
        return ended
    }

    /// Writes the ended payload and its scalars into the mirrored record in
    /// place: the share, baby, kind and start fields stay owned by Core Data
    /// mirroring, which re-imports this update as a normal server change.
    private func applyEnd(_ event: CareEvent, to record: CKRecord) throws {
        record["CD_payload"] = try JSONEncoder().encode(event) as CKRecordValue
        record["CD_endAt"] = event.end as CKRecordValue?
        record["CD_modifiedAt"] = event.modifiedAt as CKRecordValue
    }

    func switchSide(eventID: UUID, babyID: UUID, to side: BreastSide, at date: Date = Date()) throws {
        widgetSnapshotBatchDepth += 1
        defer { finishWidgetSnapshotBatch() }
        var event = try latestActivityEvent(eventID: eventID, babyID: babyID)
        guard event.kind == .breast else { throw ActivityActionFailure.wrongKind }
        guard event.end == nil, event.side != side else {
            commitProjection([.event(event, origin: eventOrigins[event.id])])
            return
        }
        event.switchSide(at: date)
        try save(event)
    }

    /// Recomputes the corrected start against the latest persisted timer and
    /// commits it through the normal save path. The editor's snapshot must
    /// still match: a partner finish, deletion or edit rejects the stale draft
    /// instead of recreating or overwriting it.
    @discardableResult
    func adjustActiveStart(eventID: UUID, babyID: UUID, to newStart: Date, expected: CareEvent,
                           now: Date = Date()) throws -> CareEvent
    {
        widgetSnapshotBatchDepth += 1
        defer { finishWidgetSnapshotBatch() }
        let current: CareEvent
        do {
            current = try latestActivityEvent(eventID: eventID, babyID: babyID)
        } catch let error as ActivityActionFailure {
            if case .wrongKind = error {
                throw error
            }
            throw ChildProfileError.conflict
        }
        guard current.end == nil else { throw ChildProfileError.conflict }
        if current.start == newStart, current.kind == expected.kind {
            // A replayed or duplicate Save already reached this start; do not
            // turn a successful idempotent write into a conflict warning, but
            // still reject a different same-start edit from another device.
            var comparable = expected
            comparable.createdBy = current.createdBy
            comparable.modifiedAt = current.modifiedAt
            comparable.lastEditedBy = current.lastEditedBy
            let produced = try comparable.adjustingActiveStart(to: newStart, now: now)
            guard Self.sameActiveTimerContent(current, produced) else {
                throw ChildProfileError.conflict
            }
            return eventsByID[eventID] ?? current
        }
        var comparable = expected
        // A displayed event can carry the creator recovered from CloudKit metadata.
        comparable.createdBy = current.createdBy
        comparable.modifiedAt = current.modifiedAt
        comparable.lastEditedBy = current.lastEditedBy
        guard Self.sameActiveTimerContent(current, comparable) else { throw ChildProfileError.conflict }
        let adjusted = try current.adjustingActiveStart(to: newStart, now: now)
        try save(adjusted, replacing: comparable)
        return eventsByID[eventID] ?? adjusted
    }

    /// Metadata timestamps can be refreshed by a no-op backfill while the
    /// editor is open; every content field still has to match the opened draft.
    private static func sameActiveTimerContent(_ lhs: CareEvent, _ rhs: CareEvent) -> Bool {
        var left = lhs
        var right = rhs
        left.modifiedAt = .distantPast
        left.lastEditedBy = nil
        right.modifiedAt = .distantPast
        right.lastEditedBy = nil
        return left == right
    }

    /// Previous sleeps of the same child that intersect the proposed start.
    /// The caller shows a confirmation; the domain permits sleep overlap.
    func overlappingSleeps(forEventID eventID: UUID, newStart: Date, now: Date = Date()) -> [CareEvent] {
        guard let event = eventsByID[eventID] ?? selectedEvent(id: eventID) else { return [] }
        return event.overlappingSleeps(startingAt: newStart, among: projectedEvents(babyID: event.babyID),
                                       now: now)
    }

    func checkAccount() async {
        #if DEBUG
            if useDebugAccountFixtureIfNeeded() {
                return
            }
        #endif
        guard ready, persistence.isLoaded, persistence.cloudEnabled || storesPreferences, !cloudSwitchInProgress,
              cloudAccountCheckID == nil else { return }
        let id = UUID()
        cloudAccountCheckID = id
        let result: Result<CKAccountStatus, Error>
        #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--ui-testing") {
                result = .success(.noAccount)
            } else {
                result = await fetchCloudAccountStatus()
            }
        #else
            result = await fetchCloudAccountStatus()
        #endif
        guard cloudAccountCheckID == id else { return }
        defer {
            if cloudAccountCheckID == id {
                cloudAccountCheckID = nil
                healthAccountResolutionFinished = true
            }
        }
        if !persistence.cloudEnabled {
            await resolveLocalHealthAccount(result, checkID: id)
            return
        }
        await applyCloudAccountStatus(result)
        guard cloudAccountCheckID == id else { return }
        // A confirmed sign-out resolves the pending partner-card decision
        // without an identity lookup; a temporary failure or an undetermined
        // status notifies nothing and keeps the decision for the next check.
        resolvePartnerAccountSignOut(result)
        await resumeInvitation()
        guard cloudAccountCheckID == id, cloudAccountAvailable else { return }
        // Verify even a cached identity: the Apple ID may have changed while the app was closed.
        // Run after handling the invitation so a slow identity lookup does not delay it.
        persistPartnerCatalogue()
        let previous = persistence.currentUserRecordName
        let account = await persistence.resolveCurrentUserRecordName(force: true)
        guard cloudAccountCheckID == id else { return }
        if let account {
            // Resolve before republishing: the verified close must carry
            // account_changed, not the roster mismatch that may follow.
            PartnerPushClient.shared?.accountCheckResolved(outcome: .verified(account: account))
            applyVerifiedPartnerAccount(account, previous: previous)
        } else {
            healthSyncAccount = nil
            updateHealthSyncBinding()
        }
        healthAccountResolutionFinished = true
        await recoverLegacyEventAuthors()
    }

    #if DEBUG
        private func useDebugAccountFixtureIfNeeded() -> Bool {
            if ProcessInfo.processInfo.arguments.contains("--cached-family-fixture"), familyRosterCache != nil {
                return true
            }
            guard shouldUseSyntheticAccountFixture else { return false }
            applySyntheticAccountFixture()
            return true
        }

        private var shouldUseSyntheticAccountFixture: Bool {
            let arguments = ProcessInfo.processInfo.arguments
            let uiTesting = arguments.contains("--ui-testing")
            return (!storesPreferences && !uiTesting) || (uiTesting && arguments.contains("--family-fixture"))
        }

        private func applySyntheticAccountFixture() {
            guard ready, persistence.isLoaded, !cloudSwitchInProgress,
                  let owner = persistence.confirmedStoreOwnership, owner.scope == .cloud,
                  let account = owner.account else { return }
            let previous = persistence.currentUserRecordName
            guard persistence.rememberCurrentUserRecordName(account) else { return }
            cloudAccountAvailable = true
            cloudAccountFailure = nil
            applyVerifiedPartnerAccount(account, previous: previous)
            updateCloudStatus()
        }
    #endif

    private func resolvePartnerAccountSignOut(_ result: Result<CKAccountStatus, Error>) {
        switch result {
        case .success(.noAccount), .success(.restricted):
            PartnerPushClient.shared?.accountCheckResolved(outcome: .signedOut)
        default:
            break
        }
    }

    private func resolveLocalHealthAccount(_ result: Result<CKAccountStatus, Error>, checkID: UUID) async {
        switch result {
        case .success(.available):
            let account = await persistence.resolveCurrentUserRecordName(force: true)
            guard cloudAccountCheckID == checkID, !persistence.cloudEnabled, let account else { return }
            verifiedHealthAccount = account
            rememberHealthAccount()
            healthAccountBlocked = false
            milestoneCloudAccountDenied = false
            bindHealth()
        case .success(.noAccount), .success(.restricted):
            invalidateStoreOnAccountDenial()
            verifiedHealthAccount = nil
            bindHealth()
            if persistence.milestoneCloudFallback {
                milestoneCloudAccountDenied = true
                reconcileMilestoneNotifications()
            }
            if case .success(.noAccount) = result {
                clearHealthIdentityAfterSignOut()
            }
        default:
            break
        }
    }

    private func clearHealthIdentityAfterSignOut() {
        guard storesPreferences, hadHealthAccount else { return }
        persistence.clearCurrentUserIdentity()
        hadHealthAccount = false
        UserDefaults.standard.removeObject(forKey: Self.hadHealthAccountKey)
    }

    private func invalidateStoreOnAccountDenial() {
        #if DEBUG
            // UI tests exercise .noAccount presentation with a synthetic,
            // non-mirroring store identity, not a real sign-out transition.
            if ProcessInfo.processInfo.arguments.contains("--ui-testing") {
                return
            }
        #endif
        guard persistence.invalidateCloudStoreForConfirmedDenial() else { return }
        if ready, persistence.isStoreAccessSuspended {
            handleCloudAccountChange()
        }
        // The invalidation can reset the check ID before checkAccount resumes.
        // Resolve synchronously after accountDidChange armed the card decision.
        PartnerPushClient.shared?.accountCheckResolved(outcome: .signedOut)
    }

    #if DEBUG
        func applyAccountStatusForTesting(_ result: Result<CKAccountStatus, Error>) async {
            let checkID = UUID()
            cloudAccountCheckID = checkID
            if persistence.cloudEnabled {
                await applyCloudAccountStatus(result)
            } else {
                await resolveLocalHealthAccount(result, checkID: checkID)
            }
        }
    #endif

    private func rememberHealthAccount() {
        guard !hadHealthAccount else { return }
        hadHealthAccount = true
        if storesPreferences {
            UserDefaults.standard.set(true, forKey: Self.hadHealthAccountKey)
        }
    }

    private func applyCloudAccountStatus(_ result: Result<CKAccountStatus, Error>) async {
        switch result {
        case let .success(status):
            cloudAccountAvailable = status == .available
            cloudAccountFailure = cloudAccountAvailable ? nil :
                String(localized: "Войдите в iCloud в настройках iPhone.")
            if status == .noAccount || status == .restricted {
                invalidateStoreOnAccountDenial()
                healthAccessUpdates?.setAccount(nil)
                healthAccountBlocked = true
                milestoneCloudAccountDenied = true
                verifiedHealthAccount = nil
                bindHealth()
                clearPartnerDiaryNames()
                scheduleMilestoneRefresh(.access)
                familyRosterAccount = nil
                familyRosterCache?.replace(with: nil)
                familyRosterImportCutover = Date()
                familyRosterImportedStores.removeAll()
            }
            if status == .noAccount {
                clearHealthIdentityAfterSignOut()
            }
        case let .failure(error):
            cloudAccountAvailable = false
            cloudAccountFailure = CloudFailure.message(for: error)
        }
        updateCloudStatus()
        if !cloudAccountAvailable {
            healthSyncAccount = nil
            updateHealthSyncBinding()
        }
    }

    func applyVerifiedPartnerAccount(_ account: String, previous: String?) {
        healthSyncAccount = account
        healthAccountBlocked = false
        milestoneCloudAccountDenied = false
        verifiedHealthAccount = account
        healthAccessUpdates?.setAccount(persistence.cloudEnabled ? account : nil)
        rememberHealthAccount()
        let discardedRoster = familyRosterCache?.discardForAccountChange(to: account) == true
        if discardedRoster || (previous != nil && previous != account) {
            familyRosterImportCutover = Date()
            familyRosterImportedStores.removeAll()
        }
        familyRosterAccount = account
        partnerCatalogue.verify(account, existingIDs: Set(babies.map(\.id)))
        persistPartnerCatalogue()
        verifiedPartnerAccount = account
        if ready, !diaryRemovalInProgress, !cloudSwitchInProgress {
            let previousSelection = selectedID
            let previousFamily = family
            let previousVisibleBabies = visibleBabies
            try? refreshAccess(reproject: previous != account)
            if previous != account || previousSelection != selectedID || previousFamily != family
                || previousVisibleBabies != visibleBabies
            {
                publishOutputsNow()
                return
            }
        }
        refreshPartnerDiaryNames()
    }

    /// Restores signatures of legacy events in one background pass, but only
    /// after the account check confirmed iCloud. `container.record(for:)` can
    /// block for a long time without reachable CloudKit (VPN/offline), so the
    /// initial bootstrap must never perform these lookups: the diary opens with
    /// unsigned legacy events instead of hanging on the loading screen.
    ///
    /// Once an origin is confirmed, the resolved author is written back into the
    /// existing JSON payload exactly once. The write re-reads the event, keeps
    /// every other field untouched, and never looks like a user edit or a
    /// partner notification. Unresolved attempts are remembered locally so the
    /// next launch does not repeat the CloudKit lookup.
    private func recoverLegacyEventAuthors() async {
        guard cloudAccountAvailable, ready, !cloudSwitchInProgress,
              !diaryRemovalInProgress, persistence.isLoaded,
              let reader = persistence.diaryReader else { return }
        await reader.setAuthorBackfillAttempts(persistence.authorBackfillAttempts())
        // Keep the lookups re-armed on every confirmed account even after the
        // one-time pass: drain/materialize may still recover new legacy events,
        // and a CloudKit error in `handleCloudEvent` suspends them again.
        await reader.setAuthorRecoveryEnabled(true)
        let accountToken = persistence.authorBackfillAccountToken
        // A confirmed identity change invalidates the previous account's cached
        // outcomes and requires a fresh pass even when the store pair is unchanged.
        guard !didRecoverAuthors || authorBackfillAccountToken != accountToken else { return }
        authorBackfillAccountToken = accountToken
        didRecoverAuthors = true
        let generation = persistence.generation
        let recovery = await reader.recoverOrigins()
        // The await can span a user edit, delete or account/store invalidation:
        // never cache or write candidates from an obsolete pass.
        guard generation == persistence.generation,
              accountToken == persistence.authorBackfillAccountToken,
              persistence.isLoaded, ready, !cloudSwitchInProgress,
              !diaryRemovalInProgress else { return }
        // Merge origins into the current projection instead of applying stale
        // reader payloads.
        let upserts = Self.mergeRecoveredOrigins(recovery.changed, into: eventsByID)
        applyRecoveredAuthorUpserts(upserts, generation: generation, failure: "Author recovery apply failed")

        let plan = authorBackfillPlan(recovery.candidates)
        if !plan.attempts.isEmpty {
            persistence.rememberAuthorBackfillAttempts(plan.attempts)
        }
        guard !plan.requests.isEmpty else {
            await reader.setAuthorBackfillAttempts(persistence.authorBackfillAttempts())
            return
        }
        let written = await persistence.backfillEventAuthors(plan.requests)
        guard generation == persistence.generation,
              accountToken == persistence.authorBackfillAccountToken,
              persistence.isLoaded, ready, !cloudSwitchInProgress,
              !diaryRemovalInProgress else { return }
        if !written.isEmpty {
            persistence.removeAuthorBackfillAttempts(eventIDs: Set(written.map(\.event.id)))
        }
        await reader.setAuthorBackfillAttempts(persistence.authorBackfillAttempts())
        let signed = Self.mergeBackfilledAuthors(written, into: eventsByID)
        applyRecoveredAuthorUpserts(signed, generation: generation, failure: "Author backfill apply failed")
    }

    private func applyRecoveredAuthorUpserts(_ upserts: [DiaryRecord], generation: UUID, failure: String) {
        guard !upserts.isEmpty, generation == persistence.generation, persistence.isLoaded,
              ready, !cloudSwitchInProgress, !diaryRemovalInProgress else { return }
        do {
            try apply(DiaryRead(generation: generation, revision: 0, replacesProjection: false,
                                upserts: upserts, removals: []), reconcileProfiles: false)
            publishOutputsNow()
        } catch {
            Self.diaryLog.error("\(failure): \(error.localizedDescription)")
        }
    }

    private func authorBackfillPlan(_ candidates: [DiaryOriginRecovery.Candidate]) -> EventAuthorBackfillPlan {
        let catalog = Dictionary(uniqueKeysWithValues: babies.map { ($0.id, $0) })
        var families: [UUID: FamilySnapshot?] = [:]
        for babyID in Set(candidates.map(\.event.babyID)) {
            families[babyID] = try? persistence.familySnapshot(babyID: babyID)
        }

        return EventAuthorBackfill.plan(
            candidates: candidates,
            babies: catalog,
            families: families,
            currentUserRecordName: persistence.currentUserRecordName
        )
    }

    /// Merges recovered CloudKit origins into the current projection instead of
    /// replacing events. The reader payload can be stale after the await: a saved
    /// edit survives, a deleted event does not resurrect, and a reused UUID
    /// (differing `createdAt`) or an already signed event needs no origin.
    static func mergeRecoveredOrigins(_ recovered: [DiaryRecord], into eventsByID: [UUID: CareEvent])
        -> [DiaryRecord]
    {
        recovered.compactMap { record in
            guard case let .event(event, origin) = record, let origin, let current = eventsByID[event.id],
                  current.createdBy == nil, current.createdAt == event.createdAt else { return nil }
            return .event(current, origin: origin)
        }
    }

    /// Applies payload backfills only when the visible event is still exactly
    /// the snapshot that was checked before the background write. A concurrent
    /// edit or delete wins; its own drain will publish the stored result.
    static func mergeBackfilledAuthors(_ written: [EventAuthorBackfillResult],
                                       into eventsByID: [UUID: CareEvent]) -> [DiaryRecord]
    {
        written.compactMap { result in
            guard eventsByID[result.event.id] == result.expected else { return nil }
            return .event(result.event)
        }
    }

    /// Retry an unverified account on foreground entry, even if the UI has a cached identity.
    func resolveCurrentUserIdentityIfNeeded() {
        let needsSyncVerification = persistence.cloudEnabled && Self.healthSyncConfiguration != nil
            && healthSyncAccount == nil
        guard persistence.cloudEnabled || storesPreferences, confirmedHealthAccount == nil || needsSyncVerification,
              !ProcessInfo.processInfo.arguments.contains("--ui-testing") else { return }
        Task { [weak self] in await self?.checkAccount() }
    }

    private func fetchCloudAccountStatus() async -> Result<CKAccountStatus, Error> {
        do {
            let status = try await CKContainer(identifier: Persistence.containerIdentifier).accountStatus()
            return .success(status)
        } catch {
            return .failure(error)
        }
    }

    func retryRestoration() async {
        if pendingDiaryDeletion {
            do {
                try await retryPendingDiaryDeletion()
            } catch {
                errorMessage = error.localizedDescription
            }
            return
        }
        if !accessBlockedDiaryIDs.isEmpty {
            try? await refresh()
            return
        }
        if let failedCloudTarget {
            cloudRequested = failedCloudTarget
            scheduleCloudSwitch(reopen: true)
        } else if !persistence.cloudEnabled || cloudSetup.failure(expected: expectedCloudStores) != nil
            || cloudImport.failure(expected: expectedCloudStores) != nil
        {
            cloudRequested = true
            scheduleCloudSwitch(reopen: true)
        } else {
            await checkAccount()
            scheduleRefresh()
        }
    }

    var pairedRecoveryBlocksCloudRetry: Bool {
        guard persistence.hasPendingPairedRecovery, !pendingDiaryDeletion, accessBlockedDiaryIDs.isEmpty else {
            return false
        }
        return failedCloudTarget != nil || !persistence.cloudEnabled
            || cloudSetup.failure(expected: expectedCloudStores) != nil
            || cloudImport.failure(expected: expectedCloudStores) != nil
    }

    func invite() async {
        guard canChangeCloudMode else { return }
        guard cloudSharingReady else {
            errorMessage = syncStatus
            return
        }
        guard let baby else { return }
        let generation = persistence.generation
        let account = persistence.currentUserRecordName
        cloudBusy = true
        defer { cloudBusy = false }
        func canPresentShare() -> Bool {
            !Task.isCancelled && generation == persistence.generation && selectedID == baby.id
                && account == persistence.currentUserRecordName && cloudSharingReady
        }
        do {
            let (share, isOwner) = try await persistence.shareWithStoreScope(babyID: baby.id)
            guard canPresentShare() else { return }
            pendingHealthShareContext = persistence.cloudShareMembership(
                babyID: baby.id, share: share, isOwner: isOwner, includeOwnerRoster: false
            ).flatMap { healthAccessContext($0) }
            pendingShare = share
            updateHealthSyncBinding { id in
                persistence.cloudShareMembership(
                    babyID: id, share: share, isOwner: isOwner, includeOwnerRoster: false
                )
            }
            if inviteSuggestionID == baby.id {
                dismissInviteSuggestion()
            }
        } catch {
            guard canPresentShare() else { return }
            errorMessage = CloudFailure.message(for: error)
        }
    }

    /// Replaces the relay's stored roster with an owner-only one when sharing
    /// stops, so guests lose push access without a CloudKit private lookup.
    /// The share's modification date orders the tombstone across devices.
    func revokePartnerRoster(share: CKShare) {
        guard let client = PartnerPushClient.shared, let baby,
              let diary = persistence.partnerPushDiary(id: baby.id, share: share)
        else { return }
        let sourceModifiedAt = share.modificationDate.map { Int64($0.timeIntervalSince1970 * 1000) }
        Task { await client.revokePartnerRoster(diary: diary, sourceModifiedAt: sourceModifiedAt) }
    }

    func clearStoppedSharingFromSettings() {
        if let entry = familyRosterCache?.entry, entry.diaryID == selectedID {
            familyRosterCache?.replace(with: nil)
            let store = entry.sharedStore ? persistence.sharedStore : persistence.privateStore
            if let store {
                familyRosterImportedStores.remove(store.identifier)
            }
        }
    }

    private static let invalidInvitationMessage =
        String(localized: "Не удалось открыть приглашение. Попросите другого родителя отправить его ещё раз.")

    func receiveInvitation(_ metadata: CKShare.Metadata) {
        guard !persistence.isStoreAuthorizationUnavailable else {
            invitationFailure = Persistence.Failure.accountUnavailable.localizedDescription
            return
        }
        if acceptingInvitation, invitation?.metadata.share.recordID == metadata.share.recordID {
            return
        }
        guard !diaryRemovalInProgress, !acceptingInvitation else {
            errorMessage = String(localized: "Дождитесь завершения операции и откройте приглашение ещё раз.")
            return
        }
        guard metadata.containerIdentifier == Persistence.containerIdentifier else {
            invitationFailure = Self.invalidInvitationMessage
            return
        }
        do {
            if invitation?.metadata.share.recordID != metadata.share.recordID {
                try saveInvitation(PendingFamilyInvitation(metadata: metadata))
            }
            invitationFailure = nil
            requestCloud(true)
        } catch {
            invitationFailure = Self.invalidInvitationMessage
        }
    }

    func resumeInvitation() async {
        guard ready, !diaryRemovalInProgress, !acceptingInvitation, let invitation,
              cloudSharingReady else { return }
        acceptingInvitation = true
        invitationFailure = nil
        defer { acceptingInvitation = false }
        do {
            try await refresh()
            guard self.invitation != nil, !invitation.accepted else { return }
            if !persistence.containsShare(invitation.metadata.share.recordID) {
                try await persistence.accept(metadata: invitation.metadata)
            }
            guard self.invitation?.metadata.share.recordID == invitation.metadata.share.recordID else { return }
            var accepted = invitation
            accepted.accepted = true
            try saveInvitation(accepted)
            // Acceptance can finish before the share and its diary are visible locally.
            try await refresh()
        } catch {
            if self.invitation != nil {
                invitationFailure = CloudFailure.message(for: error)
            }
        }
    }

    func cancelInvitation() {
        invitation = nil
        invitationFailure = nil
        if storesPreferences {
            UserDefaults.standard.removeObject(forKey: PendingFamilyInvitation.preferenceKey)
        }
    }

    private func saveInvitation(_ value: PendingFamilyInvitation) throws {
        if storesPreferences {
            try UserDefaults.standard.set(
                value.archive(),
                forKey: PendingFamilyInvitation.preferenceKey
            )
        }
        invitation = value
    }
}

extension AppStore {
    var careObservationPreferences: CareObservationPreferences {
        selectedID.flatMap { careObservationPreferencesByBaby[$0] } ?? CareObservationPreferences()
    }

    var careObservationCalendar: Calendar {
        careObservationPreferences.calendar
    }

    var careObservationSnapshot: CareObservationSnapshot {
        guard !diaryRemovalInProgress, observationSnapshot.babyID == baby?.id else {
            return CareObservationSnapshot()
        }
        return observationSnapshot
    }

    func setCareObservationsEnabled(_ enabled: Bool) {
        appReview.cancelScheduledRequest()
        updateCareObservationPreferences { preferences in
            preferences.isEnabled = enabled
            if enabled, preferences.timeZoneIdentifier == nil {
                preferences.timeZoneIdentifier = TimeZone.current.identifier
            }
        }
    }

    func setCareObservationCoverage(_ coverage: CareObservationCoverage, for category: CareObservationCategory) {
        appReview.cancelScheduledRequest()
        updateCareObservationPreferences { preferences in
            var settings = preferences.categories[category, default: .init()]
            if settings.coverage == .some, coverage == .all {
                settings.baselineReset = Date()
            }
            settings.coverage = coverage
            preferences.categories[category] = settings
        }
    }

    func setCareObservationMissing(_ missing: Bool, day: CivilDay, category: CareObservationCategory) {
        let calendar = careObservationCalendar
        guard let date = day.date(calendar: calendar),
              CivilDay(date: date, timeZone: calendar.timeZone) == day,
              date < calendar.startOfDay(for: Date()) else { return }
        updateCareObservationPreferences { preferences in
            var settings = preferences.categories[category, default: .init()]
            settings.missingDays.removeAll { $0 == day }
            if missing {
                settings.missingDays.append(day)
            }
            preferences.categories[category] = settings
        }
    }

    func restartCareObservationComparison(for category: CareObservationCategory) {
        appReview.cancelScheduledRequest()
        updateCareObservationPreferences { preferences in
            preferences.categories[category, default: .init()].baselineReset = Date()
        }
    }

    func hideCareObservation(_ observation: CareObservation) {
        appReview.cancelScheduledRequest()
        guard observation.babyID == selectedID else { return }
        updateCareObservationPreferences { preferences in
            preferences.categories[observation.category, default: .init()].hiddenEpisodes
                .append(observation.episodeDays)
        }
    }

    private func updateCareObservationPreferences(_ update: (inout CareObservationPreferences) -> Void) {
        guard !diaryRemovalInProgress, let babyID = baby?.id else { return }
        update(&careObservationPreferencesByBaby[babyID, default: .init()])
        saveCareObservationPreferences()
        refreshCareObservations()
    }

    private func saveCareObservationPreferences() {
        guard let careObservationDefaults else { return }
        if careObservationPreferencesByBaby.isEmpty {
            careObservationDefaults.removeObject(forKey: careObservationPreferenceKey)
        } else if let data = try? JSONEncoder().encode(careObservationPreferencesByBaby) {
            careObservationDefaults.set(data, forKey: careObservationPreferenceKey)
        }
    }

    private func refreshCareObservations() {
        observationMidnightTask?.cancel()
        observationMidnightTask = nil
        let preferences = careObservationPreferences
        var snapshot = CareObservationSnapshot(babyID: baby?.id)
        guard preferences.isEnabled, let babyID = snapshot.babyID else {
            observationSnapshot = snapshot
            return
        }
        let calendar = preferences.calendar
        for category in CareObservationCategory.allCases {
            guard let settings = preferences.categories[category], settings.coverage == .all else { continue }
            let evaluation = CareObservationDetector.evaluate(
                events: events, babyID: babyID, now: snapshot.evaluatedAt, calendar: calendar,
                baselineReset: settings.baselineReset,
                incompleteDays: settings.missingDays, categories: [category]
            )
            snapshot.eligibleCategories.formUnion(evaluation.eligibleCategories)
            // Backfilled events can move an episode's start. Keep overlapping comparisons hidden.
            for observation in evaluation.observations where !settings.hiddenEpisodes.contains(where: {
                $0.overlaps(observation.episodeDays)
            }) {
                if observation.isActive {
                    snapshot.active.append(observation)
                } else {
                    snapshot.history.append(observation)
                }
            }
        }
        snapshot.history.sort { lhs, rhs in
            lhs.lastDay == rhs.lastDay ? lhs.id < rhs.id : lhs.lastDay > rhs.lastDay
        }
        snapshot.history = Array(snapshot.history.prefix(5))
        observationSnapshot = snapshot

        // System midnight notifications follow the device zone. The diary zone can differ while travelling.
        if preferences.categories.values.contains(where: { $0.coverage == .all }),
           let midnight = calendar.dateInterval(of: .day, for: snapshot.evaluatedAt)?.end
        {
            observationMidnightTask = Task { [weak self] in
                do {
                    try await Task.sleep(for: .seconds(max(0.1, midnight.timeIntervalSinceNow)))
                } catch { return }
                guard !Task.isCancelled, let self, !diaryRemovalInProgress else { return }
                refreshCareObservations()
            }
        }
    }
}

/// Keeps injected stores and UI fixtures independent of the app's notification center.
@MainActor
final class IsolatedFeedingReminderScheduler: FeedingReminderScheduling {
    private let permission: FeedingReminderAuthorization
    let liveActivitiesEnabled: Bool
    private(set) var pending: FeedingReminderRequest?
    private(set) var activityRequest: FeedingReminderRequest?
    private var activityShown = false

    init(authorization: FeedingReminderAuthorization, liveActivitiesEnabled: Bool = false) {
        permission = authorization
        self.liveActivitiesEnabled = liveActivitiesEnabled
    }

    func liveActivities() -> [FeedingReminderLiveActivity] {
        guard let request = activityRequest else { return [] }
        return [.init(id: request.token, token: request.token, state: activityShown ? .shown : .pending)]
    }

    func scheduleLiveActivity(_ request: FeedingReminderRequest) throws {
        activityRequest = request
        activityShown = false
    }

    func endLiveActivities(except activityID: String?) async {
        if activityRequest?.token != activityID {
            activityRequest = nil
            activityShown = false
        }
    }

    func showScheduledActivity() {
        activityShown = true
    }

    func authorization() async -> FeedingReminderAuthorization {
        permission
    }

    func requestAuthorization() async throws {}
    func notificationState() async -> FeedingReminderNotificationState {
        .init(pendingToken: pending?.token)
    }

    func schedule(_ request: FeedingReminderRequest) async throws {
        pending = request
    }

    func removePending() {
        pending = nil
    }

    func removeDelivered() {}
}
