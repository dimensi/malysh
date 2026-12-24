import SwiftUI

/// Editor for manual doctor assignments (individual plan items), also used to create one from a kind.
struct HealthPlanEditor: View {
    let store: HealthStore
    let baby: Baby
    private let isIndividualCreation: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.healthDraftPresented) private var draftPresented
    @State private var record: HealthRecord?
    @State private var epoch: UUID
    @State private var item: HealthPlanItem
    private let initialItem: HealthPlanItem
    @State private var operation: Task<Void, Never>?
    @State private var error: String?
    @State private var showsCancelConfirmation = false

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
        initialItem = item
    }

    private var isDirty: Bool {
        item != initialItem
    }

    private var canSave: Bool {
        guard item.title.healthFieldValue != nil else { return false }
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
                HealthInputField(
                    label: "Название", text: $item.title, prompt: "Например, консультация кардиолога"
                )
                if item.kind == .vaccine {
                    stageRow
                    infectionRow
                }
            }
            scheduleSection
            statusSection
            Section("Дополнительно") {
                HealthSelectionRow(
                    label: "Клиника",
                    value: item.facility?.facility.name ?? "",
                    placeholder: "Не выбрана"
                ) {
                    HealthFacilityPicker(
                        store: store,
                        selection: $item.facility.healthPickerRecord(in: store, babyID: baby.id)
                    )
                }
                HealthNotesField(text: $item.note)
            }
        }
        .disabled(operation != nil)
        .navigationTitle("Назначение")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button {
                    if isDirty {
                        showsCancelConfirmation = true
                    } else {
                        dismiss()
                    }
                } label: {
                    Image(systemName: "xmark")
                }
                .accessibilityLabel("Отмена")
                .disabled(operation != nil)
                .confirmationDialog(
                    "Отменить изменения?", isPresented: $showsCancelConfirmation, titleVisibility: .visible
                ) {
                    Button("Отменить изменения", role: .destructive) { dismiss() }
                    Button("Продолжить редактирование", role: .cancel) {}
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(action: save) {
                    Image(systemName: "checkmark")
                }
                .accessibilityLabel("Сохранить")
                .disabled(operation != nil || !canSave)
            }
        }
        .interactiveDismissDisabled(operation != nil || isDirty)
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

    private var stageRow: some View {
        HealthSelectionRow(label: "Этап вакцинации", value: item.displayDose ?? "", placeholder: "Выбрать") {
            HealthValuePicker(
                title: "Этап вакцинации",
                knownTitle: "Этапы вакцинации",
                known: knownStages,
                recent: [],
                selection: Binding(
                    get: { item.dose },
                    set: { newValue in
                        let value = newValue.flatMap(\.healthFieldValue)
                        item.dose = value
                        item.doseIsCatalogSelection = value.map { selected in
                            Self.catalogStageValues.contains(selected)
                        }
                    }
                )
            )
        }
    }

    private var infectionRow: some View {
        HealthSelectionRow(
            label: "Инфекция",
            value: HealthLocalization.joinedInfections(item.displayInfections),
            placeholder: "Необязательно"
        ) {
            HealthValuePicker(
                title: "Инфекция",
                searchPrompt: "Поиск инфекции",
                knownTitle: "Известные инфекции",
                known: knownInfections,
                recent: [],
                selection: Binding(
                    get: { item.infections.first },
                    set: { newValue in
                        let value = newValue.flatMap(\.healthFieldValue)
                        item.infections = value.map { [$0] } ?? []
                        item.infectionsAreCatalogSelections = value.map { selected in
                            Self.catalogInfectionValues.contains(selected)
                        }
                    }
                )
            )
        }
    }

    private static let catalogStageValues = Set(HealthVaccineCatalog.russian?.stages ?? [])
    private static let catalogInfectionValues = Set(HealthVaccineCatalog.russian?.infectionNames ?? [])

    private var knownStages: [HealthValueItem] {
        var items = (HealthVaccineCatalog.russian?.stages ?? []).map {
            HealthValueItem(value: $0, displayValue: HealthLocalization.localizedStage($0))
        }
        let used = store.records.compactMap { record -> String? in
            switch record.body {
            case let .plan(plan): plan.healthIsManualPlan ? plan.dose : nil
            case let .fact(fact): fact.vaccinationStage ?? fact.dose
            default: nil
            }
        }
        items.append(contentsOf: used.compactMap(\.self).map {
            HealthValueItem(
                value: $0,
                displayValue: Self.catalogStageValues.contains($0)
                    ? HealthLocalization.localizedStage($0) : nil
            )
        })

        return items
    }

    private var knownInfections: [HealthValueItem] {
        var items = (HealthVaccineCatalog.russian?.infectionNames ?? []).map {
            HealthValueItem(value: $0, displayValue: HealthLocalization.localizedInfection($0))
        }
        let used = store.records.compactMap { record -> [String] in
            switch record.body {
            case let .plan(plan): plan.healthIsManualPlan ? plan.infections : []
            case let .fact(fact): fact.infections
            default: []
            }
        }
        items.append(contentsOf: used.flatMap(\.self).map {
            HealthValueItem(
                value: $0,
                displayValue: Self.catalogInfectionValues.contains($0)
                    ? HealthLocalization.localizedInfection($0) : nil
            )
        })

        return items
    }

    private var scheduleSection: some View {
        Section("Срок") {
            if item.recommended == nil {
                Button("Указать срок", systemImage: "calendar.badge.plus") {
                    item.recommended = CivilDay(date: Date())
                }
            } else {
                DatePicker("Дата", selection: Binding(
                    get: { (item.recommended ?? CivilDay(date: Date())).healthPickerDate },
                    set: { item.recommended = CivilDay(date: $0, timeZone: CivilDay.healthCalendar.timeZone) }
                ), displayedComponents: .date)
                Toggle("Указать конец периода", isOn: Binding(
                    get: { item.recommendedUntil != nil },
                    set: { item.recommendedUntil = $0 ? item.recommended : nil }
                ))
                if item.recommendedUntil != nil {
                    DatePicker("Конец периода", selection: Binding(
                        get: {
                            (item.recommendedUntil ?? item.recommended ?? CivilDay(date: Date()))
                                .healthPickerDate
                        },
                        set: { item.recommendedUntil = CivilDay(date: $0, timeZone: CivilDay.healthCalendar.timeZone) }
                    ), displayedComponents: .date)
                }
                if let start = item.recommended?.healthDate, let end = item.recommendedUntil?.healthDate, end < start {
                    Text("Конец периода не может быть раньше начала.")
                        .foregroundStyle(.secondary)
                }
                Button("Убрать срок", role: .destructive) {
                    item.recommended = nil
                    item.recommendedUntil = nil
                }
            }
        }
        .environment(\.calendar, CivilDay.healthCalendar)
        .environment(\.timeZone, CivilDay.healthCalendar.timeZone)
    }

    private var statusSection: some View {
        Section("Статус") {
            Picker("Статус", selection: $item.disposition) {
                ForEach(HealthDisposition.allCases, id: \.self) { disposition in
                    Text(disposition.healthDispositionLabel).tag(disposition)
                }
            }
            .pickerStyle(.menu)
            if item.disposition != .normal {
                HealthInputField(label: "Причина", text: $item.reason.healthField, prompt: "Необязательно")
            }
            if item.disposition == .deferred, item.recommended == nil {
                Text("Укажите срок для перенесённого пункта.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func save() {
        guard canSave, let title = item.title.healthFieldValue, operation == nil else { return }
        var value = item
        value.title = title
        value.dose = value.dose.flatMap(\.healthFieldValue)
        value.infections = value.infections.compactMap(\.healthFieldValue)
        value.reason = value.disposition == .normal ? nil : value.reason?.healthFieldValue
        if value.recommended == nil {
            value.recommendedUntil = nil
        }

        var updated = record ?? HealthRecord(babyID: baby.id, body: .plan(value))
        updated.body = .plan(value)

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
