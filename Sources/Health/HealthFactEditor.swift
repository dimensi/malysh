import SwiftUI

struct HealthFactDraftSnapshot: Codable, Equatable, Sendable {
    let recordRevision: UUID?
    let creationID: UUID
    let fact: HealthFact
    let pastVisit: HealthPastVisitDraft?
    let titleIsAutomatic: Bool
    let dateIsManual: Bool
    let facilityIsManual: Bool
    let doctorIsManual: Bool
    let followsPlanInfections: Bool
}

struct HealthFactEditor: View {
    let store: HealthStore
    let baby: Baby
    @State private var originalItems: [HealthPlanItem]
    private let showsCancelButton: Bool
    @State private var startsWithChoice: Bool
    private let allowsVisitChanges: Bool
    private let onDraftSave: ((HealthRecord) -> Void)?
    @State private var draftContext: HealthDraftContext
    /// Plan keys and reference keys already closed by sibling drafts or selected items in the
    /// host outcome editor; offered plan choices exclude them so one item cannot be recorded twice.
    private let occupiedPlanKeys: Set<String>

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.healthDraftPresented) private var draftPresented
    @State private var record: HealthRecord?
    @State private var epoch: UUID
    @State private var fact: HealthFact
    @State private var initialFact: HealthFact
    @State private var showsForm: Bool
    @State private var titleIsAutomatic: Bool
    @State private var query = ""
    @State private var showsAllPlanChoices = false
    @State private var dateIsManual: Bool
    @State private var facilityIsManual: Bool
    @State private var doctorIsManual: Bool
    @State private var followsPlanInfections: Bool
    @State private var draftVisit: HealthPastVisitDraft?
    @State private var confirmsClose = false
    @State private var operation: Task<Void, Never>?
    @State private var error: String?

    @State private var creationID = UUID()
    @State private var didLoadDraft = false
    @State private var skipsDraft = false
    @State private var savedDraft: HealthFactDraftSnapshot?
    @State private var offersDraft = false
    @State private var dismissAfterRecoveryError = false
    @State private var draftReadFailed = false
    @State private var draftReadMessage: LocalizedStringKey = "Черновик недоступен. Повторите попытку или удалите его."
    @State private var draftDeleteFailed = false
    @State private var failedClosingDraft = false
    @State private var recoveryNotice = false
    @State private var recoveryMessage: LocalizedStringKey = "Связанный визит или доза больше недоступны. Проверьте данные перед сохранением."

    private var supportsDraft: Bool {
        onDraftSave == nil
    }

    private var canUpdateUI: Bool {
        !Task.isCancelled && store.canAccessEditor(babyID: baby.id, epoch: epoch)
    }

    private var draftSnapshot: HealthFactDraftSnapshot {
        HealthFactDraftSnapshot(
            recordRevision: record?.revision, creationID: creationID,
            fact: fact, pastVisit: draftVisit, titleIsAutomatic: titleIsAutomatic,
            dateIsManual: dateIsManual, facilityIsManual: facilityIsManual, doctorIsManual: doctorIsManual,
            followsPlanInfections: followsPlanInfections
        )
    }

    private var canRestoreDraft: Bool {
        guard let savedDraft, store.canAccessEditor(babyID: baby.id, epoch: epoch) else { return false }
        if let id = record?.id {
            return store.records.contains {
                $0.id == id && $0.babyID == baby.id && $0.revision == savedDraft.recordRevision
            }
        }
        return savedDraft.recordRevision == nil && !store.records.contains { $0.id == savedDraft.creationID }
    }

    private func queueDraft(_ value: HealthFactDraftSnapshot?) {
        guard didLoadDraft, supportsDraft, !skipsDraft else { return }
        store.queueEditorDraft(value, context: draftContext, creationID: record == nil ? creationID : nil,
                               babyID: baby.id, epoch: epoch)
    }

    private func clearRecoveryDraft(unknownCreation: Bool = false) async throws {
        guard supportsDraft, !skipsDraft else { return }
        let id = record == nil && !unknownCreation ? (savedDraft?.creationID ?? creationID) : nil
        try await store.removeEditorDraft(context: draftContext, creationID: id, babyID: baby.id, epoch: epoch)
    }

    private func loadRecoveryDraft() async {
        guard supportsDraft, store.isReady, !didLoadDraft, !skipsDraft else { return }
        do {
            let saved = try await store.readEditorDraft(
                HealthFactDraftSnapshot.self, context: draftContext, babyID: baby.id, epoch: epoch
            )
            guard !Task.isCancelled, store.epoch == epoch else { return }
            didLoadDraft = true
            if let saved, record == nil, store.records.contains(where: { $0.id == saved.creationID }) {
                store.queueEditorDraft(HealthFactDraftSnapshot?.none, context: draftContext,
                                       creationID: saved.creationID, babyID: baby.id, epoch: epoch)
                return
            }
            savedDraft = saved
            offersDraft = saved != nil
        } catch {
            guard !Task.isCancelled, store.epoch == epoch else { return }
            draftReadMessage = "Черновик недоступен. Повторите попытку или удалите его."
            draftReadFailed = true
        }
    }

    private func discardRecoveryDraft(close: Bool, afterReadFailure: Bool = false) {
        guard operation == nil else { return }
        operation = Task {
            defer { operation = nil }
            do {
                try await clearRecoveryDraft(unknownCreation: afterReadFailure)
                guard canUpdateUI else { return }
                savedDraft = nil
                didLoadDraft = !close
                if close {
                    healthDismissKeyboard()
                    dismiss()
                }
            } catch {
                guard canUpdateUI else { return }
                if afterReadFailure {
                    draftReadMessage = "Не удалось удалить черновик. Повторите попытку или закройте форму."
                    draftReadFailed = true
                } else {
                    failedClosingDraft = close
                    draftDeleteFailed = true
                }
            }
        }
    }

    private var draftMessage: LocalizedStringKey {
        canRestoreDraft
            ? "Есть незаконченные изменения этой формы. В медицинскую карту они ещё не записаны."
            : "Исходная запись изменилась. Этот черновик нельзя применить без риска перезаписи."
    }

    init(
        store: HealthStore, baby: Baby, kind: HealthKind, items: [HealthPlanItem],
        visitID: UUID? = nil, initialDay: CivilDay? = nil, showsCancelButton: Bool = true,
        allowsVisitChanges: Bool = true, occupiedPlanKeys: Set<String> = [],
        onDraftSave: ((HealthRecord) -> Void)? = nil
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
            fact.vaccine = HealthVaccineReference.productTitle(forOptionalDoseProductID: dose.productID)
        }
        self.init(
            store: store, baby: baby, fact: fact, record: nil, initialDay: initialDay,
            showsCancelButton: showsCancelButton, allowsVisitChanges: allowsVisitChanges,
            occupiedPlanKeys: occupiedPlanKeys, onDraftSave: onDraftSave, entryVisitID: visitID
        )
    }

    init(
        store: HealthStore, baby: Baby, fact: HealthFact, record: HealthRecord?, initialDay: CivilDay? = nil,
        showsCancelButton: Bool = true, allowsVisitChanges: Bool = true,
        occupiedPlanKeys: Set<String> = [],
        onDraftSave: ((HealthRecord) -> Void)? = nil, entryVisitID: UUID? = nil
    ) {
        self.store = store
        self.baby = baby
        _originalItems = State(initialValue: fact.items)
        self.showsCancelButton = showsCancelButton
        self.allowsVisitChanges = allowsVisitChanges
        self.onDraftSave = onDraftSave
        _draftContext = State(initialValue: .fact(
            kind: fact.kind, recordID: record?.id, items: fact.items, visitID: entryVisitID,
            manualDose: record == nil && fact.items.isEmpty ? fact.vaccineDose : nil
        ))
        self.occupiedPlanKeys = occupiedPlanKeys
        let startsWithChoice = fact.kind == .vaccine && record == nil && fact.items.isEmpty
            && fact.vaccineDose == nil && fact.title.healthFieldValue == nil
            && fact.vaccine?.healthFieldValue == nil && fact.infections.isEmpty
        _startsWithChoice = State(initialValue: startsWithChoice)
        _record = State(initialValue: record)
        _epoch = State(initialValue: store.epoch)
        _fact = State(initialValue: fact)
        _initialFact = State(initialValue: fact)
        _showsForm = State(initialValue: !startsWithChoice)
        _titleIsAutomatic = State(initialValue: HealthFactTitlePolicy.isAutomatic(fact))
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
        _followsPlanInfections = State(initialValue: Self.followsPlanInfections(fact: fact))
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

    private var navigationTitle: LocalizedStringKey {
        switch fact.kind {
        case .vaccine: "Прививка"
        case .doctor: "Осмотр"
        case .exam: "Обследование"
        }
    }

    private var factTitleFieldLabel: LocalizedStringKey {
        fact.kind == .vaccine ? "Название прививки" : "Название"
    }

    private var factTitleFieldPrompt: LocalizedStringKey {
        fact.kind == .vaccine ? "Например, прививка от ветряной оспы" : "Например, осмотр педиатра"
    }

    var body: some View {
        Group {
            if startsWithChoice {
                choiceScreen
                    .navigationDestination(isPresented: $showsForm) {
                        formScreen
                    }
            } else {
                formScreen
            }
        }
        .disabled(operation != nil)
        .interactiveDismissDisabled(hasChanges || operation != nil)
        .disabled(supportsDraft && !didLoadDraft)
        .task(id: store.isReady) {
            await loadRecoveryDraft()
        }
        .onChange(of: draftSnapshot) { _, snapshot in
            guard didLoadDraft, savedDraft == nil, operation == nil else { return }
            queueDraft(hasChanges ? snapshot : nil)
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase != .active, didLoadDraft, savedDraft == nil, operation == nil, hasChanges else { return }
            queueDraft(draftSnapshot)
        }
        .alert("Незаконченная форма", isPresented: $offersDraft) {
            if canRestoreDraft {
                Button("Продолжить заполнение") {
                    guard canRestoreDraft, let snapshot = savedDraft else {
                        dismissAfterRecoveryError = true
                        recoveryMessage = "Исходная запись изменилась. Этот черновик нельзя применить без риска перезаписи."
                        recoveryNotice = true
                        return
                    }
                    let linkValid = validVisitLink(snapshot.fact, pastVisit: snapshot.pastVisit)
                    let doseValid = canConfirmOptionalDose(snapshot.fact)
                    let stalePlanLinks = hasStalePlanLinks(snapshot.fact) || hasUnavailablePlanLinks(snapshot.fact)
                    fact = snapshot.fact
                    draftVisit = snapshot.pastVisit
                    if !linkValid, snapshot.pastVisit == nil {
                        fact.visitID = nil
                    }
                    showsForm = true
                    titleIsAutomatic = snapshot.titleIsAutomatic
                    dateIsManual = snapshot.dateIsManual
                    facilityIsManual = snapshot.facilityIsManual
                    doctorIsManual = snapshot.doctorIsManual
                    followsPlanInfections = snapshot.followsPlanInfections
                    creationID = snapshot.creationID
                    savedDraft = nil
                    if !linkValid || !doseValid || stalePlanLinks {
                        recoveryMessage = stalePlanLinks
                            ? "Некоторые связанные пункты недоступны или уже выполнены. Отвяжите их перед сохранением."
                            : "Связанный визит или доза больше недоступны. Проверьте данные перед сохранением."
                        recoveryNotice = true
                    }
                }
            }
            Button("Удалить черновик", role: .destructive) {
                discardRecoveryDraft(close: false)
            }
            Button("Закрыть форму", role: .cancel) { dismiss() }
        } message: {
            Text(draftMessage)
        }
        .alert("Черновик недоступен", isPresented: $draftReadFailed) {
            Button("Повторить") { Task { await loadRecoveryDraft() } }
            Button("Удалить черновик", role: .destructive) {
                discardRecoveryDraft(close: false, afterReadFailure: true)
            }
            Button("Продолжить без восстановления") {
                guard store.canAccessEditor(babyID: baby.id, epoch: epoch) else { dismiss(); return }
                skipsDraft = true
                didLoadDraft = true
            }
            Button("Закрыть форму", role: .cancel) { dismiss() }
        } message: {
            Text(draftReadMessage) + Text(" При продолжении без восстановления черновик в этом сеансе не сохраняется.")
        }
        .alert("Не удалось удалить черновик", isPresented: $draftDeleteFailed) {
            if failedClosingDraft {
                Button("Закрыть без удаления", role: .destructive) {
                    healthDismissKeyboard()
                    dismiss()
                }
                Button("Остаться", role: .cancel) {}
            } else {
                Button("OK", role: .cancel) {
                    if savedDraft != nil {
                        offersDraft = true
                    }
                }
            }
        } message: {
            if failedClosingDraft {
                Text("Можно остаться или закрыть форму. Несохранённые данные могут остаться в черновике.")
            } else {
                Text("Попробуйте снова. Изменения не удалены.")
            }
        }
        .alert("Восстановление черновика", isPresented: $recoveryNotice) {
            Button("OK", role: .cancel) {
                if dismissAfterRecoveryError {
                    dismiss()
                }
            }
        } message: {
            Text(recoveryMessage)
        }
        .onChange(of: store.epoch) { _, _ in dismiss() }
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
        let allPlanItems = standalonePlanItems(in: projection).filter { matches($0, query: trimmedQuery) }
        let previewPlan = trimmedQuery.isEmpty && !showsAllPlanChoices
            ? Array(allPlanItems.sorted { planPreviewDate($0) < planPreviewDate($1) }.prefix(4))
            : allPlanItems
        let planRows = visitItems + previewPlan.filter { item in
            !visitItems.contains { $0.referenceKey == item.referenceKey || $0.key == item.key }
        }
        let allInfections = catalog?.infectionNames ?? []
        let infections = trimmedQuery.isEmpty
            ? (catalog?.extraInfections.map(\.name) ?? [])
            : allInfections.filter {
                matches($0, query: trimmedQuery)
                    || matches(HealthLocalization.localizedInfection($0), query: trimmedQuery)
            }
        let drugs = trimmedQuery.isEmpty ? [] : HealthVaccineReference.drugs.filter { drug in
            drug.matches(query: trimmedQuery)
                || matches(HealthLocalization.localizedDrugName(drug.name), query: trimmedQuery)
                || (drug.manufacturer.map {
                    matches(HealthLocalization.localizedManufacturer($0), query: trimmedQuery)
                } ?? false)
                || drug.matchingInfections.contains {
                    matches($0, query: trimmedQuery)
                        || matches(HealthLocalization.localizedInfection($0), query: trimmedQuery)
                }
        }

        List {
            Section {
                if trimmedQuery.isEmpty {
                    Button {
                        beginCustomForm(nil)
                    } label: {
                        Label("Ввести своё название", systemImage: "plus")
                            .frame(minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
                    }
                    .accessibilityIdentifier("health.vaccine.custom")
                } else {
                    Button {
                        beginCustomForm(trimmedQuery)
                    } label: {
                        Label("Использовать «\(trimmedQuery)»", systemImage: "plus")
                            .frame(minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
                    }
                    .accessibilityIdentifier("health.vaccine.customQuery")
                }
                if hasChanges {
                    Button {
                        showsForm = true
                    } label: {
                        HStack(spacing: AppDesign.Spacing.row) {
                            Image(systemName: "arrow.uturn.left.circle")
                            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                                Text("Продолжить заполнение")
                                if let summary = draftSummary {
                                    Text(summary)
                                        .font(AppDesign.Typography.detail)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .frame(minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
                    }
                    .accessibilityIdentifier("health.vaccine.continueDraft")
                }
            }
            if !planRows.isEmpty {
                Section("Из плана") {
                    ForEach(planRows) { item in
                        choiceRow(item)
                    }
                    if trimmedQuery.isEmpty, allPlanItems.count > 4 {
                        if showsAllPlanChoices {
                            Button("Свернуть") { showsAllPlanChoices.toggle() }
                        } else {
                            Button("Показать все пункты плана (\(allPlanItems.count))") {
                                showsAllPlanChoices.toggle()
                            }
                        }
                    }
                }
            }
            if !drugs.isEmpty {
                Section("Препараты") {
                    ForEach(drugs) { drug in
                        Button {
                            beginDrugForm(drug)
                        } label: {
                            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                                Text(HealthLocalization.localizedDrugName(drug.name))
                                if let manufacturer = drug.manufacturer?.healthFieldValue {
                                    Text(HealthLocalization.localizedManufacturer(manufacturer))
                                        .font(AppDesign.Typography.detail)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .frame(minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
                        }
                        .accessibilityIdentifier("health.vaccine.drug.\(drug.id)")
                    }
                }
            }
            if !infections.isEmpty {
                Section(trimmedQuery.isEmpty
                    ? String(localized: "Другие прививки") : String(localized: "Инфекции"))
                {
                    ForEach(infections, id: \.self) { infection in
                        Button {
                            beginInfectionForm(infection)
                        } label: {
                            Text(HealthLocalization.localizedInfection(infection))
                                .frame(minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
                        }
                    }
                }
            }
            if !trimmedQuery.isEmpty, planRows.isEmpty, drugs.isEmpty, infections.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            choiceTopBar
        }
        .scrollDismissesKeyboard(.immediately)
        .onDisappear { healthDismissKeyboard() }
        .navigationTitle("Прививка")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showsCancelButton, !showsForm {
                ToolbarItem(placement: .cancellationAction) {
                    cancelButton
                }
            }
            if catalog != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        provenanceScreen
                    } label: {
                        Image(systemName: "info.circle")
                    }
                    .accessibilityLabel("Источники справочника")
                }
            }
        }
    }

    private var choiceTopBar: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
            Text("От чего прививка?")
                .font(.title3.bold())
                .padding(.horizontal, AppDesign.Spacing.actionInset)
            choiceSearchField
        }
        .padding(.top, AppDesign.Spacing.group)
        .background(AppDesign.Palette.groupedBackground)
    }

    private var choiceSearchField: some View {
        HStack(spacing: AppDesign.Spacing.group) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Найти прививку или препарат", text: $query)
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
        .padding(.bottom, AppDesign.Spacing.group)
    }

    private var provenanceScreen: some View {
        List {
            provenanceSection
        }
        .navigationTitle("Источники")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var provenanceSection: some View {
        Section("Источники справочника") {
            if let limitations = catalog?.limitations?.healthFieldValue {
                Text(HealthLocalization.localizedVaccineLimitations() ?? limitations)
                    .font(AppDesign.Typography.detail)
                    .foregroundStyle(.secondary)
            }
            ForEach(catalog?.sources ?? [], id: \.id) { source in
                if let url = URL(string: source.url) {
                    Link(destination: url) {
                        Text(HealthLocalization.localizedVaccineSource(source))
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
        if item.kind == .vaccine, item.vaccineDose != nil {
            return item.displayTitle
        }
        if item.kind == .vaccine, item.source != nil, !item.infections.isEmpty {
            return HealthLocalization.joinedInfections(item.displayInfections)
        }

        return item.displayTitle
    }

    private func choiceDetails(_ item: HealthPlanItem) -> String? {
        var parts: [String] = []
        if let dose = item.displayDose?.healthFieldValue {
            parts.append(dose)
        }
        if let recommended = item.recommended {
            parts.append(HealthDateFormatting.range(recommended, item.recommendedUntil))
        } else if let age = item.displayAge?.healthFieldValue {
            parts.append(age)
        }
        if let condition = item.displayCondition?.healthFieldValue {
            parts.append(condition)
        }

        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func matches(_ item: HealthPlanItem, query: String) -> Bool {
        [item.title, item.infections.joined(separator: ", "), item.age, item.dose, item.condition,
         item.displayTitle, HealthLocalization.joinedInfections(item.displayInfections), item.displayAge,
         item.displayDose,
         item.displayCondition]
            .compactMap(\.self)
            .contains { matches($0, query: query) }
    }

    /// An empty query matches everything: `localizedStandardContains("")` is false.
    private func matches(_ text: String, query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }

        return text.localizedStandardContains(trimmed)
    }

    private func planPreviewDate(_ item: HealthPlanItem) -> Date {
        let calendar = CivilDay.healthCalendar
        let today = CivilDay(date: Date(), timeZone: .current).healthDate ?? Date()
        let reference = calendar.startOfDay(for: today)
        guard let recommended = item.recommended?.healthDate else { return .distantFuture }
        let start = calendar.startOfDay(for: recommended)
        if let end = item.recommendedUntil?.healthDate {
            let endDay = calendar.startOfDay(for: end)
            if reference >= start, reference <= endDay {
                return reference
            }
            return min(start, endDay)
        }
        return start >= reference ? start : start.addingTimeInterval(0.1)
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
                && !occupiedPlanKeys.contains($0.key) && !occupiedPlanKeys.contains($0.referenceKey)
        }
    }

    private func standalonePlanItems(in projection: HealthProjection) -> [HealthPlanItem] {
        let excluded = Set(scopedVisitItems(in: projection).map(\.key))

        return projection.linkablePlanItems.filter {
            $0.kind == .vaccine && !excluded.contains($0.key) && !projection.completedKeys.contains($0.key)
                && projection.healthOptionalDoseIsActionable($0)
                && !occupiedPlanKeys.contains($0.key) && !occupiedPlanKeys.contains($0.referenceKey)
        }
    }

    private var draftSummary: String? {
        if let vaccine = fact.displayVaccine?.healthFieldValue, !fact.items.isEmpty {
            return "\(vaccine) · \(HealthPlanCount.label(fact.items.count))"
        }
        if fact.title.healthFieldValue != nil {
            return fact.displayTitle
        }
        if let vaccine = fact.displayVaccine?.healthFieldValue {
            return vaccine
        }
        if fact.infections.joined(separator: ", ").healthFieldValue != nil {
            return HealthLocalization.joinedInfections(fact.displayInfections)
        }
        return fact.items.first.map(itemTitle)
    }

    private func prepareForChoice() {
        let day = fact.day
        let facility = fact.facility
        let doctor = fact.doctor
        let visitID = fact.visitID
        fact = HealthFact(
            title: "", kind: .vaccine, day: day, items: [], visitID: visitID, facility: facility, doctor: doctor
        )
        titleIsAutomatic = true
        followsPlanInfections = false
        draftVisit = nil
    }

    private func beginItemForm(_ item: HealthPlanItem) {
        healthDismissKeyboard()
        let day = fact.day
        let facility = fact.facility
        let doctor = fact.doctor
        let visitID = fact.visitID
        prepareForChoice()
        fact.day = day
        fact.facility = facility
        fact.doctor = doctor
        fact.visitID = visitID
        fact.items = [item]
        fact.infections = Self.planInfections([item])
        if fact.kind == .vaccine {
            fact.title = ""
            if let dose = item.vaccineDose {
                fact.vaccine = HealthVaccineReference.productTitle(forOptionalDoseProductID: dose.productID)
                fact.dose = item.dose
            }
        } else {
            fact.title = item.title
        }
        titleIsAutomatic = true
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
        syncAutomaticTitle()
        showsForm = true
    }

    private func beginInfectionForm(_ infection: String) {
        healthDismissKeyboard()
        prepareForChoice()
        fact.infections = [infection]
        fact.title = ""
        titleIsAutomatic = true
        followsPlanInfections = false
        syncAutomaticTitle()
        showsForm = true
    }

    private func beginDrugForm(_ drug: HealthVaccineReferenceDrug) {
        healthDismissKeyboard()
        prepareForChoice()
        fact.vaccine = drug.name
        fact.title = ""
        titleIsAutomatic = true
        followsPlanInfections = false
        syncAutomaticTitle()
        showsForm = true
    }

    private func beginCustomForm(_ customTitle: String?) {
        healthDismissKeyboard()
        prepareForChoice()
        let value = customTitle?.healthFieldValue
        fact.title = value ?? ""
        titleIsAutomatic = value == nil
        query = ""
        followsPlanInfections = false
        showsForm = true
    }

    private func syncAutomaticTitle() {
        guard titleIsAutomatic else { return }
        fact.title = HealthFactTitlePolicy.automaticTitle(
            kind: fact.kind, items: fact.items, infections: fact.infections, vaccine: fact.vaccine
        ) ?? ""
    }

    private var titleBinding: Binding<String> {
        Binding {
            titleIsAutomatic ? fact.displayTitle : fact.title
        } set: { value in
            fact.title = value
            titleIsAutomatic = value.healthFieldValue == nil
        }
    }

    // MARK: - Common form

    @ViewBuilder
    private var formScreen: some View {
        let projection = projection
        let linkedVisit = linkedVisit(in: projection)
        Form {
            headerSection
            detailsSection
            placeSection
            planSection(projection)
            visitSection(projection, linkedVisit: linkedVisit)
            additionalSection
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
            if showsCancelButton, !startsWithChoice {
                ToolbarItem(placement: .cancellationAction) {
                    cancelButton
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                saveButton
            }
        }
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
                    label: factTitleFieldLabel,
                    text: titleBinding,
                    prompt: factTitleFieldPrompt,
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
                let displayed = HealthLocalization.confirmedInfections(
                    infections, items: fact.items, bundle: .main
                )
                return HealthLocalization.joinedInfections(displayed)
            }
        }

        return uniqueDisplayTitles(fact.items)
    }

    private var contextSubtitle: String? {
        guard fact.kind == .vaccine else { return nil }
        var seen = Set<String>()
        let stages = fact.items.compactMap { item -> String? in
            guard let dose = item.dose?.healthFieldValue, seen.insert(dose).inserted else { return nil }
            return item.displayDose?.healthFieldValue
        }

        return stages.isEmpty ? nil : stages.joined(separator: " · ")
    }

    private func uniqueTitles(_ items: [HealthPlanItem]) -> String? {
        var seen = Set<String>()
        let titles = items.map(\.title).filter { seen.insert($0).inserted }

        return titles.isEmpty ? nil : titles.joined(separator: " · ")
    }

    private func uniqueDisplayTitles(_ items: [HealthPlanItem]) -> String? {
        var seen = Set<String>()
        let titles = items.filter { seen.insert($0.title).inserted }.map(\.displayTitle)

        return titles.isEmpty ? nil : titles.joined(separator: " · ")
    }

    private var detailsSection: some View {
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

            if fact.kind == .vaccine {
                vaccineFields
            }
        } footer: {
            if structuredDose != nil {
                Text(
                    "Проверьте препарат и фактическую дату. Если сведения отличаются, отвяжите дозу от курса и сохраните запись вручную."
                )
                .font(AppDesign.Typography.detail)
                .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var vaccineFields: some View {
        if structuredDose != nil {
            LabeledContent(
                "Инфекции",
                value: HealthLocalization.joinedInfections(fact.displayInfections)
            )
            LabeledContent("Препарат", value: fact.displayVaccine ?? "")
            LabeledContent("Доза", value: displayedStructuredDose ?? "")
            Button("Отвязать дозу от курса") {
                detachStructuredDose()
            }
        } else {
            if fact.items.isEmpty {
                HealthSelectionRow(
                    label: "Инфекция",
                    value: HealthLocalization.joinedInfections(fact.displayInfections),
                    placeholder: "Выбрать"
                ) {
                    infectionPicker
                }
            }
            HealthSelectionRow(
                label: "Препарат",
                value: fact.displayVaccine ?? "",
                placeholder: "Выбрать"
            ) {
                vaccinePicker
            }
            HealthInputField(
                label: "Серия препарата",
                text: $fact.lot.healthOptionalText(),
                autocapitalization: .characters,
                autocorrectionDisabled: true,
                accessibilityIdentifier: "health.fact.lot"
            )
            administeredDoseRow
        }
        if let mismatched = mismatchedVaccineInfections {
            let names = HealthLocalization.joinedInfections(
                HealthLocalization.displayedInfections(mismatched, for: fact, bundle: .main)
            )
            Label(
                String(localized: "Препарат не защищает от: \(names). Проверьте выбор препарата."),
                systemImage: "exclamationmark.triangle"
            )
            .font(AppDesign.Typography.detail)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("health.fact.vaccineMismatch")
        }

        if record != nil, structuredDose == nil, let legacy = fact.dose?.healthFieldValue {
            Text("Сохранённое значение из старой записи: \(fact.displayDose ?? legacy)")
                .font(AppDesign.Typography.detail)
                .foregroundStyle(.secondary)
        }
        if fact.items.isEmpty, structuredDose == nil {
            HealthSelectionRow(
                label: "Этап вакцинации",
                value: fact.displayVaccinationStage ?? "",
                placeholder: "Выбрать"
            ) {
                stagePicker
            }
        }
    }

    private var administeredDoseRow: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
            Text("Введённая доза")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            HStack(spacing: AppDesign.Spacing.group) {
                TextField(
                    "Введённая доза",
                    text: $fact.administeredDose.healthOptionalText(),
                    prompt: Text("Значение").foregroundStyle(.secondary)
                )
                .keyboardType(.decimalPad)
                .accessibilityLabel("Введённая доза")
                .accessibilityIdentifier("health.fact.administeredDose")

                Divider()
                    .frame(height: 22)

                Menu {
                    Button("Не выбрано") { fact.doseUnit = nil }
                    ForEach(doseUnitChoices, id: \.self) { unit in
                        let displayed = HealthLocalization.localizedDoseUnit(unit)
                        Button {
                            fact.doseUnit = unit
                        } label: {
                            if fact.doseUnit == unit {
                                Label(displayed, systemImage: "checkmark")
                            } else {
                                Text(displayed)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 2) {
                        Text(fact.doseUnit.map { HealthLocalization.localizedDoseUnit($0) }
                            ?? HealthLocalization.localizedDoseUnit("Ед."))
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .frame(minHeight: AppDesign.Metrics.minimumTouch)
                }
                .buttonStyle(.plain)
                .foregroundStyle(AppDesign.Palette.accent)
                .accessibilityLabel("Единица измерения")
                .accessibilityValue(Text(fact.doseUnit.map { HealthLocalization.localizedDoseUnit($0) }
                        ?? String(localized: "Не выбрано")))
                .accessibilityIdentifier("health.fact.doseUnit")
            }
        }
    }

    private var doseUnitChoices: [String] {
        var seen = Set<String>()
        let recent = HealthFactRecentValues.doseUnits(store: store, babyID: baby.id).map(\.value)
        let values = (catalog?.doseUnits ?? []) + recent + (fact.doseUnit.map { [$0] } ?? [])

        return values.compactMap(\.healthFieldValue).filter { seen.insert($0).inserted }
    }

    private var dayBinding: Binding<Date> {
        Binding {
            fact.day.healthPickerDate
        } set: { date in
            let oldDay = fact.day
            dateIsManual = true
            fact.day.healthPickerDate = date
            if let draft = draftVisit, draft.day == oldDay {
                draftVisit?.day = fact.day
            }
        }
    }

    private var infectionPicker: some View {
        let known = (catalog?.infectionNames ?? []).map {
            HealthValueItem(value: $0, displayValue: HealthLocalization.localizedInfection($0))
        }
        let recent = HealthFactRecentValues.infections(store: store, babyID: baby.id).map {
            HealthValueItem(
                value: $0.value, detail: $0.detail, searchTerms: $0.searchTerms,
                displayValue: HealthLocalization.localizedInfection($0.value)
            )
        }

        return HealthValuePicker(
            title: "Инфекция",
            searchPrompt: "Поиск инфекции",
            knownTitle: "Известные инфекции",
            known: known,
            recent: recent,
            selection: Binding(
                get: { fact.infections.first },
                set: { value in
                    followsPlanInfections = false
                    fact.infections = value.map { [$0] } ?? []
                    syncAutomaticTitle()
                }
            )
        )
    }

    private var vaccineContextInfections: [String] {
        let plan = Self.planInfections(fact.items)

        return plan.isEmpty ? fact.infections : plan
    }

    /// Infections of the current selection that the known drug composition does not cover;
    /// nil when the drug is unknown, the selection is empty or everything matches.
    private var mismatchedVaccineInfections: [String]? {
        guard fact.kind == .vaccine else { return nil }
        let uncovered = HealthVaccineReference.uncoveredInfections(
            vaccineContextInfections, ofDrug: fact.vaccine
        )

        return uncovered.isEmpty ? nil : uncovered
    }

    static func localizedDrugItem(_ item: HealthValueItem, bundle: Bundle = .main) -> HealthValueItem {
        HealthValueItem(
            value: item.value,
            detail: item.detail.map { HealthLocalization.localizedManufacturer($0, bundle: bundle) },
            searchTerms: item.searchTerms,
            displayValue: HealthLocalization.localizedDrugName(item.value, bundle: bundle)
        )
    }

    static func recentDrugItem(_ item: HealthValueItem, bundle: Bundle = .main) -> HealthValueItem {
        guard let drug = HealthVaccineReference.drug(named: item.value) else { return item }
        return localizedDrugItem(drug.valueItem, bundle: bundle)
    }

    private var vaccinePicker: some View {
        let context = HealthVaccineReference.drugs(matchingInfections: vaccineContextInfections)
            .map { Self.localizedDrugItem($0.valueItem) }
        let known = HealthVaccineReference.drugs.map { Self.localizedDrugItem($0.valueItem) }
        let recent = HealthFactRecentValues.vaccineItems(store: store, babyID: baby.id).map {
            Self.recentDrugItem($0)
        }

        return HealthValuePicker(
            title: "Препарат",
            searchPrompt: "Поиск препарата",
            knownTitle: "Все препараты",
            matchingTitle: context.isEmpty ? nil : "Соответствуют выбранной инфекции",
            matching: context,
            recentTitle: "Ранее использованные",
            known: known,
            recent: recent,
            selection: Binding(
                get: { fact.vaccine },
                set: { value in
                    fact.vaccine = value
                    syncAutomaticTitle()
                }
            )
        )
    }

    private var stagePicker: some View {
        let known = (catalog?.stages ?? []).map {
            HealthValueItem(value: $0, displayValue: HealthLocalization.localizedStage($0))
        }
        let recent = HealthFactRecentValues.vaccinationStages(store: store, babyID: baby.id).map {
            HealthValueItem(
                value: $0.value, detail: $0.detail, searchTerms: $0.searchTerms,
                displayValue: HealthLocalization.localizedStage($0.value)
            )
        }

        return HealthValuePicker(
            title: "Этап вакцинации",
            knownTitle: "Этапы вакцинации",
            known: known,
            recent: recent,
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
            let previous = fact.facility
            facilityIsManual = true
            selection.wrappedValue = record
            // A deliberate clear must not resurrect from the visit draft at save; the draft
            // mirrors the shared value until it is edited on its own screen.
            if let draft = draftVisit, draft.facility == previous {
                draftVisit?.facility = fact.facility
            }
        })
    }

    private var doctorPicker: some View {
        let suggestions = HealthDoctorSuggestions.items(store: store, babyID: baby.id, clinicID: fact.facility?.id)

        return HealthValuePicker(
            title: "Врач",
            searchPrompt: "Поиск врача",
            manualSearchHint: "Введите имя или фамилию врача, затем выберите «Использовать …».",
            knownTitle: "Из истории",
            recentTitle: "Из истории",
            known: suggestions,
            recent: [],
            selection: Binding(
                get: { fact.doctor },
                set: { doctor in
                    let previous = fact.doctor
                    doctorIsManual = true
                    fact.doctor = doctor
                    // The draft mirrors the shared doctor until it is edited on its own screen;
                    // clearing the fact value must clear it for the saved visit too.
                    if let draft = draftVisit, draft.doctor == previous {
                        draftVisit?.doctor = doctor
                    }
                }
            )
        )
    }

    private var additionalSection: some View {
        Section {
            if fact.kind == .vaccine {
                HealthInputField(
                    label: "Производитель",
                    text: $fact.manufacturer.healthOptionalText(),
                    prompt: "Необязательно",
                    accessibilityIdentifier: "health.fact.manufacturer"
                )
                HealthInputField(
                    label: "Реакция",
                    text: $fact.reaction.healthOptionalText(),
                    prompt: "Необязательно",
                    axis: .vertical,
                    accessibilityIdentifier: "health.fact.reaction"
                )
            }
            HealthInlineNotesField(text: $fact.note, accessibilityIdentifier: "health.fact.note")
        }
    }

    private func planSection(_ projection: HealthProjection) -> some View {
        let choices = planChoices(in: projection)
        let drug = fact.kind == .vaccine ? HealthVaccineReference.drug(named: fact.vaccine) : nil
        let displayContext = drug.map { HealthLocalization.localizedDrugName($0.name) }
        let suggested = suggestedPlanKeys(drug: drug, projection: projection, choices: choices)
        let selectedKeys = Set(fact.items.map(\.referenceKey))
        let openSuggestions = suggested.subtracting(selectedKeys)
        let initialSuggested = fact.items + choices.filter {
            suggested.contains($0.referenceKey) && !selectedKeys.contains($0.referenceKey)
        }

        return Section {
            if fact.items.isEmpty {
                NavigationLink {
                    planPicker(
                        title: "Связать с планом", choices: choices, initial: fact.items,
                        suggested: suggested, context: displayContext
                    )
                } label: {
                    Label("Связать с планом", systemImage: "plus")
                        .frame(minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
                }
                .accessibilityIdentifier("health.fact.planLink")
            } else if fact.items.count == 1, let item = fact.items.first {
                HealthSelectionRow(label: "По плану", value: planLinkTitle(item)) {
                    planPicker(
                        title: "Связанные пункты", choices: choices, initial: fact.items,
                        suggested: suggested, context: displayContext
                    )
                }
                .accessibilityIdentifier("health.fact.planLink")
            } else {
                HealthSelectionRow(label: "По плану", value: HealthPlanCount.label(fact.items.count)) {
                    planPicker(
                        title: "Связанные пункты", choices: choices, initial: fact.items,
                        suggested: suggested, context: displayContext
                    )
                }
                .accessibilityIdentifier("health.fact.planLink")
            }
            if !openSuggestions.isEmpty, drug != nil {
                NavigationLink {
                    planPicker(
                        title: "Подходящие пункты плана", choices: choices, initial: initialSuggested,
                        suggested: suggested, context: displayContext
                    )
                } label: {
                    Label("Подходящие пункты плана · \(openSuggestions.count)", systemImage: "link")
                        .frame(minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
                }
                .accessibilityIdentifier("health.fact.planSuggestions")
            }
        } footer: {
            if let drug, !drug.infections.isEmpty {
                let components = HealthLocalization.joinedInfections(
                    drug.infections.map { HealthLocalization.localizedInfection($0) }
                )
                Text("В справочнике указаны компоненты: \(components)")
                    .font(AppDesign.Typography.detail)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func planPicker(
        title: LocalizedStringKey, choices: [HealthPlanItem], initial: [HealthPlanItem],
        suggested: Set<String>, context: String?
    ) -> some View {
        HealthPlanLinkPicker(
            title: title,
            choices: choices,
            initialSelection: initial,
            key: { $0.referenceKey },
            showsKindGroups: fact.kind != .vaccine,
            contextTitle: context,
            suggestedKeys: suggested,
            onConfirm: applyPlanSelection
        )
    }

    private func planLinkTitle(_ item: HealthPlanItem) -> String {
        if item.kind == .vaccine, item.vaccineDose != nil {
            return item.displayTitle
        }
        if item.kind == .vaccine, item.source != nil, !item.infections.isEmpty {
            return HealthLocalization.joinedInfections(item.displayInfections)
        }

        return item.displayTitle
    }

    private func planChoices(in projection: HealthProjection) -> [HealthPlanItem] {
        let visit = linkedVisit(in: projection)?.healthLinkedVisit
        // Keys the edited record itself closed stay offerable, so an accidental unlink can be
        // undone before saving; items completed by other records stay hidden.
        let completed = projection.completedKeys(excluding: record?.id)
        var seen = Set<String>()
        var result: [HealthPlanItem] = []
        for item in fact.items where seen.insert(item.referenceKey).inserted {
            result.append(item)
        }
        let options = projection.linkablePlanItems + (visit?.items ?? []) + originalItems
        for option in options {
            let ref = option.referenceKey
            guard !seen.contains(ref), structuredDose == nil, option.kind == fact.kind,
                  !occupiedPlanKeys.contains(option.key), !occupiedPlanKeys.contains(ref)
            else { continue }
            if option.vaccineDose != nil,
               !projection.healthOptionalDoseIsActionable(option, excludingCompletedBy: record?.id)
            {
                continue
            }
            if !option.isReferenceOnly, completed.contains(option.key) {
                continue
            }
            seen.insert(ref)
            result.append(option)
        }

        return result
    }

    private func suggestedPlanKeys(
        drug: HealthVaccineReferenceDrug?, projection: HealthProjection, choices: [HealthPlanItem]
    ) -> Set<String> {
        guard let drug else { return [] }
        let unavailable = Set(projection.linkablePlanItems.filter { item in
            (item.vaccineDose != nil || item.key.hasPrefix("optional-vaccine:"))
                && !projection.healthOptionalDoseIsActionable(item)
        }.flatMap { [$0.key, $0.referenceKey] })

        return HealthVaccinePlanMatcher.suggestedKeys(
            drug: drug, candidates: choices, referenceDay: fact.day,
            completedKeys: projection.completedKeys(excluding: record?.id), unavailableOptionalKeys: unavailable
        )
    }

    private func applyPlanSelection(_ newItems: [HealthPlanItem]) {
        let projection = projection
        var seen = Set<String>()
        let deduped = newItems.filter { seen.insert($0.referenceKey).inserted }
        let oldStructured = fact.items.first { $0.vaccineDose != nil }

        if let doseItem = deduped.first(where: { $0.vaccineDose != nil }) {
            guard deduped.count == 1, let dose = doseItem.vaccineDose else { return }
            let wasSelected = fact.items.contains { $0.referenceKey == doseItem.referenceKey }
            if !wasSelected,
               !projection.healthOptionalDoseIsActionable(doseItem, excludingCompletedBy: record?.id)
            {
                return
            }
            let changed = fact.items.first?.referenceKey != doseItem.referenceKey || fact.items.count != 1
            fact.items = [doseItem]
            if changed {
                fact.vaccineDose = nil
                fact.vaccine = HealthVaccineReference.productTitle(forOptionalDoseProductID: dose.productID)
                fact.infections = doseItem.infections
                fact.dose = doseItem.dose
                followsPlanInfections = true
            }
        } else {
            // Unlinking removes only the plan link and the structured-dose identifier; the recorded
            // drug, infections and dose stay untouched, matching «Отвязать дозу от курса».
            let hadStructuredDose = oldStructured != nil
            fact.vaccineDose = nil
            fact.items = deduped
            if hadStructuredDose {
                followsPlanInfections = false
            }
            if followsPlanInfections {
                fact.infections = Self.planInfections(deduped)
            }
        }
        syncAutomaticTitle()
    }

    private var structuredDose: HealthVaccineDose? {
        fact.items.compactMap(\.vaccineDose).first ?? fact.vaccineDose
    }

    private var displayedStructuredDose: String? {
        if let dose = fact.dose?.healthFieldValue {
            if let item = fact.items.first(where: { $0.dose?.healthFieldValue == dose }),
               let displayed = item.displayDose?.healthFieldValue
            {
                return displayed
            }
            if let displayed = fact.displayDose?.healthFieldValue {
                return displayed
            }
            return dose
        }
        return fact.items.compactMap { $0.displayDose?.healthFieldValue }.first
    }

    private func detachStructuredDose() {
        fact.vaccineDose = nil
        fact.items.removeAll { $0.vaccineDose != nil }
        followsPlanInfections = false
        syncAutomaticTitle()
    }

    private var canConfirmOptionalDose: Bool {
        canConfirmOptionalDose(fact)
    }

    private func canConfirmOptionalDose(_ value: HealthFact) -> Bool {
        guard let dose = value.items.compactMap(\.vaccineDose).first ?? value.vaccineDose else { return true }
        let itemActionable = value.items.first.map {
            projection.healthOptionalDoseIsActionable($0, excludingCompletedBy: record?.id)
        } ?? true

        return HealthOptionalDosePolicy.canConfirm(HealthOptionalDoseConfirmation(
            dose: dose,
            items: value.items,
            hasRecord: record != nil,
            originalItems: originalItems,
            vaccine: value.vaccine,
            itemIsActionable: itemActionable,
            productTitle: HealthVaccineReference.productTitle(forOptionalDoseProductID: dose.productID)
        ))
    }

    private func hasStalePlanLinks(_ value: HealthFact) -> Bool {
        projection.hasStaleNewPlanLinks(
            value.items, existing: record == nil ? [] : originalItems, excluding: record?.id
        )
    }

    private func hasUnavailablePlanLinks(_ value: HealthFact) -> Bool {
        let current = projection
        let visitItems = current.visits.first {
            $0.id == value.visitID && $0.healthLinkedVisit?.healthOccurred == true
        }?.healthLinkedVisit?.items ?? []
        return current.hasUnavailableNewPlanLinks(
            value.items, existing: record == nil ? [] : originalItems, contextual: visitItems
        )
    }

    private func canCommit(_ value: HealthFact, pastVisit: HealthPastVisitDraft?) -> Bool {
        store.canAccessEditor(babyID: baby.id, epoch: epoch)
            && validVisitLink(value, pastVisit: pastVisit)
            && canConfirmOptionalDose(value)
            && !hasStalePlanLinks(value) && !hasUnavailablePlanLinks(value)
    }

    private func showSaveError(_ error: Error, value: HealthFact) {
        guard canUpdateUI else { return }
        self.error = hasStalePlanLinks(value) || hasUnavailablePlanLinks(value)
            ?
            String(
                localized: "Некоторые связанные пункты недоступны или уже выполнены. Отвяжите их перед сохранением."
            )
            : error.localizedDescription
    }

    private func finishSave() {
        if startsWithChoice {
            showsForm = false
        }
        dismiss()
    }

    @ViewBuilder
    private func visitSection(_ projection: HealthProjection, linkedVisit: HealthRecord?) -> some View {
        if !allowsVisitChanges {
            if let linkedVisit, let visit = linkedVisit.healthLinkedVisit {
                Section("Визит") {
                    LabeledContent("Визит", value: visit.displayTitle)
                }
            }
        } else {
            editableVisitSection(projection, linkedVisit: linkedVisit)
        }
    }

    private func editableVisitSection(_ projection: HealthProjection, linkedVisit: HealthRecord?) -> some View {
        Section("Визит") {
            if let linkedVisit, let visit = linkedVisit.healthLinkedVisit {
                HealthSelectionRow(label: "Визит", value: visit.displayTitle, placeholder: "Не выбран") {
                    HealthVisitPicker(
                        visits: occurredVisits(in: projection),
                        suggested: Set(visitCandidates(in: projection).map(\.id)),
                        selection: $fact.visitID,
                        onSelect: selectVisit
                    )
                }
            } else if let draft = draftVisit {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                    LabeledContent(
                        "Визит",
                        value: "\(draftVisitDisplayTitle(draft)) · \(HealthDateFormatting.day(draft.day))"
                    )

                    Text("Сохранится вместе с прививкой")
                        .font(AppDesign.Typography.detail)
                        .foregroundStyle(.secondary)
                }
                NavigationLink {
                    HealthPastVisitDraftEditor(
                        initialDraft: draft,
                        defaultDay: fact.day,
                        defaultFacility: fact.facility,
                        defaultDoctor: fact.doctor,
                        displayTitle: draftVisitDisplayTitle,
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
                        candidates.isEmpty
                            ? String(localized: "Связать с визитом")
                            : String(localized: "Выбрать визит (\(candidates.count))"),
                        systemImage: "calendar.badge.plus"
                    )
                }
                NavigationLink {
                    HealthPastVisitDraftEditor(
                        initialDraft: nil,
                        defaultDay: fact.day,
                        defaultFacility: fact.facility,
                        defaultDoctor: fact.doctor,
                        defaultTitle: fact.items.first?.title ?? "Визит",
                        displayTitle: draftVisitDisplayTitle,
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

    private func validVisitLink(_ value: HealthFact, pastVisit: HealthPastVisitDraft?) -> Bool {
        if let pastVisit {
            return value.visitID == pastVisit.id && !store.records.contains { $0.id == pastVisit.id }
        }
        guard let id = value.visitID else { return true }
        if record != nil, initialFact.visitID == id {
            return true
        }
        return projection.visits.contains {
            $0.id == id && $0.babyID == baby.id && $0.healthLinkedVisit?.healthOccurred == true
        }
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

    private func draftVisitDisplayTitle(_ draft: HealthPastVisitDraft) -> String {
        draft.titleIsAutomatic == true ? draftVisitDisplayTitle(draft.title) : draft.title
    }

    private func draftVisitDisplayTitle(_ title: String) -> String {
        if let item = fact.items.first(where: { $0.title == title }) {
            return item.displayTitle
        }
        if title == "Визит" {
            return String(localized: "Визит")
        }
        return title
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
                discardRecoveryDraft(close: true)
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
        value.titleIsAutomatic = titleIsAutomatic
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

        var updated = record ?? HealthRecord(id: creationID, babyID: baby.id, body: .fact(value))
        updated.body = .fact(value)

        if let onDraftSave {
            onDraftSave(updated)
            return
        }

        let acceptedVisit = draftVisit
        var creating: [HealthRecord] = []
        if let draft = acceptedVisit, value.visitID == draft.id {
            creating.append(Self.draftVisitRecord(for: draft, fact: value, babyID: baby.id))
        }

        let checkpoint = supportsDraft && !skipsDraft ? store.queueEditorDraft(
            draftSnapshot, context: draftContext, creationID: record == nil ? creationID : nil,
            babyID: baby.id, epoch: epoch
        ) : nil
        let validatedValue = value
        operation = Task {
            defer { operation = nil }
            do {
                await checkpoint?.value
                try Task.checkCancellation()
                let validate: @MainActor @Sendable () -> Bool = {
                    canCommit(validatedValue, pastVisit: acceptedVisit)
                }
                if record == nil {
                    try await store.commit(creating: creating + [updated], updating: [], epoch: epoch,
                                           validating: validate)
                } else {
                    try await store.commit(creating: creating, updating: [updated], epoch: epoch, validating: validate)
                }
                didLoadDraft = false
                try? await clearRecoveryDraft()
                guard canUpdateUI else { return }
                finishSave()
            } catch is CancellationError {
                return
            } catch {
                showSaveError(error, value: validatedValue)
            }
        }
    }

    /// The quick past visit typed in the editor, stored atomically with the fact; all its items count as done.
    static func draftVisitRecord(
        for draft: HealthPastVisitDraft, fact: HealthFact, babyID: UUID
    ) -> HealthRecord {
        let timeZone = TimeZone.current
        var visit = MedicalVisit(
            title: draft.title,
            start: HealthPastVisitDraft.start(for: draft.day, timeZone: timeZone),
            durationMinutes: 30,
            timeZoneID: timeZone.identifier,
            doctor: fact.doctor ?? draft.doctor,
            facility: fact.facility ?? draft.facility,
            items: fact.items,
            status: .awaiting,
            actualDay: draft.day,
            titleIsAutomatic: draft.titleIsAutomatic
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

    /// A fact follows plan infections while its recorded infections still mirror the linked items.
    /// A saved record whose infections diverged keeps them manual, so changing links leaves its
    /// custom value untouched; a new fact and mirrored records resync on every link change.
    static func followsPlanInfections(fact: HealthFact) -> Bool {
        fact.kind == .vaccine && !fact.items.isEmpty
            && Set(fact.infections) == Set(planInfections(fact.items))
    }
}
