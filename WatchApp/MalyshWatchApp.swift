import SwiftUI
import WatchKit

@main
struct MalyshWatchApp: App {
    @WKApplicationDelegateAdaptor(WatchApplicationDelegate.self) private var applicationDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var store = WatchStore.shared

    var body: some Scene {
        WindowGroup {
            WatchDiaryView(store: store)
                .preferredColorScheme(.dark)
                .onChange(of: scenePhase, initial: true) {
                    if scenePhase == .active {
                        store.refresh()
                    }
                }
        }
    }
}

private struct WatchDiaryView: View {
    private enum Page: Hashable {
        case bottle(diaryID: UUID, type: BottleType)
        case timer(diaryID: UUID, eventID: UUID)
        case timerStart(diaryID: UUID, eventID: UUID)
        case today(UUID)
        case stoolDetails(WatchStoolTarget)
    }

    private struct DiaperChoice {
        let diaryID: UUID
        let eventID = UUID()
    }

    private struct StoolOffer {
        let target: WatchStoolTarget
        let expiresAt = ContinuousClock.now.advanced(by: .seconds(15))
    }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    let store: WatchStore
    @State private var path: [Page] = []
    @State private var feedingChoice: UUID?
    @State private var diaperChoice: DiaperChoice?
    @State private var lastRecordedDiaperID: UUID?
    @State private var stoolOffer: StoolOffer?
    @State private var showDiaries = false
    @State private var pendingRoute: WidgetRoute?
    @State private var routeMessage: String?
    @State private var errorPresented = false

    private let tileSpacing: CGFloat = 6

    private var isWideWatch: Bool {
        WKInterfaceDevice.current().screenBounds.width >= 190
    }

    private var homeInset: CGFloat {
        isWideWatch ? AppDesign.Spacing.row : AppDesign.Spacing.group
    }

    private var usesSquareTiles: Bool {
        dynamicTypeSize <= (isWideWatch ? .xxLarge : .large)
    }

    private var visibleStoolOffer: StoolOffer? {
        guard let stoolOffer, !isLuminanceReduced, ContinuousClock.now < stoolOffer.expiresAt,
              stoolOffer.target.canEdit(in: store.selectedDiary) else { return nil }

        return stoolOffer
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollViewReader { proxy in
                GeometryReader { geometry in
                    ScrollView {
                        VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                            if let diary = store.selectedDiary {
                                if !usesSquareTiles {
                                    diaryHeader(diary)
                                }
                                if !diary.canWrite {
                                    Label("Только просмотр", systemImage: "lock")
                                        .font(AppDesign.Typography.note)
                                        .foregroundStyle(.secondary)
                                }
                                VStack(alignment: .leading, spacing: 0) {
                                    if let date = store.snapshotDate {
                                        WatchSnapshotFreshness(date: date, bottomInset: AppDesign.Spacing.group)
                                    }
                                    if let offer = visibleStoolOffer {
                                        stoolConfirmation(offer)
                                            .padding(.bottom, AppDesign.Spacing.group)
                                            .id(offer.target.eventID)
                                    }
                                    actions(diary, tileSide: squareSide(in: geometry.size.width))
                                }
                            } else {
                                emptyDiary
                            }
                            if let routeMessage {
                                Text(routeMessage)
                                    .font(AppDesign.Typography.note)
                                    .foregroundStyle(.secondary)
                            }
                            WatchSyncStatus(store: store, showsFreshness: false)
                        }
                        .padding(.horizontal, homeInset)
                        .padding(.bottom, AppDesign.Spacing.group)
                    }
                    .contentMargins(.top, 0, for: .scrollContent)
                }
                .onChange(of: visibleStoolOffer?.target.eventID) { _, id in
                    guard let id, path.isEmpty else { return }
                    proxy.scrollTo(id, anchor: .top)
                }
            }
            .toolbar {
                if usesSquareTiles, let diary = store.selectedDiary {
                    ToolbarItem(placement: .topBarLeading) {
                        diaryHeader(diary)
                    }
                }
            }
            .navigationDestination(for: Page.self, destination: destination)
        }
        .onOpenURL { url in
            guard let route = WidgetRoute(url: url),
                  route.destination == .today || route.destination == .activity else { return }
            path = []
            feedingChoice = nil
            diaperChoice = nil
            showDiaries = false
            pendingRoute = route
            routeMessage = nil
            store.refresh()
            applyRoute()
        }
        .onChange(of: store.snapshotDate) { applyRoute() }
        .onChange(of: store.selectedID) { stoolOffer = nil }
        .onChange(of: stoolOffer?.target.canEdit(in: store.selectedDiary)) { _, canEdit in
            if canEdit == false {
                stoolOffer = nil
            }
        }
        .onChange(of: !path.isEmpty || feedingChoice != nil || diaperChoice != nil || showDiaries) { _, opened in
            if opened {
                pendingRoute = nil
                routeMessage = nil
            }
        }
        .task(id: pendingRoute) {
            guard let route = pendingRoute else { return }
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, pendingRoute == route else { return }
            pendingRoute = nil
            routeMessage = route.destination == .activity
                ? "Таймер завершён или недоступен." : "Этот дневник недоступен."
        }
        .task(id: stoolOffer?.target.eventID) {
            guard let offer = stoolOffer else { return }
            try? await ContinuousClock().sleep(until: offer.expiresAt)
            guard !Task.isCancelled, stoolOffer?.target == offer.target else { return }
            stoolOffer = nil
        }
        .onChange(of: store.statusMessage, initial: true) {
            errorPresented = store.statusMessage != nil
        }
        .alert("Дневник", isPresented: $errorPresented, presenting: store.statusMessage) { _ in
            Button("OK", role: .cancel) { store.acknowledgeRejection() }
        } message: { message in
            Text(message)
        }
    }

    private func squareSide(in width: CGFloat) -> CGFloat? {
        guard usesSquareTiles else { return nil }
        let contentWidth = width - 2 * homeInset
        return max(AppDesign.Metrics.minimumTouch, floor((contentWidth - tileSpacing) / 2))
    }

    @ViewBuilder
    private func diaryHeader(_ diary: WatchDiary) -> some View {
        if store.diaries.count > 1 {
            diaryPicker {
                HStack(spacing: AppDesign.Spacing.related) {
                    diaryName(diary)
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: usesSquareTiles ? nil : AppDesign.Metrics.minimumTouch)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Выбрать дневник")
        } else {
            diaryName(diary)
        }
    }

    private func diaryPicker(@ViewBuilder label: () -> some View) -> some View {
        Button {
            showDiaries = true
        } label: {
            label()
        }
        .disabled(isLuminanceReduced)
        .accessibilityIdentifier("watch.diary")
        .confirmationDialog("Дневник", isPresented: $showDiaries, titleVisibility: .visible) {
            ForEach(store.diaries) { candidate in
                Button(candidate.name) { store.select(candidate.id) }
            }
            Button("Отмена", role: .cancel) {}
        }
    }

    private func diaryName(_ diary: WatchDiary) -> some View {
        Text(diary.name)
            .font(AppDesign.Typography.itemTitle)
            .accessibilityAddTraits(.isHeader)
            .privacySensitive()
            .redacted(reason: isLuminanceReduced ? .privacy : [])
    }

    private func stoolConfirmation(_ offer: StoolOffer) -> some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
            Label("Подгузник записан", systemImage: "checkmark.circle")
                .font(AppDesign.Typography.note)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                guard !isLuminanceReduced, ContinuousClock.now < offer.expiresAt,
                      offer.target.canEdit(in: store.selectedDiary) else { return }
                stoolOffer = nil
                path = [.stoolDetails(offer.target)]
            } label: {
                Text("Указать подробности")
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch)
            }
            .buttonStyle(.borderedProminent)
            .tint(AppDesign.Palette.accent)
            .foregroundStyle(AppDesign.Palette.onAccent)
            .accessibilityIdentifier("watch.stool.details")
        }
    }

    private func actions(_ diary: WatchDiary, tileSide: CGFloat?) -> some View {
        let breast = diary.active(.breast)
        let sleep = diary.active(.sleep)
        let timerActive = breast != nil || sleep != nil
        let showsSleepContext = sleep != nil && breast == nil

        return VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: tileSpacing) {
                if let breast {
                    timerCard(breast, diaryID: diary.id)
                    if let sleep {
                        timerCard(sleep, diaryID: diary.id)
                        diaperTile(diary, tileSide: nil, compact: true)
                    } else {
                        actionRow {
                            diaperTile(diary, tileSide: tileSide, compact: true)
                            sleepTile(diary, tileSide: tileSide, compact: true)
                        }
                    }
                } else {
                    actionRow {
                        feedingTile(diary, tileSide: tileSide, compact: timerActive)
                        diaperTile(diary, tileSide: tileSide, compact: timerActive)
                    }
                    if let sleep {
                        timerCard(sleep, diaryID: diary.id)
                    } else {
                        actionRow {
                            sleepTile(diary, tileSide: tileSide, compact: false)
                            Button {
                                path = [.today(diary.id)]
                            } label: {
                                WatchFeedingStatus(diary: diary, tileSide: tileSide)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("watch.status")
                            .accessibilityHint("Открыть сводку за сегодня")
                        }
                    }
                }
            }

            if timerActive {
                Button {
                    path = [.today(diary.id)]
                } label: {
                    HStack(spacing: AppDesign.Spacing.group) {
                        VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                            if showsSleepContext {
                                sleepFeedingContext(diary)
                            }
                            Label("Сегодня", systemImage: "list.bullet")
                                .font(AppDesign.Typography.note.weight(.semibold))
                                .foregroundStyle(.primary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: AppDesign.Metrics.minimumTouch)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("watch.today")
                .padding(.top, showsSleepContext ? AppDesign.Spacing.related : AppDesign.Spacing.group)
            }

            homeContext(diary, showWake: sleep == nil)
                .padding(.top, AppDesign.Spacing.group)
        }
        .disabled(isLuminanceReduced)
    }

    private func actionRow(@ViewBuilder content: () -> some View) -> some View {
        let layout = usesSquareTiles
            ? AnyLayout(HStackLayout(alignment: .top, spacing: tileSpacing))
            : AnyLayout(VStackLayout(spacing: tileSpacing))

        return layout(content)
    }

    private func feedingTile(_ diary: WatchDiary, tileSide: CGFloat?, compact: Bool) -> some View {
        WatchCareTile(
            title: "Кормление", artwork: "WidgetFeedingArt", tint: AppDesign.Palette.feeding,
            tileSide: tileSide, compact: compact
        ) {
            feedingChoice = diary.id
        }
        .disabled(!diary.canWrite)
        .accessibilityIdentifier("watch.feed")
        .confirmationDialog(
            "Кормление",
            isPresented: choiceBinding($feedingChoice),
            titleVisibility: .visible,
            presenting: feedingChoice
        ) { diaryID in
            ForEach(BreastSide.allCases, id: \.self) { side in
                Button("\(side.label) грудь") { startBreast(side, diaryID: diaryID) }
            }
            ForEach(BottleType.allCases, id: \.self) { type in
                Button(type.watchLabel) {
                    path = [.bottle(diaryID: diaryID, type: type)]
                }
                .accessibilityLabel(type.label)
            }
            Button("Отмена", role: .cancel) {}
        }
    }

    private func diaperTile(_ diary: WatchDiary, tileSide: CGFloat?, compact: Bool) -> some View {
        WatchCareTile(
            title: "Подгузник", artwork: "WidgetDiaperArt", tint: AppDesign.Palette.diaper,
            tileSide: tileSide, compact: compact
        ) {
            diaperChoice = DiaperChoice(diaryID: diary.id)
        }
        .disabled(!diary.canWrite)
        .accessibilityIdentifier("watch.diaper")
        .confirmationDialog(
            "Подгузник",
            isPresented: choiceBinding($diaperChoice),
            titleVisibility: .visible,
            presenting: diaperChoice
        ) { choice in
            ForEach(DiaperType.allCases, id: \.self) { type in
                Button(type.label) { recordDiaper(type, choice: choice) }
            }
            Button("Отмена", role: .cancel) {}
        }
    }

    private func sleepTile(_ diary: WatchDiary, tileSide: CGFloat?, compact: Bool) -> some View {
        WatchCareTile(
            title: "Сон", artwork: "WidgetSleepArt", tint: AppDesign.Palette.sleep,
            tileSide: tileSide, compact: compact
        ) {
            openSleep(diaryID: diary.id)
        }
        .disabled(!diary.canWrite)
        .accessibilityIdentifier("watch.sleep")
    }

    private func timerCard(_ event: CareEvent, diaryID: UUID) -> some View {
        Button {
            path = [.timer(diaryID: diaryID, eventID: event.id)]
        } label: {
            WatchRunningTimer(event: event)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(event.kind == .sleep ? "watch.sleep" : "watch.feed")
    }

    private func sleepFeedingContext(_ diary: WatchDiary) -> some View {
        TimelineView(.everyMinute) { _ in
            let now = Date.now
            if let next = diary.nextFeedingAt {
                if let remaining = feedingTimeRemaining(to: next, at: now) {
                    Label("через \(remaining)", systemImage: "fork.knife")
                        .accessibilityLabel("Кормление через \(remaining)")
                } else {
                    Label("Сейчас", systemImage: "fork.knife")
                        .accessibilityLabel("Время кормления")
                }
            } else if let latest = diary.lastFeeding(at: now) {
                let elapsed = now.timeIntervalSince(latest.feedingReferenceDate)
                Label("\(watchMinutes(elapsed, compact: true)) назад", systemImage: "fork.knife")
                    .accessibilityLabel("Кормили \(watchMinutes(elapsed)) назад")
            } else {
                Label("Нет кормлений", systemImage: "fork.knife")
            }
        }
        .font(AppDesign.Typography.note.weight(.semibold))
        .foregroundStyle(.primary)
    }

    private func homeContext(_ diary: WatchDiary, showWake: Bool) -> some View {
        VStack(alignment: .leading, spacing: tileSpacing) {
            if showWake, let wake = diary.latestCompletedSleep?.end {
                homeContextCell("Проснулся", symbol: "sun.max.fill", tint: AppDesign.Palette.sleep, date: wake)
            }
            if let diaper = diary.latestDiaper {
                homeContextCell("Подгузник", symbol: "drop.fill", tint: AppDesign.Palette.diaper, date: diaper.start)
            }
        }
        .privacySensitive()
        .redacted(reason: isLuminanceReduced ? .privacy : [])
    }

    private func homeContextCell(_ title: LocalizedStringKey, symbol: String, tint: Color, date: Date) -> some View {
        let name = Text(title)
        let time = Text(watchEventTime(date))
            .fontWeight(.semibold)
            .monospacedDigit()

        return HStack(alignment: .firstTextBaseline, spacing: tileSpacing) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .frame(width: 20)
                .accessibilityHidden(true)

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: tileSpacing) {
                    name
                        .fixedSize()
                        .frame(maxWidth: .infinity, alignment: .leading)
                    time.fixedSize()
                }

                VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                    name
                    time
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(AppDesign.Typography.note)
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, AppDesign.Spacing.group)
        .padding(.vertical, AppDesign.Spacing.related)
        .frame(minHeight: AppDesign.Metrics.minimumTouch)
        .watchCard(.white.opacity(0.10))
        .accessibilityElement(children: .combine)
    }

    private var emptyDiary: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
            Text("Малыш").font(.headline).accessibilityAddTraits(.isHeader)
            if store.isCompanionInstalled == false {
                Text("Установите «Малыш» на iPhone.")
            } else if !store.hasSnapshot {
                Text("Откройте «Малыш» на iPhone.")
            } else if store.isResolvingSelectedDiary {
                Text("Проверяем доступ к дневнику.")
                if !store.diaries.isEmpty {
                    diaryPicker { Text("Выбрать дневник") }
                }
            } else {
                Text("Нет доступных дневников. Проверьте доступ в «Малыше» на iPhone.")
            }
            Button("Обновить", systemImage: "arrow.clockwise") { store.refresh() }
                .frame(minHeight: AppDesign.Metrics.minimumTouch)
                .accessibilityIdentifier("watch.refresh")
        }
    }

    @ViewBuilder
    private func destination(_ page: Page) -> some View {
        switch page {
        case let .bottle(diaryID, type):
            if let diary = store.selectedDiary, diary.id == diaryID, diary.canWrite {
                WatchBottleView(type: type, store: store, diaryID: diaryID)
            } else {
                unavailable("Запись в дневник недоступна")
            }
        case let .timer(diaryID, eventID):
            if let diary = store.selectedDiary, diary.id == diaryID,
               let event = diary.events.first(where: {
                   $0.id == eventID && $0.end == nil && ($0.kind == .breast || $0.kind == .sleep)
               })
            {
                WatchTimerView(store: store, event: event, canWrite: diary.canWrite,
                               pendingSync: (diary.isPendingPartnerEvent(event.id)
                                    && !(event.kind == .sleep && event.sleepSession != nil && diary.usesSharedSleep == true))
                                   || store.isAwaitingSleepConfirmation(babyID: diaryID, eventID: eventID),
                               allowsSleepPauses: diary.supportsSleepPauses == true,
                               onAdjustStart: {
                                   path.append(.timerStart(diaryID: diaryID, eventID: eventID))
                               }) {
                    if !store.isAwaitingSleepConfirmation(babyID: diaryID, eventID: eventID) { path = [] }
                }
            } else if store.isAwaitingSleepConfirmation(babyID: diaryID, eventID: eventID) {
                unavailable("Ожидает подтверждения дневника")
            } else {
                unavailable("Таймер больше не активен")
            }
        case let .timerStart(diaryID, eventID):
            if let diary = store.selectedDiary, diary.id == diaryID,
               let event = diary.events.first(where: {
                   $0.id == eventID && $0.end == nil && ($0.kind == .breast || $0.kind == .sleep)
               })
            {
                WatchTimerStartView(store: store, event: event, diaryID: diaryID, canWrite: diary.canWrite,
                                    pendingSync: diary.isPendingPartnerEvent(event.id))
            } else {
                unavailable("Таймер больше не активен")
            }
        case let .today(diaryID):
            if let diary = store.selectedDiary, diary.id == diaryID {
                WatchTodayView(diary: diary)
            } else {
                unavailable("Дневник недоступен")
            }
        case let .stoolDetails(target):
            if target.canEdit(in: store.selectedDiary) {
                WatchStoolDetails(store: store, target: target)
            } else {
                unavailable("Запись подробностей недоступна")
            }
        }
    }

    private func unavailable(_ title: String) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                Text(title).font(AppDesign.Typography.itemTitle)
                WatchSyncStatus(store: store)
            }
        }
    }

    private func choiceBinding(_ selection: Binding<(some Any)?>) -> Binding<Bool> {
        Binding(
            get: { selection.wrappedValue != nil },
            set: {
                if !$0 {
                    selection.wrappedValue = nil
                }
            }
        )
    }

    private func recordDiaper(_ type: DiaperType, choice: DiaperChoice) {
        guard lastRecordedDiaperID != choice.eventID, store.selectedID == choice.diaryID else { return }
        stoolOffer = nil
        guard store.record(.diaper(type), eventID: choice.eventID) else { return }
        lastRecordedDiaperID = choice.eventID
        WKInterfaceDevice.current().play(.click)

        guard type != .wet, let diary = store.selectedDiary, diary.supportsStoolDetails == true,
              let event = diary.events.first(where: { $0.id == choice.eventID }) else { return }
        stoolOffer = StoolOffer(target: WatchStoolTarget(
            diaryID: choice.diaryID, eventID: choice.eventID, type: type, start: event.start
        ))
    }

    private func startBreast(_ side: BreastSide, diaryID: UUID) {
        guard let diary = store.selectedDiary, diary.id == diaryID,
              diary.active(.breast) == nil else { return }
        let id = UUID()
        if store.record(.startBreast(side), eventID: id) {
            path = [.timer(diaryID: diaryID, eventID: id)]
        }
    }

    private func openSleep(diaryID: UUID) {
        guard let diary = store.selectedDiary, diary.id == diaryID else { return }
        if let event = diary.active(.sleep) {
            path = [.timer(diaryID: diaryID, eventID: event.id)]
        } else {
            let id = UUID()
            if store.record(.startSleep, eventID: id) {
                path = [.timer(diaryID: diaryID, eventID: id)]
            }
        }
    }

    private func applyRoute() {
        guard let route = pendingRoute,
              let diaryID = route.babyID ?? store.selectedID,
              let diary = store.diaries.first(where: { $0.id == diaryID }) else { return }
        guard let eventID = route.eventID else {
            _ = activateDiary(diaryID)
            return
        }
        guard diary.active(.breast)?.id == eventID || diary.active(.sleep)?.id == eventID else {
            routeMessage = "Ищем таймер на iPhone…"
            return
        }
        guard activateDiary(diaryID) else { return }
        path = [.timer(diaryID: diaryID, eventID: eventID)]
    }

    private func activateDiary(_ id: UUID) -> Bool {
        if store.selectedID != id {
            store.select(id)
        }
        guard store.selectedID == id else { return false }
        pendingRoute = nil
        routeMessage = nil
        return true
    }
}

private struct WatchCareTile: View {
    @Environment(\.isEnabled) private var isEnabled
    let title: String
    let artwork: String
    let tint: Color
    let tileSide: CGFloat?
    let compact: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if tileSide == nil {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: AppDesign.Spacing.group) {
                            illustration
                            Text(title).fixedSize()
                        }
                        VStack(spacing: AppDesign.Spacing.related) {
                            illustration
                            Text(title)
                        }
                        .multilineTextAlignment(.center)
                    }
                    .font(AppDesign.Typography.itemTitle)
                    .padding(.horizontal, AppDesign.Spacing.group)
                    .padding(.vertical, AppDesign.Spacing.related)
                } else {
                    illustration
                }
            }
            .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch)
            .frame(width: tileSide, height: compact ? nil : tileSide)
            .watchCard(tint.opacity(0.21))
            .opacity(isEnabled ? 1 : 0.55)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private var illustration: some View {
        let imageSide = compact ? 28 : tileSide.map { $0 * 0.63 } ?? 32
        return Image(artwork)
            .resizable()
            .scaledToFit()
            .frame(width: imageSide, height: imageSide)
            .accessibilityHidden(true)
    }
}

private extension View {
    func watchCard(_ tint: Color) -> some View {
        background {
            RoundedRectangle(cornerRadius: AppDesign.Radius.card)
                .fill(tint)
                .environment(\.colorScheme, .light)
        }
        .contentShape(.rect(cornerRadius: AppDesign.Radius.card))
    }
}

private struct WatchRunningTimer: View {
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    let event: CareEvent

    var body: some View {
        let sleeping = event.kind == .sleep
        let tint = sleeping ? AppDesign.Palette.sleep : AppDesign.Palette.feeding

        TimelineView(.everyMinute) { _ in
            HStack(spacing: AppDesign.Spacing.cardContent) {
                Image(sleeping ? "WidgetSleepArt" : "WidgetFeedingArt")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 34, height: 34)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    let elapsed = sleeping ? event.sleepElapsed(at: .now) : event.elapsed(now: .now)
                    Text(sleeping ? (event.isSleepPaused ? "Сон на паузе" : "Спит уже") : "Кормление")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    ViewThatFits(in: .horizontal) {
                        Text(watchMinutes(elapsed)).fixedSize()
                        Text(watchMinutes(elapsed, compact: true))
                    }
                    .font(.title3.bold())
                    .monospacedDigit()
                    .accessibilityLabel(watchMinutes(elapsed))
                    Group {
                        if let pause = event.sleepSession?.pauseStartedAt {
                            Text("Пауза: \(watchMinutes(Date.now.timeIntervalSince(pause), compact: true))")
                        } else if sleeping {
                            Text("с \(event.start.formatted(date: .omitted, time: .shortened))")
                        } else {
                            Text(event.side.label)
                                .accessibilityLabel("\(event.side.label) грудь")
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .privacySensitive()
                    .redacted(reason: isLuminanceReduced ? .privacy : [])
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, AppDesign.Spacing.cardContent)
            .padding(.vertical, AppDesign.Spacing.related)
            .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
            .watchCard(tint.opacity(0.21))
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.updatesFrequently)
        }
    }
}

private struct WatchFeedingStatus: View {
    let diary: WatchDiary
    let tileSide: CGFloat?

    var body: some View {
        TimelineView(.everyMinute) { _ in
            let now = Date.now
            VStack(spacing: 2) {
                if let next = diary.nextFeedingAt {
                    Image(systemName: "fork.knife")
                        .foregroundStyle(AppDesign.Palette.feeding)
                        .accessibilityLabel("Следующее кормление")
                    if let remaining = feedingTimeRemaining(to: next, at: now) {
                        Text("через")
                        Text(remaining)
                            .font(.headline)
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                    } else {
                        Text("Сейчас")
                            .font(.headline)
                            .foregroundStyle(.primary)
                    }
                } else if let latest = diary.lastFeeding(at: now) {
                    Image(systemName: "fork.knife")
                        .foregroundStyle(AppDesign.Palette.feeding)
                        .accessibilityLabel("Последнее кормление")
                    let elapsed = now.timeIntervalSince(latest.feedingReferenceDate)
                    Text(watchMinutes(elapsed, compact: tileSide != nil))
                        .font(.headline)
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .accessibilityLabel(watchMinutes(elapsed))
                        .accessibilityIdentifier("watch.lastFeeding.elapsed")
                    Text("назад")
                } else {
                    Image(systemName: "list.bullet")
                        .accessibilityHidden(true)
                    Text("Сегодня")
                        .font(AppDesign.Typography.itemTitle)
                        .foregroundStyle(.primary)
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(AppDesign.Spacing.related)
            .frame(minHeight: AppDesign.Metrics.minimumTouch)
            .frame(width: tileSide, height: tileSide)
            .watchCard(.white.opacity(0.10))
            .accessibilityElement(children: .combine)
        }
    }
}

private struct WatchFeedingContext: View {
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    let diary: WatchDiary
    let now: Date

    var body: some View {
        if let active = diary.active(.breast) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Кормление идёт: \(watchMinutes(active.elapsed(now: now)))")
                Text("\(active.side.label) грудь")
                    .privacySensitive()
                    .redacted(reason: isLuminanceReduced ? .privacy : [])
            }
        } else if let next = diary.nextFeedingAt {
            let remaining = feedingTimeRemaining(to: next, at: now)
            VStack(alignment: .leading, spacing: 2) {
                Text(remaining == nil ? "Время кормления" : "До кормления")
                HStack(spacing: AppDesign.Spacing.related) {
                    if let remaining {
                        Text(remaining)
                            .monospacedDigit()
                        Text("·")
                            .accessibilityHidden(true)
                    }
                    Text(next, format: .dateTime.hour().minute())
                        .privacySensitive()
                        .redacted(reason: isLuminanceReduced ? .privacy : [])
                }
            }
        } else if let latest = diary.lastFeeding(at: now) {
            let elapsed = now.timeIntervalSince(latest.feedingReferenceDate)
            Text("Кормили \(watchMinutes(elapsed)) назад")
        } else {
            Text("Кормлений пока нет")
        }
    }
}

private struct WatchTodayView: View {
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @ScaledMetric(relativeTo: .headline) private var iconWidth = 20.0
    let diary: WatchDiary

    var body: some View {
        ScrollView {
            TimelineView(.everyMinute) { _ in
                let now = Date.now
                let stats = diary.statistics(at: now)
                let activeSleep = diary.active(.sleep)
                let latestSleep = todayTime(activeSleep?.start ?? diary.latestCompletedSleep?.end, at: now)
                let latestDiaper = todayTime(diary.latestDiaper?.start, at: now)

                VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                    if let stats {
                        VStack(spacing: AppDesign.Spacing.group) {
                            totalRow(
                                "Кормления", "\(stats.feeds)",
                                icon: Image(systemName: "fork.knife").foregroundStyle(AppDesign.Palette.feeding)
                            )
                            totalRow(
                                "Сон", watchMinutes(stats.sleepSeconds, compact: true),
                                spokenValue: watchMinutes(stats.sleepSeconds),
                                icon: Image(systemName: "moon.zzz.fill").foregroundStyle(AppDesign.Palette.sleep)
                            )
                            totalRow(
                                "Мокрые", "\(stats.wetDiapers)", spokenLabel: "Мокрые подгузники",
                                icon: Image(systemName: "drop.fill").foregroundStyle(AppDesign.Palette.diaper)
                            )
                            totalRow(
                                "Грязные", "\(stats.dirtyDiapers)", spokenLabel: "Грязные подгузники",
                                icon: Image("WidgetDiaperArt")
                                    .resizable()
                                    .scaledToFit()
                                    .frame(height: iconWidth)
                            )
                        }
                        .padding(.bottom, AppDesign.Spacing.group)

                        Divider()

                        VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                            Text("Подробности")
                                .font(AppDesign.Typography.itemTitle)
                                .accessibilityAddTraits(.isHeader)
                            WatchFeedingContext(diary: diary, now: now)
                            VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                                if let latestBottleML = stats.latestBottleML {
                                    VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                                        Text("Из бутылочки")
                                            .font(AppDesign.Typography.note)
                                            .accessibilityHidden(true)
                                        bottleRow("Последний раз", latestBottleML)
                                        bottleRow("Всего за день", stats.bottleML)
                                    }
                                }
                                if let latestSleep {
                                    Text(activeSleep == nil ? "Проснулся в \(latestSleep)" : "Спит с \(latestSleep)")
                                }
                                if let latestDiaper {
                                    Text("Последний подгузник в \(latestDiaper)")
                                }
                            }
                            .privacySensitive()
                            .redacted(reason: isLuminanceReduced ? .privacy : [])
                            .accessibilityHidden(isLuminanceReduced)
                        }
                        .font(AppDesign.Typography.detail)
                    } else {
                        WatchFeedingContext(diary: diary, now: now)
                            .font(AppDesign.Typography.note)
                        Text("Для сводки откройте «Малыш» на iPhone.")
                    }
                }
                .padding(.horizontal, AppDesign.Spacing.group)
            }
        }
        .navigationTitle("Сегодня")
    }

    private func totalRow(
        _ title: String, _ total: String, spokenLabel: String? = nil, spokenValue: String? = nil,
        icon: some View
    ) -> some View {
        let value = Text(total)
            .font(.title3.weight(.semibold))
            .monospacedDigit()

        return HStack(alignment: .firstTextBaseline, spacing: AppDesign.Spacing.group) {
            icon
                .font(AppDesign.Typography.itemTitle)
                .frame(width: iconWidth)
                .accessibilityHidden(true)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: AppDesign.Spacing.group) {
                    Text(title).fixedSize()
                    Spacer(minLength: 0)
                    value.fixedSize()
                }
                VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                    Text(title)
                    value
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(AppDesign.Typography.detail)
        .foregroundStyle(.primary)
        .privacySensitive()
        .redacted(reason: isLuminanceReduced ? .privacy : [])
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenLabel ?? title)
        .accessibilityValue(spokenValue ?? total)
        .accessibilityHidden(isLuminanceReduced)
    }

    private func bottleRow(_ title: String, _ volumeML: Int) -> some View {
        let volume = Text("\(volumeML)\u{00A0}мл")
            .fontWeight(.semibold)
            .monospacedDigit()

        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: AppDesign.Spacing.related) {
                Text(title).fixedSize()
                Spacer(minLength: 0)
                volume.fixedSize()
            }
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                Text(title)
                volume
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Из бутылочки, \(title)")
        .accessibilityValue("\(volumeML) мл")
    }

    private func todayTime(_ date: Date?, at now: Date) -> String? {
        guard let date, date <= now, Calendar.current.isDate(date, inSameDayAs: now) else { return nil }
        return date.formatted(date: .omitted, time: .shortened)
    }
}

private func feedingTimeRemaining(to next: Date, at date: Date) -> String? {
    let remaining = next.timeIntervalSince(date)
    guard remaining > 0 else { return nil }
    return watchMinutes(ceil(remaining / 60) * 60, compact: true)
}

private func watchEventTime(_ date: Date, now: Date = Date()) -> String {
    let calendar = Calendar.current
    if calendar.isDate(date, inSameDayAs: now) {
        return date.formatted(date: .omitted, time: .shortened)
    }
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
       calendar.isDate(date, inSameDayAs: yesterday)
    {
        return "вчера, \(date.formatted(date: .omitted, time: .shortened))"
    }
    return date.formatted(.dateTime.day().month(.abbreviated).hour().minute())
}

private extension BottleType {
    /// Short visible label on the Watch; VoiceOver still speaks `label`.
    var watchLabel: String {
        self == .formula ? "Смесь" : "Молоко"
    }
}

private struct WatchBottleView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @FocusState private var volumeFocused: Bool
    @State var type: BottleType
    @State private var volume: Double
    @State private var eventID = UUID()
    @State private var didSave = false
    let store: WatchStore
    let diaryID: UUID

    init(type: BottleType, store: WatchStore, diaryID: UUID) {
        _type = State(initialValue: type)
        _volume = State(initialValue: min(2000, max(5, Double(store.lastBottleVolumeML ?? 60))))
        self.store = store
        self.diaryID = diaryID
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: rowSpacing) {
                typeLayout {
                    typeButton(.formula)
                    typeButton(.expressed)
                }
                .disabled(isLuminanceReduced)

                if dynamicTypeSize.isAccessibilitySize {
                    volumeValue
                    HStack(spacing: AppDesign.Spacing.row) {
                        volumeButton(increment: false)
                        volumeButton(increment: true)
                    }
                    .frame(maxWidth: .infinity)
                } else {
                    HStack(spacing: AppDesign.Spacing.related) {
                        volumeButton(increment: false)
                        volumeValue
                        volumeButton(increment: true)
                    }
                }

                Button {
                    guard !didSave, store.selectedID == diaryID else { return }
                    didSave = store.record(.bottle(type, volumeML), eventID: eventID)
                    if didSave {
                        dismiss()
                    }
                } label: {
                    Text("Сохранить")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch)
                        .background(AppDesign.Palette.accent, in: Capsule())
                        .foregroundStyle(AppDesign.Palette.onAccent)
                }
                .buttonStyle(.plain)
                .disabled(isLuminanceReduced)
                .accessibilityIdentifier("watch.bottle.save")

                WatchSyncStatus(store: store)
            }
            .padding(.horizontal, AppDesign.Spacing.group)
        }
        .focusable(false)
        .navigationTitle("Бутылочка")
        .defaultFocus($volumeFocused, true)
        .onAppear { volumeFocused = true }
    }

    private var typeLayout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: AppDesign.Spacing.related))
            : AnyLayout(HStackLayout(spacing: AppDesign.Spacing.related))
    }

    private var rowSpacing: CGFloat {
        WKInterfaceDevice.current().screenBounds.width >= 190 ? AppDesign.Spacing.group : AppDesign.Spacing.related
    }

    private var volumeML: Int {
        Int(volume.rounded())
    }

    private var volumeValue: some View {
        VStack(spacing: AppDesign.Spacing.related) {
            Text(volumeML, format: .number.grouping(.never))
                .font(.title3.bold())
                .monospacedDigit()
            Text("мл")
                .font(AppDesign.Typography.note)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch)
        .contentShape(.rect)
        .onTapGesture { volumeFocused = true }
        .focusable()
        .focused($volumeFocused)
        .digitalCrownRotation(detent: $volume, from: 5, through: 2000, by: 5, sensitivity: .medium)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Объём")
        .accessibilityValue("\(volumeML) миллилитров")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: adjustVolume(by: 5)
            case .decrement: adjustVolume(by: -5)
            @unknown default: break
            }
        }
        .accessibilityIdentifier("watch.bottle.volume")
    }

    private func volumeButton(increment: Bool) -> some View {
        Button {
            adjustVolume(by: increment ? 10 : -10)
            volumeFocused = true
        } label: {
            Image(systemName: increment ? "plus" : "minus")
                .foregroundStyle(.primary)
                .frame(width: AppDesign.Metrics.minimumTouch, height: AppDesign.Metrics.minimumTouch)
                .background(.white.opacity(0.12), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(isLuminanceReduced || (increment ? volumeML >= 2000 : volumeML <= 5))
        .accessibilityLabel(increment ? "Прибавить 10 миллилитров" : "Убавить 10 миллилитров")
        .accessibilityIdentifier(increment ? "watch.bottle.volume.plus" : "watch.bottle.volume.minus")
    }

    private func typeButton(_ option: BottleType) -> some View {
        let selected = type == option

        return Button {
            type = option
            volumeFocused = true
        } label: {
            Text(option.watchLabel)
                .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch)
                .background(selected ? AppDesign.Palette.accent : .white.opacity(0.12), in: Capsule())
                .foregroundStyle(selected ? AppDesign.Palette.onAccent : Color.primary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(option.label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(option == .formula ? "watch.bottle.type" : "watch.bottle.type.expressed")
    }

    private func adjustVolume(by step: Double) {
        volume = min(2000, max(5, volume + step))
    }
}

private struct WatchTimerView: View {
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @State private var lastSwitch: ContinuousClock.Instant?
    let store: WatchStore
    let event: CareEvent
    let canWrite: Bool
    /// A partner timer that waits for its CloudKit import: the phone cannot
    /// finish or switch it yet, so the Watch keeps it read-only.
    let pendingSync: Bool
    let allowsSleepPauses: Bool
    let onAdjustStart: () -> Void
    let onFinish: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                Label(
                    event.kind == .sleep
                        ? (event.isSleepPaused ? "Сон на паузе" : "Малыш спит") : "\(event.side.label) грудь",
                    systemImage: event.kind == .sleep
                        ? (event.isSleepPaused ? "pause.circle.fill" : "moon.zzz.fill") : "heart.fill"
                )
                .font(AppDesign.Typography.itemTitle)
                .accessibilityAddTraits(.isHeader)
                .privacySensitive(event.kind == .breast)
                .redacted(reason: isLuminanceReduced ? .privacy : [])

                if pendingSync {
                    Label("Ожидает синхронизации", systemImage: "icloud")
                        .font(AppDesign.Typography.note)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("watch.timer.pending")
                }

                Group {
                    if event.isSleepPaused {
                        Text(watchMinutes(event.sleepElapsed(at: .now)))
                    } else {
                        WatchElapsedText(start: event.sleepTimerOrigin ?? event.start)
                    }
                }
                .font(.largeTitle.bold())
                .accessibilityIdentifier("watch.timer.elapsed")
                if let pause = event.sleepSession?.pauseStartedAt {
                    HStack {
                        Text("Пауза")
                        WatchElapsedText(start: pause)
                    }
                    .font(.caption)
                    .accessibilityIdentifier("watch.timer.sleep.pauseElapsed")
                }

                if event.kind == .breast {
                    TimelineView(.periodic(from: .now, by: isLuminanceReduced ? 60 : 1)) { context in
                        let sides = event.breastDurations(now: context.date)
                        let precise = !isLuminanceReduced && context.cadence <= .seconds
                        VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                            Text("Левая: \(timerDuration(sides.left, precise: precise))")
                                .accessibilityLabel("Левая грудь: \(spokenTimerDuration(sides.left, precise: precise))")
                            Text("Правая: \(timerDuration(sides.right, precise: precise))")
                                .accessibilityLabel(
                                    "Правая грудь: \(spokenTimerDuration(sides.right, precise: precise))"
                                )
                        }
                        .font(AppDesign.Typography.detail)
                        .monospacedDigit()
                        .privacySensitive()
                        .redacted(reason: isLuminanceReduced ? .privacy : [])
                    }

                    Button {
                        let now = ContinuousClock.now
                        if let lastSwitch, lastSwitch.duration(to: now) < .milliseconds(350) {
                            return
                        }
                        let side: BreastSide = event.side == .left ? .right : .left
                        if store
                            .record(.switchBreast(to: side, expected: WatchTimerVersion(event)), eventID: event.id)
                        {
                            lastSwitch = now
                        }
                    } label: {
                        Text("Сменить грудь")
                            .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!canWrite || isLuminanceReduced || pendingSync)
                    .accessibilityIdentifier("watch.timer.switch")
                    .accessibilityHint(pendingSync ? "Таймер ожидает подтверждения дневника" : "")
                }

                if event.kind == .sleep, allowsSleepPauses {
                    Button {
                        _ = store.record(.setSleepPaused(!event.isSleepPaused, expected: WatchTimerVersion(event)),
                                         eventID: event.id)
                    } label: {
                        Label(event.isSleepPaused ? "Продолжить сон" : "Пауза",
                              systemImage: event.isSleepPaused ? "play.fill" : "pause.fill")
                            .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!canWrite || isLuminanceReduced || pendingSync)
                    .accessibilityIdentifier("watch.timer.sleep.pause")
                }
                Button {
                    onAdjustStart()
                } label: {
                    Label("Изменить начало", systemImage: "pencil")
                        .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch)
                }
                .buttonStyle(.bordered)
                .disabled(!canWrite || isLuminanceReduced || pendingSync)
                .accessibilityIdentifier("watch.timer.start.edit")

                Button {
                    if store.record(.finish(expected: WatchTimerVersion(event)), eventID: event.id) {
                        onFinish()
                    }
                } label: {
                    Text(event.kind == .sleep ? "Завершить сон" : "Завершить кормление")
                        .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch)
                }
                .buttonStyle(.borderedProminent)
                .tint(AppDesign.Palette.accent)
                .foregroundStyle(AppDesign.Palette.onAccent)
                .disabled(!canWrite || isLuminanceReduced || pendingSync)
                .accessibilityIdentifier("watch.timer.finish")
                .accessibilityHint(pendingSync ? "Таймер ожидает подтверждения дневника" : "")

                WatchSyncStatus(store: store)
            }
            .padding(.horizontal, AppDesign.Spacing.group)
        }
        .navigationTitle(event.kind == .sleep ? "Сон" : "Кормление")
    }
}

private struct WatchStartPreview {
    let candidate: CareEvent?
    let error: String?
    let overlaps: [CareEvent]
}

private struct WatchTimerStartView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let store: WatchStore
    let diaryID: UUID
    let canWrite: Bool
    let pendingSync: Bool
    @State private var original: CareEvent
    @State private var start: Date
    @State private var showsOverlap = false
    @State private var overlapMessage = ""
    @State private var saveError: String?
    @State private var confirmedOverlapIDs: Set<UUID> = []

    init(store: WatchStore, event: CareEvent, diaryID: UUID, canWrite: Bool, pendingSync: Bool) {
        self.store = store
        self.diaryID = diaryID
        self.canWrite = canWrite
        self.pendingSync = pendingSync
        _original = State(initialValue: event)
        _start = State(initialValue: event.start)
    }

    var body: some View {
        TimelineView(.everyMinute) { _ in
            let now = Date()
            let result = preview(now: now)
            ScrollView {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                    quickAdjustments

                    VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                        Text("Новое начало")
                            .font(AppDesign.Typography.note)
                            .foregroundStyle(.secondary)
                        Text(watchEventTime(start, now: now))
                            .font(AppDesign.Typography.itemTitle)
                            .monospacedDigit()
                            .accessibilityIdentifier("watch.timer.start.new")
                        Text("Поворачивайте Digital Crown · шаг 1 мин")
                            .font(AppDesign.Typography.note)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let candidate = result.candidate {
                            Text("Продолжительность — \(watchMinutes(candidate.elapsed(now: now)))")
                                .font(AppDesign.Typography.detail)
                                .monospacedDigit()
                                .accessibilityIdentifier("watch.timer.start.preview")
                            if candidate.kind == .breast {
                                let sides = candidate.breastDurations(now: now)
                                Text("Л — \(watchMinutes(sides.left)) · П — \(watchMinutes(sides.right))")
                                    .font(AppDesign.Typography.note)
                                    .foregroundStyle(.secondary)
                                    .accessibilityIdentifier("watch.timer.start.preview.sides")
                            }
                        } else if let error = result.error {
                            Text(error)
                                .font(AppDesign.Typography.note)
                                .foregroundStyle(AppDesign.Palette.error)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("watch.timer.start.validation")
                        }
                        if !result.overlaps.isEmpty {
                            Label("Пересекается с другим сном", systemImage: "exclamationmark.triangle")
                                .font(AppDesign.Typography.note)
                                .foregroundStyle(.secondary)
                                .accessibilityIdentifier("watch.timer.start.overlap")
                        }
                    }
                    .padding(AppDesign.Spacing.group)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .watchCard(.white.opacity(0.10))
                    .focusable()
                    .digitalCrownRotation(crownMinutes, from: crownRange.lowerBound,
                                          through: crownRange.upperBound, by: 1, sensitivity: .medium,
                                          isContinuous: false, isHapticFeedbackEnabled: true)
                    .accessibilityHint("Поворачивайте Digital Crown для изменения времени начала")

                    Button {
                        requestSave()
                    } label: {
                        Text("Сохранить")
                            .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AppDesign.Palette.accent)
                    .foregroundStyle(AppDesign.Palette.onAccent)
                    .disabled(!canWrite || pendingSync || isLuminanceReduced || result.error != nil)
                    .accessibilityIdentifier("watch.timer.start.save")

                    Button {
                        dismiss()
                    } label: {
                        Text("Отмена")
                            .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("watch.timer.start.cancel")

                    WatchSyncStatus(store: store)
                }
                .padding(.horizontal, AppDesign.Spacing.group)
            }
        }
        .navigationTitle("Изменить время начала")
        .alert("Пересечение сна", isPresented: $showsOverlap) {
            Button("Сохранить") { confirmOverlap() }
            Button("Изменить время", role: .cancel) {}
        } message: {
            Text(
                "\(overlapMessage)\nСон в статистике учитывается без двойного счёта. Можно сохранить новое время начала."
            )
        }
        .alert(
            "Не удалось сохранить",
            isPresented: Binding(
                get: { saveError != nil },
                set: {
                    if !$0 {
                        saveError = nil
                    }
                }
            )
        ) {
            Button("Понятно", role: .cancel) { saveError = nil }
        } message: {
            Text(saveError ?? "")
        }
    }

    private var quickAdjustments: some View {
        LazyVGrid(columns: quickColumns, spacing: 6) {
            ForEach([5, 10, 15, 30], id: \.self) { minutes in
                Button {
                    start = start.addingTimeInterval(-Double(minutes * 60))
                } label: {
                    Text("−\(minutes) мин")
                        .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch)
                }
                .buttonStyle(.bordered)
                .disabled(isLuminanceReduced || !canWrite || pendingSync)
                .accessibilityLabel("Уменьшить время начала на \(minutes) минут")
                .accessibilityIdentifier("watch.timer.start.quick.\(minutes)")
            }
        }
    }

    private var quickColumns: [GridItem] {
        if dynamicTypeSize.isAccessibilitySize {
            return [GridItem(.flexible())]
        }
        return [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)]
    }

    private var crownMinutes: Binding<Double> {
        Binding(
            get: { start.timeIntervalSince(original.start) / 60 },
            set: { minutes in
                start = original.start.addingTimeInterval(minutes * 60)
            }
        )
    }

    private var crownRange: ClosedRange<Double> {
        let lower = Date.distantPast.timeIntervalSince(original.start) / 60
        let upper = Date.distantFuture.timeIntervalSince(original.start) / 60
        return lower ... upper
    }

    private func preview(now: Date) -> WatchStartPreview {
        do {
            let candidate = try original.adjustingActiveStart(to: start, now: now)
            let overlaps = original.kind == .sleep
                ? overlappingSleeps(now: now) : []
            return WatchStartPreview(candidate: candidate, error: nil, overlaps: overlaps)
        } catch {
            return WatchStartPreview(candidate: nil, error: error.localizedDescription, overlaps: [])
        }
    }

    private func overlappingSleeps(now: Date) -> [CareEvent] {
        guard let diary = store.selectedDiary, diary.id == diaryID, diary.canWrite else { return [] }
        var events = diary.events
        if let window = diary.statisticsWindow {
            let present = Set(events.map(\.id))
            events += window.entries.filter { !present.contains($0.id) }
                .map { $0.event(babyID: diary.id) }
        }
        return original.overlappingSleeps(startingAt: start, among: events, now: now)
    }

    private func requestSave() {
        let now = Date()
        let result = preview(now: now)
        if let error = result.error {
            saveError = error
            return
        }
        if !result.overlaps.isEmpty {
            confirmedOverlapIDs = Set(result.overlaps.map(\.id))
            overlapMessage = "Новое начало пересекается с другим сном этого ребёнка."
            showsOverlap = true
            return
        }
        commit()
    }

    private func confirmOverlap() {
        let now = Date()
        let result = preview(now: now)
        if let error = result.error {
            saveError = error
            return
        }
        let currentIDs = Set(result.overlaps.map(\.id))
        if !currentIDs.subtracting(confirmedOverlapIDs).isEmpty {
            confirmedOverlapIDs = currentIDs
            overlapMessage = "Новое начало пересекается с другим сном этого ребёнка."
            showsOverlap = false
            Task { @MainActor in
                await Task.yield()
                showsOverlap = true
            }
            return
        }
        commit()
    }

    private func commit() {
        guard original.kind == .sleep || original.kind == .breast else { return }
        let saved = store.record(
            .adjustStart(start, expected: WatchTimerVersion(original)),
            eventID: original.id
        )
        if saved {
            dismiss()
        } else if store.statusMessage == nil {
            saveError = "Не удалось сохранить запись с такими данными."
        }
    }
}

private struct WatchElapsedText: View {
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    let start: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: isLuminanceReduced ? 60 : 1)) { context in
            let elapsed = max(0, context.date.timeIntervalSince(start))
            let precise = !isLuminanceReduced && context.cadence <= .seconds
            Text(timerDuration(elapsed, precise: precise))
                .monospacedDigit()
                .accessibilityLabel("Прошло \(spokenTimerDuration(elapsed, precise: precise))")
        }
    }
}

private func timerDuration(_ elapsed: TimeInterval, precise: Bool) -> String {
    guard precise else { return watchMinutes(elapsed) }
    return Duration.seconds(elapsed).formatted(.time(pattern: elapsed >= 3600 ? .hourMinuteSecond : .minuteSecond))
}

private func spokenTimerDuration(_ elapsed: TimeInterval, precise: Bool) -> String {
    let minutes = watchMinutes(elapsed)
    return precise ? "\(minutes) \(Int(elapsed) % 60) сек" : minutes
}

private func watchMinutes(_ elapsed: TimeInterval, compact: Bool = false) -> String {
    let minutes = max(0, Int(elapsed / 60))
    if compact {
        return minutes >= 60 ? "\(minutes / 60)ч \(minutes % 60)м" : "\(minutes)м"
    }
    return minutes >= 60 ? "\(minutes / 60) ч \(minutes % 60) мин" : "\(minutes) мин"
}

private struct WatchSyncStatus: View {
    let store: WatchStore
    var showsFreshness = true

    var body: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
            if let message = store.statusMessage {
                Label(message, systemImage: "exclamationmark.circle")
                    .foregroundStyle(AppDesign.Palette.error)
                    .accessibilityIdentifier("watch.sync.error")
            }
            if store.pendingCount > 0 {
                Label("Ждут iPhone: \(store.pendingCount)", systemImage: "arrow.trianglehead.clockwise")
                    .accessibilityIdentifier("watch.sync.pending")
            }
            if store.hasSnapshot, store.isCompanionInstalled == false {
                Label("Установите «Малыш» на iPhone", systemImage: "iphone.slash")
            }
            if showsFreshness, let date = store.snapshotDate, store.selectedDiary != nil {
                WatchSnapshotFreshness(date: date)
            }
        }
        .font(AppDesign.Typography.note)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct WatchSnapshotFreshness: View {
    let date: Date
    var bottomInset: CGFloat = 0

    var body: some View {
        TimelineView(.everyMinute) { _ in
            if Date.now.timeIntervalSince(date) >= WatchSnapshot.freshnessInterval {
                Label("Данные могли устареть", systemImage: "clock.badge.exclamationmark")
                    .font(AppDesign.Typography.note)
                    .foregroundStyle(.secondary)
                    .accessibilityValue(date.formatted(.dateTime.day().month(.abbreviated).hour().minute()))
                    .accessibilityIdentifier("watch.sync.snapshotDate")
                    .padding(.bottom, bottomInset)
            }
        }
    }
}
