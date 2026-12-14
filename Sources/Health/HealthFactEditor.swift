import SwiftUI

struct HealthFactEditor: View {
    let store: HealthStore
    let baby: Baby
    @Environment(\.dismiss) private var dismiss
    @Environment(\.healthDraftPresented) private var draftPresented
    @State private var record: HealthRecord?
    @State private var epoch: UUID
    @State private var fact: HealthFact
    @State private var author: String
    @State private var infections: String
    @State private var choosingFacility = false
    @State private var operation: Task<Void, Never>?
    @State private var error: String?

    init(store: HealthStore, baby: Baby, kind: HealthKind, items: [HealthPlanItem], visitID: UUID? = nil) {
        let visit = store.records.first { $0.id == visitID && $0.babyID == baby.id }?.healthLinkedVisit
        let item = items.first
        var seen = Set<String>()
        let fact = HealthFact(
            title: item?.title ?? "", kind: kind,
            day: visit?.actualDay ?? CivilDay(date: Date(), timeZone: visit?.healthFactTimeZone ?? .current),
            items: items, visitID: visitID, facility: visit?.facility ?? item?.facility, doctor: visit?.doctor,
            infections: items.flatMap(\.infections).filter { seen.insert($0).inserted },
            dose: items.count == 1 ? item?.dose : nil
        )
        self.init(store: store, baby: baby, fact: fact, record: nil)
    }

    init(store: HealthStore, baby: Baby, fact: HealthFact, record: HealthRecord?) {
        self.store = store
        self.baby = baby
        _record = State(initialValue: record)
        _epoch = State(initialValue: store.epoch)
        _fact = State(initialValue: fact)
        _author = State(initialValue: record?.author ?? "")
        _infections = State(initialValue: fact.infections.joined(separator: ", "))
    }

    private var projection: HealthProjection {
        HealthProjection(baby: baby, records: store.records)
    }

    private func planChoices(in projection: HealthProjection) -> [HealthPlanItem] {
        let visit = projection.visits.first { $0.id == fact.visitID }?.healthLinkedVisit
        let selected = Dictionary(fact.items.map { ($0.referenceKey, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        let options = (visit?.items ?? []) + projection.planItems + fact.items
        return options.compactMap {
            guard seen.insert($0.referenceKey).inserted else { return nil }
            if let snapshot = selected[$0.referenceKey] {
                return snapshot
            }
            return $0.kind == fact.kind && ($0.isReferenceOnly || !projection.completedKeys.contains($0.key)) ? $0 : nil
        }
    }

    var body: some View {
        let projection = projection
        let visit = projection.visits.first { $0.id == fact.visitID }?.healthLinkedVisit
        let today = CivilDay(date: Date(), timeZone: visit?.healthFactTimeZone ?? .current)
        Form {
            Section {
                TextField("Название", text: $fact.title)
                DatePicker("Дата выполнения", selection: $fact.day.healthPickerDate,
                           in: ...max(today.healthPickerDate, fact.day.healthPickerDate), displayedComponents: .date)
                    .environment(\.calendar, CivilDay.healthCalendar)
                    .environment(\.timeZone, CivilDay.healthCalendar.timeZone)
                TextField("Врач", text: $fact.doctor.healthField)
                Button {
                    choosingFacility = true
                } label: {
                    LabeledContent("Клиника", value: fact.facility?.facility.name ?? "Не выбрана")
                }
                .sheet(isPresented: $choosingFacility) {
                    NavigationStack {
                        HealthFacilityPicker(
                            store: store,
                            selection: $fact.facility.healthPickerRecord(in: store, babyID: baby.id)
                        )
                    }
                }
                TextField("Автор записи", text: $author)
            }

            if fact.kind == .vaccine {
                Section("Прививка") {
                    TextField("Инфекции через запятую", text: $infections)
                    TextField("Вакцина", text: $fact.vaccine.healthField)
                    TextField("Доза", text: $fact.dose.healthField)
                    TextField("Серия", text: $fact.lot.healthField)
                    TextField("Производитель", text: $fact.manufacturer.healthField)
                    TextField("Реакция", text: $fact.reaction.healthField, axis: .vertical)
                }
            }
            visitSection(projection.visits)
            planSection(planChoices(in: projection))

            Section("Заметка") {
                TextField("Заметка", text: $fact.note.healthField, axis: .vertical)
            }
        }
        .disabled(operation != nil)
        .navigationTitle(record == nil ? "Добавить факт" : "Изменить факт")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Отмена") { dismiss() }.disabled(operation != nil)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Сохранить", action: save)
                    .disabled(operation != nil || fact.title.healthFieldValue == nil
                        || fact.day.healthPickerDate > today.healthPickerDate)
            }
        }
        .interactiveDismissDisabled(operation != nil)
        .onAppear { draftPresented.wrappedValue = true }
        .onDisappear {
            operation?.cancel()
            draftPresented.wrappedValue = false
        }
        .alert("Не удалось сохранить факт", isPresented: .healthError($error)) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
    }

    private func visitSection(_ visits: [HealthRecord]) -> some View {
        Section("Визит") {
            Picker("Связанный визит", selection: Binding(get: { fact.visitID }, set: { id in
                fact.visitID = id
                if record == nil, let visit = visits.first(where: { $0.id == id })?.healthLinkedVisit {
                    if fact.facility == nil {
                        fact.facility = visit.facility
                    }
                    if fact.doctor == nil {
                        fact.doctor = visit.doctor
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
    }

    private func planSection(_ choices: [HealthPlanItem]) -> some View {
        Section {
            ForEach(choices) { item in
                Toggle(isOn: Binding(
                    get: { fact.items.contains { $0.referenceKey == item.referenceKey } },
                    set: { selected in
                        if selected {
                            fact.items.append(item)
                        } else {
                            fact.items.removeAll { $0.referenceKey == item.referenceKey }
                        }
                    }
                )) {
                    VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                        Text(item.title)
                        if let date = item.recommended {
                            Text(date.healthDayLabel)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } header: {
            Text("Связать с пунктами плана")
        } footer: {
            if fact.kind == .vaccine {
                Text(
                    "Справочные пункты не закрываются. Дополнительную дозу можно сохранить без привязки к плану."
                )
            } else {
                Text("Факт закрывает только выбранные пункты.")
            }
        }
    }

    private func save() {
        guard let title = fact.title.healthFieldValue else { return }
        var value = fact
        value.title = title
        if value.kind == .vaccine {
            value.infections = infections.healthInfections
        }
        var updated = record ?? HealthRecord(babyID: baby.id, body: .fact(value))
        updated.body = .fact(value)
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
