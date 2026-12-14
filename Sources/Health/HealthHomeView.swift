import SwiftUI

struct HealthHomeView: View {
    let store: HealthStore
    let baby: Baby
    let sync: HealthSyncController
    let appStore: AppStore
    @Binding var path: NavigationPath

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var editor: HealthHomeEditor?
    @State private var createdVisitID: UUID?
    @State private var showsAllUpcoming = false

    var body: some View {
        HealthTodayProjectionView(store: store, baby: baby) { projection in
            homeList(projection)
        }
        .onAppear(perform: sync.refreshIfNeeded)
    }

    private func homeList(_ projection: HealthProjection?) -> some View {
        List {
            if store.babyID == baby.id {
                profile
                if let error = store.error {
                    Section {
                        Label(error, systemImage: "exclamationmark.circle")
                        if !store.isReady {
                            Button("Повторить") { store.retry() }
                        }
                    }
                }
                attention(projection)
                if let projection {
                    categoryGrid
                    upcoming(projection)
                } else if store.isReady || store.error == nil {
                    ProgressView("Загрузка записей")
                }
            } else {
                Text("Записи здоровья недоступны для этого дневника.")
                    .foregroundStyle(.secondary)
            }
        }
        .listSectionSpacing(.compact)
        .navigationDestination(for: HealthHomeRoute.self, destination: destination)
        .toolbar {
            if store.isReady, store.babyID == baby.id {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        menuPage(.page(.visits), "Мои визиты", symbol: "calendar.badge.clock")
                        menuPage(.page(.manualPlans), "Ручные назначения", symbol: "list.clipboard")
                        menuPage(.facilities, "Клиники", symbol: "cross.case")
                        menuPage(.settings, "Настройки здоровья", symbol: "gearshape")
                    } label: {
                        Label("Ещё", systemImage: "ellipsis.circle")
                            .labelStyle(.iconOnly)
                    }
                    .accessibilityIdentifier("health.home.more")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Визит", systemImage: "calendar.badge.plus") { editor = .visit }
                        Button("Прививка", systemImage: "syringe") { editor = .fact(.vaccine) }
                        Menu("Осмотр / исследование", systemImage: "stethoscope") {
                            Button("Осмотр врача") { editor = .fact(.doctor) }
                            Button("Исследование") { editor = .fact(.exam) }
                        }
                    } label: {
                        Label("Добавить", systemImage: "plus")
                            .labelStyle(.iconOnly)
                    }
                    .accessibilityLabel("Добавить")
                }
            }
        }
        .navigationTitle("Здоровье")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("health.home")
        .sheet(item: $editor, onDismiss: openCreatedVisit) { editor in
            HealthHomeEditorSheet(store: store, baby: baby, editor: editor) { id in
                createdVisitID = id
            }
        }
    }

    private func openCreatedVisit() {
        guard let id = createdVisitID else { return }
        createdVisitID = nil
        path.append(HealthRoute.visit(id))
    }

    private var profile: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
            Text(baby.name)
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            TimelineView(.everyMinute) { context in
                if let age = baby.ageLabel(now: context.date) {
                    Text(age)
                        .font(AppDesign.Typography.detail)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    @ViewBuilder
    private func attention(_ projection: HealthProjection?) -> some View {
        let outcomes = projection?.attention.compactMap { action -> HealthRecord? in
            guard case let .postVisit(record) = action else { return nil }
            return record
        } ?? []
        let hasRecordConflict = projection?.conflict == true
        let hasVisitConflict = projection.map { snapshot in
            snapshot.visits.contains { snapshot.conflicts.contains($0.id) }
        } ?? false
        let hasFactConflict = projection.map { snapshot in
            snapshot.facts.contains { snapshot.conflicts.contains($0.id) }
        } ?? false
        if !outcomes.isEmpty || hasRecordConflict || sync.hasConflict {
            Section("Требует внимания") {
                ForEach(outcomes) { record in
                    if let visit = record.healthLinkedVisit {
                        NavigationLink(value: HealthRoute.visit(record.id)) {
                            HealthUpcomingRow(
                                title: visit.title, detail: "Отметить итог · \(healthHomeVisitDate(visit))",
                                symbol: "checklist", color: AppDesign.Palette.feedingInk
                            )
                        }
                    }
                }
                if hasVisitConflict {
                    NavigationLink(value: HealthHomeRoute.page(.visits)) {
                        HealthUpcomingRow(
                            title: "Проверить конфликты",
                            detail: "Визиты: совпадение времени или разные версии записи",
                            symbol: "exclamationmark.triangle", color: AppDesign.Palette.error
                        )
                    }
                }
                if hasFactConflict {
                    NavigationLink(value: HealthHomeRoute.page(.history)) {
                        HealthUpcomingRow(
                            title: "Проверить конфликты", detail: "История: конфликтующие записи о выполненном",
                            symbol: "exclamationmark.triangle", color: AppDesign.Palette.error
                        )
                    }
                }
                if hasRecordConflict, !hasVisitConflict, !hasFactConflict {
                    Label("У некоторых записей есть разные версии.", systemImage: "exclamationmark.triangle")
                }
                if sync.hasConflict {
                    NavigationLink(value: HealthHomeRoute.settings) {
                        HealthUpcomingRow(
                            title: "Конфликт синхронизации", detail: "Семейная синхронизация",
                            symbol: "exclamationmark.triangle", color: AppDesign.Palette.error
                        )
                    }
                }
            }
        }
    }

    private func upcoming(_ projection: HealthProjection) -> some View {
        let events = upcomingEvents(projection, now: Date())

        return Section {
            if events.isEmpty {
                Text("Нет предстоящих событий.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(events.prefix(showsAllUpcoming ? events.count : 5)) { event in
                    upcomingLink(event)
                }
            }
            if events.count > 5 {
                Button(showsAllUpcoming ? "Свернуть" : "Показать больше") {
                    showsAllUpcoming.toggle()
                }
                .frame(minHeight: AppDesign.Metrics.minimumTouch)
            }
        } header: {
            Text("Предстоящие события")
        } footer: {
            if projection.calendarMode == .off {
                Text("Возрастной календарь выключен.")
            } else if !baby.healthHomeHasBirthDay {
                Text("Подтвердите дату рождения в профиле малыша для рекомендаций по возрасту.")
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
                HealthUpcomingRow(title: visit.title, detail: detail, symbol: "calendar",
                                  color: AppDesign.Palette.diaperInk)
            }
        case let .plan(item):
            NavigationLink(value: HealthRoute.plan(item.key)) {
                let name = item.kind == .vaccine && !item.healthIsManualPlan && !item.infections.isEmpty
                    ? item.infections.joined(separator: ", ") : item.title
                let dose = item.kind == .vaccine ? item.dose : nil
                let title = [name, dose?.healthUnbreakableDose].compactMap(\.self).joined(separator: " · ")
                let date = item.recommended?.healthDate
                let detail = date.map { healthHomeDateRange($0, item.recommendedUntil?.healthDate) }
                    ?? item.age ?? "Дата не указана"
                HealthUpcomingRow(title: title, detail: detail, symbol: item.kind.healthHomeSymbol,
                                  color: upcomingColor(item.kind),
                                  spokenTitle: [name, dose].compactMap(\.self).joined(separator: " · "))
            }
        case let .stage(age, date, end):
            NavigationLink(value: HealthHomeRoute.page(.stage(age))) {
                HealthUpcomingRow(title: "Осмотры и обследования в \(age)", detail: healthHomeDateRange(date, end),
                                  symbol: "stethoscope", color: AppDesign.Palette.diaperInk)
            }
        }
    }

    private func upcomingColor(_ kind: HealthKind) -> Color {
        switch kind {
        case .vaccine: .mint
        case .doctor: AppDesign.Palette.diaperInk
        case .exam: AppDesign.Palette.sleepInk
        }
    }

    private var categoryGrid: some View {
        Section {
            let column = GridItem(.flexible(), spacing: AppDesign.Spacing.row, alignment: .top)
            LazyVGrid(columns: Array(repeating: column, count: dynamicTypeSize.isAccessibilitySize ? 1 : 2),
                      spacing: AppDesign.Spacing.row)
            {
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
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    private func tile(_ page: HealthHomePage, subtitle: LocalizedStringKey, symbol: String, color: Color,
                      id: String) -> some View
    {
        Button {
            path.append(HealthHomeRoute.page(page))
        } label: {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                Image(systemName: symbol)
                    .font(.title3)
                    .foregroundStyle(color)
                    .accessibilityHidden(true)
                Text(page.title)
                    .font(AppDesign.Typography.itemTitle)
                Text(subtitle)
                    .font(AppDesign.Typography.note)
                    .foregroundStyle(.secondary)
            }
            .frame(minHeight: dynamicTypeSize.isAccessibilitySize ? AppDesign.Metrics.minimumTouch : 78,
                   alignment: .topLeading)
            .diaryCard(color: AppDesign.Palette.cardBackground, inset: AppDesign.Spacing.actionInset)
            .contentShape(.interaction, RoundedRectangle(cornerRadius: AppDesign.Radius.card))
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

    @ViewBuilder
    private func destination(_ route: HealthHomeRoute) -> some View {
        switch route {
        case let .page(page):
            HealthHomeListView(store: store, baby: baby, page: page, title: page.title)
        case .facilities:
            HealthFacilitiesView(store: store)
        case .settings:
            HealthSettingsView(store: appStore)
        }
    }
}

private enum HealthHomeRoute: Hashable {
    case page(HealthHomePage)
    case facilities, settings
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

    var body: some View {
        switch route {
        case let .visit(id):
            HealthVisitDetailView(store: store, baby: baby, id: id)
        case let .fact(id):
            HealthFactDetailView(store: store, baby: baby, id: id)
        case let .plan(key):
            HealthPlanDetailView(store: store, baby: baby, key: key)
        }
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
        NavigationStack {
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

private struct HealthUpcomingRow: View {
    let title: String
    let detail: String?
    let symbol: String
    let color: Color
    var spokenTitle: String?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(alignment: .top, spacing: AppDesign.Spacing.row) {
            if !dynamicTypeSize.isAccessibilitySize {
                Image(systemName: symbol)
                    .font(.body)
                    .foregroundStyle(color)
                    .frame(width: 36, height: 36)
                    .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                Text(title)
                    .font(AppDesign.Typography.itemTitle)
                    .accessibilityLabel(Text(spokenTitle ?? title))
                if let detail {
                    Text(detail)
                        .font(AppDesign.Typography.detail)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
    }
}
