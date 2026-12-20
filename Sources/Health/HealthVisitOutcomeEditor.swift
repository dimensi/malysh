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
    @State private var confirmsClose = false
    @State private var confirmsEmptySave = false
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
        day != initialDay || !selected.isEmpty
    }

    private static func today(in timeZone: TimeZone) -> Date {
        let now = Date()

        return CivilDay(date: now, timeZone: timeZone).healthDate ?? now
    }

    var body: some View {
        let projection = projection
        Form {
            Section {
                DatePicker("Дата посещения", selection: $day, in: ...today, displayedComponents: .date)
                    .environment(\.calendar, CivilDay.healthCalendar)
                    .environment(\.timeZone, CivilDay.healthCalendar.timeZone)
            }
            examsSection(projection)
            vaccineSection(projection)
        }
        .disabled(operation != nil)
        .navigationTitle("Результат визита")
        .navigationBarTitleDisplayMode(.inline)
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
            draftPresented.wrappedValue = false
        }
        .onChange(of: store.records) { _, _ in
            selected.subtract(projection.completedKeys)
        }
        .onChange(of: store.epoch) { _, _ in dismiss() }
        .healthVisitError($error)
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
        if let factRecord = factRecord(for: item), let fact = factRecord.healthFact {
            NavigationLink {
                HealthFactEditor(
                    store: store, baby: baby, fact: fact, record: factRecord, showsCancelButton: false
                )
            } label: {
                recordedRow(item.title)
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

                    Text(item.title)
                        .foregroundStyle(.primary)
                }
                .frame(minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
            }
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityValue(isSelected ? "Выбрано" : "Не выбрано")
            .accessibilityIdentifier("health.outcome.item.\(item.key)")
        }
    }

    // MARK: - Vaccinations

    private func vaccineSection(_ projection: HealthProjection) -> some View {
        let items = deduplicated(visit.items.filter { $0.kind == .vaccine })

        // Always offered so a vaccination done at this visit can be recorded even without a plan item.
        return Section("Прививки") {
            ForEach(items) { item in
                vaccineRow(item, projection: projection)
            }
            NavigationLink {
                HealthFactEditor(
                    store: store, baby: baby, kind: .vaccine, items: [],
                    visitID: record.id, initialDay: outcomeDay, showsCancelButton: false
                )
            } label: {
                Label("Другая прививка", systemImage: "plus")
                    .frame(minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private func vaccineRow(_ item: HealthPlanItem, projection: HealthProjection) -> some View {
        if let factRecord = factRecord(for: item), let fact = factRecord.healthFact {
            NavigationLink {
                HealthFactEditor(
                    store: store, baby: baby, fact: fact, record: factRecord, showsCancelButton: false
                )
            } label: {
                recordedRow(vaccineRowTitle(item))
            }
            .accessibilityIdentifier("health.outcome.vaccine.\(item.key)")
        } else if !item.isReferenceOnly, projection.completedKeys.contains(item.key) {
            historyRow(item, projection: projection)
        } else {
            // Opening the vaccination form is the explicit confirmation; nothing is saved from this row itself.
            NavigationLink {
                HealthFactEditor(
                    store: store, baby: baby, kind: .vaccine, items: [item],
                    visitID: record.id, initialDay: outcomeDay, showsCancelButton: false
                )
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
            }
            .accessibilityIdentifier("health.outcome.vaccine.\(item.key)")
        }
    }

    private func vaccineRowTitle(_ item: HealthPlanItem) -> String {
        item.infections.isEmpty ? item.title : item.infections.joined(separator: ", ")
    }

    private func vaccineRowSubtitle(_ item: HealthPlanItem) -> String? {
        var parts: [String] = []
        if !item.infections.isEmpty {
            parts.append(item.title)
        }
        if let dose = item.dose?.healthFieldValue {
            parts.append(dose)
        }

        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: - Rows and helpers

    private func recordedRow(_ title: String, detail: String = "Записано",
                             iconColor: Color = .accentColor) -> some View
    {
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
    private func historyRow(_ item: HealthPlanItem, projection _: HealthProjection) -> some View {
        let title = item.kind == .vaccine ? vaccineRowTitle(item) : item.title
        if let historyRecord = historyFactRecord(for: item), let fact = historyRecord.healthFact {
            NavigationLink {
                HealthFactEditor(
                    store: store, baby: baby, fact: fact, record: historyRecord, showsCancelButton: false
                )
            } label: {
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

    /// The saved fact of this visit that already covers the item, if any.
    private func factRecord(for item: HealthPlanItem) -> HealthRecord? {
        projection.facts.first { factRecord in
            guard let fact = factRecord.healthFact, fact.visitID == record.id else { return false }

            return fact.items.contains { $0.key == item.key || $0.referenceKey == item.referenceKey }
        }
    }

    /// The newest saved fact of another visit (or an unlinked one) covering the item.
    private func historyFactRecord(for item: HealthPlanItem) -> HealthRecord? {
        projection.facts.first { factRecord in
            guard let fact = factRecord.healthFact, fact.visitID != record.id else { return false }

            return fact.items.contains { $0.key == item.key || $0.referenceKey == item.referenceKey }
        }
    }

    // MARK: - Saving

    /// A save with nothing recorded silently closes a visit; confirm that the visit still happened.
    private func requestSave() {
        let selectedNow = selected.subtracting(projection.completedKeys)
        let hasAnyResult = !selectedNow.isEmpty
            || !projection.completedItemKeys(for: record.id).isEmpty
            || projection.facts.contains { $0.healthFact?.visitID == record.id }
        if hasAnyResult {
            save()
        } else {
            confirmsEmptySave = true
        }
    }

    private func save() {
        let linked = projection.completedItemKeys(for: record.id)
        let selectedNow = selected.subtracting(projection.completedKeys)
        let actualDay = outcomeDay
        let facts = HealthVisitOutcome.facts(
            visitRecord: record, babyID: baby.id, day: actualDay,
            selectedKeys: selectedNow, alreadyCompleted: linked.union(projection.completedKeys)
        )
        let updated = HealthVisitOutcome.updatedVisit(
            visit, day: actualDay, selectedKeys: selectedNow, alreadyCompleted: linked
        )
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
