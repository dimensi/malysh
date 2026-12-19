import SwiftUI

struct HealthFactEditor: View {
    let store: HealthStore
    let baby: Baby
    private let originalItems: [HealthPlanItem]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.healthDraftPresented) private var draftPresented
    @State private var record: HealthRecord?
    @State private var epoch: UUID
    @State private var fact: HealthFact
    @State private var infections: String
    @State private var hasManualDoctor: Bool
    @State private var hasManualFacility: Bool
    @State private var showsVisitInline = false
    @State private var showsDetails = false
    @State private var showsPlan = false
    @State private var choosingFacility = false
    @State private var operation: Task<Void, Never>?
    @State private var error: String?

    init(store: HealthStore, baby: Baby, kind: HealthKind, items: [HealthPlanItem], visitID: UUID? = nil) {
        let keys = Set(items.map(\.referenceKey))
        let showsVisitInline = visitID != nil || (!keys.isEmpty && store.records.contains { record in
            guard record.babyID == baby.id, let visit = record.healthLinkedVisit, visit.status != .cancelled else {
                return false
            }

            return visit.items.contains { keys.contains($0.referenceKey) }
        })
        let visit = store.records.first { $0.id == visitID && $0.babyID == baby.id }?.healthLinkedVisit
        let item = items.first
        var fact = HealthFact(
            title: kind == .vaccine ? "" : item?.title ?? "", kind: kind,
            day: visit?.actualDay ?? CivilDay(date: Date(), timeZone: visit?.healthFactTimeZone ?? .current),
            items: items, visitID: visitID, facility: visit?.facility ?? item?.facility, doctor: visit?.doctor,
            infections: Self.planInfections(items), dose: Self.planDose(items)
        )
        if let dose = item?.vaccineDose {
            fact.vaccine = HealthOptionalVaccineCatalog.russian?.product(id: dose.productID)?.title
        }
        self.init(store: store, baby: baby, fact: fact, record: nil)
        _hasManualDoctor = State(initialValue: false)
        _hasManualFacility = State(initialValue: false)
        _showsVisitInline = State(initialValue: showsVisitInline)
    }

    init(store: HealthStore, baby: Baby, fact: HealthFact, record: HealthRecord?) {
        self.store = store
        self.baby = baby
        originalItems = fact.items
        _record = State(initialValue: record)
        _epoch = State(initialValue: store.epoch)
        _fact = State(initialValue: fact)
        _infections = State(initialValue: fact.infections.joined(separator: ", "))
        _hasManualDoctor = State(initialValue: fact.doctor != nil)
        _hasManualFacility = State(initialValue: fact.facility != nil)
    }

    private var projection: HealthProjection {
        HealthProjection(baby: baby, records: store.records)
    }

    private func planChoices(in projection: HealthProjection) -> [HealthPlanItem] {
        let visit = projection.visits.first { $0.id == fact.visitID }?.healthLinkedVisit
        let selected = Dictionary(fact.items.map { ($0.referenceKey, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        let options = (visit?.items ?? []) + projection.visiblePlanItems + originalItems + fact.items
        return options.compactMap {
            guard seen.insert($0.referenceKey).inserted else { return nil }
            if $0.vaccineDose != nil,
               !(record != nil && selected[$0.referenceKey] != nil),
               !projection.healthOptionalDoseIsActionable($0)
            {
                return nil
            }
            if let snapshot = selected[$0.referenceKey] {
                return snapshot
            }
            guard structuredDose == nil else { return nil }
            return $0.kind == fact.kind && ($0.isReferenceOnly || !projection.completedKeys.contains($0.key)) ? $0 : nil
        }
    }

    var body: some View {
        let projection = projection
        let visit = projection.visits.first { $0.id == fact.visitID }?.healthLinkedVisit
        let today = CivilDay(date: Date(), timeZone: visit?.healthFactTimeZone ?? .current)
        let choices = planChoices(in: projection)
        Form {
            if structuredDose != nil {
                Section {
                    Text(
                        "Проверьте препарат и фактическую дату. Если сведения отличаются, отвяжите дозу от курса и сохраните запись вручную."
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }
            Section {
                if fact.kind == .vaccine {
                    if structuredDose != nil {
                        LabeledContent("Инфекции", value: fact.infections.joined(separator: ", "))
                        LabeledContent("Препарат", value: fact.vaccine ?? "")
                        LabeledContent("Доза", value: fact.dose ?? "")
                        Button("Отвязать дозу от курса") {
                            fact.vaccineDose = nil
                            fact.items.removeAll { $0.vaccineDose != nil }
                        }
                    } else {
                        TextField("Инфекции через запятую", text: infectionField)
                        TextField("Препарат", text: $fact.vaccine.healthField)
                        TextField("Доза", text: $fact.dose.healthField)
                    }
                } else {
                    TextField("Название", text: $fact.title)
                }
                DatePicker("Дата выполнения", selection: $fact.day.healthPickerDate,
                           in: ...max(today.healthPickerDate, fact.day.healthPickerDate), displayedComponents: .date)
                    .environment(\.calendar, CivilDay.healthCalendar)
                    .environment(\.timeZone, CivilDay.healthCalendar.timeZone)
            } footer: {
                if fact.kind == .vaccine, record == nil {
                    Text(
                        "Укажите инфекции, препарат или название в дополнительных сведениях либо выберите пункт плана. "
                            + "Дата — не позже сегодняшней."
                    )
                }
            }

            if showsVisitInline {
                Section {
                    visitPicker(projection.visits)
                }
            }

            if !choices.isEmpty {
                planSection(choices)
            }

            Section {
                DisclosureGroup("Дополнительные сведения", isExpanded: $showsDetails) {
                    details(projection.visits)
                }
            }
        }
        .disabled(operation != nil)
        .navigationTitle(navigationTitle)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Отмена") { dismiss() }.disabled(operation != nil)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Сохранить", action: save)
                    .disabled(operation != nil || resolvedTitle == nil
                        || !canConfirmOptionalDose || fact.day.healthPickerDate > today.healthPickerDate)
            }
        }
        .interactiveDismissDisabled(operation != nil)
        .onAppear { draftPresented.wrappedValue = true }
        .onDisappear {
            operation?.cancel()
            draftPresented.wrappedValue = false
        }
        .alert("Не удалось сохранить запись", isPresented: .healthError($error)) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
    }

    private var navigationTitle: String {
        if fact.kind == .vaccine {
            return record == nil ? "Новая прививка" : "Изменить прививку"
        }

        return record == nil ? "Добавить запись" : "Изменить запись"
    }

    private var resolvedTitle: String? {
        if let title = fact.title.healthFieldValue {
            return title
        }
        guard fact.kind == .vaccine, record == nil else { return nil }

        return fact.infections.joined(separator: ", ").healthFieldValue
            ?? fact.vaccine?.healthFieldValue
            ?? fact.items.map(\.title).joined(separator: " · ").healthFieldValue
    }

    private var infectionField: Binding<String> {
        Binding {
            infections
        } set: { text in
            infections = text
            fact.infections = text.healthInfections
        }
    }

    @ViewBuilder
    private func details(_ visits: [HealthRecord]) -> some View {
        if fact.kind == .vaccine {
            TextField("Название", text: $fact.title, prompt: record == nil ? resolvedTitle.map { Text($0) } : nil)
                .accessibilityLabel("Название")
            TextField("Серия", text: $fact.lot.healthField)
            TextField("Производитель", text: $fact.manufacturer.healthField)
            TextField("Реакция", text: $fact.reaction.healthField, axis: .vertical)
        }
        TextField("Врач", text: Binding(get: { fact.doctor.healthField }, set: { text in
            hasManualDoctor = true
            fact.doctor.healthField = text
        }))
        Button {
            choosingFacility = true
        } label: {
            LabeledContent("Клиника", value: fact.facility?.facility.name ?? "Не выбрана")
        }
        .sheet(isPresented: $choosingFacility) {
            NavigationStack {
                HealthFacilityPicker(
                    store: store,
                    selection: facilitySelection
                )
            }
        }
        if !showsVisitInline {
            visitPicker(visits)
        }
        TextField("Заметка", text: $fact.note.healthField, axis: .vertical)
    }

    private var facilitySelection: Binding<HealthRecord?> {
        let selection = $fact.facility.healthPickerRecord(in: store, babyID: baby.id)

        return Binding(get: { selection.wrappedValue }, set: { record in
            hasManualFacility = true
            selection.wrappedValue = record
        })
    }

    private func visitPicker(_ visits: [HealthRecord]) -> some View {
        Picker("Связанный визит", selection: Binding(get: { fact.visitID }, set: { id in
            fact.visitID = id
            if record == nil {
                let visit = visits.first(where: { $0.id == id })?.healthLinkedVisit
                if !hasManualFacility {
                    fact.facility = visit?.facility ?? fact.items.first?.facility
                }
                if !hasManualDoctor {
                    fact.doctor = visit?.doctor
                }
            }
        })) {
            Text("Без визита").tag(nil as UUID?)
            ForEach(visits) { record in
                if let visit = record.healthLinkedVisit {
                    Text("\(visit.title) · \(visit.start.formatted(date: .abbreviated, time: .shortened))")
                        .tag(Optional(record.id))
                }
            }
            if let id = fact.visitID, !visits.contains(where: { $0.id == id }) {
                Text("Визит недоступен").tag(Optional(id))
            }
        }
        .pickerStyle(.menu)
    }

    private func planSection(_ choices: [HealthPlanItem]) -> some View {
        Section {
            HealthPlanChoices(
                title: "Связать с пунктами плана", choices: choices, selected: fact.items,
                identity: \.referenceKey, groupsByKind: false, isExpanded: $showsPlan,
                select: selectPlanItem
            )
        } footer: {
            if showsPlan {
                if fact.kind == .vaccine {
                    Text(
                        "Справочные пункты не закрываются. Дополнительную дозу можно сохранить без привязки к плану."
                    )
                } else {
                    Text("Только выбранные пункты будут отмечены как выполненные.")
                }
            }
        }
    }

    private static func planInfections(_ items: [HealthPlanItem]) -> [String] {
        var seen = Set<String>()

        return items.flatMap(\.infections).filter { seen.insert($0).inserted }
    }

    private static func planDose(_ items: [HealthPlanItem]) -> String? {
        guard let dose = items.first?.dose, items.allSatisfy({ $0.dose == dose }) else { return nil }

        return dose
    }

    private func selectPlanItem(_ item: HealthPlanItem, selected: Bool) {
        let autofill = record == nil && fact.kind == .vaccine
        let followsInfections = autofill && infections == Self.planInfections(fact.items).joined(separator: ", ")
        let followsDose = autofill && fact.dose == Self.planDose(fact.items)
        if selected {
            if let dose = item.vaccineDose {
                guard projection.healthOptionalDoseIsActionable(item) else { return }
                fact.items.removeAll()
                fact.vaccineDose = nil
                fact.vaccine = HealthOptionalVaccineCatalog.russian?.product(id: dose.productID)?.title
                fact.infections = item.infections
                infections = fact.infections.joined(separator: ", ")
                fact.dose = item.dose
            } else if structuredDose != nil {
                return
            }
            fact.items.append(item)
        } else {
            fact.items.removeAll { $0.referenceKey == item.referenceKey }
            if item.vaccineDose != nil {
                fact.vaccineDose = nil
            }
        }
        if followsInfections {
            fact.infections = Self.planInfections(fact.items)
            infections = fact.infections.joined(separator: ", ")
        }
        if followsDose {
            fact.dose = Self.planDose(fact.items)
        }
    }

    private var structuredDose: HealthVaccineDose? {
        fact.items.compactMap(\.vaccineDose).first ?? fact.vaccineDose
    }

    private var canConfirmOptionalDose: Bool {
        guard let dose = structuredDose else { return true }
        guard fact.items.count <= 1 else { return false }
        if record == nil, let item = fact.items.first,
           !projection.healthOptionalDoseIsActionable(item)
        {
            return false
        }
        if let original = originalItems.first?.vaccineDose, record != nil, original == dose {
            return true
        }
        if record != nil, fact.items.isEmpty {
            return true
        }
        return HealthOptionalVaccineCatalog.russian?.product(id: dose.productID)?.title == fact.vaccine
    }

    private func save() {
        guard let title = resolvedTitle, canConfirmOptionalDose else { return }
        var value = fact
        value.title = title
        value.quickMark = nil
        value.vaccineDose = structuredDose
        var updated = record ?? HealthRecord(babyID: baby.id, body: .fact(value))
        updated.body = .fact(value)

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

private extension MedicalVisit {
    var healthFactTimeZone: TimeZone? {
        TimeZone(identifier: timeZoneID)
    }
}

extension HealthRecord {
    var healthLinkedVisit: MedicalVisit? {
        guard case let .visit(visit) = body else { return nil }
        return visit
    }
}
