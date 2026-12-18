import SwiftUI

private let todaySummaryMetadataColor = AppDesign.Palette.primaryText.opacity(0.76)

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
    return minutes >= 60 ? "\(minutes / 60) ч \(minutes % 60) мин" : "\(minutes) мин"
}

func sleepDurationText(from start: Date, to end: Date) -> String {
    // The time pickers show whole minutes. Compare the same endpoints the user sees.
    let calendar = Calendar.current
    let startMinute = calendar.dateInterval(of: .minute, for: start)?.start ?? start
    let endMinute = calendar.dateInterval(of: .minute, for: end)?.start ?? end
    let displayed = durationText(endMinute.timeIntervalSince(startMinute))
    let actual = durationText(end.timeIntervalSince(start))
    return displayed == actual ? displayed : "≈\(displayed)"
}

extension CareEvent {
    var detail: String {
        switch kind {
        case .breast:
            let sides = breastDurations()
            return "Л \(durationText(sides.left)) · П \(durationText(sides.right))"
        case .bottle: return "\(bottleType.label) · \(volumeML) мл"
        case .diaper: return diaperType.label
        case .sleep: return end.map { sleepDurationText(from: start, to: $0) } ?? "Спит сейчас"
        }
    }

    var isActive: Bool {
        end == nil && (kind == .breast || kind == .sleep)
    }
}

struct ContentView: View {
    private struct SavedConfirmation: Identifiable {
        let id = UUID()
        let message: String
        let color: Color
        let accessibilityIdentifier: String
        let stoolEventID: UUID?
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
    private let pro = MalyshPro.shared
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasRevealedToday = !AppDesign.Motion.animationsEnabled
    @State private var statusReveal: CGFloat = AppDesign.Motion.animationsEnabled ? 0 : 1
    @State private var tab = 0
    @State private var actionGridFitsTwoColumns = true
    @State private var todayEventID: UUID?
    @State private var showFeed = false
    @State private var showReminderFeed = false
    @State private var savedConfirmation: SavedConfirmation?
    @State private var pendingBottle: (source: FeedingDialogSource, type: BottleType)?
    @State private var showDiaper = false
    @State private var showWidgetSleep = false
    @State private var showSettings = false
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
    @State private var widgetRouteInbox = WidgetRouteInbox.shared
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

    private var hasReviewBlockingPresentation: Bool {
        hasCareDialog || pendingBottle != nil
            || showSettings || showHealthSettings || showsProPaywall || showsHealthOnboarding
            || showPhotos || editing != nil || editingMeasurement != nil
            || adjustingStart != nil
            || healthDraftPresented || todayHealthEditor != nil || healthMeasurementID != nil
            || !todayObservationPath.isEmpty || childPath.count > 0 || !healthPath.isEmpty
            || (profileHealthParentPath?.count ?? 0) > 0
            || todayEventID != nil
            || photoPresentationBusy || profilePhotoAddBusy || albumPresentationBusy
    }

    var body: some View {
        TabView(selection: manualTabSelection) {
            NavigationStack(path: $todayObservationPath) { today }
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
        .sheet(item: $todayHealthEditor, onDismiss: { didDismissHealthPlacementSheet() }, content: todayHealthSheet)
        .environment(\.healthDraftPresented, $healthDraftPresented)
        .environment(\.healthVisitMeasurement, healthVisitMeasurement)
        .tint(AppDesign.Palette.accent)
        .safeAreaInset(edge: .top, spacing: 0) {
            if store.invitation != nil {
                familyConnectionStatus
            }
        }
        .sheet(item: $editing, onDismiss: didDismissSheet) { presentation in
            let event = presentation.event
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
        .sheet(item: $adjustingStart) { event in
            ActiveTimerStartEditor(store: store, event: event)
        }
        .sheet(item: $editingMeasurement, onDismiss: {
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
            }
        }
        .sheet(isPresented: $showSettings, onDismiss: {
            inviteOnOpen = false
            didDismissHealthPlacementSheet()
        }) {
            SettingsView(store: store, inviteOnOpen: inviteOnOpen)
        }
        .sheet(isPresented: $showHealthSettings, onDismiss: {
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
        }
        .sheet(isPresented: $showPhotos, onDismiss: didDismissSheet) {
            NavigationStack {
                PhotoGalleryView(store: store, isPresentedModally: true, isPresenting: .constant(false))
            }
            .presentationSizing(.page)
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
        }
        .onChange(of: widgetRouteInbox.pending) { receiveWidgetRoute() }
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
        .onChange(of: widgetRouteInbox.pendingHealth, initial: true) { openPendingHealthLink() }
        .onChange(of: canHandleHealthLink) { openPendingHealthLink() }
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
                            title: "Кормление",
                            subtitle: hasActiveBreastTimer ? "Таймер уже идёт" : "Грудь или бутылочка",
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
                            title: "Подгузник",
                            subtitle: "Записать смену",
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
                            title: "Сон",
                            subtitle: hasActiveSleepTimer ? "Таймер уже идёт" : "Начать таймер",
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
                            title: "Сводка",
                            subtitle: "Как прошёл день",
                            symbol: "chart.bar.fill",
                            color: AppDesign.Palette.cardBackground,
                            id: "action.summary"
                        ) { tab = 2 }
                            .revealEffect(hasRevealedToday, delay: 0.28)
                    }
                    .onGeometryChange(for: Bool.self) { geometry in
                        geometry.size.width >= AppDesign.Metrics.actionTwoColumnMinimumWidth
                    } action: { fits in
                        actionGridFitsTwoColumns = fits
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

    private var activeCardRemoval: AnyTransition {
        guard AppDesign.Motion.animationsEnabled else { return .identity }
        if reduceMotion {
            return .opacity.animation(.linear(duration: 0.15))
        }
        return .opacity.combined(with: .scale(scale: 0.97, anchor: .top))
    }

    private var summaryTransition: AnyTransition {
        guard AppDesign.Motion.animationsEnabled else { return .opacity }
        if reduceMotion {
            return .opacity.animation(.linear(duration: 0.15))
        }
        return .opacity.combined(with: .scale(scale: 0.98, anchor: .top))
            .animation(.easeOut(duration: 0.22))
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
                VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                    Label(savedConfirmation.message, systemImage: "checkmark.circle")
                        .accessibilityIdentifier(savedConfirmation.accessibilityIdentifier)
                    if stoolEventForConfirmation != nil {
                        let layout = dynamicTypeSize.isAccessibilitySize
                            ? AnyLayout(VStackLayout(alignment: .leading, spacing: AppDesign.Spacing.related))
                            : AnyLayout(HStackLayout(spacing: AppDesign.Spacing.group))

                        layout {
                            Button {
                                guard let event = stoolEventForConfirmation else { return }
                                clearStoolConfirmation()
                                editing = EventPresentation(event: event, mode: .stored, opensStoolDetails: true)
                            } label: {
                                Text("Указать подробности")
                                    .frame(minWidth: AppDesign.Metrics.minimumTouch,
                                           minHeight: AppDesign.Metrics.minimumTouch)
                            }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("today.stool.details")

                            Button(action: clearStoolConfirmation) {
                                Label("Закрыть", systemImage: "xmark")
                                    .labelStyle(.iconOnly)
                                    .frame(minWidth: AppDesign.Metrics.minimumTouch,
                                           minHeight: AppDesign.Metrics.minimumTouch)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .font(.subheadline)
                .foregroundStyle(AppDesign.Palette.primaryText)
                .diaryCard(color: savedConfirmation.color)
                .transition(savedConfirmationTransition)
            }
            currentCareSummary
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
            Text(store.baby?.name ?? "Малыш")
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

    private var currentCareSummary: some View {
        let includesBreastfeeding = store.feedingReminders.includesBreastfeeding
        let wakeTimes = store.events.filter { $0.kind == .sleep }.compactMap(\.end)
        let active = store.active
        let sleep = active.filter { $0.kind == .sleep }
        let breast = active.filter { $0.kind == .breast }

        return TimelineView(.everyMinute) { _ in
            let now = Date()
            let latestFeed = CareEvent.latestFeedingAnchor(in: store.events, at: now,
                                                           includesBreastfeeding: includesBreastfeeding)
            // «Последнее кормление» reports the latest feed, excluded from reminders or not;
            // only the countdown and the overdue line follow the last feed that counts.
            let lastFeeding = store.events.lazy.filter {
                ($0.kind == .bottle || (includesBreastfeeding && $0.kind == .breast && $0.end != nil))
                    && $0.feedingReferenceDate <= now
            }.map(\.feedingReferenceDate).max()
            let interval: (anchor: Date, dueAt: Date)? = if breast.isEmpty, let latestFeed {
                store.feedingReminders.displayDueAt(for: latestFeed).map { dueAt in
                    (anchor: latestFeed.feedingReferenceDate, dueAt: dueAt)
                }
            } else {
                nil
            }
            let wakeTime = wakeTimes.lazy.filter { $0 <= now }.max()
            let dueAt = interval?.dueAt
            let remaining = dueAt?.timeIntervalSince(now)
            let balanced = remaining.map { $0 >= 30 * 60 && $0 <= 90 * 60 } ?? false
            let hasSleep = !sleep.isEmpty || wakeTime != nil
            let hasFeeding = !breast.isEmpty || lastFeeding != nil
            let split = balanced && hasSleep && sleep.count <= 1
            let feedingPrimary = !breast.isEmpty || (remaining.map { $0 < 30 * 60 } ?? false)
            let columns = split && actionGridFitsTwoColumns && dynamicTypeSize <= .large
            let separateFields = split || (feedingPrimary && hasSleep)
            let fieldInset = separateFields ? AppDesign.Spacing.row : 0
            let layout = columns
                ? AnyLayout(HStackLayout(alignment: .top, spacing: AppDesign.Spacing.group))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: AppDesign.Spacing.group))

            VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
                layout {
                    if hasSleep {
                        VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                            if split, let event = sleep.first {
                                TimerCard(
                                    event: event,
                                    isPending: store.isPendingPartnerEvent(event.id),
                                    showsControls: false,
                                    editStart: store.isPendingPartnerEvent(event.id) ? nil : {
                                        adjustingStart = event
                                    },
                                    finish: { finishTimer(event) },
                                    switchSide: {}
                                )
                                .activeCardAppearance(enabled: hasRevealedToday, backdrop: .clear)
                            } else if !sleep.isEmpty {
                                ForEach(sleep) { event in
                                    activeTimer(event, compact: feedingPrimary)
                                }
                            } else if let wakeTime {
                                Label(split ? "Бодрствует" : "После пробуждения", systemImage: "sun.max")
                                    .font(.headline)
                                Text(durationText(now.timeIntervalSince(wakeTime)))
                                    .font(split || feedingPrimary ? .subheadline.bold() : .title.bold())
                                    .monospacedDigit()
                                if split {
                                    Text("с \(wakeTime.formatted(date: .omitted, time: .shortened))")
                                        .font(.subheadline)
                                        .foregroundStyle(todaySummaryMetadataColor)
                                }
                            }
                        }
                        .diaryCard(
                            color: separateFields && !columns ? AppDesign.Palette.sleep : .clear,
                            inset: fieldInset
                        )
                    }

                    if hasFeeding {
                        VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                            if !breast.isEmpty {
                                ForEach(breast) { event in
                                    activeTimer(event)
                                }
                            } else if let lastFeeding {
                                feedingSummary(
                                    interval: interval,
                                    lastFeeding: lastFeeding,
                                    now: now,
                                    balanced: split,
                                    emphasized: feedingPrimary || !hasSleep
                                )
                                .transition(summaryTransition)
                            }
                        }
                        .diaryCard(
                            color: separateFields && !columns ? AppDesign.Palette.feeding : .clear,
                            inset: fieldInset
                        )
                    }

                    if !hasSleep, !hasFeeding {
                        Label(
                            includesBreastfeeding
                                ? "Пока нет записей о сне и кормлении"
                                : "Пока нет записей о сне и кормлении из бутылочки",
                            systemImage: "heart.fill"
                        )
                        .font(.headline)
                    }
                }
                .background {
                    if columns {
                        HStack(spacing: AppDesign.Spacing.group) {
                            RoundedRectangle(cornerRadius: AppDesign.Radius.card).fill(AppDesign.Palette.sleep)
                            RoundedRectangle(cornerRadius: AppDesign.Radius.card).fill(AppDesign.Palette.feeding)
                        }
                        .accessibilityHidden(true)
                    }
                }

                if split, let event = sleep.first {
                    activityTarget(event) {
                        TimerFinishButton(event: event, compact: false, fullWidth: true) { finishTimer(event) }
                    }
                }
                if split, let lastFeeding {
                    Text("Последнее кормление \(durationText(now.timeIntervalSince(lastFeeding))) назад")
                        .font(.subheadline)
                        .foregroundStyle(todaySummaryMetadataColor)
                        .padding(.horizontal, fieldInset)
                }
            }
            .diaryCard(
                color: separateFields || (!hasSleep && !hasFeeding) ? AppDesign.Palette.cardBackground
                    : feedingPrimary || !hasSleep ? AppDesign.Palette.feeding : AppDesign.Palette.sleep,
                inset: separateFields ? AppDesign.Spacing.group : AppDesign.Spacing.contentInset
            )
        }
        .cardDrawingReveal(progress: statusReveal)
        .transition(.opacity)
    }

    private func activeTimer(_ event: CareEvent, compact: Bool = false) -> some View {
        activityTarget(event) {
            TimerCard(
                event: event,
                isPending: store.isPendingPartnerEvent(event.id),
                compact: compact,
                editStart: store.isPendingPartnerEvent(event.id) ? nil : { adjustingStart = event },
                finish: { finishTimer(event) },
                switchSide: { store.switchSide(event) }
            )
            .activeCardAppearance(enabled: hasRevealedToday, backdrop: .clear)
        }
        .transition(.asymmetric(insertion: .identity, removal: activeCardRemoval))
    }

    private func activityTarget(_ event: CareEvent, @ViewBuilder content: () -> some View) -> some View {
        content()
            .id("activity.\(event.id.uuidString)")
            .onScrollVisibilityChange(threshold: 0.9) { visible in
                if visible {
                    visibleActiveIDs.insert(event.id)
                } else {
                    visibleActiveIDs.remove(event.id)
                }
            }
    }

    private func feedingSummary(
        interval: (anchor: Date, dueAt: Date)?, lastFeeding: Date, now: Date, balanced: Bool, emphasized: Bool
    ) -> some View {
        let dueAt = interval?.dueAt
        let elapsed = durationText(now.timeIntervalSince(lastFeeding))

        return VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
            if let interval, interval.dueAt <= now {
                Label("Время кормления", systemImage: "bell.fill")
                    .font(.title2.bold())
                Text("После кормления прошло \(durationText(now.timeIntervalSince(interval.anchor)))")
                    .foregroundStyle(todaySummaryMetadataColor)
                Button {
                    clearStoolConfirmation()
                    showReminderFeed = true
                } label: {
                    Text("Записать кормление")
                        .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : nil)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityIdentifier("today.reminder.feed")
                .confirmationDialog("Кормление", isPresented: $showReminderFeed, titleVisibility: .visible) {
                    feedingOptions(from: .reminder)
                }
            } else if let dueAt {
                let countdown = durationText(ceil(dueAt.timeIntervalSince(now) / 60) * 60)
                if balanced {
                    Label("Кормление", systemImage: "heart.fill").font(.headline)
                }
                Text(balanced ? "через \(countdown)" : "Кормление через \(countdown)")
                    .font(emphasized ? .title2.bold() : .subheadline.bold())
                    .monospacedDigit()
                    .accessibilityIdentifier("today.feeding.countdown")
                Text("в \(dueAt.formatted(date: .omitted, time: .shortened))")
                    .foregroundStyle(todaySummaryMetadataColor)
                if !balanced {
                    Text("Последнее кормление \(elapsed) назад")
                        .foregroundStyle(todaySummaryMetadataColor)
                }
            } else if emphasized {
                Label("Последнее кормление", systemImage: "heart.fill")
                    .font(.headline)
                    .accessibilityIdentifier("today.feeding.last")
                Text("\(elapsed) назад").font(.title.bold()).monospacedDigit()
            } else {
                Text("Последнее кормление \(elapsed) назад")
                    .foregroundStyle(todaySummaryMetadataColor)
                    .accessibilityIdentifier("today.feeding.last")
            }
        }
        .font(.subheadline)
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
        let message: String
        let identifier: String
        switch event.kind {
        case .sleep:
            message = "Сон сохранён · \(event.detail)"
            identifier = "today.sleep.saved"
        case .breast:
            message = "Кормление сохранено · \(event.detail)"
            identifier = "today.event.saved"
        case .bottle:
            message = "Бутылочка сохранена · \(event.detail)"
            identifier = "today.event.saved"
        case .diaper:
            message = "Подгузник записан · \(event.detail)"
            identifier = "today.event.saved"
        }
        let confirmation = SavedConfirmation(
            message: message,
            color: event.kind.tint,
            accessibilityIdentifier: identifier,
            stoolEventID: offersStoolDetails ? event.id : nil
        )
        withAnimation(AppDesign.Motion.state) {
            savedConfirmation = confirmation
        }
        AccessibilityNotification.Announcement(message).post()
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
                    HealthHomeListView(store: store.health, baby: baby, page: page, title: page.title)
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
            NavigationStack {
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
            hasBlockingPresentation: healthDraftPresented || todayHealthEditor != nil || editing != nil
                || editingMeasurement != nil || showSettings || showHealthSettings || showPhotos
                || photoPresentationBusy || profilePhotoAddBusy || albumPresentationBusy || hasCareDialog
                || widgetRouteAwaitsSheetDismissal || proPaywallSource != nil,
            healthAccessPending: store.healthAccessPending,
            selectedBabyID: store.baby?.id,
            healthBabyID: store.health.babyID,
            healthReady: store.health.isReady,
            healthHasError: store.health.error != nil,
            records: store.health.records
        )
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
            store.errorMessage = "Эта запись о здоровье недоступна в текущем дневнике."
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
        pendingWidgetRoute = route
        openPendingWidgetRoute()
    }

    private func openPendingWidgetRoute() {
        guard store.ready, todayHealthEditor == nil, !showHealthSettings,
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
            activityRouteTask = Task { await openActivityRoute(route) }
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
            store.errorMessage = "Дневник недоступен. Проверьте доступ к нему и попробуйте ещё раз."
            return
        }
        do {
            guard !store.diaryRemovalInProgress else { throw AppStore.ActivityActionFailure.unavailable }
            try? await store.refresh()
            guard !Task.isCancelled else { return }
            guard !store.diaryRemovalInProgress, !store.cloudSwitchInProgress else {
                throw AppStore.ActivityActionFailure.unavailable
            }
            try store.refreshAccess()
            guard store.visibleBabies.contains(where: { $0.id == babyID }),
                  try store.persistence.babyObject(id: babyID) != nil
            else {
                store.errorMessage = "Дневник недоступен. Проверьте доступ к нему и попробуйте ещё раз."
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
            try await waitForPartnerRecord(eventID: eventID, babyID: babyID)
        } catch {
            guard !Task.isCancelled else { return }
            store.errorMessage = error.localizedDescription
            return
        }
    }

    /// A remote alert can arrive before its CloudKit record. Use the normal
    /// background import pipeline while the user is in the target diary.
    private func waitForPartnerRecord(eventID: UUID, babyID: UUID) async throws {
        guard PartnerPushConfiguration.current != nil else {
            store.errorMessage = "Запись недоступна. Возможно, она была удалена или доступ к дневнику изменился."
            return
        }
        tab = 0
        for _ in 0 ..< 12 {
            try await Task.sleep(for: .seconds(1))
            guard store.selectedID == babyID, store.visibleBabies.contains(where: { $0.id == babyID }) else { return }
            if let event = store.selectedEvent(id: eventID) {
                showActivity(event)
                return
            }
        }
        store.errorMessage = "Запись пока недоступна. Проверьте синхронизацию дневника."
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
        guard !hasCareDialog, editing == nil, editingMeasurement == nil, !showSettings, !showHealthSettings,
              !showPhotos, !photoPresentationBusy, !profilePhotoAddBusy, !albumPresentationBusy,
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

private struct TimerCard: View {
    let event: CareEvent
    /// A pending partner timer is read-only except Stop, so switching sides
    /// stays disabled while the finish button keeps working.
    let isPending: Bool
    var compact = false
    var showsControls = true
    var editStart: (() -> Void)?
    let finish: () -> Void
    let switchSide: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(alignment: .leading, spacing: showsControls ? 14 : AppDesign.Spacing.related) {
                Label(
                    event.kind == .sleep ? "Малыш спит" : "Кормление · \(event.side.label.lowercased()) грудь",
                    systemImage: event.kind.symbol
                )
                .font(.headline)
                .padding(.trailing, editStart != nil && !isPending ? 36 : 0)
                if isPending {
                    Label("Ожидает синхронизации", systemImage: "icloud")
                        .font(AppDesign.Typography.note)
                        .foregroundStyle(AppDesign.Palette.secondaryText)
                }
                Text(event.start, style: .timer)
                    .font(!showsControls ? .subheadline.bold() : compact ? .title3.bold() : .largeTitle.bold())
                    .monospacedDigit()
                    .accessibilityLabel("Прошло \(durationText(event.elapsed(now: context.date)))")
                if let editStart, !isPending {
                    ActiveTimerStartLine(
                        start: event.start,
                        now: context.date,
                        action: editStart
                    )
                } else if !showsControls {
                    Text("с \(event.start.formatted(date: .omitted, time: .shortened))")
                        .font(.subheadline)
                        .foregroundStyle(todaySummaryMetadataColor)
                }
                if showsControls {
                    if event.kind == .breast {
                        let sides = event.breastDurations(now: context.date)
                        Text("Левая: \(durationText(sides.left)) · Правая: \(durationText(sides.right))")
                            .font(.subheadline)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: AppDesign.Spacing.row) {
                                switchSideButton(compact: true)
                                TimerFinishButton(event: event, compact: true, finish: finish)
                            }
                            VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
                                switchSideButton(compact: false)
                                TimerFinishButton(event: event, compact: false, finish: finish)
                            }
                        }
                    } else {
                        TimerFinishButton(event: event, compact: compact, finish: finish)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .topTrailing) {
                if let editStart, !isPending {
                    ActiveTimerEditButton(
                        start: event.start,
                        now: context.date,
                        identifier: "timer.start.\(event.id.uuidString)",
                        action: editStart
                    )
                }
            }
        }
    }

    private func switchSideButton(compact: Bool) -> some View {
        Button(action: switchSide) {
            Label(compact ? "Сменить" : "Сменить грудь", systemImage: "arrow.left.arrow.right")
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .tint(AppDesign.Palette.primaryText)
        .disabled(isPending)
        .accessibilityLabel("Сменить грудь")
        .accessibilityIdentifier("timer.switch.\(event.id.uuidString)")
    }
}

private struct TimerFinishButton: View {
    let event: CareEvent
    let compact: Bool
    var fullWidth = false
    let finish: () -> Void

    private var finishSymbol: String {
        event.kind == .sleep ? "sun.max.fill" : "checkmark.circle.fill"
    }

    private var finishLabel: String {
        event.kind == .sleep ? "Завершить сон" : "Завершить кормление"
    }

    var body: some View {
        Button(action: finish) {
            Label(compact ? "Завершить" : finishLabel, systemImage: finishSymbol)
                .frame(maxWidth: fullWidth ? .infinity : nil)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .tint(AppDesign.Palette.accent)
        .foregroundStyle(AppDesign.Palette.onAccent)
        .accessibilityLabel(finishLabel)
        .accessibilityIdentifier("timer.finish.\(event.id.uuidString)")
    }
}
