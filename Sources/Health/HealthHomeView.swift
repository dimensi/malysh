import SwiftUI

struct HealthHomeView: View {
    let store: HealthStore
    let baby: Baby
    let sync: HealthSyncController
    @Binding var path: NavigationPath

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var editor: HealthHomeEditor?
    @State private var showsAllAttention = false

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
                if let projection {
                    content(projection)
                } else if store.isReady || store.error == nil {
                    ProgressView("Загрузка записей")
                }
                if sync.connected {
                    Section("Семейная синхронизация") {
                        if sync.hasConflict {
                            NavigationLink(value: HealthHomeRoute.sync) {
                                Label("Разрешить конфликт синхронизации", systemImage: "exclamationmark.triangle")
                            }
                        } else {
                            Text(sync.status)
                                .foregroundStyle(.secondary)
                        }
                    }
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
                        menuPage(.page(.visits), "Визиты", symbol: "calendar.badge.clock")
                        menuPage(.page(.calendar), "Календарь здоровья", symbol: "calendar")
                        menuPage(.page(.checklists), "Осмотры по возрасту", symbol: "checklist")
                        menuPage(.facilities, "Клиники", symbol: "cross.case")
                        menuPage(.sources, "Возрастной календарь и источники", symbol: "doc.text")
                        menuPage(.sync, "Семейная синхронизация", symbol: "arrow.triangle.2.circlepath")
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
        .sheet(item: $editor) { editor in
            HealthHomeEditorSheet(store: store, baby: baby, editor: editor)
        }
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
    private func content(_ projection: HealthProjection) -> some View {
        let actions = homeActions(projection.attention)
        nextStep(actions.first)

        Section {
            let column = GridItem(.flexible(), spacing: AppDesign.Spacing.row, alignment: .top)
            LazyVGrid(columns: Array(repeating: column, count: dynamicTypeSize.isAccessibilitySize ? 1 : 2),
                      spacing: AppDesign.Spacing.row)
            {
                tile(
                    .kind(.vaccine),
                    subtitle: vaccinationSubtitle(projection.attention),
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

        let attention = actions.dropFirst().sorted { $0.date < $1.date }
        Section {
            if !attention.isEmpty {
                ForEach(attention.prefix(showsAllAttention ? attention.count : 3)) { action in
                    actionLink(action)
                }
                if attention.count > 3 {
                    Button(showsAllAttention ? "Свернуть" : "Ещё \(attention.count - 3)") {
                        showsAllAttention.toggle()
                    }
                    .frame(minHeight: AppDesign.Metrics.minimumTouch)
                }
            }
            NavigationLink(value: HealthHomeRoute.page(.visits)) {
                Label("Все визиты", systemImage: "calendar.badge.clock")
            }
            if projection.conflict {
                NavigationLink(value: HealthHomeRoute.page(.visits)) {
                    HealthHomeRow(title: "Проверить конфликты",
                                  detail: "Совпадение времени визитов или разные версии записи",
                                  symbol: "exclamationmark.triangle")
                }
            }
        } header: {
            Text("Ближайшие события")
        } footer: {
            if projection.calendarMode != .off, !baby.healthHomeHasBirthDay {
                Text("Подтвердите дату рождения в профиле малыша для рекомендаций по возрасту.")
            }
        }
    }

    private func vaccinationSubtitle(_ attention: [HealthProjection.Attention]) -> LocalizedStringKey {
        let date = attention.compactMap { action -> Date? in
            guard case let .booking(item) = action, item.kind == .vaccine else { return nil }
            return item.recommended?.healthDate
        }.min()
        if let date {
            return "\(healthHomeDayLabel(date))"
        }
        return "По возрасту"
    }

    private func nextStep(_ action: HealthHomeAction?) -> some View {
        Section {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                Text("Следующий шаг")
                    .font(AppDesign.Typography.note)
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)

                if let action {
                    actionLink(action)
                } else {
                    Text("Нет ближайших действий")
                        .font(AppDesign.Typography.itemTitle)
                    Button {
                        editor = .visit
                    } label: {
                        Label("Запланировать визит", systemImage: "calendar.badge.plus")
                            .frame(minHeight: AppDesign.Metrics.minimumTouch)
                    }
                    .buttonStyle(.borderless)
                }
            }
            .diaryCard(color: AppDesign.Palette.cardBackground)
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

    private func homeActions(_ actions: [HealthProjection.Attention]) -> [HealthHomeAction] {
        var seen = Set<HealthHomeAction.Key>()
        return actions.compactMap { action in
            let row: HealthHomeAction = if case let .booking(item) = action, item.source == "ru-checkups",
                                           let age = item.age
            {
                .checklist(age: age, date: item.recommended?.healthDate)
            } else {
                .action(action)
            }
            return seen.insert(row.id).inserted ? row : nil
        }
    }

    @ViewBuilder
    private func actionLink(_ action: HealthHomeAction) -> some View {
        switch action {
        case let .action(action):
            HealthAttentionLink(action: action)
        case let .checklist(age, date):
            NavigationLink(value: HealthHomeRoute.page(.checklists)) {
                let detail = [age, date.map(healthHomeDayLabel)].compactMap(\.self).joined(separator: " · ")
                HealthHomeRow(title: dynamicTypeSize.isAccessibilitySize ? "Осмотр" : "Профилактический осмотр",
                              detail: detail, symbol: "checklist")
            }
        }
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
        case .sources:
            HealthHomeSourcesView(store: store, baby: baby)
        case .sync:
            HealthSyncView(sync: sync)
        }
    }
}

private enum HealthHomeRoute: Hashable {
    case page(HealthHomePage)
    case facilities, sources, sync
}

private enum HealthHomeAction: Identifiable {
    case action(HealthProjection.Attention)
    case checklist(age: String, date: Date?)

    enum Key: Hashable {
        case route(HealthRoute)
        case checklist(String)
    }

    var id: Key {
        switch self {
        case let .action(action): .route(action.route)
        case let .checklist(age, _): .checklist(age)
        }
    }

    var date: Date {
        switch self {
        case let .checklist(_, date):
            date ?? .distantFuture
        case let .action(.booking(item)):
            item.recommended?.healthDate ?? .distantFuture
        case let .action(.postVisit(record)), let .action(.imminent(record)), let .action(.upcoming(record)):
            if case let .visit(visit) = record.body {
                visit.start
            } else {
                .distantFuture
            }
        }
    }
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

    var body: some View {
        NavigationStack {
            switch editor {
            case .visit:
                HealthVisitEditor(store: store, baby: baby, items: [])
            case let .plan(kind):
                HealthPlanEditor(store: store, baby: baby, kind: kind)
            case let .fact(kind):
                HealthFactEditor(store: store, baby: baby, kind: kind, items: [])
            }
        }
    }
}

private struct HealthAttentionLink: View {
    let action: HealthProjection.Attention

    var body: some View {
        NavigationLink(value: action.route) {
            switch action {
            case let .booking(item):
                let detail = item.recommended?.healthDate.map(healthHomeDayLabel) ?? item.age
                HealthHomeRow(title: item.title, detail: detail, symbol: "calendar.badge.plus")
            case let .postVisit(record):
                if case let .visit(visit) = record.body {
                    HealthHomeRow(title: visit.title, detail: "Отметить итог · \(healthHomeVisitDate(visit))",
                                  symbol: "checklist")
                }
            case let .imminent(record), let .upcoming(record):
                if case let .visit(visit) = record.body {
                    HealthHomeRow(title: visit.title, detail: healthHomeVisitDate(visit), symbol: "calendar",
                                  prominentDetail: true)
                }
            }
        }
    }
}

private extension HealthProjection.Attention {
    var route: HealthRoute {
        switch self {
        case let .postVisit(record), let .imminent(record), let .upcoming(record): .visit(record.id)
        case let .booking(item): .plan(item.key)
        }
    }
}
