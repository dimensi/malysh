import SwiftUI

struct HealthOptionalVaccinesSection: View {
    let store: HealthStore
    let baby: Baby?

    var body: some View {
        if let baby {
            Section("Дополнительная вакцинация") {
                NavigationLink {
                    HealthOptionalVaccinesView(store: store, baby: baby)
                } label: {
                    Label("Дополнительные прививки", systemImage: "syringe")
                }
                .accessibilityIdentifier("health.optionalVaccines")
            }
        }
    }
}

struct HealthOptionalVaccinesView: View {
    let store: HealthStore
    let baby: Baby
    @State private var manualEntry = false
    @State private var manualDirection: HealthVaccineDirection?

    private var facts: [HealthFact] {
        store.records.compactMap {
            guard $0.babyID == baby.id, case let .fact(fact) = $0.body else { return nil }
            return fact
        }
    }

    var body: some View {
        List {
            Section {
                ForEach(HealthVaccineDirection.allCases) { direction in
                    let record = currentRecord(direction)
                    let course = record.flatMap { record -> HealthVaccinationCourse? in
                        guard case let .vaccinationCourse(course) = record.body else { return nil }
                        return course
                    } ?? HealthVaccinationCourse(direction: direction)
                    NavigationLink {
                        HealthVaccinationCourseEditor(store: store, baby: baby, record: record, course: course)
                    } label: {
                        VStack(alignment: .leading) {
                            Text(HealthLocalization.localizedDirectionTitle(direction))
                            Text(course.enabled
                                ? evaluation(course).status : String(localized: "Выключено"))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .disabled(!store.isReady || store.babyID != baby.id)
                    .accessibilityIdentifier("health.optionalVaccines." + direction.id)
                    if course.enabled {
                        let result = evaluation(course)
                        if let total = result.totalCount {
                            Text("Записано доз: \(result.completedCount) из \(total)")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        ForEach(result.items) { item in
                            if item.approximate == true {
                                doseLabel(item)
                            } else {
                                NavigationLink {
                                    HealthDestinationView(store: store, baby: baby, route: .plan(item.key))
                                } label: {
                                    doseLabel(item)
                                }
                            }
                        }
                    }
                    Button("Записать дозу вручную") { manualDirection = direction }
                        .disabled(!store.isReady || store.babyID != baby.id)
                        .accessibilityIdentifier("health.optionalVaccines.manual." + direction.id)
                    let history = history(direction)
                    if !history.isEmpty {
                        DisclosureGroup("Записанные дозы") {
                            ForEach(history) { record in
                                if case let .fact(fact) = record.body {
                                    NavigationLink {
                                        HealthDestinationView(store: store, baby: baby, route: .fact(record.id))
                                    } label: {
                                        LabeledContent(fact.displayTitle, value: fact.day.healthDayLabel)
                                    }
                                    .accessibilityIdentifier("health.optionalVaccines.recordedDose." + direction.id)
                                }
                            }
                        }
                        .accessibilityIdentifier("health.optionalVaccines.history." + direction.id)
                    }
                }
                Button("Записать сделанную прививку") { manualEntry = true }
                    .accessibilityIdentifier("health.optionalVaccines.manualEntry")
                    .disabled(!store.isReady || store.babyID != baby.id)
            } footer: {
                Text(
                    "Это справочный план, а не назначение врача или запись на приём. Выключение курса не удаляет историю и визиты."
                )
            }
        }
        .navigationTitle("Дополнительные прививки")
        .sheet(isPresented: $manualEntry) {
            NavigationStack {
                HealthFactEditor(store: store, baby: baby, kind: .vaccine, items: [])
            }
        }
        .sheet(item: $manualDirection) { direction in
            NavigationStack {
                HealthManualVaccinePicker(store: store, baby: baby, direction: direction)
            }
        }
        .onChange(of: store.epoch) {
            manualEntry = false
            manualDirection = nil
        }
    }

    private func doseLabel(_ item: HealthPlanItem) -> some View {
        VStack(alignment: .leading) {
            Text(item.displayTitle)
            if let dose = item.displayDose {
                Text(dose).font(.subheadline)
            }
            if let day = item.recommended {
                Text(item.approximate == true
                    ? String(localized: "Предварительно: не раньше \(day.healthDayLabel)")
                    : String(localized: "Не раньше \(day.healthDayLabel)"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let end = item.recommendedUntil {
                Text("До \(end.healthDayLabel) включительно").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func history(_ direction: HealthVaccineDirection) -> [HealthRecord] {
        store.records.filter {
            guard $0.babyID == baby.id, case let .fact(fact) = $0.body else { return false }
            return fact.vaccineDose?.direction == direction
        }
    }

    private func currentRecord(_ direction: HealthVaccineDirection) -> HealthRecord? {
        store.records.first {
            guard $0.babyID == baby.id, case let .vaccinationCourse(course) = $0.body else { return false }
            return course.direction == direction
        }
    }

    private func evaluation(_ course: HealthVaccinationCourse) -> HealthVaccinationEvaluation {
        HealthVaccinationScheduleEngine.evaluate(
            course: course, baby: baby, facts: facts, today: CivilDay(date: .now, timeZone: .current)
        )
    }
}

private struct HealthVaccinationCourseEditor: View {
    let store: HealthStore
    let baby: Baby
    let record: HealthRecord?
    @State private var course: HealthVaccinationCourse
    @Environment(\.dismiss) private var dismiss
    @State private var epoch: UUID
    @State private var operation: Task<Void, Never>?
    @State private var error: String?

    init(store: HealthStore, baby: Baby, record: HealthRecord?, course: HealthVaccinationCourse) {
        self.store = store
        self.baby = baby
        self.record = record
        _course = State(initialValue: course)
        _epoch = State(initialValue: store.epoch)
    }

    private var facts: [HealthFact] {
        store.records.compactMap {
            guard $0.babyID == baby.id, case let .fact(fact) = $0.body else { return nil }
            return fact
        }
    }

    var body: some View {
        let catalog = HealthOptionalVaccineCatalog.russian
        let products = (catalog?.products ?? []).filter { $0.direction == course.direction }
        let today = CivilDay(date: .now, timeZone: .current)
        let preview = HealthVaccinationScheduleEngine.evaluate(course: course, baby: baby, facts: facts, today: today)
        Form {
            Section {
                Toggle("Включить курс", isOn: $course.enabled)
                    .accessibilityIdentifier("health.optionalVaccines.enabled")
                if course.enabled {
                    Picker("Препарат", selection: $course.productID) {
                        Text("Препарат ещё не выбран").tag(nil as String?)
                        if let productID = course.productID, !products.contains(where: { $0.id == productID }) {
                            Text("Сохранённый препарат недоступен").tag(Optional(productID))
                        }
                        ForEach(products.filter { !$0.historical || $0.id == course.productID }, id: \.id) { product in
                            Text(HealthLocalization.localizedDrugName(product.title)).tag(Optional(product.id))
                        }
                    }
                    .accessibilityIdentifier("health.optionalVaccines.product")
                    .onChange(of: course.productID) { course.variant = nil }
                    if course.productID == "bexsero", catalog?.product(id: "bexsero")?.automatic == true {
                        Picker("Вариант схемы", selection: $course.variant) {
                            Text("Уточнить у врача").tag(nil as String?)
                            Text("2 + 1").tag(Optional("2+1"))
                            Text("3 + 1").tag(Optional("3+1"))
                        }
                    }
                    if baby.birthDateConfirmed, let birth = baby.birthDay?.healthDate {
                        Menu("Возраст начала курса") {
                            agePreset("6 недель", component: .day, value: 42, birth: birth)
                            agePreset("6 месяцев", component: .month, value: 6, birth: birth)
                            agePreset("9 месяцев", component: .month, value: 9, birth: birth)
                            agePreset("12 месяцев", component: .month, value: 12, birth: birth)
                        }
                    }
                    Toggle("Указать планируемую дату начала", isOn: Binding(
                        get: { course.plannedStart != nil },
                        set: { course.plannedStart = $0 ? today : nil }
                    ))
                    if course.plannedStart != nil {
                        DatePicker("Начало курса", selection: Binding(
                            get: { (course.plannedStart ?? today).healthPickerDate },
                            set: { course.plannedStart = CivilDay(date: $0, timeZone: CivilDay.healthCalendar.timeZone)
                            }
                        ), displayedComponents: .date)
                            .environment(\.calendar, CivilDay.healthCalendar)
                            .environment(\.timeZone, CivilDay.healthCalendar.timeZone)
                    }
                }
            }
            if course.enabled {
                Section("Предпросмотр") {
                    Text(preview.status)
                        .accessibilityIdentifier("health.optionalVaccines.preview")
                    if let total = preview.totalCount {
                        Text("Записано доз: \(preview.completedCount) из \(total)")
                    }
                    if let day = preview.items.first?.recommended {
                        LabeledContent(
                            preview.items.first?.displayDose ?? String(localized: "Следующая доза"),
                            value: String(localized: "Не раньше \(day.healthDayLabel)")
                        )
                        .accessibilityIdentifier("health.optionalVaccines.nextDose")
                    }
                    if let end = preview.items.first?.recommendedUntil {
                        LabeledContent("До включительно", value: end.healthDayLabel)
                    }
                    if let id = course.productID, let product = catalog?.product(id: id), product.automatic,
                       let source = URL(string: product.source), source.scheme == "https"
                    {
                        Link("Инструкция к препарату", destination: source)
                    }
                }
            }
        }
        .navigationTitle(HealthLocalization.localizedDirectionTitle(course.direction))
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Сохранить", action: save)
                    .disabled((record == nil && !course.enabled) || operation != nil || epoch != store.epoch || !store
                        .isReady || store.babyID != baby.id)
                    .accessibilityIdentifier("health.optionalVaccines.save")
            }
        }
        .disabled(operation != nil)
        .onChange(of: store.epoch) { dismiss() }
        .onDisappear { operation?.cancel() }
        .alert("Не удалось сохранить курс", isPresented: .healthError($error)) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
    }

    private func agePreset(
        _ title: LocalizedStringKey, component: Calendar.Component, value: Int, birth: Date
    ) -> some View {
        Button(title) {
            let calendar = CivilDay.healthCalendar
            if let date = calendar.date(byAdding: component, value: value, to: birth) {
                course.plannedStart = CivilDay(date: date, timeZone: calendar.timeZone)
            }
        }
    }

    private func save() {
        let epoch = epoch
        guard epoch == store.epoch, store.babyID == baby.id, operation == nil else { return }
        let creating = record == nil
        var updated = record ?? HealthRecord(babyID: baby.id, body: .vaccinationCourse(course))
        updated.body = .vaccinationCourse(course)
        operation = Task {
            defer { operation = nil }
            do {
                if creating {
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

private struct HealthManualVaccinePicker: View {
    let store: HealthStore
    let baby: Baby
    let direction: HealthVaccineDirection
    @Environment(\.dismiss) private var dismiss
    @State private var productID: String?
    @State private var ordinal = 1
    @State private var draft: HealthFact?

    var body: some View {
        let products = (HealthOptionalVaccineCatalog.russian?.products ?? []).filter { $0.direction == direction }
        Form {
            Section {
                Picker("Препарат", selection: $productID) {
                    Text("Выберите препарат").tag(nil as String?)
                    ForEach(products) { product in
                        Text(HealthLocalization.localizedDrugName(product.title)).tag(Optional(product.id))
                    }
                }
                .accessibilityIdentifier("health.optionalVaccines.manualProduct")
                Stepper("Доза \(ordinal)", value: $ordinal, in: 1 ... 8)
                Button("Указать дату и сохранить") {
                    guard let product = products.first(where: { $0.id == productID }) else { return }
                    var fact = HealthFact(title: product.title, kind: .vaccine,
                                          day: CivilDay(date: .now, timeZone: .current),
                                          infections: [direction.title], dose: "Доза \(ordinal)",
                                          titleIsAutomatic: true)
                    fact.vaccine = product.title
                    fact.vaccineDose = HealthVaccineDose(direction: direction, productID: product.id,
                                                         schemeID: "manual", ordinal: ordinal, rulesVersion: 1)
                    draft = fact
                }
                .disabled(productID == nil)
                .accessibilityIdentifier("health.optionalVaccines.manualContinue")
            } footer: {
                Text("Ручная запись сохранится в истории. Она не подтверждает расчётную схему.")
            }
        }
        .navigationTitle(HealthLocalization.localizedDirectionTitle(direction))
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
        }
        .navigationDestination(isPresented: Binding(get: { draft != nil }, set: {
            if !$0 {
                draft = nil
            }
        })) {
            if let draft {
                HealthFactEditor(store: store, baby: baby, fact: draft, record: nil)
            }
        }
    }
}
