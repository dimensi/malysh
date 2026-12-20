import SwiftUI

struct HealthFactEditor: View {
    let store: HealthStore
    let baby: Baby
    private let originalItems: [HealthPlanItem]
    private let showsCancelButton: Bool

    private enum Stage {
        case choose, form
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.healthDraftPresented) private var draftPresented
    @State private var record: HealthRecord?
    @State private var epoch: UUID
    @State private var fact: HealthFact
    @State private var initialFact: HealthFact
    @State private var stage: Stage
    @State private var query = ""
    @State private var dateIsManual: Bool
    @State private var facilityIsManual: Bool
    @State private var doctorIsManual: Bool
    @State private var followsPlanInfections: Bool
    @State private var showsManufacturerField: Bool
    @State private var showsReactionField: Bool
    @State private var draftVisit: HealthPastVisitDraft?
    @State private var confirmsClose = false
    @State private var operation: Task<Void, Never>?
    @State private var error: String?

    init(
        store: HealthStore, baby: Baby, kind: HealthKind, items: [HealthPlanItem],
        visitID: UUID? = nil, initialDay: CivilDay? = nil, showsCancelButton: Bool = true
    ) {
        let projection = HealthProjection(baby: baby, records: store.records)
        let linkedVisit: HealthRecord?
        let defaults: HealthVisitLinking.FactDefaults?
        if let visitID {
            linkedVisit = store.records.first { $0.id == visitID && $0.babyID == baby.id }
            defaults = linkedVisit.flatMap(HealthVisitLinking.defaults(for:))
        } else {
            linkedVisit = Self.autoLinkedVisit(for: items, in: projection)
            defaults = linkedVisit.flatMap(HealthVisitLinking.defaults(for:))
        }
        var fact = HealthFact(
            title: kind == .vaccine ? "" : items.first?.title ?? "",
            kind: kind,
            day: initialDay ?? defaults?.day ?? CivilDay(date: Date(), timeZone: .current),
            items: items,
            visitID: visitID ?? linkedVisit?.id,
            facility: defaults?.facility ?? items.first?.facility,
            doctor: defaults?.doctor,
            infections: Self.planInfections(items)
        )
        if let dose = items.first?.vaccineDose {
            fact.vaccine = HealthOptionalVaccineCatalog.russian?.product(id: dose.productID)?.title
        }
        self.init(
            store: store, baby: baby, fact: fact, record: nil, initialDay: initialDay,
            showsCancelButton: showsCancelButton
        )
    }

    init(
        store: HealthStore, baby: Baby, fact: HealthFact, record: HealthRecord?, initialDay: CivilDay? = nil,
        showsCancelButton: Bool = true
    ) {
        self.store = store
        self.baby = baby
        originalItems = fact.items
        self.showsCancelButton = showsCancelButton
        _record = State(initialValue: record)
        _epoch = State(initialValue: store.epoch)
        _fact = State(initialValue: fact)
        _initialFact = State(initialValue: fact)
        _stage = State(initialValue: fact.kind == .vaccine && record == nil && fact.items.isEmpty
            && fact.vaccineDose == nil && fact.title.healthFieldValue == nil
            && fact.vaccine?.healthFieldValue == nil && fact.infections.isEmpty
            ? Stage.choose
            : Stage.form)
        let defaults = fact.visitID.flatMap { id in
            store.records.first { $0.id == id && $0.babyID == baby.id }
        }.flatMap(HealthVisitLinking.defaults(for:))
        let dateIsManual: Bool
        let facilityIsManual: Bool
        let doctorIsManual: Bool
        if record == nil {
            dateIsManual = initialDay != nil
            facilityIsManual = false
            doctorIsManual = false
        } else if let defaults {
            dateIsManual = fact.day != defaults.day
            facilityIsManual = fact.facility != defaults.facility
            doctorIsManual = fact.doctor != defaults.doctor
        } else {
            dateIsManual = true
            facilityIsManual = fact.facility != nil
            doctorIsManual = fact.doctor != nil
        }
        _dateIsManual = State(initialValue: dateIsManual)
        _facilityIsManual = State(initialValue: facilityIsManual)
        _doctorIsManual = State(initialValue: doctorIsManual)
        _followsPlanInfections = State(initialValue: record == nil && fact.kind == .vaccine && !fact.items.isEmpty)
        _showsManufacturerField = State(initialValue: fact.manufacturer?.healthFieldValue != nil)
        _showsReactionField = State(initialValue: fact.reaction?.healthFieldValue != nil)
    }

    private var projection: HealthProjection {
        HealthProjection(baby: baby, records: store.records)
    }

    private var catalog: HealthVaccineCatalog? {
        HealthVaccineCatalog.russian
    }

    private var today: CivilDay {
        CivilDay(date: Date(), timeZone: .current)
    }

    private var navigationTitle: String {
        switch fact.kind {
        case .vaccine: "Прививка"
        case .doctor: "Осмотр"
        case .exam: "Обследование"
        }
    }

    var body: some View {
        Group {
            if stage == .choose {
                choiceScreen
            } else {
                formScreen
            }
        }
        .disabled(operation != nil)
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

    // MARK: - Selection screen for a standalone vaccination

    @ViewBuilder
    private var choiceScreen: some View {
        let projection = projection
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let visitItems = scopedVisitItems(in: projection).filter { matches($0, query: trimmedQuery) }
        let planItems = standalonePlanItems(in: projection).filter { matches($0, query: trimmedQuery) }
        let knownInfections = catalog?.infectionNames ?? []
        let infections = trimmedQuery.isEmpty
            ? knownInfections
            : knownInfections.filter { matches($0, query: trimmedQuery) }
        let drugs = (catalog?.drugs ?? []).filter { drug in
            guard !trimmedQuery.isEmpty else { return true }

            return drug.allNames.contains { matches($0, query: trimmedQuery) }
                || drug.manufacturer.map { matches($0, query: trimmedQuery) } == true
        }
        List {
            if !visitItems.isEmpty {
                Section("Пункты визита") {
                    ForEach(visitItems) { item in
                        choiceRow(item)
                    }
                }
            }
            if !planItems.isEmpty {
                Section("Пункты плана") {
                    ForEach(planItems) { item in
                        choiceRow(item)
                    }
                }
            }
            if !infections.isEmpty {
                Section("Известные инфекции") {
                    ForEach(infections, id: \.self) { infection in
                        Button {
                            beginInfectionForm(infection)
                        } label: {
                            Text(infection)
                                .frame(minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
                        }
                    }
                }
            }
            if !drugs.isEmpty {
                Section("Препараты") {
                    ForEach(drugs, id: \.id) { drug in
                        Button {
                            beginDrugForm(drug)
                        } label: {
                            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                                Text(drug.name)

                                if let manufacturer = drug.manufacturer?.healthFieldValue {
                                    Text(manufacturer)
                                        .font(AppDesign.Typography.detail)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .frame(minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
                        }
                    }
                }
            }
            Section {
                Button {
                    beginCustomForm()
                } label: {
                    Label("Добавить другую прививку", systemImage: "plus")
                        .frame(minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
                }
            }
            if catalog != nil {
                provenanceSection
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            choiceSearchField
        }
        .scrollDismissesKeyboard(.immediately)
        .onDisappear { healthDismissKeyboard() }
        .navigationTitle("Прививка")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showsCancelButton {
                ToolbarItem(placement: .cancellationAction) {
                    cancelButton
                }
            }
        }
    }

    private var choiceSearchField: some View {
        HStack(spacing: AppDesign.Spacing.group) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Поиск", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { healthDismissKeyboard() }
                .accessibilityIdentifier("health.vaccine.search")
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Очистить поиск")
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: AppDesign.Metrics.minimumTouch)
        .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, AppDesign.Spacing.actionInset)
        .padding(.vertical, AppDesign.Spacing.group)
        .background(AppDesign.Palette.groupedBackground)
    }

    private var provenanceSection: some View {
        Section("Источники справочника") {
            if let limitations = catalog?.limitations?.healthFieldValue {
                Text(limitations)
                    .font(AppDesign.Typography.detail)
                    .foregroundStyle(.secondary)
            }
            ForEach(catalog?.sources ?? [], id: \.id) { source in
                if let url = URL(string: source.url) {
                    Link(destination: url) {
                        Text(source.title)
                            .font(AppDesign.Typography.detail)
                    }
                }
            }
            Text("Поиск не является медицинской рекомендацией; выбор препарата делает врач.")
                .font(AppDesign.Typography.detail)
                .foregroundStyle(.secondary)
        }
    }

    private func choiceRow(_ item: HealthPlanItem) -> some View {
        Button {
            beginItemForm(item)
        } label: {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                Text(itemTitle(item))

                if let details = choiceDetails(item) {
                    Text(details)
                        .font(AppDesign.Typography.detail)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
        }
    }

    private func itemTitle(_ item: HealthPlanItem) -> String {
        if item.kind == .vaccine, item.source != nil, !item.infections.isEmpty {
            return item.infections.joined(separator: ", ")
        }

        return item.title
    }

    private func choiceDetails(_ item: HealthPlanItem) -> String? {
        var parts: [String] = []
        if let dose = item.dose?.healthFieldValue {
            parts.append(dose)
        }
        if let recommended = item.recommended {
            parts.append(HealthDateFormatting.range(recommended, item.recommendedUntil))
        } else if let age = item.age?.healthFieldValue {
            parts.append(age)
        }
        if let condition = item.condition?.healthFieldValue {
            parts.append(condition)
        }

        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func matches(_ item: HealthPlanItem, query: String) -> Bool {
        [item.title, item.infections.joined(separator: ", "), item.age, item.dose, item.condition]
            .compactMap(\.self)
            .contains { matches($0, query: query) }
    }

    /// An empty query matches everything: `localizedStandardContains("")` is false.
    private func matches(_ text: String, query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }

        return text.localizedStandardContains(trimmed)
    }

    private func scopedVisitItems(in projection: HealthProjection) -> [HealthPlanItem] {
        guard let id = fact.visitID,
              let visitRecord = store.records.first(where: { $0.id == id && $0.babyID == baby.id }),
              let visit = visitRecord.healthLinkedVisit
        else { return [] }

        return HealthVisitLinking.uncompletedItems(
            of: .vaccine, in: visit,
            completedKeys: projection.completedItemKeys(for: id).union(projection.completedKeys)
        ).filter {
            !projection.completedKeys.contains($0.key) && projection.healthOptionalDoseIsActionable($0)
        }
    }

    private func standalonePlanItems(in projection: HealthProjection) -> [HealthPlanItem] {
        let excluded = Set(scopedVisitItems(in: projection).map(\.key))

        return projection.planItems.filter {
            $0.kind == .vaccine && !excluded.contains($0.key) && !projection.completedKeys.contains($0.key)
                && projection.healthOptionalDoseIsActionable($0)
        }
    }

    private func beginItemForm(_ item: HealthPlanItem) {
        healthDismissKeyboard()
        fact.items = [item]
        fact.title = fact.kind == .vaccine ? "" : item.title
        fact.infections = Self.planInfections([item])
        if let dose = item.vaccineDose {
            fact.vaccine = HealthOptionalVaccineCatalog.russian?.product(id: dose.productID)?.title
            fact.dose = item.dose
        }
        followsPlanInfections = fact.kind == .vaccine
        if record == nil, fact.visitID == nil,
           let visit = HealthVisitLinking.uniqueEligibleVisit(for: item, in: projection)
        {
            // Linking after the fact keeps prefilled day, clinic and doctor overridable until edited.
            fact.visitID = visit.id
            HealthVisitLinking.applyVisit(
                HealthVisitLinking.defaults(for: visit),
                to: &fact,
                dateIsManual: dateIsManual, facilityIsManual: facilityIsManual, doctorIsManual: doctorIsManual
            )
        } else if !facilityIsManual, let facility = item.facility {
            fact.facility = facility
        }
        stage = .form
    }

    private func beginInfectionForm(_ infection: String) {
        healthDismissKeyboard()
        fact.items = []
        fact.infections = [infection]
        fact.title = "Прививка: \(infection)"
        followsPlanInfections = false
        stage = .form
    }

    private func beginDrugForm(_ drug: HealthVaccineDrug) {
        healthDismissKeyboard()
        fact.items = []
        fact.infections = []
        fact.vaccine = drug.name
        fact.title = "Прививка: \(drug.name)"
        followsPlanInfections = false
        stage = .form
    }

    private func beginCustomForm() {
        healthDismissKeyboard()
        fact.items = []
        fact.infections = []
        fact.vaccine = nil
        fact.title = query.trimmingCharacters(in: .whitespacesAndNewlines)
        query = ""
        followsPlanInfections = false
        stage = .form
    }

    // MARK: - Common form

    @ViewBuilder
    private var formScreen: some View {
        let projection = projection
        let linkedVisit = linkedVisit(in: projection)
        Form {
            if structuredDose != nil {
                Section {
                    Text(
                        "Проверьте препарат и фактическую дату. Если сведения отличаются, отвяжите дозу от курса и сохраните запись вручную."
                    )
                    .font(AppDesign.Typography.detail)
                    .foregroundStyle(.secondary)
                }
            }
            headerSection
            dateSection
            if fact.kind == .vaccine {
                vaccineSection
            }
            placeSection
            additionalSection
            planSection(projection)
            visitSection(projection, linkedVisit: linkedVisit)
        }
        .navigationTitle(navigationTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()

                Button("Готово") {
                    healthDismissKeyboard()
                }
                .accessibilityIdentifier("health.keyboard.done")
            }
            if showsCancelButton {
                ToolbarItem(placement: .cancellationAction) {
                    cancelButton
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                saveButton
            }
        }
        .interactiveDismissDisabled(hasChanges || operation != nil)
        .scrollDismissesKeyboard(.interactively)
    }

    private var headerSection: some View {
        Section {
            if let context = contextTitle {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                    Text(context)
                        .font(.title3.bold())
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)

                    if let subtitle = contextSubtitle {
                        Text(subtitle)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                HealthInputField(
                    label: fact.kind == .vaccine ? "Название прививки" : "Название",
                    text: $fact.title,
                    prompt: fact.kind == .vaccine ? "Например, прививка от ветряной оспы" : "Например, осмотр педиатра",
                    accessibilityIdentifier: "health.fact.title"
                )
            }
        }
    }

    private var contextTitle: String? {
        guard !fact.items.isEmpty else { return nil }
        if fact.kind == .vaccine {
            let infections = Self.planInfections(fact.items)
            if !infections.isEmpty {
                return infections.joined(separator: ", ")
            }
        }

        return uniqueTitles(fact.items)
    }

    private var contextSubtitle: String? {
        guard fact.kind == .vaccine else { return nil }
        var seen = Set<String>()
        let stages = fact.items.compactMap { $0.dose?.healthFieldValue }.filter { seen.insert($0).inserted }

        return stages.isEmpty ? nil : stages.joined(separator: " · ")
    }

    private func uniqueTitles(_ items: [HealthPlanItem]) -> String? {
        var seen = Set<String>()
        let titles = items.map(\.title).filter { seen.insert($0).inserted }

        return titles.isEmpty ? nil : titles.joined(separator: " · ")
    }

    private var dateSection: some View {
        Section {
            DatePicker(
                fact.kind == .vaccine ? "Дата прививки" : "Дата выполнения",
                selection: dayBinding,
                in: ...max(today.healthPickerDate, fact.day.healthPickerDate),
                displayedComponents: .date
            )
            .accessibilityIdentifier("health.fact.date")
            .environment(\.calendar, CivilDay.healthCalendar)
            .environment(\.timeZone, CivilDay.healthCalendar.timeZone)
        }
    }

    private var dayBinding: Binding<Date> {
        Binding {
            fact.day.healthPickerDate
        } set: { date in
            dateIsManual = true
            fact.day.healthPickerDate = date
        }
    }

    private var vaccineSection: some View {
        Section("Прививка") {
            if structuredDose != nil {
                LabeledContent("Инфекции", value: fact.infections.joined(separator: ", "))
                LabeledContent("Препарат", value: fact.vaccine ?? "")
                LabeledContent("Доза", value: structuredDoseLabel ?? "")
                Button("Отвязать дозу от курса") {
                    detachStructuredDose()
                }
            } else {
                if fact.items.isEmpty {
                    HealthSelectionRow(
                        label: "Инфекция",
                        value: fact.infections.joined(separator: ", "),
                        placeholder: "Необязательно"
                    ) {
                        infectionPicker
                    }
                }
                HealthSelectionRow(label: "Препарат", value: fact.vaccine ?? "", placeholder: "Выбрать") {
                    vaccinePicker
                }
            }
            HealthInputField(
                label: "Серия препарата",
                text: $fact.lot.healthOptionalText(),
                prompt: "Необязательно",
                autocapitalization: .characters,
                autocorrectionDisabled: true,
                accessibilityIdentifier: "health.fact.lot"
            )
            HealthInputField(
                label: "Введённая доза",
                text: $fact.administeredDose.healthOptionalText(),
                prompt: "Необязательно",
                keyboard: .decimalPad,
                autocapitalization: nil,
                accessibilityIdentifier: "health.fact.administeredDose"
            )
            HealthSelectionRow(
                label: "Единица измерения",
                value: fact.doseUnit ?? "",
                placeholder: "Необязательно"
            ) {
                doseUnitPicker
            }
            if record != nil, structuredDose == nil, let legacy = fact.dose?.healthFieldValue {
                Text("Сохранённое значение из старой записи: \(legacy)")
                    .font(AppDesign.Typography.detail)
                    .foregroundStyle(.secondary)
            }
            if fact.items.isEmpty, structuredDose == nil {
                HealthSelectionRow(
                    label: "Этап вакцинации",
                    value: fact.vaccinationStage ?? "",
                    placeholder: "Необязательно"
                ) {
                    stagePicker
                }
            }
        }
    }

    private var infectionPicker: some View {
        let known = (catalog?.infectionNames ?? []).map { HealthValueItem(value: $0) }

        return HealthValuePicker(
            title: "Инфекция",
            searchPrompt: "Поиск инфекции",
            knownTitle: "Известные инфекции",
            known: known,
            recent: HealthFactRecentValues.infections(store: store, babyID: baby.id),
            selection: Binding(
                get: { fact.infections.first },
                set: { value in
                    followsPlanInfections = false
                    fact.infections = value.map { [$0] } ?? []
                }
            )
        )
    }

    private var vaccinePicker: some View {
        let known = catalog?.drugItems ?? []

        return HealthValuePicker(
            title: "Препарат",
            searchPrompt: "Поиск препарата",
            knownTitle: "Подходящие препараты",
            known: known,
            recent: HealthFactRecentValues.vaccineItems(store: store, babyID: baby.id),
            selection: Binding(
                get: { fact.vaccine },
                set: { fact.vaccine = $0 }
            )
        )
    }

    private var doseUnitPicker: some View {
        let known = (catalog?.doseUnits ?? []).map { HealthValueItem(value: $0) }

        return HealthValuePicker(
            title: "Единица измерения",
            searchPrompt: "Поиск",
            knownTitle: "Единицы",
            known: known,
            recent: HealthFactRecentValues.doseUnits(store: store, babyID: baby.id),
            selection: $fact.doseUnit
        )
    }

    private var stagePicker: some View {
        let known = (catalog?.stages ?? []).map { HealthValueItem(value: $0) }

        return HealthValuePicker(
            title: "Этап вакцинации",
            knownTitle: "Этапы вакцинации",
            known: known,
            recent: HealthFactRecentValues.vaccinationStages(store: store, babyID: baby.id),
            selection: $fact.vaccinationStage
        )
    }

    private var placeSection: some View {
        Section("Место проведения") {
            HealthSelectionRow(label: "Клиника", value: fact.facility?.facility.name ?? "", placeholder: "Выбрать") {
                HealthFacilityPicker(store: store, selection: facilitySelection)
            }
            HealthSelectionRow(label: "Врач", value: fact.doctor ?? "", placeholder: "Выбрать или ввести") {
                doctorPicker
            }
        }
    }

    private var facilitySelection: Binding<HealthRecord?> {
        let selection = $fact.facility.healthPickerRecord(in: store, babyID: baby.id)

        return Binding(get: { selection.wrappedValue }, set: { record in
            facilityIsManual = true
            selection.wrappedValue = record
        })
    }

    private var doctorPicker: some View {
        let suggestions = HealthDoctorSuggestions.items(store: store, babyID: baby.id, clinicID: fact.facility?.id)

        return HealthValuePicker(
            title: "Врач",
            searchPrompt: "Поиск врача",
            knownTitle: "Из истории",
            recentTitle: "Из истории",
            known: suggestions,
            recent: [],
            selection: Binding(
                get: { fact.doctor },
                set: { doctor in
                    doctorIsManual = true
                    fact.doctor = doctor
                }
            )
        )
    }

    private var additionalSection: some View {
        Section {
            if fact.kind == .vaccine {
                if showsManufacturerField {
                    HealthInputField(
                        label: "Производитель",
                        text: $fact.manufacturer.healthOptionalText(),
                        prompt: "Необязательно",
                        accessibilityIdentifier: "health.fact.manufacturer"
                    )
                } else {
                    Button {
                        showsManufacturerField = true
                    } label: {
                        Label("Указать производителя", systemImage: "plus")
                    }
                }
                if showsReactionField {
                    HealthInputField(
                        label: "Реакция",
                        text: $fact.reaction.healthOptionalText(),
                        prompt: "Необязательно",
                        axis: .vertical,
                        accessibilityIdentifier: "health.fact.reaction"
                    )
                } else {
                    Button {
                        showsReactionField = true
                    } label: {
                        Label("Указать реакцию", systemImage: "plus")
                    }
                }
            }
            HealthNotesField(text: $fact.note, accessibilityIdentifier: "health.fact.note")
        }
    }

    private func planSection(_ projection: HealthProjection) -> some View {
        Section {
            NavigationLink {
                HealthPlanLinkPicker(
                    title: fact.items.isEmpty ? "Связать с планом" : "Связанные пункты",
                    choices: planChoices(in: projection),
                    selected: fact.items,
                    key: { $0.referenceKey },
                    showsKindGroups: fact.kind != .vaccine,
                    onToggle: selectPlanItem
                )
            } label: {
                if fact.items.isEmpty {
                    Text("Связать с планом")
                } else {
                    LabeledContent("Связано с планом", value: HealthPlanCount.label(fact.items.count))
                }
            }
            .accessibilityIdentifier("health.fact.planLink")

            if let vaccine = fact.vaccine?.healthFieldValue,
               let drug = catalog?.drug(named: vaccine), !drug.infections.isEmpty
            {
                Text("В справочнике указаны компоненты: \(drug.infections.joined(separator: ", "))")
                    .font(AppDesign.Typography.detail)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func planChoices(in projection: HealthProjection) -> [HealthPlanItem] {
        let visit = linkedVisit(in: projection)?.healthLinkedVisit
        let selected = Dictionary(fact.items.map { ($0.referenceKey, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        let options = (visit?.items ?? []) + projection.visiblePlanItems + originalItems + fact.items

        return options.compactMap { option -> HealthPlanItem? in
            guard seen.insert(option.referenceKey).inserted else { return nil }
            if option.vaccineDose != nil,
               !(record != nil && selected[option.referenceKey] != nil),
               !projection.healthOptionalDoseIsActionable(option)
            {
                return nil
            }
            if let snapshot = selected[option.referenceKey] {
                return snapshot
            }
            guard structuredDose == nil, option.kind == fact.kind else { return nil }

            return option.isReferenceOnly || !projection.completedKeys.contains(option.key) ? option : nil
        }
    }

    private func selectPlanItem(_ item: HealthPlanItem, selected: Bool) {
        if selected {
            if let dose = item.vaccineDose {
                guard projection.healthOptionalDoseIsActionable(item) else { return }
                fact.items.removeAll()
                fact.vaccineDose = nil
                fact.vaccine = HealthOptionalVaccineCatalog.russian?.product(id: dose.productID)?.title
                fact.infections = item.infections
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
        if followsPlanInfections {
            fact.infections = Self.planInfections(fact.items)
        }
    }

    private var structuredDose: HealthVaccineDose? {
        fact.items.compactMap(\.vaccineDose).first ?? fact.vaccineDose
    }

    private var structuredDoseLabel: String? {
        fact.dose?.healthFieldValue ?? fact.items.compactMap { $0.dose?.healthFieldValue }.first
    }

    private func detachStructuredDose() {
        fact.vaccineDose = nil
        fact.items.removeAll { $0.vaccineDose != nil }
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

    private func visitSection(_ projection: HealthProjection, linkedVisit: HealthRecord?) -> some View {
        Section("Визит") {
            if let linkedVisit, let visit = linkedVisit.healthLinkedVisit {
                HealthSelectionRow(label: "Визит", value: visit.title, placeholder: "Не выбран") {
                    HealthVisitPicker(
                        visits: occurredVisits(in: projection),
                        suggested: Set(visitCandidates(in: projection).map(\.id)),
                        selection: $fact.visitID,
                        onSelect: selectVisit
                    )
                }
            } else if let draft = draftVisit {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                    LabeledContent("Визит", value: "\(draft.title) · \(HealthDateFormatting.day(draft.day))")

                    Text("Сохранится вместе с прививкой")
                        .font(AppDesign.Typography.detail)
                        .foregroundStyle(.secondary)
                }
                NavigationLink {
                    HealthPastVisitDraftEditor(
                        initialDraft: draft,
                        defaultDay: today,
                        defaultFacility: fact.facility,
                        defaultDoctor: fact.doctor,
                        onSave: applyDraftVisit,
                        onRemove: removeDraftVisit
                    )
                } label: {
                    Label("Изменить прошедший визит", systemImage: "pencil")
                }
                Button(role: .destructive) {
                    removeDraftVisit()
                } label: {
                    Label("Убрать визит", systemImage: "trash")
                }
            } else {
                let candidates = visitCandidates(in: projection)
                NavigationLink {
                    HealthVisitPicker(
                        visits: occurredVisits(in: projection),
                        suggested: Set(candidates.map(\.id)),
                        selection: $fact.visitID,
                        onSelect: selectVisit
                    )
                } label: {
                    Label(
                        candidates.isEmpty ? "Связать с визитом" : "Выбрать визит (\(candidates.count))",
                        systemImage: "calendar.badge.plus"
                    )
                }
                NavigationLink {
                    HealthPastVisitDraftEditor(
                        initialDraft: nil,
                        defaultDay: today,
                        defaultFacility: fact.facility,
                        defaultDoctor: fact.doctor,
                        defaultTitle: fact.items.first?.title ?? "Визит",
                        onSave: applyDraftVisit
                    )
                } label: {
                    Label("Добавить прошедший визит", systemImage: "plus")
                }
            }
        }
    }

    private func linkedVisit(in projection: HealthProjection) -> HealthRecord? {
        fact.visitID.flatMap { id in projection.visits.first { $0.id == id } }
    }

    private func occurredVisits(in projection: HealthProjection) -> [HealthRecord] {
        projection.visits.filter { record in
            record.healthLinkedVisit.map(\.healthOccurred) == true
        }
    }

    /// Visits that already happened and contain every selected plan item; empty while editing a saved fact.
    private func visitCandidates(in projection: HealthProjection) -> [HealthRecord] {
        guard record == nil, !fact.items.isEmpty,
              fact.visitID == nil || fact.visitID == draftVisit?.id,
              let first = fact.items.first
        else { return [] }
        let keys = Set(fact.items.map(\.referenceKey))

        return HealthVisitLinking.eligibleVisits(for: first, in: projection).filter { record in
            guard let visit = record.healthLinkedVisit else { return false }

            return keys.allSatisfy { key in
                visit.items.contains { $0.key == key || $0.referenceKey == key }
            }
        }
    }

    private func selectVisit(_ record: HealthRecord?) {
        draftVisit = nil
        fact.visitID = record?.id
        if record == nil {
            resetVisitPrefillsForNewRecord()
        }
        HealthVisitLinking.applyVisit(
            record.flatMap(HealthVisitLinking.defaults(for:)),
            to: &fact,
            dateIsManual: dateIsManual, facilityIsManual: facilityIsManual, doctorIsManual: doctorIsManual
        )
    }

    private func resetVisitPrefillsForNewRecord() {
        guard record == nil else { return }
        if !dateIsManual {
            fact.day = CivilDay(date: Date(), timeZone: .current)
        }
        if !facilityIsManual {
            fact.facility = fact.items.first?.facility
        }
        if !doctorIsManual {
            fact.doctor = nil
        }
    }

    private func applyDraftVisit(_ draft: HealthPastVisitDraft) {
        draftVisit = draft
        fact.visitID = draft.id
        HealthVisitLinking.applyVisit(
            HealthVisitLinking.FactDefaults(day: draft.day, facility: draft.facility, doctor: draft.doctor),
            to: &fact,
            dateIsManual: dateIsManual, facilityIsManual: facilityIsManual, doctorIsManual: doctorIsManual
        )
    }

    private func removeDraftVisit() {
        draftVisit = nil
        fact.visitID = nil
        resetVisitPrefillsForNewRecord()
    }

    // MARK: - Saving

    private var cancelButton: some View {
        Button {
            if hasChanges {
                confirmsClose = true
            } else {
                healthDismissKeyboard()
                dismiss()
            }
        } label: {
            Image(systemName: "xmark")
        }
        .accessibilityLabel("Отмена")
        .accessibilityIdentifier("health.fact.cancel")
        .disabled(operation != nil)
        .confirmationDialog("Закрыть без сохранения?", isPresented: $confirmsClose, titleVisibility: .visible) {
            Button("Закрыть без сохранения", role: .destructive) {
                healthDismissKeyboard()
                dismiss()
            }
            Button("Остаться", role: .cancel) {}
        }
    }

    private var saveButton: some View {
        Button(action: save) {
            Image(systemName: "checkmark")
        }
        .accessibilityLabel("Сохранить")
        .accessibilityIdentifier("health.fact.save")
        .disabled(operation != nil || !canSave)
    }

    private var hasChanges: Bool {
        fact != initialFact || draftVisit != nil
    }

    private var canSave: Bool {
        resolvedTitle != nil && canConfirmOptionalDose
            && fact.day.healthPickerDate <= today.healthPickerDate
    }

    private var resolvedTitle: String? {
        if let title = fact.title.healthFieldValue {
            return title
        }
        if !fact.items.isEmpty {
            return uniqueTitles(fact.items)
        }
        guard fact.kind == .vaccine else { return nil }

        return fact.infections.joined(separator: ", ").healthFieldValue ?? fact.vaccine?.healthFieldValue
    }

    private func save() {
        guard let title = resolvedTitle, canSave else { return }
        var value = fact
        value.title = title
        value.quickMark = nil
        value.vaccineDose = structuredDose
        value.vaccine = value.vaccine?.healthFieldValue
        value.lot = value.lot?.healthFieldValue
        value.manufacturer = value.manufacturer?.healthFieldValue
        value.reaction = value.reaction?.healthFieldValue
        value.doctor = value.doctor?.healthFieldValue
        value.vaccinationStage = value.vaccinationStage?.healthFieldValue
        value.administeredDose = value.administeredDose?.healthFieldValue
        value.doseUnit = value.doseUnit?.healthFieldValue
        value.note = value.note?.healthFieldValue
        var seen = Set<String>()
        value.infections = value.infections.compactMap(\.healthFieldValue).filter { seen.insert($0).inserted }

        // A fact linked to calendar items stays a snapshot of them; the legacy `dose` stays untouched.
        if value.kind == .vaccine, !value.items.isEmpty {
            value.vaccinationStage = nil
            if followsPlanInfections {
                let infections = Self.planInfections(value.items)
                if !infections.isEmpty {
                    value.infections = infections
                }
            }
        }

        var updated = record ?? HealthRecord(babyID: baby.id, body: .fact(value))
        updated.body = .fact(value)

        var creating: [HealthRecord] = []
        if let draft = draftVisit, value.visitID == draft.id {
            creating.append(Self.draftVisitRecord(for: draft, fact: value, babyID: baby.id))
        }

        operation = Task {
            defer { operation = nil }
            do {
                if record == nil {
                    try await store.commit(creating: creating + [updated], updating: [], epoch: epoch)
                } else {
                    try await store.commit(creating: creating, updating: [updated], epoch: epoch)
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

    /// The quick past visit typed in the editor, stored atomically with the fact; all its items count as done.
    private static func draftVisitRecord(
        for draft: HealthPastVisitDraft, fact: HealthFact, babyID: UUID
    ) -> HealthRecord {
        var visit = MedicalVisit(
            title: draft.title,
            start: HealthPastVisitDraft.start(for: draft.day),
            durationMinutes: 30,
            doctor: fact.doctor ?? draft.doctor,
            facility: fact.facility ?? draft.facility,
            items: fact.items,
            status: .awaiting,
            actualDay: fact.day
        )
        visit.status = visit.confirmedStatus(
            completedItemKeys: Set(fact.items.filter { !$0.isReferenceOnly }.map(\.key))
        )

        return HealthRecord(id: draft.id, babyID: babyID, body: .visit(visit))
    }

    /// The only visit that already happened and contains every selected plan item.
    private static func autoLinkedVisit(
        for items: [HealthPlanItem], in projection: HealthProjection
    ) -> HealthRecord? {
        guard !items.isEmpty, let first = items.first else { return nil }
        let keys = Set(items.map(\.referenceKey))
        let candidates = HealthVisitLinking.eligibleVisits(for: first, in: projection).filter { record in
            guard let visit = record.healthLinkedVisit else { return false }

            return keys.allSatisfy { key in
                visit.items.contains { $0.key == key || $0.referenceKey == key }
            }
        }

        return candidates.count == 1 ? candidates[0] : nil
    }

    private static func planInfections(_ items: [HealthPlanItem]) -> [String] {
        var seen = Set<String>()

        return items.flatMap(\.infections).filter { seen.insert($0).inserted }
    }
}
