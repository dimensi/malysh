import SwiftUI

struct HealthHomeView: View {
    let store: HealthStore
    let baby: Baby
    let sync: HealthSyncController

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
                if sync.connected {
                    Section("Семейная синхронизация") {
                        if sync.hasConflict {
                            NavigationLink {
                                HealthSyncView(sync: sync)
                            } label: {
                                Label("Разрешить конфликт синхронизации", systemImage: "exclamationmark.triangle")
                            }
                        } else {
                            Text(sync.status)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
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
            } else {
                Text("Записи здоровья недоступны для этого дневника.")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationDestination(for: HealthHomeRoute.self, destination: destination)
        .toolbar {
            if store.isReady, store.babyID == baby.id {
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
                    }
                }
            }
        }
        .navigationTitle("Здоровье")
        .accessibilityIdentifier("health.home")
        .sheet(item: $editor) { editor in
            HealthHomeEditorSheet(store: store, baby: baby, editor: editor)
        }
    }

    @ViewBuilder
    private func content(_ projection: HealthProjection) -> some View {
        let actions = homeActions(projection.attention)
        Section {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                Text(actions.first?.isPlan == true ? "Из плана" : "Следующий шаг")
                    .font(AppDesign.Typography.note)
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)

                if let action = actions.first {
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
                }
            }
            .diaryCard(color: AppDesign.Palette.cardBackground)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }

        let attention = actions.dropFirst().filter {
            if case .action(.upcoming) = $0 {
                return false
            }
            return true
        }
        if projection.conflict || !attention.isEmpty {
            let limit = projection.conflict ? 1 : 2
            Section("Ближайшие дела") {
                if projection.conflict {
                    NavigationLink(value: HealthHomeRoute.page(.visits)) {
                        HealthHomeRow(title: "Проверить конфликты",
                                      detail: "Совпадение времени визитов или разные версии записи",
                                      symbol: "exclamationmark.triangle")
                    }
                }
                ForEach(attention.prefix(showsAllAttention ? attention.count : limit)) { action in
                    actionLink(action)
                }
                if attention.count > limit {
                    Button {
                        showsAllAttention.toggle()
                    } label: {
                        Text(showsAllAttention ? "Свернуть" : "Ещё \(attention.count - limit)")
                            .frame(minHeight: AppDesign.Metrics.minimumTouch)
                    }
                }
            }
        }

        Section("Дневник здоровья") {
            page(.calendar, "Календарь здоровья", symbol: "calendar")
            page(.history, "История", symbol: "clock.arrow.circlepath")
            page(.visits, "Визиты", symbol: "calendar.badge.clock")
            page(.kind(.vaccine), "Вакцинация", symbol: "syringe")
            page(.checklists, dynamicTypeSize.isAccessibilitySize ? "Осмотры по возрасту" : "Профилактические осмотры",
                 symbol: "checklist")
            page(.kind(.doctor), "Врачи", symbol: "stethoscope")
            page(.kind(.exam), "Обследования", symbol: "list.clipboard")
            NavigationLink(value: HealthHomeRoute.facilities) {
                Label("Клиники", systemImage: "cross.case")
            }
        }

        Section {
            NavigationLink(value: HealthHomeRoute.sources) {
                Label("Возрастной календарь и источники", systemImage: "doc.text")
            }
        } footer: {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                if projection.calendarMode != .off, !baby.healthHomeHasBirthDay {
                    Text("Подтвердите дату рождения в профиле малыша для рекомендаций по возрасту.")
                }
                if !sync.connected {
                    Text(
                        "Записи здоровья доступны на этом устройстве без интернета. iCloud не синхронизирует их с семейным дневником."
                    )
                }
            }
        }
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

    private func page(_ page: HealthHomePage, _ title: LocalizedStringKey, symbol: String) -> some View {
        NavigationLink(value: HealthHomeRoute.page(page)) {
            if dynamicTypeSize.isAccessibilitySize {
                Text(title)
            } else {
                Label(title, systemImage: symbol)
            }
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
        }
    }
}

private enum HealthHomeRoute: Hashable {
    case page(HealthHomePage)
    case facilities, sources
}

private enum HealthHomeAction: Identifiable {
    case action(HealthProjection.Attention)
    case checklist(age: String, date: Date?)

    enum Key: Hashable {
        case route(HealthRoute)
        case checklist(String, Date?)
    }

    var id: Key {
        switch self {
        case let .action(action): .route(action.route)
        case let .checklist(age, date): .checklist(age, date)
        }
    }

    var isPlan: Bool {
        switch self {
        case .checklist, .action(.booking): true
        default: false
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
