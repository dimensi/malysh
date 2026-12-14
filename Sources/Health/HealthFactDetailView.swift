import SwiftUI

struct HealthFactDetailView: View {
    let store: HealthStore
    let baby: Baby
    let id: UUID

    @Environment(\.dismiss) private var dismiss
    @State private var editing: HealthRecord?
    @State private var deletion: HealthRecord?
    @State private var deletionEpoch: UUID?
    @State private var confirmDelete = false
    @State private var operation: Task<Void, Never>?
    @State private var error: String?

    var body: some View {
        Group {
            if let record = store.records.first(where: { $0.id == id && $0.babyID == baby.id }),
               case let .fact(fact) = record.body
            {
                details(fact, record: record)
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
                            .alert("Удалить факт?", isPresented: $confirmDelete) {
                                Button("Отмена", role: .cancel) {}
                                Button("Удалить", role: .destructive, action: delete)
                            } message: {
                                Text("Закрытые только этим фактом пункты снова появятся в плане.")
                            }
                        }
                    }
            } else {
                ContentUnavailableView("Факт недоступен", systemImage: "doc.text")
            }
        }
        .disabled(operation != nil)
        .navigationTitle("Факт выполнения")
        .onDisappear { operation?.cancel() }
        .sheet(item: $editing) { record in
            if case let .fact(fact) = record.body {
                NavigationStack { HealthFactEditor(store: store, baby: baby, fact: fact, record: record) }
            }
        }
        .alert("Не удалось удалить факт", isPresented: .healthError($error)) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
    }

    private func details(_ fact: HealthFact, record: HealthRecord) -> some View {
        List {
            Section {
                Text(fact.title).font(.headline)
                LabeledContent("Выполнено", value: fact.day.healthDayLabel)
                if let doctor = fact.doctor {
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
                    NavigationLink(value: HealthRoute.visit(visitID)) { Text(visit.title) }
                }
            }
            if fact.kind == .vaccine {
                vaccinationDetails(fact)
            }
            if !fact.items.isEmpty {
                let keys = Set(HealthProjection(baby: baby, records: store.records).planItems.map(\.key))
                Section(fact.items
                    .contains { $0.annual == true } ? "Связанные пункты плана" : "Закрытые пункты плана")
                {
                    ForEach(fact.items) { item in
                        if keys.contains(item.key) {
                            NavigationLink(value: HealthRoute.plan(item.key)) { Text(item.title) }
                        } else {
                            Text(item.title)
                        }
                    }
                }
            }
            if let note = fact.note {
                Section("Заметка") { Text(note) }
            }
        }
    }

    private func vaccinationDetails(_ fact: HealthFact) -> some View {
        Section("Прививка") {
            if !fact.infections.isEmpty {
                LabeledContent("Инфекции", value: fact.infections.joined(separator: ", "))
            }
            if let vaccine = fact.vaccine {
                LabeledContent("Вакцина", value: vaccine)
            }
            if let dose = fact.dose {
                LabeledContent("Доза", value: dose)
            }
            if let lot = fact.lot {
                LabeledContent("Серия", value: lot)
            }
            if let manufacturer = fact.manufacturer {
                LabeledContent("Производитель", value: manufacturer)
            }
            if let reaction = fact.reaction {
                LabeledContent("Реакция", value: reaction)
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
