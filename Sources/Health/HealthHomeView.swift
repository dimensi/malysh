import SwiftUI

struct HealthHomeView: View {
    let store: HealthStore
    let baby: Baby
    let sync: HealthSyncController
    let appStore: AppStore
    @Binding var path: NavigationPath
    let openSettings: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var editor: HealthHomeEditor?
    @State private var createdVisitID: UUID?
    @State private var showsAllUpcoming = false
    @State private var showsBirthDateEditor = false

    var body: some View {
        HealthTodayProjectionView(store: store, baby: baby) { projection in
            home(projection)
        }
        .onAppear(perform: sync.refreshIfNeeded)
    }

    private func home(_ projection: HealthProjection?) -> some View {
        DiaryAdaptiveLayout(paneInset: AppDesign.Spacing.contentInset) { isExpanded in
            // Без готовой проекции правая панель осталась бы пустой половиной экрана.
            let panesExpanded = isExpanded && projection != nil
            DiaryPanes(isExpanded: panesExpanded) {
                DiaryRootScroll {
                    if store.babyID == baby.id {
                        profile
                        if let error = store.error {
                            errorCard(error)
                        }
                        attention(projection)
                        if let projection {
                            if store.documentArchiveAccess(epoch: store.epoch) != nil {
                                NavigationLink {
                                    MedicalArchiveRoute(store: store, babyID: baby.id, epoch: store.epoch)
                                } label: {
                                    Label("Медицинский архив", systemImage: "folder")
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(.bordered)
                                .accessibilityIdentifier("health.home.archive")
                            }
                            categoryGrid
                            if !panesExpanded {
                                upcoming(projection)
                            }
                        } else if store.isReady || store.error == nil {
                            ProgressView("Загрузка записей")
                        }
                    } else {
                        Text("Записи здоровья недоступны для этого дневника.")
                            .foregroundStyle(.secondary)
                    }
                }
            } detail: {
                if let projection {
                    ScrollView {
                        upcoming(projection)
                            .padding(AppDesign.Spacing.contentInset)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
            }
        }
        .toolbar {
            if store.isReady, store.babyID == baby.id {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        menuPage(.page(.visits), "Мои визиты", symbol: "calendar.badge.clock")
                        menuPage(.page(.manualPlans), "Назначения врача", symbol: "list.clipboard")
                        menuPage(.facilities, "Клиники", symbol: "cross.case")
                        Button("Настройки здоровья", systemImage: "gearshape", action: openSettings)
                    } label: {
                        Label("Ещё", systemImage: "ellipsis.circle")
                            .labelStyle(.iconOnly)
                    }
                    .accessibilityIdentifier("health.home.more")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Запланировать визит", systemImage: "calendar.badge.plus") { editor = .visit }
                        Button("Прививка", systemImage: "syringe") { editor = .fact(.vaccine) }
                        Button("Осмотр врача", systemImage: "stethoscope") { editor = .fact(.doctor) }
                        Button("Обследование", systemImage: "list.clipboard") { editor = .fact(.exam) }
                    } label: {
                        Label("Добавить", systemImage: "plus")
                            .labelStyle(.iconOnly)
                    }
                    .accessibilityLabel("Добавить")
                }
            }
        }
        .navigationTitle("Здоровье")
        .navigationBarTitleDisplayMode(.large)
        .accessibilityIdentifier("health.home")
        .sheet(item: $editor, onDismiss: openCreatedVisit) { editor in
            HealthHomeEditorSheet(store: store, baby: baby, editor: editor) { id in
                createdVisitID = id
            }
        }
        .sheet(isPresented: $showsBirthDateEditor) {
            HealthFormStack {
                HealthBirthDateEditor(appStore: appStore, baby: baby)
            }
        }
    }

    private func openCreatedVisit() {
        guard let id = createdVisitID else { return }
        createdVisitID = nil
        path.append(HealthRoute.visit(id))
    }

    private var profile: some View {
        ChildHeader(diaryIsShared: appStore.isSharedDiary) {
            ChildPhotoAvatar(store: appStore)
                .accessibilityHidden(true)
        } name: {
            Text(baby.name)
                .accessibilityAddTraits(.isHeader)
        } details: {
            TimelineView(.everyMinute) { context in
                if let age = baby.ageLabel(now: context.date) {
                    Text(age)
                }
            }
        } trailing: {
            EmptyView()
        }
    }

    private func errorCard(_ error: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Label(error, systemImage: "exclamationmark.circle")
                .padding(.vertical, AppDesign.Spacing.actionInset)
                .frame(minHeight: AppDesign.Metrics.minimumTouch)
                .padding(.horizontal, AppDesign.Spacing.contentInset)
            if !store.isReady {
                Divider()
                cardButton("Повторить", action: store.retry)
            }
        }
        .diaryCard(color: AppDesign.Palette.cardBackground, inset: 0)
    }

    @ViewBuilder
    private func attention(_ projection: HealthProjection?) -> some View {
        let outcomes = projection?.attention.compactMap { action -> (id: UUID, visit: MedicalVisit)? in
            guard case let .postVisit(record) = action, let visit = record.healthLinkedVisit else { return nil }
            return (record.id, visit)
        } ?? []
        let hasRecordConflict = projection?.conflict == true
        let hasVisitConflict = projection.map { snapshot in
            snapshot.visits.contains { snapshot.conflicts.contains($0.id) }
        } ?? false
        let hasFactConflict = projection.map { snapshot in
            snapshot.facts.contains { snapshot.conflicts.contains($0.id) }
        } ?? false
        if !outcomes.isEmpty || hasRecordConflict || sync.hasConflict {
            cardSection("Требует внимания") {
                ForEach(outcomes, id: \.id) { outcome in
                    rowDivider(if: outcome.id != outcomes.first?.id)
                    NavigationLink(value: HealthRoute.visit(outcome.id)) {
                        rowLabel(HealthHomeRow(
                            title: outcome.visit.displayTitle,
                            detail: String(localized: "Записать результат · \(healthHomeVisitDate(outcome.visit))"),
                            icon: .visit
                        ))
                    }
                }
                if hasVisitConflict {
                    rowDivider(if: !outcomes.isEmpty)
                    NavigationLink(value: HealthHomeRoute.page(.visits)) {
                        rowLabel(HealthHomeRow(
                            title: String(localized: "Проверить конфликты"),
                            detail: String(localized: "Визиты: совпадение времени или разные версии записи"),
                            icon: .conflict
                        ))
                    }
                }
                if hasFactConflict {
                    rowDivider(if: !outcomes.isEmpty || hasVisitConflict)
                    NavigationLink(value: HealthHomeRoute.page(.history)) {
                        rowLabel(HealthHomeRow(
                            title: String(localized: "Проверить конфликты"),
                            detail: String(localized: "История: конфликтующие записи о выполненном"),
                            icon: .conflict
                        ))
                    }
                }
                if hasRecordConflict, !hasVisitConflict, !hasFactConflict {
                    rowDivider(if: !outcomes.isEmpty)
                    rowLabel(HealthHomeRow(title: String(localized: "У некоторых записей есть разные версии."),
                                           detail: nil, icon: .conflict), showsChevron: false)
                }
                if sync.hasConflict {
                    rowDivider(if: !outcomes.isEmpty || hasRecordConflict || hasVisitConflict || hasFactConflict)
                    Button(action: openSettings) {
                        rowLabel(HealthHomeRow(
                            title: String(localized: "Конфликт синхронизации"),
                            detail: String(localized: "Семейная синхронизация"),
                            icon: .conflict
                        ), showsChevron: false)
                    }
                }
            }
        }
    }

    private func upcoming(_ projection: HealthProjection) -> some View {
        let events = upcomingEvents(projection, now: Date())

        return VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
            cardSection("Предстоящие события") {
                if events.isEmpty {
                    Text("Нет предстоящих событий.")
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, AppDesign.Spacing.contentInset)
                        .padding(.vertical, AppDesign.Spacing.actionInset)
                } else {
                    ForEach(events.prefix(showsAllUpcoming ? events.count : 5)) { event in
                        rowDivider(if: event.id != events.first?.id)
                        upcomingLink(event)
                    }
                }
                if events.count > 5 {
                    rowDivider
                    cardButton(showsAllUpcoming ? "Свернуть" : "Показать больше") {
                        showsAllUpcoming.toggle()
                    }
                }
            }
            upcomingFooter(projection)
                .padding(.horizontal, AppDesign.Spacing.contentInset)
        }
    }

    private func cardSection(_ title: LocalizedStringKey, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
            Text(title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, AppDesign.Spacing.contentInset)
            VStack(alignment: .leading, spacing: 0, content: rows)
                .buttonStyle(.plain)
                .diaryCard(color: AppDesign.Palette.cardBackground, inset: 0)
        }
    }

    private var rowDivider: some View {
        Divider()
            .padding(.leading, AppDesign.Spacing.contentInset + (dynamicTypeSize.isAccessibilitySize
                    ? 0 : 36 + AppDesign.Spacing.row))
    }

    @ViewBuilder
    private func rowDivider(if hasPreviousRow: Bool) -> some View {
        if hasPreviousRow {
            rowDivider
        }
    }

    private func rowLabel(_ row: HealthHomeRow, showsChevron: Bool = true) -> some View {
        HStack(spacing: AppDesign.Spacing.row) {
            row.frame(maxWidth: .infinity, alignment: .leading)
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, AppDesign.Spacing.contentInset)
        .padding(.vertical, AppDesign.Spacing.actionInset)
        .contentShape(Rectangle())
    }

    private func cardButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .frame(minHeight: AppDesign.Metrics.minimumTouch)
                .padding(.horizontal, AppDesign.Spacing.contentInset)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(AppDesign.Palette.accent)
    }

    @ViewBuilder
    private func upcomingFooter(_ projection: HealthProjection) -> some View {
        if projection.calendarMode == .off {
            Text("Возрастной календарь выключен.")
                .font(AppDesign.Typography.note)
                .foregroundStyle(.secondary)
        } else if !baby.healthHomeHasBirthDay {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                Text("Укажите дату рождения, чтобы видеть рекомендации по возрасту.")
                    .font(AppDesign.Typography.note)
                    .foregroundStyle(.secondary)
                PrimaryCardButton(String(localized: "Указать дату рождения"), symbol: "calendar") {
                    showsBirthDateEditor = true
                }
                .accessibilityLabel(Text("Указать дату рождения"))
                .accessibilityIdentifier("health.birthdate.set")
            }
        }
    }

    private func upcomingEvents(_ projection: HealthProjection, now: Date) -> [HealthUpcomingEvent] {
        let visits = projection.visits.compactMap { record -> (UUID, MedicalVisit)? in
            guard let visit = record.healthLinkedVisit else { return nil }
            return (record.id, visit)
        }
        var events = visits.compactMap { id, visit -> HealthUpcomingEvent? in
            guard visit.status.hasScheduledTime, visit.end > now else { return nil }
            return .visit(id, visit)
        }
        let bookedKeys = Set(visits.flatMap { _, visit -> [String] in
            guard visit.status.hasScheduledTime || visit.status == .awaiting else { return [] }
            return visit.items.map(\.key)
        })
        let today = CivilDay(date: now, timeZone: .current).healthDate ?? now
        var stages = Set<HealthUpcomingEvent.Key>()
        for item in projection.visiblePlanItems {
            guard !item.isReferenceOnly,
                  !projection.completedKeys.contains(item.key), !bookedKeys.contains(item.key),
                  item.isAutomaticBookingCandidate || item.disposition == .deferred
            else { continue }

            let date = item.recommended?.healthDate
            let isExplicitlyDeferred = !item.healthIsManualPlan && projection.explicitlyDeferredKeys.contains(item.key)
            let deadline = isExplicitlyDeferred ? date : item.recommendedUntil?.healthDate ?? date
            guard (deadline ?? .distantFuture) >= today else { continue }

            if !item.healthIsManualPlan {
                guard item.condition == nil, let date else { continue }
                if !isExplicitlyDeferred, item.source == "ru-checkups", let age = item.age {
                    let stage = HealthUpcomingEvent.stage(age, date, deadline ?? date)
                    if stages.insert(stage.id).inserted {
                        events.append(stage)
                    }
                    continue
                }
            }

            events.append(.plan(item))
        }

        return events.sorted { $0.date < $1.date }
    }

    @ViewBuilder
    private func upcomingLink(_ event: HealthUpcomingEvent) -> some View {
        switch event {
        case let .visit(id, visit):
            NavigationLink(value: HealthRoute.visit(id)) {
                let detail = [healthHomeVisitDate(visit), visit.facility?.facility.name]
                    .compactMap(\.self).joined(separator: " · ")
                rowLabel(HealthHomeRow(title: visit.displayTitle, detail: detail, icon: .visit))
            }
        case let .plan(item):
            NavigationLink(value: HealthRoute.plan(item.key)) {
                let name = item.kind == .vaccine && !item.healthIsManualPlan && !item.infections.isEmpty
                    ? HealthLocalization.joinedInfections(item.displayInfections) : item.displayTitle
                let dose = item.kind == .vaccine ? item.displayDose : nil
                let title = [name, dose?.healthUnbreakableDose].compactMap(\.self).joined(separator: " · ")
                let date = item.recommended?.healthDate
                let detail = date.map { healthHomeDateRange($0, item.recommendedUntil?.healthDate) }
                    ?? item.displayAge ?? String(localized: "Дата не указана")
                rowLabel(HealthHomeRow(title: title, detail: detail, icon: .kind(item.kind),
                                       spokenTitle: [name, dose].compactMap(\.self).joined(separator: " · ")))
            }
        case let .stage(age, date, end):
            NavigationLink(value: HealthHomeRoute.page(.stage(age))) {
                let displayedAge = HealthLocalization.localized(age)
                rowLabel(HealthHomeRow(
                    title: String(localized: "Осмотры и обследования в \(displayedAge)"),
                    detail: healthHomeDateRange(date, end),
                    icon: .kind(.doctor)
                ))
            }
        }
    }

    private var categoryGrid: some View {
        ActionTileGrid {
            tile(
                .kind(.vaccine),
                subtitle: "План и выполненное",
                symbol: "syringe",
                color: .mint,
                id: "health.home.vaccine"
            )
            tile(.kind(.doctor), subtitle: "Осмотры и приёмы", symbol: "stethoscope",
                 color: AppDesign.Palette.diaperInk, id: "health.home.doctor")
            tile(.kind(.exam), subtitle: "УЗИ и анализы", symbol: "list.clipboard",
                 color: AppDesign.Palette.sleepInk, id: "health.home.exam")
            tile(.history, subtitle: "Визиты и результаты", symbol: "clock.arrow.circlepath",
                 color: AppDesign.Palette.feedingInk, id: "health.home.history")
        }
    }

    private func tile(_ page: HealthHomePage, subtitle: LocalizedStringKey, symbol: String, color: Color,
                      id: String) -> some View
    {
        Button {
            path.append(HealthHomeRoute.page(page))
        } label: {
            ActionTileLabel(title: Text(page.title), subtitle: Text(subtitle), symbol: symbol,
                            palette: .neutral(icon: color))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(page.title))
        .accessibilityHint(Text(subtitle))
        .accessibilityIdentifier(id)
    }

    private func menuPage(_ route: HealthHomeRoute, _ title: LocalizedStringKey, symbol: String) -> some View {
        Button {
            path.append(route)
        } label: {
            Label(title, systemImage: symbol)
        }
    }
}

private enum HealthUpcomingEvent: Identifiable {
    case visit(UUID, MedicalVisit)
    case plan(HealthPlanItem)
    case stage(String, Date, Date)

    enum Key: Hashable {
        case route(HealthRoute)
        case stage(String, Date)
    }

    var id: Key {
        switch self {
        case let .visit(id, _): .route(.visit(id))
        case let .plan(item): .route(.plan(item.key))
        case let .stage(age, date, _): .stage(age, date)
        }
    }

    var date: Date {
        switch self {
        case let .visit(_, visit): visit.start
        case let .plan(item): item.recommended?.healthDate ?? .distantFuture
        case let .stage(_, date, _): date
        }
    }
}

private func healthHomeDateRange(_ start: Date, _ end: Date?) -> String {
    let first = healthHomeDayLabel(start)
    guard let end, end > start else { return first }
    return "\(first) – \(healthHomeDayLabel(end))"
}

struct HealthDestinationView: View {
    let store: HealthStore
    let baby: Baby
    let route: HealthRoute
    let ancestors: Set<HealthRoute>

    init(store: HealthStore, baby: Baby, route: HealthRoute, ancestors: Set<HealthRoute> = []) {
        self.store = store
        self.baby = baby
        self.route = route
        self.ancestors = ancestors
    }

    var body: some View {
        let path = ancestors.union([route])
        Group {
            switch route {
            case let .visit(id):
                HealthVisitDetailView(store: store, baby: baby, id: id, path: path)
            case let .fact(id):
                HealthFactDetailView(store: store, baby: baby, id: id, path: path)
            case let .plan(key):
                HealthPlanDetailView(store: store, baby: baby, key: key, path: path)
            }
        }
        // `.automatic` would inherit the root's large title; pushed Health screens stay inline.
        .navigationBarTitleDisplayMode(.inline)
    }
}

enum HealthHomeEditor: Hashable, Identifiable {
    case visit
    case plan(HealthKind)
    case fact(HealthKind)

    var id: Self {
        self
    }
}

struct HealthHomeEditorSheet: View {
    let store: HealthStore
    let baby: Baby
    let editor: HealthHomeEditor
    var onCreated: (UUID) -> Void = { _ in }

    var body: some View {
        HealthFormStack {
            switch editor {
            case .visit:
                HealthVisitEditor(store: store, baby: baby, items: [], onCreated: onCreated)
            case let .plan(kind):
                HealthPlanEditor(store: store, baby: baby, kind: kind)
            case let .fact(kind):
                HealthFactEditor(store: store, baby: baby, kind: kind, items: [])
            }
        }
    }
}
