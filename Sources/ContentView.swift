import SwiftUI

extension EventKind {
    var symbol: String {
        switch self {
        case .breast: "heart.fill"
        case .bottle: "waterbottle.fill"
        case .diaper: "drop.fill"
        case .sleep: "moon.zzz.fill"
        }
    }

    var tint: Color {
        switch self {
        case .breast, .bottle: AppDesign.Palette.feeding
        case .diaper: AppDesign.Palette.diaper
        case .sleep: AppDesign.Palette.sleep
        }
    }
}

func durationText(_ seconds: TimeInterval) -> String {
    let minutes = max(0, Int(seconds / 60))
    let units: Set<Duration.UnitsFormatStyle.Unit> = minutes >= 60 ? [.hours, .minutes] : [.minutes]
    return Duration.seconds(minutes * 60).formatted(
        .units(allowed: units, width: .abbreviated, zeroValueUnits: .show(length: 1))
    )
}

func sleepDurationParts(from start: Date, to end: Date) -> (minutes: Int, approximate: Bool) {
    // The time pickers show whole minutes. Compare the same endpoints the user sees.
    let calendar = Calendar.current
    let startMinute = calendar.dateInterval(of: .minute, for: start)?.start ?? start
    let endMinute = calendar.dateInterval(of: .minute, for: end)?.start ?? end
    let displayedSeconds = endMinute.timeIntervalSince(startMinute)
    let actualSeconds = end.timeIntervalSince(start)
    let displayedMinutes = max(0, Int(displayedSeconds / 60))
    let matchesMinute = displayedMinutes == max(0, Int(actualSeconds / 60))
    return (displayedMinutes, !matchesMinute)
}

func sleepDurationText(from start: Date, to end: Date) -> String {
    let duration = sleepDurationParts(from: start, to: end)
    let displayed = durationText(Double(duration.minutes * 60))
    return duration.approximate ? String(localized: "≈\(displayed)") : displayed
}

extension CareEvent {
    var detail: String {
        switch kind {
        case .breast:
            let sides = breastDurations()
            return String(localized: "Л \(durationText(sides.left)) · П \(durationText(sides.right))")
        case .bottle: return String(localized: "\(bottleType.label) · \(volumeML) мл")
        case .diaper: return diaperType.label
        case .sleep: return end.map { sleepDurationText(from: start, to: $0) } ?? String(localized: "Спит сейчас")
        }
    }

    var isActive: Bool {
        end == nil && (kind == .breast || kind == .sleep)
    }
}

struct ContentView: View {
    private struct SavedConfirmation: Identifiable {
        let id = UUID()
        let title: String
        let detail: String
        let color: Color
        let accessibilityIdentifier: String
        let stoolEventID: UUID?

        var message: String {
            String(localized: "\(title) · \(detail)")
        }
    }

    private enum FeedingDialogSource {
        case tile, reminder
    }

    private enum ProPaywallSource {
        case shortcut, healthProfile, healthTab, healthLink
    }

    private enum EventPresentationMode {
        case standard, newDiaper, stored, pendingRecord
    }

    private struct EventPresentation: Identifiable {
        let event: CareEvent
        var mode: EventPresentationMode = .standard
        var opensStoolDetails = false

        var id: UUID {
            event.id
        }
    }

    @Bindable var store: AppStore
    @Binding var medicalArchivePresented: Bool
    @Binding var archivePresentationActive: Bool
    @Binding var archiveDismissalGeneration: UUID
    private let pro = MalyshPro.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasRevealedToday = !AppDesign.Motion.animationsEnabled
    @State private var statusReveal: CGFloat = AppDesign.Motion.animationsEnabled ? 0 : 1
    @State private var tab = 0
    @State private var todayEventID: UUID?
    @State private var showFeed = false
    @State private var showReminderFeed = false
    @State private var savedConfirmation: SavedConfirmation?
    @State private var pendingBottle: (source: FeedingDialogSource, type: BottleType)?
    @State private var showDiaper = false
    @State private var showWidgetSleep = false
    @State private var showSettings = false
    @State private var opensMedicalArchiveAfterSettings = false
    @State private var awaitsMedicalArchiveDismissal = false
    @State private var showHealthSettings = false
    @State private var showsProPaywall = false
    @State private var proPaywallSource: ProPaywallSource?
    @State private var didUnlockHealthPaywall = false
    @State private var showsHealthOnboarding = false
    @State private var inviteOnOpen = false
    @State private var todayObservationPath: [CareObservationRoute] = []
    @State private var childPath = NavigationPath()
    @AppStorage("health.separateTab") private var healthSeparateTab = false
    @AppStorage("health.showToday") private var healthShowToday = true
    @AppStorage(healthOnboardingCompletedKey) private var healthOnboardingCompleted = false
    @State private var healthTabVisible = false
    @State private var healthPath = NavigationPath()
    @State private var profileHealthParentPath: NavigationPath?
    @State private var healthDraftPresented = false
    @State private var todayHealthEditor: TodayHealthPresentation?
    @State private var editingMeasurement: MeasurementPresentation?
    @State private var healthMeasurementID: UUID?
    @State private var showPhotos = false
    @State private var photoPresentationBusy = false
    @State private var profilePhotoAddBusy = false
    @State private var albumPresentationBusy = false
    @State private var editing: EventPresentation?
    @State private var adjustingStart: CareEvent?
    @State private var pendingWidgetRoute: WidgetRoute?
    @State private var activityRouteTask: Task<Void, Never>?
    @State private var activeActivityRoute: WidgetRoute?
    @State private var widgetRouteInbox = WidgetRouteInbox.shared
    @State private var milestonePrompt: MilestonePrompt?
    @State private var milestoneInitialSound = false
    @State private var milestonePresentation: MilestoneSnapshot?
    @State private var milestonePresentationScope: MilestoneLifecycle.Scope?
    @State private var milestonePresented = false
    @State private var milestoneDismissing = false
    @State private var milestonePostcard = false
    @State private var milestoneReplay = 0
    @State private var milestoneReplayHandoff = MilestoneReplayHandoff()
    @State private var milestoneSelectedRoute: MilestoneRoute?
    @State private var activeRouteBlockingSheets: Set<RouteBlockingSheet> = []
    @State private var widgetRouteAwaitsSheetDismissal = false
    @State private var visibleWidgetActions: Set<String> = []
    @State private var widgetActionScrollRequest = 0
    @State private var activityScrollTarget: UUID?
    @State private var activityScrollRequest = 0
    @State private var activityTargetTab = 0
    @State private var handledTodayActivityScrollRequest = 0
    @State private var visibleActiveIDs: Set<UUID> = []

    private var hasCareDialog: Bool {
        showFeed || showReminderFeed || showDiaper || showWidgetSleep || store.errorMessage != nil
    }

    private var archiveBlocksPresentation: Bool {
        opensMedicalArchiveAfterSettings || awaitsMedicalArchiveDismissal || archivePresentationActive
    }

    private var hasReviewBlockingPresentation: Bool {
        archiveBlocksPresentation || hasCareDialog || pendingBottle != nil
            || showSettings || showHealthSettings || showsProPaywall || showsHealthOnboarding
            || showPhotos || editing != nil || editingMeasurement != nil
            || adjustingStart != nil
            || healthDraftPresented || todayHealthEditor != nil || healthMeasurementID != nil
            || !todayObservationPath.isEmpty || childPath.count > 0 || !healthPath.isEmpty
            || (profileHealthParentPath?.count ?? 0) > 0
            || todayEventID != nil
            || photoPresentationBusy || profilePhotoAddBusy || albumPresentationBusy
            || milestonePrompt != nil || milestonePresentation != nil || milestonePresented
    }

    var body: some View {
        TabView(selection: manualTabSelection) {
            NavigationStack(path: $todayObservationPath) {
                today.navigationDestination(isPresented: $milestonePostcard) {
                    if let snapshot = milestonePresentation, milestonePresentationScope == store.milestoneScope {
                        MilestonePostcardView(
                            payload: snapshot.payload, viewer: store.milestoneViewer, isPushed: true, store: store
                        )
                        .toolbarVisibility(.hidden, for: .tabBar)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button("Закрыть", systemImage: "xmark", action: dismissMilestone)
                                    .accessibilityIdentifier("milestone.postcard.close")
                            }
                        }
                    }
                }
            }
            .tabItem { Label("Сегодня", systemImage: "sun.max.fill") }.tag(0)
            NavigationStack {
                AdaptiveHistoryView(
                    store: store,
                    edit: edit,
                    activityTarget: activityTargetTab == 1 ? activityScrollTarget : nil,
                    activityScrollRequest: $activityScrollRequest
                )
            }
            .tabItem { Label("История", systemImage: "clock.fill") }.tag(1)
            NavigationStack { AdaptiveStatisticsView(store: store, edit: edit) }
                .tabItem { Label("Статистика", systemImage: "chart.bar.fill") }.tag(2)
            NavigationStack(path: childNavigationPath) {
                ChildProfileView(
                    store: store,
                    editingMeasurement: $editingMeasurement,
                    photoAddPresentationBusy: $profilePhotoAddBusy,
                    albumPresentationBusy: $albumPresentationBusy,
                    onAlbumDismiss: didDismissSheet,
                    showsHealth: !healthTabVisible,
                    openHealth: openHealthFromProfile
                )
                .navigationDestination(for: HealthProfileDestination.self) { _ in
                    healthHome(path: childNavigationPath)
                }
                .navigationDestination(for: HealthHomeRoute.self, destination: healthHomeDestination)
                .navigationDestination(for: HealthRoute.self, destination: healthDestination)
            }
            .tabItem {
                Label {
                    Text("Малыш")
                } icon: {
                    Image("BabyBear").renderingMode(.template)
                }
            }.tag(3)
            if healthTabVisible, store.healthProAccess.allowsHealth {
                NavigationStack(path: $healthPath) {
                    healthHome(path: $healthPath)
                        .navigationDestination(for: HealthHomeRoute.self, destination: healthHomeDestination)
                        .navigationDestination(for: HealthRoute.self, destination: healthDestination)
                }
                .tabItem {
                    Label("Здоровье", systemImage: "cross.case")
                        .accessibilityIdentifier("health.tab")
                }
                .tag(4)
            }
        }
        .sheet(item: $todayHealthEditor, onDismiss: {
            activeRouteBlockingSheets.remove(.todayHealth)
            didDismissHealthPlacementSheet()
        }) { presentation in
            todayHealthSheet(presentation).onAppear { activeRouteBlockingSheets.insert(.todayHealth) }
        }
        .environment(\.healthDraftPresented, $healthDraftPresented)
        .environment(\.healthVisitMeasurement, healthVisitMeasurement)
        .tint(AppDesign.Palette.accent)
        .safeAreaInset(edge: .top, spacing: 0) {
            if store.invitation != nil {
                familyConnectionStatus
            }
        }
        .allowsHitTesting(!showsMilestoneOverlay)
        .accessibilityHidden(showsMilestoneOverlay)
        .overlay {
            if showsMilestoneOverlay, let snapshot = milestonePresentation {
                milestoneOverlay(snapshot)
                    .transition(.opacity)
            }
        }
        .environment(\.milestoneCelebrationStore, store)
        .environment(\.milestoneReplayHandoff, milestoneReplayHandoff)
        .sheet(item: $editing, onDismiss: {
            activeRouteBlockingSheets.remove(.event)
            didDismissSheet()
        }) { presentation in
            let event = presentation.event
            Group {
                if presentation.mode == .pendingRecord {
                    let pending = store.isPendingPartnerEvent(event.id) ? store.selectedEvent(id: event.id) : nil
                    ZStack {
                        if let pending {
                            pendingEventDetail(pending)
                        }
                    }
                    // Reopen from history after import rather than editing the push snapshot.
                    .onChange(of: pending == nil, initial: true) { _, unavailable in
                        if unavailable {
                            editing = nil
                        }
                    }
                } else if event.babyID == store.selectedID, store.isPendingPartnerEvent(event.id) {
                    pendingEventDetail(store.selectedEvent(id: event.id) ?? event)
                } else if event.babyID == store.selectedID {
                    let isStored = presentation.mode == .stored ||
                        (presentation.mode == .standard && store.selectedEvent(id: event.id) != nil)
                    let original = presentation.mode == .stored ? event : nil
                    EventEditor(event: event,
                                isNew: !isStored,
                                opensStoolDetails: presentation.opensStoolDetails,
                                store: store,
                                creatorLabel: store.authorLabel(for: event.createdBy, babyID: event.babyID),
                                lastEditorLabel: event.lastEditedBy.map { store.authorLabel(
                                    for: $0,
                                    babyID: event.babyID
                                ) },
                                onSave: { saved in
                                    try store.save(saved, replacing: original)
                                    if !isStored {
                                        showSavedConfirmation(for: saved)
                                    }
                                },
                                onDelete: isStored ? { try store.delete(event) } : nil)
                        .id(event.id)
                }
            }
            .onAppear { activeRouteBlockingSheets.insert(.event) }
        }
        .sheet(item: $adjustingStart, onDismiss: { activeRouteBlockingSheets.remove(.timer) }) { event in
            ActiveTimerStartEditor(store: store, event: event)
                .onAppear { activeRouteBlockingSheets.insert(.timer) }
        }
        .sheet(item: $editingMeasurement, onDismiss: {
            activeRouteBlockingSheets.remove(.measurement)
            let wasHealthMeasurement = healthMeasurementID != nil
            healthMeasurementID = nil
            if wasHealthMeasurement {
                didDismissHealthPlacementSheet()
            } else {
                didDismissSheet()
            }
        }) { presentation in
            if presentation.id != healthMeasurementID || store.healthProAccess.allowsHealth {
                MeasurementEditor(store: store, measurement: presentation.measurement, isNew: presentation.isNew)
                    .onAppear { activeRouteBlockingSheets.insert(.measurement) }
            }
        }
        .sheet(isPresented: $showSettings, onDismiss: {
            activeRouteBlockingSheets.remove(.settings)
            inviteOnOpen = false
            if opensMedicalArchiveAfterSettings {
                opensMedicalArchiveAfterSettings = false
                awaitsMedicalArchiveDismissal = true
                DispatchQueue.main.async { medicalArchivePresented = true }
            } else {
                didDismissHealthPlacementSheet()
            }
        }) {
            SettingsView(store: store, inviteOnOpen: inviteOnOpen, openMedicalArchive: {
                opensMedicalArchiveAfterSettings = true
                showSettings = false
            })
            .onAppear { activeRouteBlockingSheets.insert(.settings) }
        }
        .onChange(of: archiveDismissalGeneration) { _, _ in
            awaitsMedicalArchiveDismissal = false
            if widgetRouteInbox.pendingHealth != nil || widgetRouteInbox.pendingMilestone != nil {
                pendingWidgetRoute = nil
            } else if widgetRouteInbox.pending != nil {
                receiveWidgetRoute()
            }
            didDismissHealthPlacementSheet()
        }
        .onChange(of: archiveBlocksPresentation) { _, blocked in
            if blocked, let route = activeActivityRoute {
                activityRouteTask?.cancel()
                activityRouteTask = nil
                activeActivityRoute = nil
                if pendingWidgetRoute == nil {
                    pendingWidgetRoute = route
                }
            }
        }
        .sheet(isPresented: $showHealthSettings, onDismiss: {
            activeRouteBlockingSheets.remove(.healthSettings)
            didDismissHealthPlacementSheet(fromHealthSettings: true)
            openPendingHealthLink()
        }) {
            NavigationStack {
                HealthSettingsView(store: store)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Готово") { showHealthSettings = false }
                                .accessibilityIdentifier("health.settings.done")
                        }
                    }
            }
            .onAppear { activeRouteBlockingSheets.insert(.healthSettings) }
        }
        .fullScreenCover(isPresented: $showPhotos, onDismiss: {
            activeRouteBlockingSheets.remove(.photos)
            didDismissSheet()
        }) {
            NavigationStack {
                PhotoGalleryView(store: store, isPresentedModally: true, isPresenting: .constant(false))
            }
            .onAppear { activeRouteBlockingSheets.insert(.photos) }
        }
        .fullScreenCover(isPresented: $showsProPaywall, onDismiss: didDismissProPaywall) {
            HealthEntryCover(
                pro: pro,
                store: store,
                showsOnboarding: $showsHealthOnboarding,
                onFinish: finishHealthOnboarding,
                onClose: { showsProPaywall = false }
            )
        }
        .onChange(of: pro.showsShortcutPaywall, initial: true) {
            presentShortcutPaywallIfNeeded()
        }
        .onChange(of: pro.access.allowsAutomation) { _, allowsAutomation in
            if allowsAutomation {
                pro.showsShortcutPaywall = false
                if proPaywallSource == .shortcut {
                    showsProPaywall = false
                }
            }
        }
        .onChange(of: hasCareDialog) { _, isPresented in
            if !isPresented {
                presentShortcutPaywallIfNeeded()
            }
        }
        .onChange(of: hasReviewBlockingPresentation, initial: true) { _, isPresented in
            store.appReview.setReviewBlockingPresentation(isPresented)
        }
        .task(id: savedConfirmationTimeoutID) {
            guard savedConfirmationTimeoutID != nil else { return }
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            withAnimation(AppDesign.Motion.state) {
                savedConfirmation = nil
            }
        }
        .onChange(of: tab) {
            store.appReview.cancelScheduledRequest()
            if tab != 0 {
                clearStoolConfirmation()
            }
        }
        .onChange(of: showFeed) { _, isPresented in
            guard !isPresented else { return }
            schedulePendingManual(after: .tile)
        }
        .onChange(of: showReminderFeed) { _, isPresented in
            guard !isPresented else { return }
            schedulePendingManual(after: .reminder)
        }
        .onChange(of: store.selectedID) {
            store.appReview.cancelScheduledRequest()
            savedConfirmation = nil
            pendingBottle = nil
            visibleActiveIDs.removeAll()
            showReminderFeed = false
            todayEventID = nil
            todayObservationPath.removeAll()
            childPath = NavigationPath()
            profileHealthParentPath = nil
            healthPath = NavigationPath()
            healthDraftPresented = false
            todayHealthEditor = nil
            showHealthSettings = false
            editing = nil
            adjustingStart = nil
            editingMeasurement = nil
            showPhotos = false
            photoPresentationBusy = false
            profilePhotoAddBusy = false
            albumPresentationBusy = false
        }
        .onChange(of: store.joinedDiaryID) { _, id in
            if id != nil {
                tab = 0
            }
        }
        .onChange(of: store.invitationNotice, initial: true) { _, notice in
            if let notice {
                store.errorMessage = notice
            }
        }
        .onAppear { receiveWidgetRoute() }
        .onDisappear {
            activityRouteTask?.cancel()
            activityRouteTask = nil
            activeActivityRoute = nil
        }
        .onChange(of: widgetRouteInbox.pending) { receiveWidgetRoute() }
        .onChange(of: widgetRouteInbox.pendingMilestone, initial: true) { _, route in
            guard store.milestonesEnabled else { return }
            milestoneSelectedRoute = nil
            guard route != nil else { return }
            milestonePrompt = nil
            activityRouteTask?.cancel()
            activityRouteTask = nil
            activeActivityRoute = nil
            pendingWidgetRoute = nil
        }
        .onChange(of: milestoneRouteAction, initial: true) { _, action in
            handleMilestoneRoute(action)
        }
        .onChange(of: canPromptMilestone) { _, canPrompt in
            if !canPrompt {
                milestonePrompt = nil
            }
        }
        .onChange(of: milestonePrompt != nil) { _, isPrompting in
            if !isPrompting {
                openPendingWidgetRoute()
                presentShortcutPaywallIfNeeded()
            }
        }
        .onChange(of: store.milestoneScope) {
            if milestonePrompt?.scope != store.milestoneScope {
                milestonePrompt = nil
            }
            milestoneReplayHandoff.clear()
            if milestonePresentation != nil, milestonePresentationScope != store.milestoneScope {
                dismissMilestone()
            }
        }
        .onChange(of: healthSeparateTab, initial: true) { updateHealthTab() }
        .onChange(of: store.healthProAccess, initial: true) {
            updateHealthTab()
            if store.healthProAccess.allowsHealth, showsProPaywall, !showsHealthOnboarding,
               proPaywallSource == .healthProfile || proPaywallSource == .healthLink
            {
                didUnlockHealthPaywall = true
                showsProPaywall = false
            }
            openPendingHealthLink()
        }
        .onChange(of: healthDraftPresented) {
            updateHealthTab()
            openPendingHealthLink()
            if !healthDraftPresented {
                presentShortcutPaywallIfNeeded()
            }
        }
        .onChange(of: store.health.epoch) { todayHealthEditor = nil }
        .onChange(of: widgetRouteInbox.pendingHealth, initial: true) { _, route in
            if route != nil {
                pendingWidgetRoute = nil
                activityRouteTask?.cancel()
                activityRouteTask = nil
                activeActivityRoute = nil
            }
            openPendingHealthLink()
        }
        .onChange(of: canHandleHealthLink) { openPendingHealthLink() }
        .milestoneSoundAlert(isPresented: Binding(
            get: { milestonePrompt != nil },
            set: {
                if !$0 {
                    milestonePrompt = nil
                }
            }
        ), onChoose: openConfirmedMilestone)
        .alert(
            "Не удалось выполнить действие",
            isPresented: Binding(get: { store.errorMessage != nil }, set: {
                if !$0 {
                    store.errorMessage = nil
                }
            })
        ) {
            Button("Понятно") { store.errorMessage = nil }
        } message: { Text(store.errorMessage ?? "") }
    }

    private var familyConnectionStatus: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
            if let failure = store.familyConnectionFailure {
                Text(failure).font(.subheadline)
                Button("Попробовать снова") {
                    Task { await store.retryRestoration() }
                }
                Button("Отменить подключение", role: .cancel) {
                    store.cancelInvitation()
                }
            } else if store.cloudSwitchInProgress {
                ProgressView("Подключаем iCloud")
            } else if store.isImportingFamily {
                ProgressView("Синхронизируем семейный дневник")
            } else {
                ProgressView("Подключаем семейный дневник")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(AppDesign.Spacing.contentInset)
        .background(.regularMaterial)
    }

    private var today: some View {
        DiaryAdaptiveLayout { isExpanded in
            DiaryPanes(isExpanded: isExpanded) {
                todayActions(isExpanded: isExpanded)
            } detail: {
                TodayRecentPane(store: store, selectedID: $todayEventID, openHistory: { tab = 1 }, edit: edit)
            }
        }
        .navigationTitle("Сегодня")
        .navigationBarTitleDisplayMode(.large)
        .navigationDestination(for: CareObservationRoute.self) { route in
            CareObservationDestination(store: store, route: route, edit: edit)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showSettings = true } label: { Image(systemName: "gearshape") }
                    .accessibilityLabel("Настройки").accessibilityIdentifier("settings.open")
            }
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    ForEach(EventKind.allCases, id: \.self) { kind in
                        Button("\(kind.label) вручную") { addManual(kind) }
                    }
                } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Добавить запись за прошлое время")
                    .accessibilityIdentifier("manual.add")
            }
        }
    }

    private func todayActions(isExpanded: Bool) -> some View {
        ScrollViewReader { scrollProxy in
            let healthBaby = healthShowToday && store.healthProAccess.allowsHealth ? store.baby : nil
            HealthTodayProjectionView(store: store.health, baby: healthBaby) { health in
                DiaryRootScroll {
                    milestoneTodayCard
                    todayHeader
                        .revealEffect(hasRevealedToday)
                    if let suggestionID = store.inviteSuggestionID, suggestionID == store.selectedID {
                        inviteSuggestion
                            .revealEffect(hasRevealedToday, delay: 0.04)
                    }
                    todayStatus
                    healthTodayCard(health, aboveActions: true)

                    ActionTileGrid {
                        ActionTile(
                            title: String(localized: "Кормление"),
                            subtitle: hasActiveBreastTimer
                                ? String(localized: "Таймер уже идёт")
                                : String(localized: "Грудь или бутылочка"),
                            symbol: "heart.fill",
                            color: AppDesign.Palette.feeding,
                            id: "action.feed"
                        ) {
                            clearStoolConfirmation()
                            showFeed = true
                        }
                        .id("widget.breast")
                        .onScrollVisibilityChange(threshold: 0.8) { updateWidgetActionVisibility(
                            "breast",
                            visible: $0
                        ) }
                        .revealEffect(hasRevealedToday, delay: 0.16)
                        .confirmationDialog("Кормление", isPresented: $showFeed, titleVisibility: .visible) {
                            feedingOptions(from: .tile)
                        }
                        .disabled(hasActiveBreastTimer)
                        ActionTile(
                            title: String(localized: "Подгузник"),
                            subtitle: String(localized: "Записать смену"),
                            symbol: "drop.fill",
                            color: AppDesign.Palette.diaper,
                            id: "action.diaper"
                        ) {
                            clearStoolConfirmation()
                            showDiaper = true
                        }
                        .id("widget.diaper")
                        .onScrollVisibilityChange(threshold: 0.8) { updateWidgetActionVisibility(
                            "diaper",
                            visible: $0
                        ) }
                        .revealEffect(hasRevealedToday, delay: 0.20)
                        .confirmationDialog("Подгузник", isPresented: $showDiaper, titleVisibility: .visible) {
                            ForEach(DiaperType.allCases, id: \.self) { type in
                                Button(type.label) {
                                    if let event = store.diaper(type) {
                                        showSavedConfirmation(for: event, offersStoolDetails: type != .wet)
                                    }
                                }
                                .accessibilityIdentifier("diaper.\(type.rawValue)")
                            }
                            Button("Указать подробности") { addManual(.diaper, diaperType: .dirty) }
                                .accessibilityIdentifier("diaper.details")
                        }
                        .tint(AppDesign.Palette.primaryText)
                        ActionTile(
                            title: String(localized: "Сон"),
                            subtitle: hasActiveSleepTimer
                                ? String(localized: "Таймер уже идёт")
                                : String(localized: "Начать таймер"),
                            symbol: "moon.zzz.fill",
                            color: AppDesign.Palette.sleep,
                            id: "action.sleep"
                        ) {
                            clearStoolConfirmation()
                            Task { await store.start(.sleep) }
                        }
                        .id("widget.sleep")
                        .onScrollVisibilityChange(threshold: 0.8) { updateWidgetActionVisibility(
                            "sleep",
                            visible: $0
                        ) }
                        .revealEffect(hasRevealedToday, delay: 0.24)
                        .confirmationDialog("Сон", isPresented: $showWidgetSleep, titleVisibility: .visible) {
                            if !hasActiveSleepTimer {
                                Button("Начать сон") { Task { await store.start(.sleep) } }
                                    .accessibilityIdentifier("widget.sleep.start")
                            }
                            Button("Отмена", role: .cancel) {}
                        }
                        .disabled(hasActiveSleepTimer)
                        ActionTile(
                            title: String(localized: "Сводка"),
                            subtitle: String(localized: "Как прошёл день"),
                            symbol: "chart.bar.fill",
                            color: AppDesign.Palette.cardBackground,
                            id: "action.summary"
                        ) { tab = 2 }
                            .revealEffect(hasRevealedToday, delay: 0.28)
                    }
                    healthTodayCard(health, aboveActions: false)
                    if let observation = store.careObservationSnapshot.active.first {
                        CareObservationHomeCard(observation: observation)
                            .revealEffect(hasRevealedToday, delay: 0.32)
                    }
                    if !isExpanded {
                        TodayRecentEvents(store: store, openHistory: { tab = 1 }, openEvent: edit)
                            .revealEffect(hasRevealedToday, delay: 0.34)
                    }
                }
                .task { await revealTodayIfNeeded() }
                .animation(activeAnimation, value: activeIDs)
            }
            .onAppear {
                if let route = pendingWidgetRoute {
                    scrollProxy.scrollTo("widget." + route.destination.rawValue, anchor: .center)
                    openPendingWidgetRoute()
                }
                if tab == 0, activityTargetTab == 0, let activityScrollTarget,
                   handledTodayActivityScrollRequest != activityScrollRequest
                {
                    handledTodayActivityScrollRequest = activityScrollRequest
                    scrollProxy.scrollTo("activity." + activityScrollTarget.uuidString, anchor: .center)
                }
            }
            .onChange(of: widgetActionScrollRequest) {
                if let route = pendingWidgetRoute {
                    scrollProxy.scrollTo("widget." + route.destination.rawValue, anchor: .center)
                }
            }
            .onChange(of: activeIDs) { oldIDs, newIDs in
                scrollToNewActiveCard(from: oldIDs, to: newIDs, using: scrollProxy)
            }
            .onChange(of: activityScrollRequest) {
                if tab == 0, activityTargetTab == 0, let activityScrollTarget,
                   handledTodayActivityScrollRequest != activityScrollRequest
                {
                    handledTodayActivityScrollRequest = activityScrollRequest
                    let request = activityScrollRequest
                    Task { @MainActor in
                        await Task.yield()
                        guard request == activityScrollRequest else { return }
                        scrollProxy.scrollTo("activity." + activityScrollTarget.uuidString, anchor: .center)
                    }
                }
            }
        }
    }

    private var activeIDs: [UUID] {
        store.active.map(\.id)
    }

    private var hasActiveBreastTimer: Bool {
        store.active.contains { $0.kind == .breast }
    }

    private var hasActiveSleepTimer: Bool {
        store.active.contains { $0.kind == .sleep }
    }

    private var activeAnimation: Animation {
        guard AppDesign.Motion.animationsEnabled, !reduceMotion else { return .linear(duration: 0) }
        return AppDesign.Motion.flip
    }

    private var savedConfirmationTransition: AnyTransition {
        reduceMotion || !AppDesign.Motion.animationsEnabled
            ? .opacity : .move(edge: .top).combined(with: .opacity)
    }

    private var savedConfirmationAnimation: Animation {
        reduceMotion ? .linear(duration: 0.15) : AppDesign.Motion.state
    }

    private var savedConfirmationTimeoutID: UUID? {
        stoolEventForConfirmation == nil ? savedConfirmation?.id : nil
    }

    private var stoolEventForConfirmation: CareEvent? {
        guard let id = savedConfirmation?.stoolEventID,
              !store.isPendingPartnerEvent(id),
              let event = store.selectedEvent(id: id),
              event.kind == .diaper, event.diaperType != .wet, event.stoolDetails == nil
        else { return nil }

        return event
    }

    private func clearStoolConfirmation() {
        if savedConfirmation?.stoolEventID != nil {
            savedConfirmation = nil
        }
    }

    private var todayStatus: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.section) {
            if let savedConfirmation {
                ConfirmationBanner(
                    color: savedConfirmation.color,
                    title: savedConfirmation.title,
                    detail: savedConfirmation.detail,
                    accessibilityIdentifier: savedConfirmation.accessibilityIdentifier,
                    actions: stoolEventForConfirmation == nil ? nil : ConfirmationBanner.Actions(
                        openDetails: {
                            guard let event = stoolEventForConfirmation else { return }
                            clearStoolConfirmation()
                            editing = EventPresentation(event: event, mode: .stored, opensStoolDetails: true)
                        },
                        dismiss: clearStoolConfirmation
                    )
                )
                .transition(savedConfirmationTransition)
            }
            careSummary
        }
        .animation(activeAnimation, value: activeIDs)
        .animation(savedConfirmationAnimation, value: savedConfirmation?.id)
    }

    private func scrollToNewActiveCard(from oldIDs: [UUID], to newIDs: [UUID], using scrollProxy: ScrollViewProxy) {
        let addedIDs = newIDs.filter { !oldIDs.contains($0) }
        visibleActiveIDs.formIntersection(newIDs)
        guard let addedID = addedIDs.first else { return }
        let target = "activity.\(addedID.uuidString)"
        let diaryID = store.selectedID
        Task { @MainActor in
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(60))
            guard tab == 0, store.selectedID == diaryID,
                  store.active.contains(where: { $0.id == addedID }),
                  !visibleActiveIDs.contains(addedID)
            else { return }
            if reduceMotion || !AppDesign.Motion.animationsEnabled {
                scrollProxy.scrollTo(target, anchor: .center)
            } else {
                withAnimation(AppDesign.Motion.flip) {
                    scrollProxy.scrollTo(target, anchor: .center)
                }
            }
        }
    }

    private func revealTodayIfNeeded() async {
        guard !hasRevealedToday else { return }
        if AppDesign.Motion.animationsEnabled {
            try? await Task.sleep(for: .milliseconds(40))
        }
        guard !Task.isCancelled else { return }
        if !AppDesign.Motion.animationsEnabled {
            statusReveal = 1
            hasRevealedToday = true
            return
        }
        if reduceMotion {
            withAnimation(.linear(duration: 0.15)) {
                statusReveal = 1
            }
            hasRevealedToday = true
            return
        }
        withAnimation(AppDesign.Motion.reveal.delay(0.06)) {
            statusReveal = 1
        }
        hasRevealedToday = true
    }

    private var todayHeader: some View {
        ChildHeader(
            diaryIsShared: store.isSharedDiary,
            identityAction: .init(identifier: "child.profile.open", hint: "Открывает профиль ребёнка и измерения",
                                  action: openChildProfile)
        ) {
            Button { showPhotos = true } label: {
                ChildPhotoAvatar(store: store)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Фотографии малыша")
            .accessibilityIdentifier("photo.gallery.open")
            .accessibilityValue(ChildPhotoAvatar.accessibilityValue(for: store))
        } name: {
            Text(store.baby?.name ?? String(localized: "app.name"))
        } details: {
            TimelineView(.everyMinute) { context in
                if let age = store.baby?.ageLabel(now: context.date) {
                    Text(age)
                } else {
                    Text(context.date, format: .dateTime.day().month(.wide))
                }
            }
        } trailing: {
            PhotoAddButton(
                store: store,
                isPresenting: $photoPresentationBusy,
                onDismiss: didDismissSheet,
                handlesServiceErrors: true
            )
        }
    }

    @ViewBuilder
    private func feedingOptions(from source: FeedingDialogSource) -> some View {
        Button("Левая грудь") { Task { await store.start(.breast, side: .left) } }
            .accessibilityIdentifier("feed.left")
        Button("Правая грудь") { Task { await store.start(.breast, side: .right) } }
            .accessibilityIdentifier("feed.right")
        Button("Бутылочка: смесь") {
            pendingBottle = (source, .formula)
            closeFeedingDialog(source)
        }
        .accessibilityIdentifier("feed.bottle")
        Button("Бутылочка: молоко") {
            pendingBottle = (source, .expressed)
            closeFeedingDialog(source)
        }
        .accessibilityIdentifier("feed.bottle.expressed")
    }

    private func closeFeedingDialog(_ source: FeedingDialogSource) {
        switch source {
        case .tile: showFeed = false
        case .reminder: showReminderFeed = false
        }
    }

    private func schedulePendingManual(after source: FeedingDialogSource) {
        guard let pending = pendingBottle, pending.source == source else { return }
        pendingBottle = nil
        let bottleType = pending.type
        let diaryID = store.selectedID
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            guard tab == 0, store.selectedID == diaryID else { return }
            addManual(.bottle, bottleType: bottleType)
        }
    }

    private var careSummary: some View {
        let includesBreastfeeding = store.feedingReminders.includesBreastfeeding
        let events = store.events
        let active = store.active

        return TimelineView(.everyMinute) { _ in
            let state = CareSummaryState(
                now: Date(),
                events: events,
                active: active,
                includesBreastfeeding: includesBreastfeeding,
                dueAt: { store.feedingReminders.displayDueAt(for: $0) }
            )
            CareSummary(
                state: state,
                actions: CareSummaryActions(
                    isPending: { store.isPendingPartnerEvent($0.id) },
                    finish: finishTimer,
                    switchSide: { store.switchSide($0) },
                    editStart: { adjustingStart = $0 },
                    openFeedingReminder: openFeedingReminder,
                    activityVisibilityChanged: { event, visible in
                        if visible {
                            visibleActiveIDs.insert(event.id)
                        } else {
                            visibleActiveIDs.remove(event.id)
                        }
                    }
                ),
                isRevealed: hasRevealedToday,
                feedingDialogIsPresented: $showReminderFeed
            ) {
                feedingOptions(from: .reminder)
            }
            .cardDrawingReveal(progress: statusReveal)
            .transition(.opacity)
        }
    }

    private func openFeedingReminder() {
        clearStoolConfirmation()
        showReminderFeed = true
    }

    private func finishTimer(_ event: CareEvent) {
        clearStoolConfirmation()
        if store.isPendingPartnerEvent(event.id) {
            finishPendingTimer(event)
            return
        }
        let requestedEnd = Date()
        store.perform {
            try store.finish(eventID: event.id, babyID: event.babyID, at: requestedEnd)
            guard event.babyID == store.selectedID,
                  let saved = store.selectedEvent(id: event.id), saved.end == requestedEnd
            else { return }
            showSavedConfirmation(for: saved)
        }
    }

    /// A pending partner timer has no local row: Stop finishes the mirrored
    /// CloudKit record through the runtime, which updates the overlay itself.
    private func finishPendingTimer(_ event: CareEvent) {
        Task {
            do {
                try await CareActivityRuntime.current.finish(eventID: event.id, babyID: event.babyID)
            } catch {
                store.errorMessage = error.localizedDescription
                return
            }

            if let saved = store.selectedEvent(id: event.id), saved.end != nil {
                showSavedConfirmation(for: saved)
            }
        }
    }

    private func showSavedConfirmation(for event: CareEvent, offersStoolDetails: Bool = false) {
        guard event.babyID == store.selectedID else { return }
        let title: String
        let detail: String
        let identifier: String
        switch event.kind {
        case .sleep:
            title = String(localized: "Сон сохранён")
            detail = event.detail
            identifier = "today.sleep.saved"
        case .breast:
            title = String(localized: "Кормление сохранено")
            let sides = event.breastDurations()
            detail = String(
                localized: "Левая \(durationText(sides.left)) · Правая \(durationText(sides.right))"
            )
            identifier = "today.event.saved"
        case .bottle:
            title = String(localized: "Бутылочка сохранена")
            detail = event.detail
            identifier = "today.event.saved"
        case .diaper:
            title = String(localized: "Подгузник записан")
            detail = event.detail
            identifier = "today.event.saved"
        }
        let confirmation = SavedConfirmation(
            title: title,
            detail: detail,
            color: event.kind.tint,
            accessibilityIdentifier: identifier,
            stoolEventID: offersStoolDetails ? event.id : nil
        )
        withAnimation(AppDesign.Motion.state) {
            savedConfirmation = confirmation
        }
        AccessibilityNotification.Announcement(confirmation.message).post()
    }

    private var inviteSuggestion: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
            Label("Ведите дневник вместе", systemImage: "person.2")
                .font(.headline)
            Text("Пригласите второго родителя, чтобы записи были доступны вам обоим")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: AppDesign.Spacing.row) { inviteSuggestionActions }
                VStack(alignment: .leading) { inviteSuggestionActions }
            }
            .buttonStyle(.borderless)
        }
        .diaryCard(color: AppDesign.Palette.cardBackground)
    }

    @ViewBuilder
    private var inviteSuggestionActions: some View {
        Button("Пригласить") {
            inviteOnOpen = true
            showSettings = true
            // Settings auto-invites once iCloud is ready; enable it right away
            // so the invite sheet appears without a disabled intermediate state.
            if !store.persistence.cloudEnabled {
                store.requestCloud(true)
            }
        }
        .frame(minHeight: AppDesign.Metrics.minimumTouch)
        Button("Позже") { store.dismissInviteSuggestion() }
            .frame(minHeight: AppDesign.Metrics.minimumTouch)
            .accessibilityIdentifier("onboarding.invite.later")
    }

    private var childNavigationPath: Binding<NavigationPath> {
        Binding(get: { childPath }, set: { path, transaction in
            if let parent = profileHealthParentPath, path.count <= parent.count {
                profileHealthParentPath = nil
            }

            $childPath.transaction(transaction).wrappedValue = path
        })
    }

    private func openChildProfile() {
        if healthDraftPresented, profileHealthParentPath != nil {
            tab = 3
            return
        }
        childPath = NavigationPath()
        profileHealthParentPath = nil
        tab = 3
    }

    @ViewBuilder private func healthHome(path: Binding<NavigationPath>) -> some View {
        if store.healthProAccess.allowsHealth, let baby = store.baby {
            HealthHomeView(store: store.health, baby: baby, sync: store.healthSync, appStore: store, path: path) {
                showHealthSettings = true
            }
            .id(baby.id)
        }
    }

    @ViewBuilder private func healthHomeDestination(_ route: HealthHomeRoute) -> some View {
        if store.healthProAccess.allowsHealth, let baby = store.baby {
            Group {
                switch route {
                case let .page(page):
                    HealthHomeListView(store: store.health, baby: baby, page: page, title: page.title,
                                       appStore: store)
                case .facilities:
                    HealthFacilitiesView(store: store.health)
                }
            }
            // `.automatic` would inherit the root's large title; pushed Health screens stay inline.
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func isImminent(_ projection: HealthProjection) -> Bool {
        if case .imminent = projection.today {
            return true
        }

        return false
    }

    @ViewBuilder private func healthTodayCard(_ projection: HealthProjection?, aboveActions: Bool) -> some View {
        if store.healthProAccess.allowsHealth, let projection, let baby = store.baby,
           isImminent(projection) == aboveActions
        {
            let epoch = store.health.epoch
            HealthTodayContextCard(
                projection: projection,
                openVisit: { openHealth(.visit($0)) },
                openStage: { age in openHealth { $0.append(HealthHomeRoute.page(.stage(age))) } }
            ) { editor in
                guard store.healthProAccess.allowsHealth, !healthDraftPresented,
                      todayHealthEditor == nil, store.selectedID == baby.id,
                      store.health.babyID == baby.id, store.health.epoch == epoch else { return }
                todayHealthEditor = TodayHealthPresentation(baby: baby, epoch: epoch, editor: editor)
            }
        }
    }

    private struct TodayHealthPresentation: Identifiable {
        let id = UUID()
        let baby: Baby
        let epoch: UUID
        let editor: HealthTodayEditor
    }

    @ViewBuilder private func todayHealthSheet(_ presentation: TodayHealthPresentation) -> some View {
        let baby = presentation.baby
        let health = store.health
        if store.healthProAccess.allowsHealth, store.selectedID == baby.id, health.epoch == presentation.epoch {
            HealthFormStack {
                switch presentation.editor {
                case let .book(item):
                    HealthVisitEditor(store: health, baby: baby, items: [item])
                case let .reschedule(record):
                    HealthVisitEditor(
                        store: health, baby: baby, items: record.healthLinkedVisit?.items ?? [],
                        record: record, rescheduling: true
                    )
                case let .outcome(record, visit):
                    HealthVisitOutcomeEditor(store: health, baby: baby, record: record, visit: visit)
                }
            }
        }
    }

    private var healthVisitMeasurement: Binding<MeasurementPresentation?> {
        Binding(get: {
            editingMeasurement?.id == healthMeasurementID ? editingMeasurement : nil
        }, set: { presentation in
            guard store.healthProAccess.allowsHealth else { return }
            healthMeasurementID = presentation?.id
            editingMeasurement = presentation
        })
    }

    @ViewBuilder private func healthDestination(_ route: HealthRoute) -> some View {
        if store.healthProAccess.allowsHealth, let baby = store.baby, store.health.babyID == baby.id {
            HealthDestinationView(store: store.health, baby: baby, route: route)
                .id(baby.id)
        }
    }

    private func updateHealthTab(fromHealthSettings: Bool = false) {
        let allowsHealth = store.healthProAccess.allowsHealth
        let hasHealthMeasurement = healthMeasurementID != nil && editingMeasurement?.id == healthMeasurementID
        if !allowsHealth {
            if todayHealthEditor != nil || hasHealthMeasurement || showHealthSettings {
                widgetRouteAwaitsSheetDismissal = true
            }
            todayHealthEditor = nil
            showHealthSettings = false
            if hasHealthMeasurement {
                editingMeasurement = nil
            }
            healthDraftPresented = false
        }
        let showsTab = allowsHealth && healthSeparateTab
        if !showsTab, proPaywallSource == .healthTab {
            showsProPaywall = false
        }
        if allowsHealth {
            guard !showSettings, !showHealthSettings, healthTabVisible != showsTab,
                  !healthDraftPresented, todayHealthEditor == nil,
                  !hasHealthMeasurement else { return }
        }

        let staysOnHealth = allowsHealth && fromHealthSettings && tab == (healthTabVisible ? 4 : 3)
        if let parent = profileHealthParentPath {
            childPath = parent
            profileHealthParentPath = nil
        }
        healthPath = NavigationPath()
        if tab == 4 {
            tab = 3
        }
        healthTabVisible = showsTab
        if staysOnHealth {
            openHealth(nil)
        }
    }

    private func openHealthFromProfile() {
        guard proPaywallSource == nil else { return }
        switch store.healthProAccess {
        case .checking:
            break
        case .locked, .revoked:
            presentProPaywall(.healthProfile, showsOnboarding: !healthOnboardingCompleted)
        case .free, .purchased:
            if healthOnboardingCompleted {
                openHealth(nil)
            } else {
                presentProPaywall(.healthProfile, showsOnboarding: true)
            }
        }
    }

    private var manualTabSelection: Binding<Int> {
        Binding(get: { tab }, set: { selection in
            if selection == 4, tab != 4, !healthOnboardingCompleted {
                guard healthTabVisible, store.healthProAccess.allowsHealth else { return }
                presentProPaywall(.healthTab, showsOnboarding: true)
            } else {
                tab = selection
            }
        })
    }

    private func finishHealthOnboarding() {
        guard showsProPaywall else { return }
        healthOnboardingCompleted = true
        if store.healthProAccess.allowsHealth {
            didUnlockHealthPaywall = true
            showsProPaywall = false
        } else {
            showsHealthOnboarding = false
        }
    }

    private func openHealth(_ route: HealthRoute?) {
        openHealth { path in
            if let route {
                path.append(route)
            }
        }
    }

    private func openHealth(appending append: (inout NavigationPath) -> Void) {
        guard store.healthProAccess.allowsHealth, store.baby != nil else { return }
        if healthDraftPresented {
            tab = healthTabVisible ? 4 : 3
            return
        }

        if healthTabVisible {
            var path = NavigationPath()
            append(&path)
            if healthPath != path {
                healthPath = path
            }
            tab = 4
        } else {
            let parent = profileHealthParentPath ?? childPath
            var path = parent
            path.append(HealthProfileDestination.home)
            append(&path)
            profileHealthParentPath = parent
            if childPath != path {
                childPath = path
            }
            tab = 3
        }
    }

    private var healthLinkContext: HealthLinkContext {
        HealthLinkContext(
            access: store.healthProAccess,
            storeReady: store.ready,
            hasBlockingPresentation: archiveBlocksPresentation || healthDraftPresented || todayHealthEditor != nil ||
                editing != nil
                || editingMeasurement != nil || showSettings || showHealthSettings || showPhotos
                || photoPresentationBusy || profilePhotoAddBusy || albumPresentationBusy || hasCareDialog
                || widgetRouteAwaitsSheetDismissal || proPaywallSource != nil || milestonePrompt != nil
                || milestonePresented,
            healthAccessPending: store.healthAccessPending,
            selectedBabyID: store.baby?.id,
            healthBabyID: store.health.babyID,
            healthReady: store.health.isReady,
            healthHasError: store.health.error != nil,
            records: store.health.records
        )
    }

    private enum RouteBlockingSheet {
        case todayHealth, event, timer, measurement, settings, healthSettings, photos
    }

    @ViewBuilder private var milestoneTodayCard: some View {
        if let snapshot = store.todayMilestone {
            MilestoneTodayCard(snapshot: snapshot) {
                widgetRouteInbox.receive(MilestoneRoute(id: snapshot.id))
            } dismiss: {
                store.dismissTodayMilestone(snapshot.id)
            }
        }
    }

    private struct MilestonePrompt {
        let route: MilestoneRoute
        let scope: MilestoneLifecycle.Scope
    }

    private enum MilestoneRouteAction: Equatable {
        case wait, discard, select(MilestoneRoute), generate(MilestoneRoute, CivilDay), prompt(MilestoneRoute)
    }

    private var canPromptMilestone: Bool {
        store.milestonesEnabled && store.ready && !store.cloudSwitchInProgress && !archiveBlocksPresentation
            && !store.diaryRemovalInProgress && store.replacingDiaryID == nil && !store.milestoneRouteAccessPending
            && activeRouteBlockingSheets.isEmpty && !milestonePresented && !hasCareDialog && pendingBottle == nil
            && adjustingStart == nil && !healthDraftPresented && todayHealthEditor == nil && editing == nil
            && editingMeasurement == nil && !showSettings && !showHealthSettings && !showPhotos &&
            !photoPresentationBusy
            && !profilePhotoAddBusy && !albumPresentationBusy && !widgetRouteAwaitsSheetDismissal
            && proPaywallSource == nil
    }

    private var milestoneRouteAction: MilestoneRouteAction {
        guard canPromptMilestone, milestonePrompt == nil, let route = widgetRouteInbox.pendingMilestone
        else { return .wait }
        guard store.canOpenMilestones(for: route.id.babyID) else { return .discard }
        if store.selectedID != route.id.babyID {
            return milestoneSelectedRoute == route ? .discard : .select(route)
        }
        if store.milestoneSnapshot(for: route.id) != nil {
            return .prompt(route)
        }
        let day = CivilDay(date: Date(), timeZone: .current)
        return store.milestonesGenerated(on: day) ? .discard : .generate(route, day)
    }

    private func handleMilestoneRoute(_ action: MilestoneRouteAction) {
        switch action {
        case .wait:
            break
        case .discard:
            _ = widgetRouteInbox.takeMilestone()
        case let .select(route):
            milestoneSelectedRoute = route
            store.select(route.id.babyID)
            todayObservationPath.removeAll()
            tab = 0
        case .generate:
            store.scheduleMilestoneRefresh(.foreground)
        case let .prompt(route):
            guard milestoneRouteAction == .prompt(route),
                  let scope = store.milestoneScope, scope.babyID == route.id.babyID
            else { return }
            _ = widgetRouteInbox.takeMilestone()
            store.appReview.cancelScheduledRequest()
            todayObservationPath.removeAll()
            tab = 0
            milestonePrompt = MilestonePrompt(route: route, scope: scope)
        }
    }

    private func openConfirmedMilestone(soundEnabled: Bool) {
        guard let prompt = milestonePrompt else { return }
        milestonePrompt = nil
        guard canPromptMilestone, prompt.scope == store.milestoneScope,
              widgetRouteInbox.pendingMilestone == nil, widgetRouteInbox.pendingHealth == nil,
              widgetRouteInbox.pending == nil, pendingWidgetRoute == nil,
              let snapshot = store.milestoneSnapshot(for: prompt.route.id)
        else { return }

        milestoneReplayHandoff.clear()
        milestoneReplay = 0
        milestoneInitialSound = soundEnabled
        milestonePresented = true
        milestonePresentationScope = prompt.scope
        withAnimation(milestoneAnimation) {
            milestonePresentation = snapshot
        }
        store.markMilestoneViewed(snapshot.id)
    }

    private var showsMilestoneOverlay: Bool {
        milestonePresentation != nil && milestonePresentationScope == store.milestoneScope
            && !milestonePostcard && !milestoneDismissing
    }

    private var milestoneAnimation: Animation? {
        guard AppDesign.Motion.animationsEnabled else { return nil }
        return reduceMotion ? .linear(duration: 0.15) : AppDesign.Motion.state
    }

    private func milestoneOverlay(_ snapshot: MilestoneSnapshot) -> some View {
        MilestoneCelebrationView(
            payload: snapshot.payload,
            onClose: dismissMilestone,
            onCreatePostcard: { milestonePostcard = true },
            onReplay: { milestoneReplay += 1 }
        )
        .environment(\.milestoneInitialSound, milestoneInitialSound)
        .id(milestoneReplay)
    }

    private func dismissMilestone() {
        guard milestonePresentation != nil, !milestoneDismissing else { return }
        milestoneReplayHandoff.clear()
        withAnimation(milestoneAnimation, completionCriteria: .removed) {
            milestoneDismissing = true
            milestonePostcard = false
        } completion: {
            milestonePresentation = nil
            milestonePresented = false
            milestoneDismissing = false
            milestonePresentationScope = nil
            didDismissSheet()
        }
    }

    private var canHandleHealthLink: Bool {
        HealthLinkResolver.resolve(widgetRouteInbox.pendingHealth, in: healthLinkContext) != .wait
    }

    private func openPendingHealthLink() {
        switch HealthLinkResolver.consume(widgetRouteInbox, in: healthLinkContext) {
        case .wait:
            return
        case .paywall:
            presentProPaywall(.healthLink)
        case .unavailable:
            store.errorMessage = String(localized: "Эта запись о здоровье недоступна в текущем дневнике.")
        case let .open(route):
            openHealth(route)
        }
    }

    private func receiveWidgetRoute() {
        guard let route = widgetRouteInbox.take() else { return }
        store.appReview.cancelScheduledRequest()
        activityScrollTarget = nil
        activityScrollRequest += 1
        activityRouteTask?.cancel()
        activityRouteTask = nil
        activeActivityRoute = nil
        pendingWidgetRoute = route
        openPendingWidgetRoute()
    }

    private func openPendingWidgetRoute() {
        guard store.ready, !archiveBlocksPresentation,
              widgetRouteInbox.pendingHealth == nil, widgetRouteInbox.pendingMilestone == nil,
              todayHealthEditor == nil, !showHealthSettings, milestonePrompt == nil, !milestonePresented,
              !widgetRouteAwaitsSheetDismissal, proPaywallSource == nil,
              let route = pendingWidgetRoute else { return }
        guard route.destination == .activity || route.babyID == nil || route.babyID == store.baby?.id else {
            pendingWidgetRoute = nil
            return
        }
        // UIKit must finish dismissing the current sheet before its presenter
        // can show a widget action's anchored confirmation dialog.
        if editing != nil || editingMeasurement != nil || showSettings || showPhotos || photoPresentationBusy
            || profilePhotoAddBusy || albumPresentationBusy
        {
            widgetRouteAwaitsSheetDismissal = true
            editing = nil
            editingMeasurement = nil
            showSettings = false
            showPhotos = false
            photoPresentationBusy = false
            profilePhotoAddBusy = false
            albumPresentationBusy = false
            return
        }
        if route.destination == .activity {
            pendingWidgetRoute = nil
            startActivityRoute(route)
            return
        }
        if route.destination != .history, !todayObservationPath.isEmpty {
            todayObservationPath.removeAll()
            tab = 0
            return
        }
        let needsAction = route.destination == .breast || route.destination == .diaper ||
            (route.destination == .sleep && !store.active.contains(where: { $0.kind == .sleep }))
        if needsAction, !visibleWidgetActions.contains(route.destination.rawValue) {
            tab = 0
            widgetActionScrollRequest += 1
            return
        }
        pendingWidgetRoute = nil
        activityScrollTarget = nil
        showFeed = false
        showReminderFeed = false
        showDiaper = false
        showWidgetSleep = false
        tab = route.destination == .history ? 1 : 0
        switch route.destination {
        case .breast:
            clearStoolConfirmation()
            showFeed = true
        case .diaper:
            clearStoolConfirmation()
            showDiaper = true
        case .sleep:
            clearStoolConfirmation()
            showWidgetSleep = !store.active.contains(where: { $0.kind == .sleep })
        case .today, .history, .activity: break
        }
    }

    private func openActivityRoute(_ route: WidgetRoute) async {
        guard let babyID = route.babyID, let eventID = route.eventID else {
            store.errorMessage = String(
                localized: "Дневник недоступен. Проверьте доступ к нему и попробуйте ещё раз."
            )
            return
        }
        do {
            guard !store.diaryRemovalInProgress else { throw AppStore.ActivityActionFailure.unavailable }
            try? await store.refresh()
            guard !Task.isCancelled, !deferActivityForArchive(route) else { return }
            guard !store.diaryRemovalInProgress, !store.cloudSwitchInProgress else {
                throw AppStore.ActivityActionFailure.unavailable
            }
            try store.refreshAccess()
            guard store.visibleBabies.contains(where: { $0.id == babyID }),
                  try store.persistence.babyObject(id: babyID) != nil
            else {
                store.errorMessage = String(
                    localized: "Дневник недоступен. Проверьте доступ к нему и попробуйте ещё раз."
                )
                return
            }
            if store.selectedID != babyID {
                try store.selectAndReload(babyID)
            }
            if store.baby?.id == babyID,
               let event = try store.persistence.event(id: eventID, babyID: babyID)
            {
                showActivity(event)
                return
            }
            // A pending overlay resolves through the projection, so its detail
            // opens immediately instead of waiting for the import poll.
            if store.baby?.id == babyID, let event = store.selectedEvent(id: eventID) {
                showActivity(event)
                return
            }
            try await waitForPartnerRecord(eventID: eventID, babyID: babyID, route: route)
        } catch {
            guard !Task.isCancelled, !deferActivityForArchive(route) else { return }
            store.errorMessage = error.localizedDescription
            return
        }
    }

    private func startActivityRoute(_ route: WidgetRoute) {
        activeActivityRoute = route
        activityRouteTask = Task {
            await openActivityRoute(route)
            if !Task.isCancelled {
                activeActivityRoute = nil
            }
        }
    }

    private func deferActivityForArchive(_ route: WidgetRoute) -> Bool {
        guard archiveBlocksPresentation else { return false }
        if pendingWidgetRoute == nil {
            pendingWidgetRoute = route
        }
        return true
    }

    /// A remote alert can arrive before its CloudKit record. Use the normal
    /// background import pipeline while the user is in the target diary.
    private func waitForPartnerRecord(eventID: UUID, babyID: UUID, route: WidgetRoute) async throws {
        guard PartnerPushConfiguration.current != nil else {
            store.errorMessage = String(
                localized: "Запись недоступна. Возможно, она была удалена или доступ к дневнику изменился."
            )
            return
        }
        tab = 0
        for _ in 0 ..< 12 {
            try await Task.sleep(for: .seconds(1))
            try Task.checkCancellation()
            guard !deferActivityForArchive(route), store.selectedID == babyID,
                  store.visibleBabies.contains(where: { $0.id == babyID }) else { return }
            if let event = store.selectedEvent(id: eventID) {
                showActivity(event)
                return
            }
        }
        store.errorMessage = String(localized: "Запись пока недоступна. Проверьте синхронизацию дневника.")
    }

    private func showActivity(_ event: CareEvent) {
        showFeed = false
        showReminderFeed = false
        showDiaper = false
        showWidgetSleep = false
        activityScrollTarget = event.id
        activityTargetTab = event.isActive ? 0 : 1
        if activityTargetTab == 0 {
            todayObservationPath.removeAll()
        }
        tab = activityTargetTab
        activityScrollRequest += 1
    }

    private func updateWidgetActionVisibility(_ action: String, visible: Bool) {
        if visible {
            visibleWidgetActions.insert(action)
        } else {
            visibleWidgetActions.remove(action)
        }
        if visible {
            openPendingWidgetRoute()
        }
    }

    private func didDismissHealthPlacementSheet(fromHealthSettings: Bool = false) {
        if store.healthProAccess.allowsHealth {
            updateHealthTab(fromHealthSettings: fromHealthSettings)
        }
        didDismissSheet()
    }

    private func didDismissSheet() {
        widgetRouteAwaitsSheetDismissal = false
        openPendingWidgetRoute()
        presentShortcutPaywallIfNeeded()
    }

    private func presentProPaywall(_ source: ProPaywallSource, showsOnboarding: Bool = false) {
        guard proPaywallSource == nil else { return }
        proPaywallSource = source
        showsHealthOnboarding = showsOnboarding
        showsProPaywall = true
    }

    private func didDismissProPaywall() {
        let source = proPaywallSource
        let dismissedOnboarding = showsHealthOnboarding
        let shouldContinueHealth = didUnlockHealthPaywall && store.healthProAccess.allowsHealth
        proPaywallSource = nil
        showsHealthOnboarding = false
        didUnlockHealthPaywall = false
        if source == .shortcut {
            pro.showsShortcutPaywall = false
        } else if !shouldContinueHealth, !dismissedOnboarding {
            widgetRouteInbox.clearHealth()
        } else if shouldContinueHealth, widgetRouteInbox.pendingHealth == nil, pendingWidgetRoute == nil {
            if source == .healthProfile {
                openHealth(nil)
            } else if source == .healthTab, healthTabVisible, healthSeparateTab {
                tab = 4
            }
        }
        openPendingWidgetRoute()
        openPendingHealthLink()
        presentShortcutPaywallIfNeeded()
    }

    private func presentShortcutPaywallIfNeeded() {
        guard pro.showsShortcutPaywall else { return }
        if pro.access.allowsAutomation {
            pro.showsShortcutPaywall = false
            return
        }
        guard !archiveBlocksPresentation, milestonePrompt == nil, !milestonePresented, !hasCareDialog,
              editing == nil, editingMeasurement == nil,
              !showSettings,
              !showHealthSettings, !showPhotos, !photoPresentationBusy, !profilePhotoAddBusy, !albumPresentationBusy,
              !healthDraftPresented, todayHealthEditor == nil, !widgetRouteAwaitsSheetDismissal else { return }

        presentProPaywall(.shortcut)
    }

    private func addManual(_ kind: EventKind, bottleType: BottleType = .formula, diaperType: DiaperType = .wet) {
        guard let baby = store.baby else { return }
        clearStoolConfirmation()
        let now = Date()
        let start = (kind == .sleep || kind == .breast) ? now.addingTimeInterval(-600) : now
        let event = CareEvent(babyID: baby.id, kind: kind, start: start, end: now,
                              leftSeconds: kind == .breast ? 600 : 0,
                              bottleType: bottleType,
                              diaperType: diaperType)
        editing = EventPresentation(event: event, mode: kind == .diaper ? .newDiaper : .standard)
    }

    private func edit(_ event: CareEvent) {
        clearStoolConfirmation()
        // A pending overlay has no local row: editing would fabricate one, so the
        // sheet routes it to the read-only pending detail instead. An active
        // pending timer also lands there, never on the activity card route. A pending
        // diaper or feeding closes on import rather than reopening the push snapshot
        // in the editor over the imported row.
        if store.isPendingPartnerEvent(event.id) {
            editing = EventPresentation(event: event, mode: event.kind == .sleep ? .standard : .pendingRecord)
            return
        }
        if event.isActive {
            showActivity(event)
            return
        }
        // Diaper and feeding edits keep the copy the editor opened: an imported change
        // or deletion then rejects the save instead of being overwritten or resurrected.
        editing = EventPresentation(event: event, mode: event.kind == .sleep ? .standard : .stored)
    }

    /// The sheet content for a pending event: a read-only detail instead of the
    /// editable editor, also covering an event that became pending after
    /// `editing` was already set.
    private func pendingEventDetail(_ event: CareEvent) -> some View {
        NavigationStack {
            DiaryEventDetail(
                store: store,
                event: event,
                edit: { _ in },
                isPending: true
            )
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { editing = nil }
                        .accessibilityIdentifier("event.detail.pending.close")
                }
            }
        }
    }
}
