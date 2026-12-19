import SwiftUI

struct HealthPlanDetailView: View {
    let store: HealthStore
    let baby: Baby
    let key: String
    let path: Set<HealthRoute>

    private enum Editor: String, Identifiable {
        case plan, fact, newVisit, existingVisit

        var id: String {
            rawValue
        }
    }

    @State private var editor: Editor?
    @State private var createdVisitID: UUID?
    @State private var openedVisitID: UUID?

    var body: some View {
        let projection = HealthProjection(baby: baby, records: store.records)
        Group {
            if let item = projection.planItem(for: key) {
                let record = projection.plan.first {
                    if case let .plan(item) = $0.body {
                        return item.key == key
                    }
                    return false
                }
                details(item, record: record, projection: projection)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            if item.annual != true, item.vaccineDose == nil {
                                Button("Изменить", systemImage: "pencil") { editor = .plan }
                            }
                        }
                    }
                    .sheet(item: $editor, onDismiss: openCreatedVisit) { selection in
                        NavigationStack {
                            switch selection {
                            case .plan:
                                HealthPlanEditor(store: store, baby: baby, item: item, record: record)
                            case .fact:
                                HealthFactEditor(store: store, baby: baby, kind: item.kind, items: [item])
                            case .newVisit:
                                HealthVisitEditor(store: store, baby: baby, items: [item]) { id in
                                    createdVisitID = id
                                }
                            case .existingVisit:
                                HealthPlanVisitPicker(store: store, baby: baby, item: item)
                            }
                        }
                    }
            } else {
                ContentUnavailableView("Пункт недоступен", systemImage: "list.bullet")
            }
        }
        .navigationTitle("Пункт плана")
        .navigationDestination(item: $openedVisitID) { id in
            HealthDestinationView(store: store, baby: baby, route: .visit(id), ancestors: path)
        }
    }

    private func openCreatedVisit() {
        openedVisitID = createdVisitID
        createdVisitID = nil
    }

    private func details(_ item: HealthPlanItem, record: HealthRecord?, projection: HealthProjection) -> some View {
        let completed = projection.completedKeys.contains(item.key)
        let visits = projection.visits.filter {
            $0.healthLinkedVisit?.items.contains { $0.key == item.key } == true
        }
        let activeVisits = visits.filter {
            guard let visit = $0.healthLinkedVisit else { return false }

            return visit.status.hasScheduledTime || visit.status == .awaiting
        }
        let pastVisits = visits.filter { visit in !activeVisits.contains { $0.id == visit.id } }
        let facts = projection.facts.filter {
            if case let .fact(fact) = $0.body {
                return fact.items.contains { $0.referenceKey == item.referenceKey }
            }
            return false
        }
        let completion = facts.first { record in
            guard completed, case let .fact(fact) = record.body else { return false }

            return fact.items.contains { $0.key == item.key && !$0.isReferenceOnly }
        }
        return List {
            if !activeVisits.isEmpty {
                Section("Визит") {
                    visitLinks(activeVisits)
                }
            }
            Section {
                Text(item.title).font(.headline)
                Text(item.healthIsManualPlan ? "Назначение врача" : "По возрасту")
                    .foregroundStyle(.secondary)
                statusRows(item, completed: completed, completion: completion)
                scheduleRows(item)
                referenceRows(item, author: record?.author)
            }

            guidanceSection(item, sources: projection.scheduleSources)
            if let note = item.note {
                Section("Заметка") { Text(note) }
            }

            if item.annual == true {
                Section {
                    Button("Записать прививку") { editor = .fact }
                }
            } else if !completed, projection.healthOptionalDoseIsActionable(item) {
                actions(item, visits: projection.visits, hasActiveVisit: !activeVisits.isEmpty)
            }

            history(visits: pastVisits, facts: facts.filter { $0.id != completion?.id || item.annual == true })
        }
    }

    @ViewBuilder
    private func guidanceSection(_ item: HealthPlanItem, sources: [HealthSchedule.Source]) -> some View {
        if item.guidance != nil || item.source != nil {
            Section("Справочная информация") {
                if let guidance = item.guidance {
                    Text(guidance)
                }
                if let source = item.source {
                    if let reference = sources.first(where: { $0.id == source }) {
                        Link(destination: reference.url) {
                            Label(reference.title, systemImage: "arrow.up.right.square")
                        }
                    } else if let dose = item.vaccineDose,
                              let trustedSource = HealthOptionalVaccineCatalog.russian?.product(id: dose.productID)?
                                  .source,
                              let url = URL(string: trustedSource), url.scheme == "https"
                    {
                        Link("Инструкция к препарату", destination: url)
                    } else {
                        LabeledContent("Источник", value: source)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func statusRows(_ item: HealthPlanItem, completed: Bool, completion: HealthRecord?) -> some View {
        if item.annual == true {
            Text("Сезонная вакцинация").foregroundStyle(.secondary)
        } else if let completion, case let .fact(fact) = completion.body {
            HealthDetailLink(store: store, baby: baby, route: .fact(completion.id), path: path) {
                LabeledContent("Выполнено", value: fact.day.healthDayLabel)
            }
        } else {
            if completed || item.disposition != .normal {
                LabeledContent("Статус", value: completed ? "Выполнено" : item.disposition.healthDispositionLabel)
            }
            if let reason = item.reason {
                LabeledContent("Причина", value: reason)
            }
            if item.disposition == .exempt {
                Text("Медотвод — освобождение от процедуры по медицинским показаниям.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func scheduleRows(_ item: HealthPlanItem) -> some View {
        if item.annual != true, !item.hasOnlyNewbornAge, let start = item.recommended {
            let label = item.vaccineDose != nil ? "Не раньше"
                : (item.disposition == .deferred ? "Новая дата" : "Рекомендуемая дата")
            LabeledContent(label, value: start.healthDayLabel)
        }
        if item.annual != true, !item.hasOnlyNewbornAge, let end = item.recommendedUntil {
            LabeledContent("Конец периода", value: end.healthDayLabel)
        }
        if let age = item.age {
            LabeledContent("Возраст", value: age)
        }
        if item.approximate == true {
            Text("Ориентировочный срок").foregroundStyle(.secondary)
        }
        if item.yearWindow == true {
            Text("До конца календарного года").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func referenceRows(_ item: HealthPlanItem, author: String?) -> some View {
        if let condition = item.condition {
            LabeledContent("Условие", value: condition)
        }
        if !item.infections.isEmpty {
            LabeledContent("Инфекции", value: item.infections.joined(separator: ", "))
        }
        if let dose = item.dose {
            LabeledContent("Доза", value: dose)
        }
        if let facility = item.facility {
            HealthSavedFacilityRows(snapshot: facility)
        }
        if let author {
            LabeledContent("Автор записи", value: author)
        }
    }

    private func actions(_ item: HealthPlanItem, visits: [HealthRecord], hasActiveVisit: Bool) -> some View {
        let canSchedule = !hasActiveVisit && !item.hasOnlyNewbornAge
            && (item.disposition == .normal || item.disposition == .deferred)
        return Section {
            Button("Записать выполнение") { editor = .fact }
            if canSchedule {
                Button("Запланировать визит") { editor = .newVisit }
                if visits.contains(where: { $0.healthCanAttachPlan(item.key) }) {
                    Button("Привязать существующий визит") { editor = .existingVisit }
                }
            }
        } footer: {
            if canSchedule {
                Text(
                    "Договоритесь о приёме с клиникой, затем сохраните дату и время здесь. Приложение не записывает на приём."
                )
            }
        }
    }

    private func visitLinks(_ visits: [HealthRecord]) -> some View {
        ForEach(visits) { record in
            if let visit = record.healthLinkedVisit {
                let zone = TimeZone(identifier: visit.timeZoneID) ?? .current
                HealthDetailLink(store: store, baby: baby, route: .visit(record.id), path: path) {
                    LabeledContent(
                        visit.title,
                        value: visit.start.formatted(
                            Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: zone)
                        )
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func history(visits: [HealthRecord], facts: [HealthRecord]) -> some View {
        if !visits.isEmpty {
            Section("Визиты") {
                visitLinks(visits)
            }
        }
        if !facts.isEmpty {
            Section("История выполнения") {
                ForEach(facts) { record in
                    if case let .fact(fact) = record.body {
                        HealthDetailLink(store: store, baby: baby, route: .fact(record.id), path: path) {
                            LabeledContent(fact.title, value: fact.day.healthDayLabel)
                        }
                    }
                }
            }
        }
    }
}

private extension HealthRecord {
    func healthCanAttachPlan(_ key: String) -> Bool {
        guard let visit = healthLinkedVisit,
              visit.status.hasScheduledTime || visit.status == .awaiting else { return false }
        return !visit.items.contains { $0.key == key }
    }
}

private struct HealthPlanVisitPicker: View {
    let store: HealthStore
    let baby: Baby
    let item: HealthPlanItem
    @Environment(\.dismiss) private var dismiss
    @Environment(\.healthDraftPresented) private var draftPresented
    @State private var epoch: UUID
    @State private var operation: Task<Void, Never>?
    @State private var error: String?

    init(store: HealthStore, baby: Baby, item: HealthPlanItem) {
        self.store = store
        self.baby = baby
        self.item = item
        _epoch = State(initialValue: store.epoch)
    }

    var body: some View {
        let projection = HealthProjection(baby: baby, records: store.records)
        let visits = projection.visits.filter {
            guard let visit = $0.healthLinkedVisit else { return false }
            return $0.healthCanAttachPlan(item.key)
                && projection.healthOptionalDoseIsActionable(item, visitDate: visit.start,
                                                             timeZone: TimeZone(identifier: visit.timeZoneID) ??
                                                                 .current)
        }
        List(visits) { record in
            if let visit = record.healthLinkedVisit {
                Button {
                    attach(record, visit: visit)
                } label: {
                    LabeledContent(visit.title, value: visit.start.formatted(date: .abbreviated, time: .shortened))
                }
            }
        }
        .overlay {
            if visits.isEmpty {
                ContentUnavailableView("Нет доступных визитов", systemImage: "calendar")
            }
        }
        .disabled(operation != nil)
        .navigationTitle("Привязать к визиту")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Отмена") { dismiss() }.disabled(operation != nil)
            }
        }
        .interactiveDismissDisabled(operation != nil)
        .onAppear { draftPresented.wrappedValue = true }
        .onDisappear {
            operation?.cancel()
            draftPresented.wrappedValue = false
        }
        .alert("Не удалось привязать пункт", isPresented: .healthError($error)) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
    }

    private func attach(_ record: HealthRecord, visit: MedicalVisit) {
        guard HealthProjection(baby: baby, records: store.records)
            .healthOptionalDoseIsActionable(item, visitDate: visit.start,
                                            timeZone: TimeZone(identifier: visit.timeZoneID) ?? .current)
        else { return }
        var updatedVisit = visit
        updatedVisit.items.append(item)
        var updated = record
        updated.body = .visit(updatedVisit)

        operation = Task {
            defer { operation = nil }
            do {
                try await store.save([updated], epoch: epoch)
                try Task.checkCancellation()
                dismiss()
            } catch is CancellationError {
                return
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

extension HealthProjection {
    func healthOptionalDoseIsActionable(_ item: HealthPlanItem, visitDate: Date? = nil,
                                        timeZone: TimeZone = .current) -> Bool
    {
        guard item.vaccineDose != nil || item.key.hasPrefix("optional-vaccine:") else { return true }
        guard let dose = item.vaccineDose, item.approximate != true,
              let latest = visiblePlanItems.first(where: { $0.key == item.key }),
              latest.vaccineDose == dose, latest.approximate != true,
              latest.disposition == .normal || latest.disposition == .deferred,
              !completedKeys.contains(item.key)
        else { return false }
        guard let visitDate else { return true }
        let day = CivilDay(date: visitDate, timeZone: timeZone).healthPickerDate
        return (latest.recommended.map { day >= $0.healthPickerDate } ?? false)
            && (latest.recommendedUntil.map { day <= $0.healthPickerDate } ?? true)
    }
}
