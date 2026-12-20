import SwiftUI

struct HealthFactDetailView: View {
    let store: HealthStore
    let baby: Baby
    let id: UUID
    let path: Set<HealthRoute>

    @Environment(\.dismiss) private var dismiss
    @State private var editing: HealthRecord?
    @State private var editingReaction: HealthRecord?
    @State private var deletion: HealthRecord?
    @State private var deletionEpoch: UUID?
    @State private var confirmDelete = false
    @State private var operation: Task<Void, Never>?
    @State private var error: String?

    var body: some View {
        Group {
            if let record = store.records.first(where: { $0.id == id && $0.babyID == baby.id }),
               let fact = record.healthFact
            {
                details(fact, record: record)
                    .navigationTitle(detailTitle(fact))
                    .toolbar {
                        ToolbarItemGroup(placement: .topBarTrailing) {
                            Button("Изменить", systemImage: "pencil") { editing = record }
                            Button(role: .destructive) {
                                deletion = record
                                deletionEpoch = store.epoch
                                confirmDelete = true
                            } label: {
                                Label("Удалить", systemImage: "trash")
                            }
                            .alert("Удалить запись?", isPresented: $confirmDelete) {
                                Button("Отмена", role: .cancel) {}
                                Button("Удалить", role: .destructive, action: delete)
                            } message: {
                                Text("Пункты, выполненные только по этой записи, снова появятся в плане.")
                            }
                        }
                    }
            } else {
                ContentUnavailableView("Запись недоступна", systemImage: "doc.text")
                    .navigationTitle("Запись")
            }
        }
        .disabled(operation != nil)
        .onDisappear { operation?.cancel() }
        .sheet(item: $editing) { record in
            if let fact = record.healthFact {
                HealthFormStack {
                    HealthFactEditor(store: store, baby: baby, fact: fact, record: record)
                }
            }
        }
        .sheet(item: $editingReaction) { record in
            HealthFormStack {
                HealthFactReactionEditor(store: store, baby: baby, record: record)
            }
        }
        .alert("Не удалось удалить запись", isPresented: .healthError($error)) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
    }

    private func detailTitle(_ fact: HealthFact) -> String {
        switch fact.kind {
        case .vaccine: "Прививка"
        case .doctor: "Осмотр врача"
        case .exam: "Обследование"
        }
    }

    private func details(_ fact: HealthFact, record: HealthRecord) -> some View {
        let projection = HealthProjection(baby: baby, records: store.records)

        return List {
            Section {
                Text(fact.title)
                    .font(.title2.bold())
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                LabeledContent("Выполнено", value: HealthDateFormatting.day(fact.day))
                if let doctor = fact.doctor?.healthFieldValue {
                    LabeledContent("Врач", value: doctor)
                }
                if let facility = fact.facility {
                    HealthSavedFacilityRows(snapshot: facility)
                }
                if let author = record.author {
                    LabeledContent("Автор записи", value: author)
                }
                if let visitID = fact.visitID,
                   let visit = store.records.first(where: { $0.id == visitID && $0.babyID == baby.id })?
                       .healthLinkedVisit
                {
                    HealthDetailLink(store: store, baby: baby, route: .visit(visitID), path: path) {
                        LabeledContent("Визит", value: visit.title)
                    }
                }
            }
            if fact.kind == .vaccine {
                vaccinationDetails(fact)
                reactionSection(record)
            }
            if !fact.items.isEmpty {
                planItemsSection(fact, projection: projection)
            }
            if let note = fact.note?.healthFieldValue {
                Section("Заметка") {
                    Text(note)
                }
            }
        }
    }

    private func vaccinationDetails(_ fact: HealthFact) -> some View {
        Section("Прививка") {
            if !fact.infections.isEmpty {
                LabeledContent("Инфекции", value: fact.infections.joined(separator: ", "))
            }
            if let vaccine = fact.vaccine?.healthFieldValue {
                LabeledContent("Препарат", value: vaccine)
            }
            if let stage = shownStage(fact) {
                LabeledContent("Этап вакцинации", value: stage)
            }
            // Historical data written by older versions stays visible and is never rewritten.
            if let legacy = fact.dose?.healthFieldValue, legacy != shownStage(fact) {
                LabeledContent("Доза (старая запись)", value: legacy)
            }
            if let administered = administeredDoseLabel(fact) {
                LabeledContent("Введённая доза", value: administered)
            }
            if let lot = fact.lot?.healthFieldValue {
                LabeledContent("Серия препарата", value: lot)
            }
            if let manufacturer = fact.manufacturer?.healthFieldValue {
                LabeledContent("Производитель", value: manufacturer)
            }
        }
    }

    /// Stage of a linked calendar item when present, otherwise the standalone chosen stage.
    private func shownStage(_ fact: HealthFact) -> String? {
        if !fact.items.isEmpty {
            var seen = Set<String>()
            let stages = fact.items.compactMap { $0.dose?.healthFieldValue }.filter { seen.insert($0).inserted }
            if !stages.isEmpty {
                return stages.joined(separator: " · ")
            }
        }

        return fact.vaccinationStage?.healthFieldValue
    }

    private func administeredDoseLabel(_ fact: HealthFact) -> String? {
        guard let dose = fact.administeredDose?.healthFieldValue else { return nil }
        guard let unit = fact.doseUnit?.healthFieldValue else { return dose }

        return "\(dose) \(unit)"
    }

    @ViewBuilder
    private func reactionSection(_ record: HealthRecord) -> some View {
        if let reaction = record.healthFact?.reaction?.healthFieldValue {
            Section("Реакция") {
                Text(reaction)
                Button("Изменить реакцию") { editingReaction = record }
            }
        } else {
            Section {
                Button {
                    editingReaction = record
                } label: {
                    Label("Добавить реакцию", systemImage: "plus")
                }
            }
        }
    }

    private func planItemsSection(_ fact: HealthFact, projection: HealthProjection) -> some View {
        let keys = Set(projection.planItems.map(\.key))

        return Section(fact.items
            .contains { $0.annual == true } ? "Связанные пункты плана" : "Выполненные пункты плана")
        {
            ForEach(fact.items) { item in
                if keys.contains(item.key) {
                    HealthDetailLink(store: store, baby: baby, route: .plan(item.key), path: path) {
                        Text(item.title)
                            .accessibilityIdentifier("health.fact.plan.\(item.key)")
                    }
                } else {
                    Text(item.title)
                }
            }
        }
    }

    private func delete() {
        guard let deletion, let deletionEpoch else { return }
        operation = Task {
            defer { operation = nil }
            do {
                try await store.delete(deletion, epoch: deletionEpoch)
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

extension HealthKind {
    var healthResultLabel: String {
        switch self {
        case .doctor: "Осмотр"
        case .exam: "Обследование"
        case .vaccine: "Прививка"
        }
    }
}
