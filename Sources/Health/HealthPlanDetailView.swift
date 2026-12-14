import SwiftUI

struct HealthPlanDetailView: View {
    let store: HealthStore
    let baby: Baby
    let key: String

    private enum Editor: String, Identifiable {
        case plan, fact, newVisit, existingVisit

        var id: String {
            rawValue
        }
    }

    @State private var editor: Editor?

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
                            if item.annual != true {
                                Button("Изменить", systemImage: "pencil") { editor = .plan }
                            }
                        }
                    }
                    .sheet(item: $editor) { selection in
                        NavigationStack {
                            switch selection {
                            case .plan:
                                HealthPlanEditor(store: store, baby: baby, item: item, record: record)
                            case .fact:
                                HealthFactEditor(store: store, baby: baby, kind: item.kind, items: [item])
                            case .newVisit:
                                HealthVisitEditor(store: store, baby: baby, items: [item])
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
    }

    private func details(_ item: HealthPlanItem, record: HealthRecord?, projection: HealthProjection) -> some View {
        let completed = projection.completedKeys.contains(item.key)
        let visits = projection.visits.filter {
            $0.healthLinkedVisit?.items.contains { $0.key == item.key } == true
        }
        let facts = projection.facts.filter {
            if case let .fact(fact) = $0.body {
                return fact.items.contains { $0.referenceKey == item.referenceKey }
            }
            return false
        }
        return List {
            Section {
                Text(item.title).font(.headline)
                Text(item.healthIsManualPlan ? "Ручное назначение" : "По возрасту")
                    .foregroundStyle(.secondary)
                if item.annual == true {
                    Text("Сезонная вакцинация").foregroundStyle(.secondary)
                } else {
                    LabeledContent("Статус", value: completed ? "Выполнено" : item.disposition.healthDispositionLabel)
                    if let reason = item.reason {
                        LabeledContent("Причина", value: reason)
                    }
                    if item.disposition == .exempt {
                        Text("Медотвод — освобождение от процедуры по медицинским показаниям.")
                            .foregroundStyle(.secondary)
                    }
                }
                scheduleRows(item)
                referenceRows(item, author: record?.author, sources: projection.scheduleSources)
            }

            if let guidance = item.guidance {
                Section("Справочная информация") { Text(guidance) }
            }
            if let note = item.note {
                Section("Заметка") { Text(note) }
            }

            if item.annual == true {
                Section {
                    Button("Записать прививку") { editor = .fact }
                }
            } else if !completed {
                actions(item, visits: projection.visits)
            }

            history(visits: visits, facts: facts)
        }
    }

    @ViewBuilder
    private func scheduleRows(_ item: HealthPlanItem) -> some View {
        if item.annual != true, let start = item.recommended {
            let label = item.disposition == .deferred ? "Новая дата" : "Рекомендуемая дата"
            LabeledContent(label, value: start.healthDayLabel)
        }
        if item.annual != true, let end = item.recommendedUntil {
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
    private func referenceRows(_ item: HealthPlanItem, author: String?, sources: [HealthSchedule.Source]) -> some View {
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
        if let source = item.source {
            if let reference = sources.first(where: { $0.id == source }) {
                Link(reference.title, destination: reference.url)
            } else {
                LabeledContent("Источник", value: source)
            }
        }
        if let author {
            LabeledContent("Автор записи", value: author)
        }
    }

    private func actions(_ item: HealthPlanItem, visits: [HealthRecord]) -> some View {
        let canSchedule = item.disposition == .normal || item.disposition == .deferred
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

    @ViewBuilder
    private func history(visits: [HealthRecord], facts: [HealthRecord]) -> some View {
        if !visits.isEmpty {
            Section("Визиты") {
                ForEach(visits) { record in
                    if let visit = record.healthLinkedVisit {
                        NavigationLink(value: HealthRoute.visit(record.id)) {
                            LabeledContent(
                                visit.title,
                                value: visit.start.formatted(date: .abbreviated, time: .shortened)
                            )
                        }
                    }
                }
            }
        }
        if !facts.isEmpty {
            Section("История выполнения") {
                ForEach(facts) { record in
                    if case let .fact(fact) = record.body {
                        NavigationLink(value: HealthRoute.fact(record.id)) {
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
        let visits = HealthProjection(baby: baby, records: store.records).visits.filter {
            $0.healthCanAttachPlan(item.key)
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
