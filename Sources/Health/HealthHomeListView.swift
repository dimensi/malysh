import SwiftUI

enum HealthHomePage: Hashable {
    case calendar, history, visits, checklists, manualPlans, kind(HealthKind)

    var title: LocalizedStringKey {
        switch self {
        case .calendar: "Календарь здоровья"
        case .history: "История"
        case .visits: "Мои визиты"
        case .checklists: "Осмотры по возрасту"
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
    @State private var completingItem: HealthPlanItem?

    var body: some View {
        List {
            if store.isReady, store.babyID == baby.id {
                let projection = HealthProjection(baby: baby, records: store.records)
                switch page {
                case .calendar:
                    timeline(projection, history: false)
                case .history:
                    timeline(projection, history: true)
                case .visits:
                    visits(projection)
                case .manualPlans:
                    ForEach(projection.visiblePlanItems.filter(\.healthIsManualPlan)) { item in
                        HealthManualPlanLink(item: item, completed: projection.completedKeys.contains(item.key))
                    }
                case .checklists, .kind(.doctor), .kind(.exam):
                    let firstKind: HealthKind = page == .kind(.exam) ? .exam : .doctor
                    categoryActions(firstKind)
                    HealthChecklistSections(projection: projection, baby: baby, firstKind: firstKind) {
                        completingItem = $0
                    }
                    categoryFacts(projection, kinds: [.doctor, .exam])
                case .kind(.vaccine):
                    categoryActions(.vaccine)
                    HealthChecklistSections(projection: projection, baby: baby, firstKind: .vaccine) {
                        completingItem = $0
                    }
                    categoryFacts(projection, kinds: [.vaccine])
                }
            } else {
                Text("Записи здоровья недоступны для этого дневника.")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle(title)
        .sheet(item: $editor) { editor in
            HealthHomeEditorSheet(store: store, baby: baby, editor: editor)
        }
        .sheet(item: $completingItem) { item in
            let visits = HealthProjection(baby: baby, records: store.records).visits.filter {
                $0.healthLinkedVisit?.items.contains { $0.key == item.key } == true
            }
            let occurred = visits.filter { record in
                guard let visit = record.healthLinkedVisit else { return false }
                return visit.actualDay != nil || visit.status == .completed || visit.status == .partial
            }
            NavigationStack {
                if visits.isEmpty {
                    HealthChecklistCompletion(store: store, babyID: baby.id, item: item)
                } else {
                    HealthFactEditor(store: store, baby: baby, kind: item.kind, items: [item],
                                     visitID: occurred.count == 1 ? occurred.first?.id : nil)
                }
            }
        }
    }

    @ViewBuilder
    private func timeline(_ projection: HealthProjection, history: Bool) -> some View {
        let now = Date()
        let entries = timelineEntries(projection, history: history, now: now)
        let groups = Dictionary(grouping: entries, by: \.day)
        let days = groups.keys.sorted {
            history ? $0 > $1 : $0 < $1
        }

        if days.isEmpty {
            Text(history ? "Пока нет записей в истории." : "Нет ближайших визитов и рекомендаций.")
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

        if !history {
            Section {
                addVisit
            } footer: {
                Text("Возрастные рекомендации — ориентир, а не назначение врача или запись на приём.")
            }
        }
    }

    private func timelineEntries(_ projection: HealthProjection, history: Bool, now: Date) -> [TimelineEntry] {
        let visits = projection.visits.compactMap { record -> TimelineEntry? in
            guard case let .visit(visit) = record.body, history != visit.healthHomeIsUpcoming(at: now) else {
                return nil
            }
            let zone = TimeZone(identifier: visit.timeZoneID) ?? .current
            let day = history ? visit.actualDay ?? CivilDay(date: visit.start, timeZone: zone)
                : CivilDay(date: visit.start, timeZone: zone)
            guard let date = day.healthDate else { return nil }

            return TimelineEntry(id: .visit(record.id), day: date, title: visit.title,
                                 detail: visitSummary(
                                     visit,
                                     conflict: projection.conflicts.contains(record.id),
                                     now: now
                                 ),
                                 symbol: "calendar")
        }

        if history {
            return visits + projection.facts.compactMap { record in
                guard case let .fact(fact) = record.body, let day = fact.day.healthDate else { return nil }
                let clinic = fact.facility?.facility.name
                return TimelineEntry(id: .fact(record.id), day: day, title: fact.title,
                                     detail: ["Выполнено", clinic].compactMap(\.self).joined(separator: " · "),
                                     symbol: fact.kind.healthHomeSymbol)
            }
        }

        let booked = Set(projection.visits.flatMap { record -> [String] in
            guard case let .visit(visit) = record.body,
                  visit.status.hasScheduledTime || visit.status == .awaiting else { return [] }
            return visit.items.map(\.key)
        })
        let today = CivilDay(date: now, timeZone: .current).healthDate ?? now
        let plans = projection.visiblePlanItems.compactMap { item -> TimelineEntry? in
            guard let start = item.recommended?.healthDate,
                  item.disposition == .normal || item.disposition == .deferred,
                  !projection.completedKeys.contains(item.key), !booked.contains(item.key) else { return nil }
            let end = item.recommendedUntil?.healthDate ?? start
            guard end >= today else { return nil }

            let type = item.healthIsManualPlan ? "Ручное назначение" : "По возрасту"
            let status = if item.disposition == .deferred {
                "Отложено"
            } else {
                item.condition ?? (item.approximate == true ? "Примерный срок" : "Нет записи на приём")
            }
            return TimelineEntry(id: .plan(item.key), day: start, title: item.title,
                                 detail: "\(type) · \(status)", symbol: item.kind.healthHomeSymbol)
        }
        return visits + plans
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

    @ViewBuilder
    private func categoryFacts(_ projection: HealthProjection, kinds: Set<HealthKind>) -> some View {
        let facts = projection.facts.filter {
            if case let .fact(fact) = $0.body {
                return kinds.contains(fact.kind)
            }
            return false
        }
        if !facts.isEmpty {
            Section("Выполнено") {
                ForEach(facts) { record in
                    if case let .fact(fact) = record.body {
                        NavigationLink(value: HealthRoute.fact(record.id)) {
                            let clinic = fact.facility?.facility.name
                            let detail = [fact.day.healthDayLabel, clinic].compactMap(\.self).joined(separator: " · ")
                            HealthHomeRow(title: fact.title, detail: detail, symbol: fact.kind.healthHomeSymbol)
                        }
                    }
                }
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
