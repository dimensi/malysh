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
    @State private var initialDay: Date
    @State private var selected: Set<String> = []
    @State private var drafts: [UUID: HealthRecord] = [:]
    /// IDs that were present in the store when their draft was staged. They stay updates even if
    /// the record disappears later; a vanished update must fail the whole package, not resurrect.
    @State private var stagedAsUpdates: Set<UUID> = []
    @State private var activeEditor: EditorRoute?
    @State private var confirmsClose = false
    @State private var confirmsEmptySave = false
    @State private var operation: Task<Void, Never>?
    @State private var error: String?

    private struct EditorRoute {
        let id: String
        let record: HealthRecord?
        let fact: HealthFact?
        let kind: HealthKind?
        let items: [HealthPlanItem]
    }

    init(store: HealthStore, baby: Baby, record: HealthRecord, visit: MedicalVisit) {
        self.store = store
        self.baby = baby
        _record = State(initialValue: record)
        _visit = State(initialValue: visit)
        _epoch = State(initialValue: store.epoch)
        let visitZone = TimeZone(identifier: visit.timeZoneID) ?? .current
        let scheduledDay = CivilDay(date: visit.start, timeZone: visitZone)
        let today = Self.today(in: visitZone)
        let initialDay = min(visit.actualDay?.healthDate ?? scheduledDay.healthDate ?? today, today)
        _day = State(initialValue: initialDay)
        _initialDay = State(initialValue: initialDay)
    }

    private var projection: HealthProjection {
        HealthProjection(baby: baby, records: store.records)
    }

    private var today: Date {
        Self.today(in: TimeZone(identifier: visit.timeZoneID) ?? .current)
    }

    private var outcomeDay: CivilDay {
        CivilDay(date: day, timeZone: CivilDay.healthCalendar.timeZone)
    }

    private var hasChanges: Bool {
        day != initialDay || !selected.isEmpty || !drafts.isEmpty
    }

    private static func today(in timeZone: TimeZone) -> Date {
        let now = Date()

        return CivilDay(date: now, timeZone: timeZone).healthDate ?? now
    }

    var body: some View {
        let projection = projection
        Form {
            Section {
                DatePicker("Дата посещения", selection: dayBinding, in: ...today, displayedComponents: .date)
                    .environment(\.calendar, CivilDay.healthCalendar)
                    .environment(\.timeZone, CivilDay.healthCalendar.timeZone)
            }
            examsSection(projection)
            vaccineSection(projection)
        }
        .disabled(operation != nil)
        .navigationTitle("Результат визита")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: editorPresented) {
            if let route = activeEditor {
                editorDestination(route)
            }
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button {
                    if hasChanges {
                        confirmsClose = true
                    } else {
                        dismiss()
                    }
                } label: {
                    Image(systemName: "xmark")
                }
                .accessibilityLabel("Отмена")
                .disabled(operation != nil)
                .confirmationDialog("Закрыть без сохранения?", isPresented: $confirmsClose, titleVisibility: .visible) {
                    Button("Закрыть без сохранения", role: .destructive) { dismiss() }
                    Button("Остаться", role: .cancel) {}
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    requestSave()
                } label: {
                    Image(systemName: "checkmark")
                }
                .accessibilityLabel("Сохранить")
                .disabled(operation != nil)
                .alert("Сохранить результат без отмеченных процедур?", isPresented: $confirmsEmptySave) {
                    Button("Сохранить") { save() }
                    Button("Отмена", role: .cancel) {}
                } message: {
                    Text("Визит будет отмечен как состоявшийся; выполненные процедуры не отмечены.")
                }
            }
        }
        .interactiveDismissDisabled(hasChanges || operation != nil)
        .onAppear { draftPresented.wrappedValue = true }
        .onDisappear {
            operation?.cancel()
            if activeEditor == nil {
                draftPresented.wrappedValue = false
            }
        }
        .onChange(of: store.records) { _, _ in
            selected.subtract(projection.completedKeys)
        }
        .onChange(of: store.epoch) { _, _ in dismiss() }
        .healthVisitError($error)
    }

    // MARK: - Child editors

    private var editorPresented: Binding<Bool> {
        Binding {
            activeEditor != nil
        } set: { presented in
            if !presented {
                activeEditor = nil
            }
        }
    }

    @ViewBuilder
    private func editorDestination(_ route: EditorRoute) -> some View {
        let occupied = siblingOccupiedKeys(excluding: route.record?.id)
        if let fact = route.fact, let record = route.record {
            HealthFactEditor(
                store: store, baby: baby, fact: fact, record: record,
                showsCancelButton: false, allowsVisitChanges: false,
                occupiedPlanKeys: occupied,
                onDraftSave: { stageDraft($0) }
            )
        } else {
            HealthFactEditor(
                store: store, baby: baby, kind: route.kind ?? .vaccine, items: route.items,
                visitID: record.id, initialDay: outcomeDay,
                showsCancelButton: false, allowsVisitChanges: false,
                occupiedPlanKeys: occupied,
                onDraftSave: { stageDraft($0) }
            )
        }
    }

    /// Plan keys closed by other drafts or selected items of this outcome, excluding the editor
    /// being opened, so the nested picker cannot record one plan item twice.
    private func siblingOccupiedKeys(excluding recordID: UUID?) -> Set<String> {
        let projection = projection
        var keys = Set<String>()
        for entry in visitFacts(projection) where entry.record.id != recordID {
            for item in entry.fact.items where !item.isReferenceOnly {
                keys.insert(item.key)
                keys.insert(item.referenceKey)
            }
        }
        keys.formUnion(selected.subtracting(projection.completedKeys))

        return keys
    }

    private func stageDraft(_ drafted: HealthRecord) {
        let wasStored = store.records.contains { $0.id == drafted.id }
        if wasStored, let original = store.records.first(where: { $0.id == drafted.id }),
           original.body == drafted.body
        {
            drafts.removeValue(forKey: drafted.id)
            stagedAsUpdates.remove(drafted.id)
        } else {
            drafts[drafted.id] = drafted
            if wasStored {
                stagedAsUpdates.insert(drafted.id)
            }
        }
        activeEditor = nil
    }

    private func openExisting(_ record: HealthRecord) {
        guard let fact = record.healthFact else { return }
        activeEditor = EditorRoute(
            id: "existing-\(record.id.uuidString)",
            record: record,
            fact: fact,
            kind: nil,
            items: []
        )
    }

    private func openNew(kind: HealthKind, items: [HealthPlanItem], id: String) {
        activeEditor = EditorRoute(
            id: id,
            record: nil,
            fact: nil,
            kind: kind,
            items: items
        )
    }

    // MARK: - Exams

    @ViewBuilder
    private func examsSection(_ projection: HealthProjection) -> some View {
        let items = deduplicated(visit.items.filter { $0.kind != .vaccine && !$0.isReferenceOnly })
        if !items.isEmpty {
            Section("Осмотры") {
                ForEach(items) { item in
                    examRow(item, projection: projection)
                }
            }
        }
    }

    @ViewBuilder
    private func examRow(_ item: HealthPlanItem, projection: HealthProjection) -> some View {
        if let factEntry = factRecord(for: item, projection: projection) {
            editorButton(record: factEntry.record) {
                recordedRow(item.displayTitle)
            }
            .accessibilityIdentifier("health.outcome.item.\(item.key)")
        } else if projection.completedKeys.contains(item.key) {
            historyRow(item, projection: projection)
        } else {
            let isSelected = selected.contains(item.key)
            Button {
                if isSelected {
                    selected.remove(item.key)
                } else {
                    selected.insert(item.key)
                }
            } label: {
                HStack(spacing: AppDesign.Spacing.row) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                        .accessibilityHidden(true)

                    Text(item.displayTitle)
                        .foregroundStyle(.primary)
                }
                .frame(minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityValue(isSelected ? "Выбрано" : "Не выбрано")
            .accessibilityIdentifier("health.outcome.item.\(item.key)")
        }
    }

    // MARK: - Vaccinations

    private func vaccineSection(_ projection: HealthProjection) -> some View {
        let items = deduplicated(visit.items.filter { $0.kind == .vaccine })
        let extras = extraVaccineResults(projection)

        return Group {
            Section("Прививки") {
                ForEach(items) { item in
                    vaccineRow(item, projection: projection)
                }
                Button {
                    openNew(kind: .vaccine, items: [], id: "new-other-vaccine")
                } label: {
                    Label("Другая прививка", systemImage: "plus")
                        .frame(minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.primary)
                .accessibilityIdentifier("health.outcome.vaccine.other")
            }
            if !extras.isEmpty {
                Section("Другие прививки") {
                    ForEach(extras, id: \.record.id) { entry in
                        editorButton(record: entry.record) {
                            recordedRow(entry.fact.displayTitle)
                        }
                        .accessibilityIdentifier("health.outcome.vaccine.extra.\(entry.record.id.uuidString)")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func vaccineRow(_ item: HealthPlanItem, projection: HealthProjection) -> some View {
        if let factEntry = factRecord(for: item, projection: projection) {
            editorButton(record: factEntry.record) {
                recordedRow(vaccineRowTitle(item))
            }
            .accessibilityIdentifier("health.outcome.vaccine.\(item.key)")
        } else if !item.isReferenceOnly, projection.completedKeys.contains(item.key) {
            historyRow(item, projection: projection)
        } else if item.vaccineDose != nil, !projection.healthOptionalDoseIsActionable(item) {
            recordedRow(vaccineRowTitle(item), detail: "Доза больше не актуальна", iconColor: Color.secondary)
                .accessibilityIdentifier("health.outcome.vaccine.\(item.key)")
        } else {
            Button {
                openNew(kind: .vaccine, items: [item], id: "new-vaccine-\(item.key)")
            } label: {
                HStack(spacing: AppDesign.Spacing.row) {
                    Image(systemName: "plus.circle")
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                        Text("Записать прививку")

                        if let subtitle = vaccineRowSubtitle(item) {
                            Text(subtitle)
                                .font(AppDesign.Typography.detail)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            .accessibilityIdentifier("health.outcome.vaccine.\(item.key)")
        }
    }

    private func vaccineRowTitle(_ item: HealthPlanItem) -> String {
        if item.vaccineDose != nil {
            return item.displayTitle
        }

        return item.infections.isEmpty
            ? item.displayTitle : HealthLocalization.joinedInfections(item.displayInfections)
    }

    private func vaccineRowSubtitle(_ item: HealthPlanItem) -> String? {
        var parts: [String] = []
        if !item.infections.isEmpty {
            parts.append(item.displayTitle)
        }
        if let dose = item.displayDose?.healthFieldValue {
            parts.append(dose)
        }

        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: - Rows and effective facts

    private func editorButton(
        record: HealthRecord, @ViewBuilder label: () -> some View
    ) -> some View {
        Button {
            openExisting(record)
        } label: {
            label()
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
    }

    private func recordedRow(
        _ title: String, detail: LocalizedStringKey = "Записано", iconColor: Color = .accentColor
    ) -> some View {
        HStack(spacing: AppDesign.Spacing.row) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(iconColor)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                Text(title)

                Text(detail)
                    .font(AppDesign.Typography.detail)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// History mark; navigable when another saved fact covers the item so a wrong link can be corrected.
    @ViewBuilder
    private func historyRow(_ item: HealthPlanItem, projection: HealthProjection) -> some View {
        let title = item.kind == .vaccine ? vaccineRowTitle(item) : item.displayTitle
        if let historyRecord = historyFactRecord(for: item, projection: projection) {
            editorButton(record: historyRecord) {
                recordedRow(title, detail: "Есть в истории", iconColor: Color.secondary)
            }
        } else {
            recordedRow(title, detail: "Есть в истории", iconColor: Color.secondary)
        }
    }

    private func deduplicated(_ items: [HealthPlanItem]) -> [HealthPlanItem] {
        var seen = Set<String>()

        return items.filter { seen.insert($0.key).inserted }
    }

    private func effectiveRecord(_ record: HealthRecord) -> HealthRecord {
        drafts[record.id] ?? record
    }

    private func visitFacts(
        _ projection: HealthProjection
    ) -> [(record: HealthRecord, fact: HealthFact)] {
        var byID: [UUID: HealthRecord] = [:]
        for stored in projection.facts where stored.healthFact?.visitID == record.id {
            byID[stored.id] = effectiveRecord(stored)
        }
        for (id, draft) in drafts where byID[id] == nil {
            guard let fact = draft.healthFact else { continue }
            let stored = store.records.first { $0.id == id }
            if let stored {
                if stored.healthFact?.visitID == record.id {
                    byID[id] = draft
                }
            } else if fact.visitID == record.id {
                byID[id] = draft
            }
        }
        let ordered = byID.values.sorted {
            if $0.createdAt != $1.createdAt {
                return $0.createdAt < $1.createdAt
            }
            return $0.id.uuidString < $1.id.uuidString
        }

        return ordered.compactMap { record in
            guard let fact = record.healthFact else { return nil }
            return (record: record, fact: fact)
        }
    }

    private func factRecord(
        for item: HealthPlanItem, projection: HealthProjection
    ) -> (record: HealthRecord, fact: HealthFact)? {
        visitFacts(projection).first { entry in
            entry.fact.items.contains { $0.key == item.key || $0.referenceKey == item.referenceKey }
        }
    }

    /// The newest saved fact of another visit (or an unlinked one) covering the item.
    private func historyFactRecord(for item: HealthPlanItem, projection: HealthProjection) -> HealthRecord? {
        projection.facts.first { stored in
            let record = effectiveRecord(stored)
            guard let fact = record.healthFact, fact.visitID != self.record.id else { return false }

            return fact.items.contains { $0.key == item.key || $0.referenceKey == item.referenceKey }
        }.map(effectiveRecord)
    }

    private func extraVaccineResults(
        _ projection: HealthProjection
    ) -> [(record: HealthRecord, fact: HealthFact)] {
        let visitKeys = Set(visit.items.map(\.key))
        let visitReferenceKeys = Set(visit.items.map(\.referenceKey))

        return visitFacts(projection).filter { entry in
            guard entry.fact.kind == .vaccine else { return false }
            return !entry.fact.items.contains { item in
                visitKeys.contains(item.key) || visitReferenceKeys.contains(item.referenceKey)
            }
        }
    }

    // MARK: - Date binding

    private var dayBinding: Binding<Date> {
        Binding {
            day
        } set: { newValue in
            let oldDay = outcomeDay
            day = newValue
            let newDay = CivilDay(date: newValue, timeZone: CivilDay.healthCalendar.timeZone)
            let storedIDs = Set(store.records.map(\.id))
            for (id, record) in drafts where !storedIDs.contains(id) {
                guard var fact = record.healthFact, fact.day == oldDay else { continue }
                fact.day = newDay
                var updated = record
                updated.body = .fact(fact)
                drafts[id] = updated
            }
        }
    }

    // MARK: - Saving

    /// A save with nothing recorded silently closes a visit; confirm that the visit still happened.
    private func requestSave() {
        let projection = projection
        let selectedNow = selected.subtracting(projection.completedKeys)
        let hasAnyResult = !selectedNow.isEmpty || !drafts.isEmpty
            || !visitFacts(projection).isEmpty
            || !projection.completedItemKeys(for: record.id).isEmpty
        if hasAnyResult {
            save()
        } else {
            confirmsEmptySave = true
        }
    }

    private func save() {
        let projection = projection
        let actualDay = outcomeDay
        let effectiveFacts = visitFacts(projection)
        var linkedCompleted = Set<String>()
        for entry in effectiveFacts where entry.fact.visitID == record.id {
            linkedCompleted.formUnion(entry.fact.items.filter { !$0.isReferenceOnly }.map(\.key))
        }
        let selectedNow = selected.subtracting(projection.completedKeys)
        let alreadyCompleted = linkedCompleted.union(projection.completedKeys)
        let examFacts = HealthVisitOutcome.facts(
            visitRecord: record, babyID: baby.id, day: actualDay,
            selectedKeys: selectedNow, alreadyCompleted: alreadyCompleted
        )
        let updatedVisit = HealthVisitOutcome.updatedVisit(
            visit, day: actualDay, selectedKeys: selectedNow, alreadyCompleted: linkedCompleted
        )
        var replacement = record
        replacement.body = .visit(updatedVisit)

        let storedIDs = Set(store.records.map(\.id))
        let draftRecords = Array(drafts.values)
        let (draftCreating, draftUpdating) = Self.draftSavePlan(
            drafts: draftRecords, stagedAsUpdates: stagedAsUpdates, storedIDs: storedIDs
        )
        let creating = examFacts + draftCreating
        let updating = draftUpdating + [replacement]

        operation = Task {
            defer { operation = nil }
            do {
                try await store.commit(creating: creating, updating: updating, epoch: epoch)
                try Task.checkCancellation()
                dismiss()
            } catch is CancellationError {
                return
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// Splits outcome drafts into create and update intents. A draft staged against a stored
    /// record stays an update when that record later disappears: the commit then fails on the
    /// missing row and rolls back the whole package instead of resurrecting the deleted fact.
    static func draftSavePlan(
        drafts: [HealthRecord], stagedAsUpdates: Set<UUID>, storedIDs: Set<UUID>
    ) -> (creating: [HealthRecord], updating: [HealthRecord]) {
        let creating = drafts.filter { !storedIDs.contains($0.id) && !stagedAsUpdates.contains($0.id) }
        let updating = drafts.filter { storedIDs.contains($0.id) || stagedAsUpdates.contains($0.id) }

        return (creating, updating)
    }
}
