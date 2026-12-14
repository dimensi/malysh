import SwiftUI

struct HealthPlanEditor: View {
    let store: HealthStore
    let baby: Baby
    private let isIndividualCreation: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.healthDraftPresented) private var draftPresented
    @State private var record: HealthRecord?
    @State private var epoch: UUID
    @State private var item: HealthPlanItem
    @State private var author: String
    @State private var infections: String
    @State private var choosingFacility = false
    @State private var operation: Task<Void, Never>?
    @State private var error: String?

    init(store: HealthStore, baby: Baby, kind: HealthKind) {
        self.init(store: store, baby: baby, item: HealthPlanItem(title: "", kind: kind), record: nil,
                  isIndividualCreation: true)
    }

    init(
        store: HealthStore,
        baby: Baby,
        item: HealthPlanItem,
        record: HealthRecord?,
        isIndividualCreation: Bool = false
    ) {
        self.store = store
        self.baby = baby
        _record = State(initialValue: record)
        self.isIndividualCreation = isIndividualCreation
        _epoch = State(initialValue: store.epoch)
        _item = State(initialValue: item)
        _author = State(initialValue: record?.author ?? "")
        _infections = State(initialValue: item.infections.joined(separator: ", "))
    }

    private var canSave: Bool {
        guard item.title.healthFieldValue != nil else { return false }
        if item.disposition == .exempt || item.disposition == .notApplicable, item.reason?.healthFieldValue == nil {
            return false
        }
        if item.disposition == .deferred, item.recommended == nil {
            return false
        }
        if let start = item.recommended?.healthDate, let end = item.recommendedUntil?.healthDate {
            return start <= end
        }
        return true
    }

    var body: some View {
        Form {
            Section {
                TextField("Название", text: $item.title)
                if item.kind == .vaccine {
                    TextField("Инфекции через запятую", text: $infections)
                    TextField("Доза", text: $item.dose.healthField)
                }
                TextField("Автор записи", text: $author)
            }
            Section {
                Picker("Статус", selection: $item.disposition) {
                    ForEach(HealthDisposition.allCases, id: \.self) { disposition in
                        Text(disposition.healthDispositionLabel).tag(disposition)
                    }
                }
                .pickerStyle(.menu)
                if item.disposition != .normal {
                    TextField("Причина", text: $item.reason.healthField, axis: .vertical)
                }
                dayField(item.disposition == .deferred ? "Новая дата" : "Рекомендуемая дата",
                         day: $item.recommended, fallback: CivilDay(date: Date()))
                if let start = item.recommended {
                    dayField("Конец периода", day: $item.recommendedUntil, fallback: start)
                    if let start = start.healthDate, let end = item.recommendedUntil?.healthDate, end < start {
                        Text("Конец периода не может быть раньше начала.")
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Срок и статус")
            } footer: {
                if item.disposition == .exempt {
                    Text("Медотвод — освобождение от процедуры по медицинским показаниям. Укажите причину.")
                } else if isIndividualCreation {
                    Text("Назначение попадёт в план. Оно не создаёт запись на приём.")
                }
            }
            .environment(\.calendar, CivilDay.healthCalendar)
            .environment(\.timeZone, CivilDay.healthCalendar.timeZone)

            Section("Дополнительно") {
                Button {
                    choosingFacility = true
                } label: {
                    LabeledContent("Клиника", value: item.facility?.facility.name ?? "Не выбрана")
                }
                .sheet(isPresented: $choosingFacility) {
                    NavigationStack {
                        HealthFacilityPicker(
                            store: store,
                            selection: $item.facility.healthPickerRecord(in: store, babyID: baby.id)
                        )
                    }
                }
                TextField("Заметка", text: $item.note.healthField, axis: .vertical)
                TextField("Источник", text: $item.source.healthField)
                TextField("Возраст", text: $item.age.healthField)
                TextField("Условие", text: $item.condition.healthField)
                TextField("Рекомендация", text: $item.guidance.healthField, axis: .vertical)
                Toggle("Ориентировочный срок", isOn: Binding(
                    get: { item.approximate == true },
                    set: { item.approximate = $0 }
                ))
            }
        }
        .disabled(operation != nil)
        .navigationTitle(isIndividualCreation ? "Ручное назначение" : "Изменить план")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Отмена") { dismiss() }.disabled(operation != nil)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Сохранить", action: save).disabled(operation != nil || !canSave)
            }
        }
        .interactiveDismissDisabled(operation != nil)
        .onAppear { draftPresented.wrappedValue = true }
        .onDisappear {
            operation?.cancel()
            draftPresented.wrappedValue = false
        }
        .alert("Не удалось сохранить пункт", isPresented: .healthError($error)) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
    }

    @ViewBuilder
    private func dayField(_ title: String, day: Binding<CivilDay?>, fallback: CivilDay) -> some View {
        Toggle(title, isOn: Binding(get: { day.wrappedValue != nil }, set: { enabled in
            day.wrappedValue = enabled ? fallback : nil
        }))
        if day.wrappedValue != nil {
            DatePicker(title, selection: Binding(
                get: { (day.wrappedValue ?? fallback).healthPickerDate },
                set: { day.wrappedValue = CivilDay(date: $0, timeZone: CivilDay.healthCalendar.timeZone) }
            ), displayedComponents: .date)
        }
    }

    private func save() {
        guard canSave, let title = item.title.healthFieldValue else { return }
        var value = item
        value.title = title
        if value.kind == .vaccine {
            value.infections = infections.healthInfections
        }
        value.reason = value.disposition == .normal ? nil : value.reason?.healthFieldValue
        value.condition = value.condition?.healthFieldValue
        if value.recommended == nil {
            value.recommendedUntil = nil
        }
        var updated = record ?? HealthRecord(babyID: baby.id, body: .plan(value))
        updated.body = .plan(value)
        updated.author = author.healthFieldValue

        operation = Task {
            defer { operation = nil }
            do {
                if record == nil {
                    try await store.create([updated], epoch: epoch)
                } else {
                    try await store.save([updated], epoch: epoch)
                }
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

extension HealthPlanItem {
    var healthIsManualPlan: Bool {
        // The manual editor creates UUID keys; the bundled schedule uses its own stable keys.
        UUID(uuidString: key) != nil
    }
}
