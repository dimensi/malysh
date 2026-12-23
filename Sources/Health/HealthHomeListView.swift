import SwiftUI

enum HealthHomePage: Hashable {
    case history, visits, manualPlans, kind(HealthKind), stage(String)

    var title: LocalizedStringKey {
        switch self {
        case .history: "История"
        case .visits: "Мои визиты"
        case let .stage(age): LocalizedStringKey(HealthLocalization.localized(age))
        case .manualPlans: "Назначения врача"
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
    let appStore: AppStore

    @State private var editor: HealthHomeEditor?
    @State private var detailRoute: HealthRoute?
    @State private var showsBirthDateEditor = false
    @State private var operation: Task<Void, Never>?
    @State private var error: String?

    var body: some View {
        let projection = store.isReady && store.babyID == baby.id
            ? HealthProjection(baby: baby, records: store.records) : nil
        let manualPlans = page == .manualPlans ? projection?.visiblePlanItems.filter(\.healthIsManualPlan) : nil

        List {
            if let projection {
                switch page {
                case .history:
                    history(projection)
                case .visits:
                    visits(projection)
                case .manualPlans:
                    if let manualPlans, !manualPlans.isEmpty {
                        Section {
                            addManualPlan
                        }
                        Section {
                            ForEach(manualPlans) { item in
                                HealthManualPlanLink(item: item, completed: projection.completedKeys.contains(item.key))
                            }
                        }
                    }
                case let .kind(kind):
                    categoryActions(kind)
                    if kind == .vaccine {
                        HealthOptionalVaccinesSection(store: store, baby: baby)
                    }
                    HealthChecklistSections(projection: projection, baby: baby, selection: .kind(kind),
                                            isWriting: operation != nil, toggle: toggle,
                                            onSetBirthDate: { showsBirthDateEditor = true })
                        .id(store.epoch)
                case let .stage(age):
                    HealthChecklistSections(projection: projection, baby: baby, selection: .stage(age),
                                            isWriting: operation != nil, toggle: toggle,
                                            onSetBirthDate: { showsBirthDateEditor = true })
                        .id(store.epoch)
                }
            } else {
                Text("Записи здоровья недоступны для этого дневника.")
                    .foregroundStyle(.secondary)
            }
        }
        .listSectionSpacing(sectionSpacing)
        .overlay {
            if manualPlans?.isEmpty == true {
                ContentUnavailableView {
                    Label("Назначений пока нет", systemImage: "list.clipboard")
                } description: {
                    Text("Добавьте осмотр, обследование или прививку, которые рекомендовал врач.")
                } actions: {
                    addManualPlan
                        .buttonStyle(.borderedProminent)
                        .foregroundStyle(AppDesign.Palette.onAccent)
                }
            }
        }
        .navigationTitle(title)
        .navigationDestination(item: $detailRoute) { route in
            HealthDestinationView(store: store, baby: baby, route: route)
        }
        .sheet(item: $editor) { editor in
            HealthHomeEditorSheet(store: store, baby: baby, editor: editor)
        }
        .sheet(isPresented: $showsBirthDateEditor) {
            HealthFormStack {
                HealthBirthDateEditor(appStore: appStore, baby: baby)
            }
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

    private var addManualPlan: some View {
        Menu {
            Button("Осмотр врача") { editor = .plan(.doctor) }
            Button("Обследование") { editor = .plan(.exam) }
            Button("Прививка") { editor = .plan(.vaccine) }
        } label: {
            Label("Добавить назначение", systemImage: "plus")
        }
    }

    private var sectionSpacing: ListSectionSpacing {
        switch page {
        case .kind, .stage: .compact
        case .history, .visits, .manualPlans: .default
        }
    }

    private func toggle(_ item: HealthPlanItem, completed: Bool) {
        guard operation == nil, store.isReady, store.babyID == baby.id else { return }
        let projection = HealthProjection(baby: baby, records: store.records)
        guard completed == projection.completedKeys.contains(item.key) else { return }
        if item.key.hasPrefix("optional-vaccine:") {
            detailRoute = .plan(item.key)
            return
        }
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
                                  items: [item], facility: item.facility, infections: item.infections,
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
                        HealthHomeRow(title: entry.title, detail: entry.detail, icon: entry.icon,
                                      resultsCount: entry.resultsCount)
                    }
                }
            }
        }
    }

    private func historyEntries(_ projection: HealthProjection, now: Date) -> [TimelineEntry] {
        let facts = projection.facts.compactMap { record -> (id: UUID, fact: HealthFact)? in
            guard case let .fact(fact) = record.body else { return nil }
            return (record.id, fact)
        }
        let factsByVisit = Dictionary(grouping: facts, by: { $0.fact.visitID })
        var groupedFactIDs: Set<UUID> = []

        let visits = projection.visits.compactMap { record -> TimelineEntry? in
            guard case let .visit(visit) = record.body, !visit.healthHomeIsUpcoming(at: now) else {
                return nil
            }
            let zone = TimeZone(identifier: visit.timeZoneID) ?? .current
            let plannedDay = CivilDay(date: visit.start, timeZone: zone)
            let day = visit.actualDay ?? plannedDay
            guard let date = day.healthDate else { return nil }

            let today = CivilDay(date: now, timeZone: zone).healthDate ?? now
            let canGroup = visit.status != .cancelled && visit.status != .needsPlanning
                && date <= today && (visit.actualDay != nil || visit.start <= now)
            let results = canGroup ? factsByVisit[record.id, default: []].filter { $0.fact.day == day } : []
            groupedFactIDs.formUnion(results.map(\.id))

            let time = visit.status != .needsPlanning && day == plannedDay ? visit.start.formatted(
                Date.FormatStyle(date: .omitted, time: .shortened, locale: .current, timeZone: zone)
            ) : nil
            let displayedTitle = visit.displayTitle
            let lowerTitle = displayedTitle.lowercased()
            let firstWord = lowerTitle.split(whereSeparator: { $0.isWhitespace || $0 == ":" }).first
            let prefixes = Set(["визит", String(localized: "Визит").lowercased()])
            let hasVisitPrefix = firstWord.map { prefixes.contains(String($0)) } ?? false
            let title = hasVisitPrefix ? displayedTitle : String(localized: "Визит: \(displayedTitle)")
            let detail = visitSummary(
                visit,
                dateOrTime: time,
                conflict: projection.conflicts.contains(record.id),
                now: now
            )
            return TimelineEntry(id: .visit(record.id), day: date, title: title, detail: detail,
                                 icon: .visit, resultsCount: results.isEmpty ? nil : results.count)
        }

        return visits + facts.compactMap { entry in
            let fact = entry.fact
            guard !groupedFactIDs.contains(entry.id), let day = fact.day.healthDate else { return nil }
            let kind = switch fact.kind {
            case .doctor: String(localized: "Осмотр врача")
            case .exam: String(localized: "Обследование")
            case .vaccine: String(localized: "Прививка")
            }
            let mark = fact.quickMark == true ? String(localized: "Отмечено отдельно") : nil
            let clinic = fact.facility?.facility.name
            return TimelineEntry(id: .fact(entry.id), day: day, title: fact.displayTitle,
                                 detail: [kind, mark, clinic].compactMap(\.self).joined(separator: " · "),
                                 icon: .kind(fact.kind))
        }
    }

    private struct TimelineEntry: Identifiable {
        let id: HealthRoute
        let day: Date
        let title: String
        let detail: String
        let icon: HealthHomeIcon
        var resultsCount: Int?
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
                    HealthHomeRow(title: visit.displayTitle,
                                  detail: visitSummary(
                                      visit, dateOrTime: healthHomeVisitDate(visit),
                                      conflict: projection.conflicts.contains(record.id),
                                      now: now
                                  ),
                                  icon: .visit)
                }
            }
        }
    }

    private func visitSummary(_ visit: MedicalVisit, dateOrTime: String?, conflict: Bool, now: Date) -> String {
        var parts = [dateOrTime, visit.healthHomeStatus(at: now)].compactMap(\.self)
        if let clinic = visit.facility?.facility.name {
            parts.append(clinic)
        }
        if conflict {
            parts.append(String(localized: "Проверьте конфликт"))
        }
        return parts.joined(separator: " · ")
    }

    private func categoryActions(_ kind: HealthKind) -> some View {
        Section {
            Button {
                editor = .fact(kind)
            } label: {
                Label(
                    kind == .vaccine
                        ? String(localized: "Записать прививку") : String(localized: "Отметить выполненное"),
                    systemImage: "plus"
                )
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
            HealthHomeRow(title: item.displayTitle, detail: detail, icon: .kind(item.kind))
        }
    }

    private var detail: String {
        var parts: [String] = [completed ? String(localized: "Выполнено") : item.disposition.healthDispositionLabel]
        if let date = item.recommended?.healthDate {
            parts.append(healthHomeDayLabel(date))
        }
        if item.disposition == .exempt, let until = item.exemptionUntil,
           let summary = HealthExemptionPolicy.summary(until: until)
        {
            parts.append(summary)
        }

        return parts.joined(separator: " · ")
    }
}

struct HealthHomeRow: View {
    let title: String
    let detail: String?
    let icon: HealthHomeIcon
    var spokenTitle: String?
    var resultsCount: Int?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(alignment: .top, spacing: AppDesign.Spacing.row) {
            if !dynamicTypeSize.isAccessibilitySize {
                icon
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
                if let resultsCount {
                    Text("Результатов: \(resultsCount)")
                        .font(AppDesign.Typography.note)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
    }
}

func healthHomeDayLabel(_ date: Date) -> String {
    date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: .current,
                                    timeZone: CivilDay.healthCalendar.timeZone))
}

func healthHomeVisitDate(_ visit: MedicalVisit) -> String {
    visit.start.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: .current,
                                           timeZone: TimeZone(identifier: visit.timeZoneID) ?? .current))
}

enum HealthHomeIcon: View {
    case kind(HealthKind), visit, conflict

    private var symbol: String {
        switch self {
        case .kind(.vaccine): "syringe"
        case .kind(.doctor): "stethoscope"
        case .kind(.exam): "list.clipboard"
        case .visit: "calendar"
        case .conflict: "exclamationmark.triangle"
        }
    }

    private var color: Color {
        switch self {
        case .kind(.vaccine): .mint
        case .kind(.doctor), .visit: AppDesign.Palette.diaperInk
        case .kind(.exam): AppDesign.Palette.sleepInk
        case .conflict: AppDesign.Palette.error
        }
    }

    var body: some View {
        Image(systemName: symbol)
            .font(.body)
            .foregroundStyle(color)
            .frame(width: 36, height: 36)
            .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
            .accessibilityHidden(true)
    }
}

extension MedicalVisit {
    fileprivate func healthHomeIsUpcoming(at now: Date) -> Bool {
        status.hasScheduledTime && end > now
    }

    func healthHomeStatus(at now: Date) -> String {
        if status.hasScheduledTime, end <= now {
            return String(localized: "Результат не записан")
        }

        return switch status {
        case .planned: String(localized: "Запись на приём")
        case .awaiting: String(localized: "Результат не записан")
        case .completed: String(localized: "Визит состоялся")
        case .partial: String(localized: "Частично выполнен")
        case .cancelled: String(localized: "Визит отменён")
        case .rescheduled: String(localized: "Запись перенесена")
        case .needsPlanning: String(localized: "Нужно запланировать")
        }
    }
}
