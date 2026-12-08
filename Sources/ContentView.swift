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
    @Bindable var store: AppStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var tab = 0
    @State private var actionGridFitsTwoColumns = true
    @State private var todayEventID: UUID?
    @State private var showFeed = false
    @State private var showReminderFeed = false
    @State private var savedSleep: CareEvent?
    @State private var showDiaper = false
    @State private var showWidgetSleep = false
    @State private var showSettings = false
    @State private var inviteOnOpen = false
    @State private var todayObservationPath: [CareObservationRoute] = []
    @State private var childPath = NavigationPath()
    @State private var editingMeasurement: MeasurementPresentation?
    @State private var showPhotos = false
    @State private var photoPresentationBusy = false
    @State private var profilePhotoAddBusy = false
    @State private var albumPresentationBusy = false
    @State private var editing: CareEvent?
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

    var body: some View {
        TabView(selection: $tab) {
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
            NavigationStack(path: $childPath) {
                ChildProfileView(
                    store: store,
                    editingMeasurement: $editingMeasurement,
                    photoAddPresentationBusy: $profilePhotoAddBusy,
                    albumPresentationBusy: $albumPresentationBusy,
                    onAlbumDismiss: resumeWidgetRouteAfterSheet
                )
            }
            .tabItem {
                Label {
                    Text("Малыш")
                } icon: {
                    Image("BabyBear").renderingMode(.template)
                }
            }.tag(3)
        }
        .tint(AppDesign.Palette.accent)
        .safeAreaInset(edge: .top, spacing: 0) {
            if store.invitation != nil {
                familyConnectionStatus
            }
        }
        .sheet(item: $editing, onDismiss: resumeWidgetRouteAfterSheet) { event in
            let isStored = store.selectedEvent(id: event.id) != nil
            EventEditor(event: event,
                        isNew: !isStored,
                        creatorLabel: store.authorLabel(for: event.createdBy, babyID: event.babyID),
                        lastEditorLabel: event.lastEditedBy.map { store.authorLabel(
                            for: $0,
                            babyID: event.babyID
                        ) },
                        onSave: { try store.save($0) },
                        onDelete: isStored ? { try store.delete(event) } : nil)
        }
        .sheet(item: $editingMeasurement, onDismiss: resumeWidgetRouteAfterSheet) { presentation in
            MeasurementEditor(store: store, measurement: presentation.measurement, isNew: presentation.isNew)
        }
        .sheet(isPresented: $showSettings, onDismiss: {
            inviteOnOpen = false
            resumeWidgetRouteAfterSheet()
        }) {
            SettingsView(store: store, inviteOnOpen: inviteOnOpen)
        }
        .sheet(isPresented: $showPhotos, onDismiss: resumeWidgetRouteAfterSheet) {
            NavigationStack {
                PhotoGalleryView(store: store, isPresentedModally: true, isPresenting: .constant(false))
            }
            .presentationSizing(.page)
        }
        .task(id: savedSleep?.id) {
            guard savedSleep != nil else { return }
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            savedSleep = nil
        }
        .onChange(of: store.selectedID) {
            savedSleep = nil
            showReminderFeed = false
            todayEventID = nil
            todayObservationPath.removeAll()
            childPath = NavigationPath()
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
            ScrollView {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.section) {
                    todayHeader
                    if let suggestionID = store.inviteSuggestionID, suggestionID == store.selectedID {
                        inviteSuggestion
                    }
                    todayStatus

                    LazyVGrid(columns: dynamicTypeSize.isAccessibilitySize || !actionGridFitsTwoColumns
                        ? [GridItem(.flexible())]
                        : [GridItem(.flexible()), GridItem(.flexible())], spacing: AppDesign.Spacing.row)
                    {
                        ActionTile(
                            title: "Кормление",
                            subtitle: "Грудь или бутылочка",
                            symbol: "heart.fill",
                            color: AppDesign.Palette.feeding,
                            id: "action.feed"
                        ) { showFeed = true }
                            .id("widget.breast")
                            .onScrollVisibilityChange(threshold: 0.8) { updateWidgetActionVisibility(
                                "breast",
                                visible: $0
                            ) }
                            .confirmationDialog("Кормление", isPresented: $showFeed, titleVisibility: .visible) {
                                feedingOptions
                            }
                        ActionTile(
                            title: "Подгузник",
                            subtitle: "Записать смену",
                            symbol: "drop.fill",
                            color: AppDesign.Palette.diaper,
                            id: "action.diaper"
                        ) { showDiaper = true }
                            .id("widget.diaper")
                            .onScrollVisibilityChange(threshold: 0.8) { updateWidgetActionVisibility(
                                "diaper",
                                visible: $0
                            ) }
                            .confirmationDialog("Подгузник", isPresented: $showDiaper, titleVisibility: .visible) {
                                ForEach(DiaperType.allCases, id: \.self) { type in
                                    Button(type.label) { store.diaper(type) }
                                        .accessibilityIdentifier("diaper.\(type.rawValue)")
                                }
                            }
                        ActionTile(
                            title: "Сон",
                            subtitle: store.active
                                .contains(where: { $0.kind == .sleep }) ? "Таймер уже идёт" : "Начать таймер",
                            symbol: "moon.zzz.fill",
                            color: AppDesign.Palette.sleep,
                            id: "action.sleep"
                        ) { Task { await store.start(.sleep) } }
                            .id("widget.sleep")
                            .onScrollVisibilityChange(threshold: 0.8) { updateWidgetActionVisibility(
                                "sleep",
                                visible: $0
                            ) }
                            .confirmationDialog("Сон", isPresented: $showWidgetSleep, titleVisibility: .visible) {
                                if !store.active.contains(where: { $0.kind == .sleep }) {
                                    Button("Начать сон") { Task { await store.start(.sleep) } }
                                        .accessibilityIdentifier("widget.sleep.start")
                                }
                                Button("Отмена", role: .cancel) {}
                            }
                        ActionTile(
                            title: "Сводка",
                            subtitle: "Как прошёл день",
                            symbol: "chart.bar.fill",
                            color: AppDesign.Palette.cardBackground,
                            id: "action.summary"
                        ) { tab = 2 }
                    }
                    if let observation = store.careObservationSnapshot.active.first {
                        CareObservationHomeCard(observation: observation)
                    }
                    if !isExpanded {
                        TodayRecentEvents(store: store, openHistory: { tab = 1 }, openEvent: edit)
                    }
                }
                .onGeometryChange(for: Bool.self) { geometry in
                    geometry.size.width >= 2 * 140 + AppDesign.Spacing.row
                } action: { fits in
                    actionGridFitsTwoColumns = fits
                }
                .padding(AppDesign.Spacing.contentInset)
            }
            .background(AppDesign.Palette.groupedBackground)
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

    @ViewBuilder
    private var todayStatus: some View {
        ForEach(store.active) { event in
            TimerCard(
                event: event,
                finish: { finishTimer(event) },
                switchSide: { store.switchSide(event) }
            )
            .id("activity.\(event.id.uuidString)")
        }
        if let savedSleep, savedSleep.babyID == store.selectedID {
            let message = "Сон сохранён · \(savedSleep.detail)"
            Label(message, systemImage: "checkmark.circle")
                .font(.subheadline)
                .foregroundStyle(AppDesign.Palette.primaryText)
                .diaryCard(color: AppDesign.Palette.sleep)
                .accessibilityIdentifier("today.sleep.saved")
        }
        if !store.active.contains(where: { $0.kind == .breast }) {
            currentCareSummary
        }
    }

    private var todayHeader: some View {
        HStack(spacing: AppDesign.Spacing.row) {
            Button { showPhotos = true } label: {
                ChildPhotoAvatar(store: store)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Фотографии малыша")
            .accessibilityIdentifier("photo.gallery.open")
            .accessibilityValue(ChildPhotoAvatar.accessibilityValue(for: store))
            Button(action: openChildProfile) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(store.baby?.name ?? "Малыш").font(.title3.bold())
                        if store.isSharedDiary {
                            Image(systemName: "person.2.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .accessibilityLabel("Семейный дневник")
                                .accessibilityIdentifier("family.header")
                        }
                    }
                    TimelineView(.everyMinute) { context in
                        if let age = store.baby?.ageLabel(now: context.date) {
                            Text(age).foregroundStyle(.secondary)
                        } else {
                            Text(context.date, format: .dateTime.day().month(.wide))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("child.profile.open")
            .accessibilityHint("Открывает профиль ребёнка и измерения")
            Spacer()
            PhotoAddButton(
                store: store,
                isPresenting: $photoPresentationBusy,
                onDismiss: resumeWidgetRouteAfterSheet,
                handlesServiceErrors: true
            )
        }
    }

    @ViewBuilder
    private var feedingOptions: some View {
        Button("Левая грудь") { Task { await store.start(.breast, side: .left) } }
            .accessibilityIdentifier("feed.left")
        Button("Правая грудь") { Task { await store.start(.breast, side: .right) } }
            .accessibilityIdentifier("feed.right")
        Button("Бутылочка") { addManual(.bottle) }
            .accessibilityIdentifier("feed.bottle")
    }

    private var currentCareSummary: some View {
        let feedTimes = store.events
            .filter { $0.kind == .bottle || ($0.kind == .breast && $0.end != nil) }
            .map(\.feedingReferenceDate)
        let wakeTimes = store.events.filter { $0.kind == .sleep }.compactMap(\.end)
        let activeSleep = store.active.contains { $0.kind == .sleep }

        let reminderDueAt = store.feedingReminders.inAppReminderDueAt(babyID: store.selectedID)

        return TimelineView(.everyMinute) { _ in
            let now = Date()
            let lastFeed = feedTimes.filter { $0 <= now }.max()
            let wakeTime = wakeTimes.filter { $0 <= now }.max()
            let reminderDue = reminderDueAt.map { $0 <= now } ?? false
            if reminderDue || !activeSleep {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.cardContent) {
                    if reminderDue {
                        Label("Напоминание о кормлении", systemImage: "bell.fill")
                            .font(.headline)
                        if let lastFeed {
                            Text("После кормления прошло \(durationText(now.timeIntervalSince(lastFeed)))")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        if !activeSleep, let wakeTime {
                            Text("После пробуждения прошло \(durationText(now.timeIntervalSince(wakeTime)))")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Button("Записать кормление") { showReminderFeed = true }
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                            .accessibilityIdentifier("today.reminder.feed")
                            .confirmationDialog(
                                "Кормление", isPresented: $showReminderFeed, titleVisibility: .visible
                            ) {
                                feedingOptions
                            }
                    } else if let wakeTime {
                        Label("После пробуждения", systemImage: "sun.max")
                            .font(.headline)
                        Text(durationText(now.timeIntervalSince(wakeTime)))
                            .font(.title.bold()).monospacedDigit()
                        if let lastFeed {
                            Text("Последнее кормление \(durationText(now.timeIntervalSince(lastFeed))) назад")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    } else if let lastFeed {
                        Label("Последнее кормление", systemImage: "heart.fill")
                            .font(.headline)
                        Text("\(durationText(now.timeIntervalSince(lastFeed))) назад")
                            .font(.title.bold()).monospacedDigit()
                    } else {
                        Label("Пока нет записей о сне и кормлении", systemImage: "heart.fill")
                            .font(.headline)
                    }
                }
                .foregroundStyle(AppDesign.Palette.primaryText)
                .diaryCard(color: reminderDue || wakeTime == nil ? AppDesign.Palette.feeding : AppDesign.Palette.sleep)
            }
        }
    }

    private func finishTimer(_ event: CareEvent) {
        let requestedEnd = Date()
        store.perform {
            try store.finish(eventID: event.id, babyID: event.babyID, at: requestedEnd)
            guard event.kind == .sleep, event.babyID == store.selectedID,
                  let saved = store.selectedEvent(id: event.id), saved.end == requestedEnd
            else { return }
            savedSleep = saved
            AccessibilityNotification.Announcement("Сон сохранён · \(saved.detail)").post()
        }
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
        }
        .frame(minHeight: AppDesign.Metrics.minimumTouch)
        Button("Позже") { store.dismissInviteSuggestion() }
            .frame(minHeight: AppDesign.Metrics.minimumTouch)
            .accessibilityIdentifier("onboarding.invite.later")
    }

    private func openChildProfile() {
        childPath = NavigationPath()
        tab = 3
    }

    private func receiveWidgetRoute() {
        guard let route = widgetRouteInbox.take() else { return }
        activityScrollTarget = nil
        activityScrollRequest += 1
        activityRouteTask?.cancel()
        activityRouteTask = nil
        pendingWidgetRoute = route
        openPendingWidgetRoute()
    }

    private func openPendingWidgetRoute() {
        guard store.ready, !widgetRouteAwaitsSheetDismissal, let route = pendingWidgetRoute else { return }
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
        case .breast: showFeed = true
        case .diaper: showDiaper = true
        case .sleep:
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

    private func resumeWidgetRouteAfterSheet() {
        widgetRouteAwaitsSheetDismissal = false
        openPendingWidgetRoute()
    }

    private func addManual(_ kind: EventKind) {
        guard let baby = store.baby else { return }
        let now = Date()
        let start = (kind == .sleep || kind == .breast) ? now.addingTimeInterval(-600) : now
        editing = CareEvent(babyID: baby.id, kind: kind, start: start, end: now,
                            leftSeconds: kind == .breast ? 600 : 0)
    }

    private func edit(_ event: CareEvent) {
        if event.isActive {
            showActivity(event)
            return
        }
        editing = event
    }
}

private struct TimerCard: View {
    let event: CareEvent
    let finish: () -> Void
    let switchSide: () -> Void
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(alignment: .leading, spacing: 14) {
                Label(
                    event.kind == .sleep ? "Малыш спит" : "Кормление · \(event.side.label.lowercased()) грудь",
                    systemImage: event.kind.symbol
                )
                .font(.headline)
                Text(event.start, style: .timer).font(.largeTitle.bold()).monospacedDigit()
                    .accessibilityLabel("Прошло \(durationText(event.elapsed(now: context.date)))")
                if event.kind == .breast {
                    let sides = event.breastDurations(now: context.date)
                    Text("Левая: \(durationText(sides.left)) · Правая: \(durationText(sides.right))").font(.subheadline)
                    Button("Сменить грудь", action: switchSide).buttonStyle(.bordered).controlSize(.large)
                        .accessibilityIdentifier("timer.switch.\(event.id.uuidString)")
                }
                Button(event.kind == .sleep ? "Завершить сон" : "Завершить кормление", action: finish)
                    .buttonStyle(.borderedProminent).controlSize(.large).tint(AppDesign.Palette.accent)
                    .foregroundStyle(AppDesign.Palette.onAccent)
                    .accessibilityIdentifier("timer.finish.\(event.id.uuidString)")
            }
            .diaryCard(color: event.kind.tint)
        }
    }
}
