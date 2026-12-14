import SwiftUI

struct HealthVisitOutcomeEditor: View {
    let store: HealthStore
    let baby: Baby
    @Environment(\.dismiss) private var dismiss
    @Environment(\.healthDraftPresented) private var draftPresented
    @State private var record: HealthRecord
    @State private var visit: MedicalVisit
    @State private var epoch: UUID
    @State private var day: Date
    @State private var selected: Set<String> = []
    @State private var operation: Task<Void, Never>?
    @State private var error: String?

    init(store: HealthStore, baby: Baby, record: HealthRecord, visit: MedicalVisit) {
        self.store = store
        self.baby = baby
        _record = State(initialValue: record)
        _visit = State(initialValue: visit)
        _epoch = State(initialValue: store.epoch)
        let visitZone = TimeZone(identifier: visit.timeZoneID) ?? .current
        let scheduledDay = CivilDay(date: visit.start, timeZone: visitZone)
        let today = Self.today(in: visitZone)
        _day = State(initialValue: min(visit.actualDay?.healthDate ?? scheduledDay.healthDate ?? today, today))
    }

    private var projection: HealthProjection {
        HealthProjection(baby: baby, records: store.records)
    }

    private var today: Date {
        Self.today(in: TimeZone(identifier: visit.timeZoneID) ?? .current)
    }

    private static func today(in timeZone: TimeZone) -> Date {
        let now = Date()

        return CivilDay(date: now, timeZone: timeZone).healthDate ?? now
    }

    var body: some View {
        let projection = projection
        let linked = projection.completedItemKeys(for: record.id)
        Form {
            Section("Когда состоялся визит") {
                DatePicker("Фактическая дата", selection: $day, in: ...today, displayedComponents: .date)
                    .environment(\.calendar, CivilDay.healthCalendar)
                    .environment(\.timeZone, CivilDay.healthCalendar.timeZone)
            }
            if !visit.items.isEmpty {
                Section {
                    ForEach(visit.items) { item in
                        if linked.contains(item.key) {
                            LabeledContent(item.title, value: "Записано")
                        } else if projection.completedKeys.contains(item.key) {
                            LabeledContent(item.title, value: "Есть в истории")
                        } else if item.kind == .vaccine {
                            LabeledContent(item.title, value: "Записывается отдельно")
                        } else {
                            Toggle(item.title, isOn: Binding {
                                selected.contains(item.key)
                            } set: { isSelected in
                                if isSelected {
                                    selected.insert(item.key)
                                } else {
                                    selected.remove(item.key)
                                }
                            })
                        }
                    }
                } header: {
                    Text("Что выполнили")
                } footer: {
                    Text("Отметьте только выполненные осмотры и обследования. Прививки добавляются отдельно.")
                }
            }
        }
        .disabled(operation != nil)
        .navigationTitle("Итог визита")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Отмена") { dismiss() }
                    .disabled(operation != nil)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Сохранить", action: save)
                    .disabled(operation != nil)
            }
        }
        .interactiveDismissDisabled(operation != nil)
        .onAppear { draftPresented.wrappedValue = true }
        .onDisappear {
            operation?.cancel()
            draftPresented.wrappedValue = false
        }
        .onChange(of: store.epoch) { dismiss() }
        .healthVisitError($error)
    }

    private func save() {
        let projection = projection
        let items = visit.items.filter {
            $0.kind != .vaccine && selected.contains($0.key) && !projection.completedKeys.contains($0.key)
        }
        let actualDay = CivilDay(date: day, timeZone: CivilDay.healthCalendar.timeZone)
        let facts = items.map { item in
            HealthRecord(babyID: baby.id, body: .fact(HealthFact(
                title: item.title, kind: item.kind, day: actualDay, items: [item], visitID: record.id,
                facility: visit.facility, doctor: visit.doctor
            )))
        }
        let recorded = projection.completedItemKeys(for: record.id).union(items.map(\.key))
        var updated = visit
        updated.actualDay = actualDay
        updated.snoozeUntil = nil
        updated.status = updated.confirmedStatus(completedItemKeys: recorded)
        var replacement = record
        replacement.body = .visit(updated)

        operation = Task {
            defer { operation = nil }
            do {
                try await store.commit(creating: facts, updating: [replacement], epoch: epoch)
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
