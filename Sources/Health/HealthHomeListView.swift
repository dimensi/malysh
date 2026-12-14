import SwiftUI

enum HealthHomePage: Hashable {
    case history, visits, manualPlans, kind(HealthKind), stage(String)

    var title: LocalizedStringKey {
        switch self {
        case .history: "История"
        case .visits: "Мои визиты"
        case let .stage(age): LocalizedStringKey(age)
        case .manualPlans: "Ручные назначения"
        case .kind(.vaccine): "Прививки"
        case .kind(.doctor): "Врачи"
        case .kind(.exam): "Обследования"
        }
    }
}

struct HealthHomeListView: View {
    let store: HealthStore
    let baby: Baby
    let page: HealthHomePage
    let title: LocalizedStringKey

    @State private var editor: HealthHomeEditor?
    @State private var detailRoute: HealthRoute?
    @State private var operation: Task<Void, Never>?
    @State private var error: String?

    var body: some View {
        List {
            if store.isReady, store.babyID == baby.id {
                let projection = HealthProjection(baby: baby, records: store.records)
                switch page {
                case .history:
                    history(projection)
                case .visits:
                    visits(projection)
                case .manualPlans:
                    ForEach(projection.visiblePlanItems.filter(\.healthIsManualPlan)) { item in
                        HealthManualPlanLink(item: item, completed: projection.completedKeys.contains(item.key))
                    }
                case let .kind(kind):
                    categoryActions(kind)
                    HealthChecklistSections(projection: projection, baby: baby, selection: .kind(kind),
                                            isWriting: operation != nil, toggle: toggle)
                        .id(store.epoch)
                case let .stage(age):
                    HealthChecklistSections(projection: projection, baby: baby, selection: .stage(age),
                                            isWriting: operation != nil, toggle: toggle)
                        .id(store.epoch)
                }
            } else {
                Text("Записи здоровья недоступны для этого дневника.")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle(title)
        .navigationDestination(item: $detailRoute) { route in
            switch route {
            case let .plan(key): HealthPlanDetailView(store: store, baby: baby, key: key)
            case let .visit(id): HealthVisitDetailView(store: store, baby: baby, id: id)
            case .fact: EmptyView()
            }
        }
        .sheet(item: $editor) { editor in
            HealthHomeEditorSheet(store: store, baby: baby, editor: editor)
        }
        .alert("Не удалось изменить отметку", isPresented: .healthError($error)) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
        .onDisappear { operation?.cancel() }
        .onChange(of: store.epoch) {
            operation?.cancel()
            detailRoute = nil
            error = nil
        }
    }

    private func toggle(_ item: HealthPlanItem, completed: Bool) {
        guard operation == nil, store.isReady, store.babyID == baby.id else { return }
        let projection = HealthProjection(baby: baby, records: store.records)
        guard completed == projection.completedKeys.contains(item.key) else { return }
        let epoch = store.epoch
        let record: HealthRecord
        if completed {
            guard let mark = projection.removableQuickMark(for: item.key) else {
                detailRoute = .plan(item.key)
                return
            }
            record = mark
        } else {
            let visits = projection.outcomeVisits(for: item.key)
            if let visit = visits.first {
                detailRoute = visits.count == 1 ? .visit(visit.id) : .plan(item.key)
                return
            }

            let fact = HealthFact(title: item.title, kind: item.kind, day: CivilDay(date: .now, timeZone: .current),
                                  items: [item], facility: item.facility, infections: item.infections, dose: item.dose,
                                  quickMark: true)
            record = HealthRecord(babyID: baby.id, body: .fact(fact))
        }

        operation = Task {
            defer { operation = nil }
            do {
                if completed {
                    try await store.delete(record, epoch: epoch)
                } else {
                    try await store.create([record], epoch: epoch)
                }
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled, store.epoch == epoch {
                    self.error = error.localizedDescription
                }
            }
        }
    }

    @ViewBuilder
    private func history(_ projection: HealthProjection) -> some View {
        let now = Date()
        let entries = historyEntries(projection, now: now)
        let groups = Dictionary(grouping: entries, by: \.day)
        let days = groups.keys.sorted(by: >)

        if days.isEmpty {
            Text("Пока нет записей в истории.")
                .foregroundStyle(.secondary)
        }

        ForEach(days, id: \.self) { day in
            Section(healthHomeDayLabel(day)) {
                ForEach(groups[day, default: []]) { entry in
                    NavigationLink(value: entry.id) {
                        HealthHomeRow(title: entry.title, detail: entry.detail, symbol: entry.symbol)
                    }
                }
            }
        }
    }

    private func historyEntries(_ projection: HealthProjection, now: Date) -> [TimelineEntry] {
        let visits = projection.visits.compactMap { record -> TimelineEntry? in
            guard case let .visit(visit) = record.body, !visit.healthHomeIsUpcoming(at: now) else {
                return nil
            }
            let zone = TimeZone(identifier: visit.timeZoneID) ?? .current
            let day = visit.actualDay ?? CivilDay(date: visit.start, timeZone: zone)
            guard let date = day.healthDate else { return nil }

            return TimelineEntry(id: .visit(record.id), day: date, title: visit.title,
                                 detail: visitSummary(
                                     visit,
                                     conflict: projection.conflicts.contains(record.id),
                                     now: now
                                 ),
                                 symbol: "calendar")
        }

        return visits + projection.facts.compactMap { record in
            guard case let .fact(fact) = record.body, let day = fact.day.healthDate else { return nil }
            let clinic = fact.facility?.facility.name
            return TimelineEntry(id: .fact(record.id), day: day, title: fact.title,
                                 detail: ["Выполнено", clinic].compactMap(\.self).joined(separator: " · "),
                                 symbol: fact.kind.healthHomeSymbol)
        }
    }

    private struct TimelineEntry: Identifiable {
        let id: HealthRoute
        let day: Date
        let title: String
        let detail: String
        let symbol: String
    }

    @ViewBuilder
    private func visits(_ projection: HealthProjection) -> some View {
        let now = Date()
        let upcoming = projection.visits.filter {
            if case let .visit(visit) = $0.body {
                return visit.healthHomeIsUpcoming(at: now)
            }
            return false
        }
        let upcomingIDs = Set(upcoming.map(\.id))
        let other = projection.visits.filter { !upcomingIDs.contains($0.id) }

        Section {
            if projection.visits.isEmpty {
                Text("Здесь будут визиты, о которых вы договорились с клиникой.")
                    .foregroundStyle(.secondary)
            }
            addVisit
        }
        if !projection.visits.isEmpty {
            Section("Предстоящие") {
                if upcoming.isEmpty {
                    Text("Нет предстоящих визитов.")
                        .foregroundStyle(.secondary)
                }
                visitLinks(upcoming, projection: projection, now: now)
            }
        }
        if !other.isEmpty {
            Section("Остальные визиты") {
                visitLinks(Array(other.reversed()), projection: projection, now: now)
            }
        }
    }

    private var addVisit: some View {
        Button {
            editor = .visit
        } label: {
            Label("Запланировать визит", systemImage: "calendar.badge.plus")
        }
    }

    private func visitLinks(_ records: [HealthRecord], projection: HealthProjection, now: Date) -> some View {
        ForEach(records) { record in
            if case let .visit(visit) = record.body {
                NavigationLink(value: HealthRoute.visit(record.id)) {
                    HealthHomeRow(title: visit.title,
                                  detail: visitSummary(
                                      visit,
                                      conflict: projection.conflicts.contains(record.id),
                                      now: now
                                  ),
                                  symbol: "calendar")
                }
            }
        }
    }

    private func visitSummary(_ visit: MedicalVisit, conflict: Bool, now: Date) -> String {
        var parts = [healthHomeVisitDate(visit), visit.healthHomeStatus(at: now)]
        if let clinic = visit.facility?.facility.name {
            parts.append(clinic)
        }
        if conflict {
            parts.append("Проверьте конфликт")
        }
        return parts.joined(separator: " · ")
    }

    private func categoryActions(_ kind: HealthKind) -> some View {
        Section {
            Button {
                editor = .fact(kind)
            } label: {
                Label(kind == .vaccine ? "Записать прививку" : "Отметить выполненное", systemImage: "plus")
            }
            Button {
                editor = .plan(kind)
            } label: {
                Label("Добавить назначение", systemImage: "calendar.badge.plus")
            }
        }
    }
}

struct HealthManualPlanLink: View {
    let item: HealthPlanItem
    let completed: Bool

    var body: some View {
        NavigationLink(value: HealthRoute.plan(item.key)) {
            let status = completed ? "Выполнено" : item.disposition.healthDispositionLabel
            let detail = [status, item.recommended?.healthDate.map(healthHomeDayLabel)]
                .compactMap(\.self).joined(separator: " · ")
            HealthHomeRow(title: item.title, detail: detail, symbol: "list.clipboard")
        }
    }
}

struct HealthHomeRow: View {
    let title: String
    let detail: String?
    let symbol: String
    var prominentDetail = false

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(alignment: .top, spacing: AppDesign.Spacing.row) {
            if !dynamicTypeSize.isAccessibilitySize {
                Image(systemName: symbol)
                    .foregroundStyle(AppDesign.Palette.accent)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                Text(title)
                    .font(AppDesign.Typography.itemTitle)
                if let detail {
                    Text(detail)
                        .font(AppDesign.Typography.detail)
                        .foregroundStyle(prominentDetail ? .primary : .secondary)
                }
            }
        }
        .frame(minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
    }
}

func healthHomeDayLabel(_ date: Date) -> String {
    date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: Locale(identifier: "ru_RU"),
                                    timeZone: CivilDay.healthCalendar.timeZone))
}

func healthHomeVisitDate(_ visit: MedicalVisit) -> String {
    visit.start.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: Locale(identifier: "ru_RU"),
                                           timeZone: TimeZone(identifier: visit.timeZoneID) ?? .current))
}

extension HealthKind {
    var healthHomeSymbol: String {
        switch self {
        case .vaccine: "syringe"
        case .doctor: "stethoscope"
        case .exam: "list.clipboard"
        }
    }
}

private extension MedicalVisit {
    func healthHomeIsUpcoming(at now: Date) -> Bool {
        status.hasScheduledTime && end > now
    }

    func healthHomeStatus(at now: Date) -> String {
        if status.hasScheduledTime, end <= now {
            return "Ждёт итога"
        }

        return switch status {
        case .planned: "Запись на приём"
        case .awaiting: "Ждёт итога"
        case .completed: "Завершён"
        case .partial: "Частично выполнен"
        case .cancelled: "Отменён"
        case .rescheduled: "Запись перенесена"
        case .needsPlanning: "Нужно запланировать"
        }
    }
}
