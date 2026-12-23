import SwiftUI
import UIKit

extension HealthRecord {
    /// The stored visit body, or nil for any other record kind.
    var healthLinkedVisit: MedicalVisit? {
        guard case let .visit(visit) = body else { return nil }
        return visit
    }
}

extension MedicalVisit {
    /// Has actually happened: confirmed actual day, a completed/partial/awaiting status,
    /// or a planned time that has fully passed; mirrors `HealthVisitLinking`'s rule.
    var healthOccurred: Bool {
        if actualDay != nil {
            return true
        }
        switch status {
        case .completed, .partial, .awaiting:
            return true
        case .cancelled, .needsPlanning:
            return false
        case .planned, .rescheduled:
            return end <= Date()
        }
    }
}

/// Dismisses the active keyboard, for accessory-bar buttons on forms without a return key.
@MainActor
func healthDismissKeyboard() {
    UIApplication.shared.sendAction(
        #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil
    )
}

extension Binding where Value == String? {
    /// Text binding for input fields; empty input clears the optional value.
    func healthOptionalText() -> Binding<String> {
        Binding<String>(
            get: { wrappedValue ?? "" },
            set: { wrappedValue = $0.isEmpty ? nil : $0 }
        )
    }
}

/// Pluralized number of linked plan points; plural forms live in the String Catalog.
enum HealthPlanCount {
    static func label(_ count: Int) -> String {
        String(localized: "\(count) пункта")
    }
}

/// Doctors seen in the baby's history; doctors of the currently chosen clinic come first.
@MainActor
enum HealthDoctorSuggestions {
    static func items(store: HealthStore, babyID: UUID, clinicID: UUID?) -> [HealthValueItem] {
        struct Entry {
            let doctor: String
            let clinicID: UUID?
            let clinicName: String?
            let date: Date
        }

        var entries: [Entry] = []
        for record in store.records where record.babyID == babyID {
            let facility: (id: UUID, name: String)?
            let doctor: String?
            let date: Date
            switch record.body {
            case let .visit(visit):
                guard visit.status != .cancelled else { continue }
                facility = visit.facility.map { ($0.id, $0.facility.name) }
                doctor = visit.doctor
                date = visit.actualDay?.healthDate ?? visit.start
            case let .fact(fact):
                facility = fact.facility.map { ($0.id, $0.facility.name) }
                doctor = fact.doctor
                date = fact.day.healthDate ?? record.createdAt
            default:
                continue
            }
            guard let name = doctor?.healthFieldValue else { continue }

            entries.append(Entry(doctor: name, clinicID: facility?.id, clinicName: facility?.name, date: date))
        }

        return HealthValueItem.deduplicated(entries.sorted {
            let leftPriority = $0.clinicID == clinicID && clinicID != nil
            let rightPriority = $1.clinicID == clinicID && clinicID != nil
            if leftPriority != rightPriority {
                return leftPriority
            }
            if $0.date != $1.date {
                return $0.date > $1.date
            }

            return $0.doctor < $1.doctor
        }.map { HealthValueItem(value: $0.doctor, detail: $0.clinicName) })
    }
}

/// Recently used vaccination values taken from the baby's saved facts, newest first.
@MainActor
enum HealthFactRecentValues {
    static func vaccineItems(store: HealthStore, babyID: UUID) -> [HealthValueItem] {
        collected(store: store, babyID: babyID) { fact in
            fact.vaccine?.healthFieldValue.map {
                HealthValueItem(value: $0, detail: fact.manufacturer?.healthFieldValue)
            }
        }
    }

    static func doseUnits(store: HealthStore, babyID: UUID) -> [HealthValueItem] {
        collected(store: store, babyID: babyID) { fact in
            fact.doseUnit?.healthFieldValue.map { HealthValueItem(value: $0) }
        }
    }

    static func vaccinationStages(store: HealthStore, babyID: UUID) -> [HealthValueItem] {
        collected(store: store, babyID: babyID) { fact in
            fact.vaccinationStage?.healthFieldValue.map { HealthValueItem(value: $0) }
        }
    }

    static func infections(store: HealthStore, babyID: UUID) -> [HealthValueItem] {
        var seen = Set<String>()
        var items: [HealthValueItem] = []
        for record in factsSorted(store: store, babyID: babyID) {
            guard case let .fact(fact) = record.body else { continue }
            for infection in fact.infections.compactMap(\.healthFieldValue)
                where seen.insert(HealthValueItem.identifier(for: infection)).inserted
            {
                items.append(HealthValueItem(value: infection))
            }
        }

        return items
    }

    private static func collected(
        store: HealthStore, babyID: UUID, extract: (HealthFact) -> HealthValueItem?
    ) -> [HealthValueItem] {
        factsSorted(store: store, babyID: babyID).compactMap {
            guard case let .fact(fact) = $0.body else { return nil }
            return extract(fact)
        }
    }

    private static func factsSorted(store: HealthStore, babyID: UUID) -> [HealthRecord] {
        store.records.filter { record in
            guard record.babyID == babyID, case .fact = record.body else { return false }

            return true
        }.sorted {
            let left = $0.modifiedAt
            let right = $1.modifiedAt

            return left != right ? left > right : $0.id.uuidString < $1.id.uuidString
        }
    }
}

/// Keeps an automatically generated vaccination title in sync with the current selection while
/// preserving a title explicitly entered by the user.
enum HealthFactTitlePolicy {
    static func automaticTitle(
        kind: HealthKind, items: [HealthPlanItem], infections: [String], vaccine: String?
    ) -> String? {
        if kind == .vaccine, items.isEmpty {
            if let vaccine = vaccine?.healthFieldValue {
                return "Прививка: \(vaccine)"
            }
            let names = unique(infections)
            return names.isEmpty ? nil : "Прививка: \(names.joined(separator: ", "))"
        }
        let planInfections = unique(items.flatMap(\.infections))
        if kind == .vaccine, !planInfections.isEmpty {
            return planInfections.joined(separator: ", ")
        }
        let titles = unique(items.map(\.title))
        return titles.isEmpty ? nil : titles.joined(separator: " · ")
    }

    static func isAutomatic(_ fact: HealthFact) -> Bool {
        // An explicitly stored mode wins; the heuristic only resolves legacy records without it.
        if let stored = fact.titleIsAutomatic {
            return stored
        }
        guard let stored = fact.title.healthFieldValue else { return true }
        let key = normalized(stored)
        return candidates(
            kind: fact.kind, items: fact.items, infections: fact.infections, vaccine: fact.vaccine
        ).contains { normalized($0) == key }
    }

    private static func candidates(
        kind: HealthKind, items: [HealthPlanItem], infections: [String], vaccine: String?
    ) -> [String] {
        var values: [String] = []
        let titles = unique(items.map(\.title))
        if !titles.isEmpty {
            values.append(titles.joined(separator: " · "))
            values.append(contentsOf: titles)
        }
        let planInfections = unique(items.flatMap(\.infections))
        if kind == .vaccine, !planInfections.isEmpty {
            values.append(planInfections.joined(separator: ", "))
        }
        if kind == .vaccine, items.isEmpty {
            let infectionText = unique(infections).joined(separator: ", ")
            if !infectionText.isEmpty {
                values.append("Прививка: \(infectionText)")
                values.append(infectionText)
            }
            if let vaccine = vaccine?.healthFieldValue {
                values.append("Прививка: \(vaccine)")
                values.append(vaccine)
            }
        }
        return values
    }

    private static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.compactMap(\.healthFieldValue).filter { seen.insert($0).inserted }
    }

    private static func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .lowercased(with: Locale(identifier: "ru_RU"))
    }
}

/// Preserves the structured-course confirmation guards so the generic editor cannot bypass them.
struct HealthOptionalDoseConfirmation {
    let dose: HealthVaccineDose
    let items: [HealthPlanItem]
    let hasRecord: Bool
    let originalItems: [HealthPlanItem]
    let vaccine: String?
    let itemIsActionable: Bool
    let productTitle: String?
}

enum HealthOptionalDosePolicy {
    static func canConfirm(_ context: HealthOptionalDoseConfirmation) -> Bool {
        guard context.items.count <= 1 else { return false }
        if let original = context.originalItems.first?.vaccineDose, context.hasRecord, original == context.dose {
            return true
        }
        if context.items.first != nil, !context.itemIsActionable {
            return false
        }
        if context.hasRecord, context.items.isEmpty {
            return true
        }
        return context.productTitle == context.vaccine
    }
}

/// Conservative matching of a selected combination vaccine against open plan recommendations.
/// Uses only the verified catalog composition; it never infers medical applicability. A compact
/// automatic suggestion is produced only when each matched infection has one nearest stage and the
/// selected stages belong to one coherent vaccination stage; otherwise the picker stays manual.
enum HealthVaccinePlanMatcher {
    static func matches(_ drug: HealthVaccineReferenceDrug, item: HealthPlanItem) -> Bool {
        guard item.kind == .vaccine else { return false }
        if let dose = item.vaccineDose {
            guard drug.optionalProductID == dose.productID else { return false }
        } else if item.key.hasPrefix("optional-vaccine:") {
            return false
        }
        let itemInfections = Set(item.infections.map(HealthValueItem.inputKey(for:)))
        guard !itemInfections.isEmpty else { return false }
        let drugInfections = Set(drug.matchingInfections.map(HealthValueItem.inputKey(for:)))
        return itemInfections.isSubset(of: drugInfections)
    }

    static func suggestedKeys(
        drug: HealthVaccineReferenceDrug, candidates: [HealthPlanItem], referenceDay: CivilDay,
        completedKeys: Set<String>, unavailableOptionalKeys: Set<String> = []
    ) -> Set<String> {
        let eligible = eligibleCandidates(
            drug: drug, candidates: candidates, completedKeys: completedKeys,
            unavailableOptionalKeys: unavailableOptionalKeys
        )
        guard !eligible.isEmpty,
              let nearest = nearestStage(drug: drug, eligible: eligible, referenceDate: referenceDay.healthDate),
              hasCoherentStage(nearest)
        else { return [] }

        return Set(nearest.map(\.referenceKey))
    }

    private static func eligibleCandidates(
        drug: HealthVaccineReferenceDrug, candidates: [HealthPlanItem], completedKeys: Set<String>,
        unavailableOptionalKeys: Set<String>
    ) -> [HealthPlanItem] {
        var uniqueKeys = Set<String>()

        return candidates.filter { item in
            guard eligibleForSuggestion(
                item, completedKeys: completedKeys, unavailableOptionalKeys: unavailableOptionalKeys
            ) else { return false }
            return matches(drug, item: item) && item.recommended != nil
                && uniqueKeys.insert(item.referenceKey).inserted
        }
    }

    private static func nearestStage(
        drug: HealthVaccineReferenceDrug, eligible: [HealthPlanItem], referenceDate: Date?
    ) -> [HealthPlanItem]? {
        var nearest: [HealthPlanItem] = []
        let infections = Set(drug.matchingInfections.map(HealthValueItem.inputKey(for:)))
        for infection in infections {
            let items = eligible.filter { item in
                item.infections.contains { HealthValueItem.inputKey(for: $0) == infection }
            }
            // A suggestion is only valid with full composition coverage: an infection without
            // a unique nearest candidate keeps the picker manual.
            guard !items.isEmpty, let closest = closestItems(items, to: referenceDate) else { return nil }
            let closestKeys = Set(closest.map(\.referenceKey))
            guard closestKeys.count == 1, let item = closest.first else { return nil }
            if !nearest.contains(where: { $0.referenceKey == item.referenceKey }) {
                nearest.append(item)
            }
        }

        return nearest.isEmpty ? nil : nearest
    }

    private static func closestItems(
        _ items: [HealthPlanItem], to referenceDate: Date?
    ) -> [HealthPlanItem]? {
        let scored = items.map { (item: $0, distance: distance($0, from: referenceDate)) }
        guard let best = scored.map(\.distance).min() else { return nil }

        return scored.filter { $0.distance == best }.map(\.item)
    }

    private static func hasCoherentStage(_ nearest: [HealthPlanItem]) -> Bool {
        let startDays = Set(nearest.compactMap { item in
            item.recommended.map { "\($0.year)-\($0.month)-\($0.day)" }
        })
        guard startDays.count == 1 else { return false }
        var claimedInfections = Set<String>()
        for item in nearest {
            let infections = Set(item.infections.map(HealthValueItem.inputKey(for:)))
            guard claimedInfections.isDisjoint(with: infections) else { return false }
            claimedInfections.formUnion(infections)
        }

        return true
    }

    private static func eligibleForSuggestion(
        _ item: HealthPlanItem, completedKeys: Set<String>, unavailableOptionalKeys: Set<String>
    ) -> Bool {
        guard !item.isReferenceOnly, item.condition == nil,
              item.disposition == .normal || item.disposition == .deferred,
              !completedKeys.contains(item.key), !unavailableOptionalKeys.contains(item.referenceKey)
        else { return false }
        if item.vaccineDose != nil, unavailableOptionalKeys.contains(item.key) {
            return false
        }
        return true
    }

    private static func distance(_ item: HealthPlanItem, from reference: Date?) -> Int {
        guard let reference else { return .max }
        let calendar = CivilDay.healthCalendar
        let refDay = calendar.startOfDay(for: reference)
        if let start = item.recommended?.healthDate, let end = item.recommendedUntil?.healthDate {
            let startDay = calendar.startOfDay(for: start)
            let endDay = calendar.startOfDay(for: end)
            if refDay >= startDay, refDay <= endDay {
                return 0
            }
            // Distance to the nearest period boundary: before the period counts to its start,
            // not to its end.
            let boundary = refDay < startDay ? startDay : endDay
            let days = calendar.dateComponents([.day], from: min(refDay, boundary), to: max(refDay, boundary)).day
            return max(0, days ?? .max)
        }
        guard let date = item.recommended?.healthDate ?? item.recommendedUntil?.healthDate else { return .max }
        let day = calendar.startOfDay(for: date)
        return calendar.dateComponents([.day], from: min(refDay, day), to: max(refDay, day)).day.map(abs) ?? .max
    }
}

/// A past visit typed directly in the vaccination editor; committed together with the fact on save.
struct HealthPastVisitDraft: Identifiable, Equatable, Codable, Sendable {
    let id: UUID
    var title: String
    var day: CivilDay
    var facility: HealthFacilitySnapshot?
    var doctor: String?
    var titleIsAutomatic: Bool?

    /// Midday of the chosen civil day in the given time zone, or the current moment for today
    /// before noon. Keeps the visit start and its civil actual day in the same zone.
    static func start(
        for day: CivilDay, now: Date = Date(), timeZone: TimeZone = .current
    ) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard let date = day.date(calendar: calendar) else { return now }
        let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: date) ?? now
        let today = CivilDay(date: now, timeZone: timeZone)

        return day == today ? min(noon, now) : noon
    }
}

/// Pushed quick editor for a past visit; nothing is stored until the host form is saved.
struct HealthPastVisitDraftEditor: View {
    let initialDraft: HealthPastVisitDraft?
    let defaultDay: CivilDay
    let defaultFacility: HealthFacilitySnapshot?
    let defaultDoctor: String?
    let displayTitle: (String) -> String
    let onSave: (HealthPastVisitDraft) -> Void
    var onRemove: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var titleIsAutomatic: Bool
    @State private var day: CivilDay

    init(
        initialDraft: HealthPastVisitDraft?, defaultDay: CivilDay,
        defaultFacility: HealthFacilitySnapshot?, defaultDoctor: String?,
        defaultTitle: String = "", displayTitle: @escaping (String) -> String = { $0 },
        onSave: @escaping (HealthPastVisitDraft) -> Void, onRemove: (() -> Void)? = nil
    ) {
        self.initialDraft = initialDraft
        self.defaultDay = defaultDay
        self.defaultFacility = defaultFacility
        self.defaultDoctor = defaultDoctor
        self.displayTitle = displayTitle
        self.onSave = onSave
        self.onRemove = onRemove
        _title = State(initialValue: initialDraft?.title ?? defaultTitle)
        _titleIsAutomatic = State(initialValue: initialDraft?.titleIsAutomatic ?? (initialDraft == nil))
        _day = State(initialValue: initialDraft?.day ?? defaultDay)
    }

    private var titleBinding: Binding<String> {
        Binding {
            titleIsAutomatic ? displayTitle(title) : title
        } set: { value in
            title = value
            titleIsAutomatic = false
        }
    }

    private var today: CivilDay {
        CivilDay(date: Date(), timeZone: .current)
    }

    private var canSave: Bool {
        title.healthFieldValue != nil && day.healthPickerDate <= today.healthPickerDate
    }

    var body: some View {
        Form {
            Section {
                HealthInputField(label: "Название", text: titleBinding, prompt: "Например, осмотр педиатра")
                DatePicker("Дата", selection: $day.healthPickerDate, in: ...today.healthPickerDate,
                           displayedComponents: .date)
                    .environment(\.calendar, CivilDay.healthCalendar)
                    .environment(\.timeZone, CivilDay.healthCalendar.timeZone)
                    .accessibilityIdentifier("health.pastVisit.date")
            }

            Section {
                if let facility = defaultFacility {
                    LabeledContent("Клиника", value: facility.facility.name)
                }
                if let doctor = defaultDoctor {
                    LabeledContent("Врач", value: doctor)
                }
            } footer: {
                Text("Врач и клинику можно изменить в форме прививки.")
            }
        }
        .navigationTitle("Прошедший визит")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Сохранить", action: save).disabled(!canSave)
            }
        }
    }

    private func save() {
        guard let name = title.healthFieldValue else { return }
        let draft = HealthPastVisitDraft(
            id: initialDraft?.id ?? UUID(),
            title: name,
            day: day,
            facility: initialDraft?.facility ?? defaultFacility,
            doctor: initialDraft?.doctor ?? defaultDoctor,
            titleIsAutomatic: titleIsAutomatic
        )
        onSave(draft)
        dismiss()
    }
}

/// Pushed inside the form stack; picks an occurred visit or clears the link.
struct HealthVisitPicker: View {
    let visits: [HealthRecord]
    var suggested: Set<UUID> = []
    @Binding var selection: UUID?
    var onSelect: (HealthRecord?) -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let preferred = visits.filter { suggested.contains($0.id) }
        let rest = visits.filter { !suggested.contains($0.id) }
        List {
            Section {
                Button("Без визита") { choose(nil) }
            }

            if !preferred.isEmpty {
                Section("Подходящие") {
                    ForEach(preferred) { row($0) }
                }
            }

            if !rest.isEmpty {
                Section(preferred.isEmpty ? "Визиты" : "Другие визиты") {
                    ForEach(rest) { row($0) }
                }
            }

            if let id = selection, !visits.contains(where: { $0.id == id }) {
                Section {
                    Text("Связанный визит недоступен.")
                        .font(AppDesign.Typography.detail)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Визит")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func row(_ record: HealthRecord) -> some View {
        if case let .visit(visit) = record.body {
            Button {
                choose(record)
            } label: {
                rowLabel(visit, isSelected: selection == record.id)
            }
        }
    }

    private func rowLabel(_ visit: MedicalVisit, isSelected: Bool) -> some View {
        var details = [visit.start.formatted(date: .abbreviated, time: .shortened)]
        if let clinic = visit.facility?.facility.name.healthFieldValue {
            details.append(clinic)
        }
        if let doctor = visit.doctor?.healthFieldValue {
            details.append(doctor)
        }

        return HStack {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                Text(visit.displayTitle)

                Text(details.joined(separator: " · "))
                    .font(AppDesign.Typography.detail)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if isSelected {
                Image(systemName: "checkmark")
                    .accessibilityHidden(true)
            }
        }
    }

    private func choose(_ record: HealthRecord?) {
        selection = record?.id
        onSelect(record)
        dismiss()
    }
}

/// Late reaction entry for a saved vaccination; edits only the reaction field.
struct HealthFactReactionEditor: View {
    let store: HealthStore
    let baby: Baby
    let record: HealthRecord

    @Environment(\.dismiss) private var dismiss
    @Environment(\.healthDraftPresented) private var draftPresented
    @State private var epoch: UUID
    @State private var reaction: String
    @State private var confirmsClose = false
    @State private var operation: Task<Void, Never>?
    @State private var error: String?
    private let initialReaction: String

    init(store: HealthStore, baby: Baby, record: HealthRecord) {
        self.store = store
        self.baby = baby
        self.record = record
        _epoch = State(initialValue: store.epoch)
        let saved: String? = if case let .fact(fact) = record.body {
            fact.reaction
        } else {
            nil
        }
        _reaction = State(initialValue: saved ?? "")
        initialReaction = saved ?? ""
    }

    private var isDirty: Bool {
        reaction != initialReaction
    }

    var body: some View {
        Form {
            Section {
                HealthInputField(
                    label: "Реакция",
                    text: $reaction,
                    prompt: "Необязательно",
                    axis: .vertical,
                    accessibilityIdentifier: "health.fact.reaction"
                )
            }
        }
        .disabled(operation != nil)
        .navigationTitle("Реакция")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Отмена") {
                    if isDirty {
                        confirmsClose = true
                    } else {
                        dismiss()
                    }
                }
                .disabled(operation != nil)
                .confirmationDialog("Закрыть без сохранения?", isPresented: $confirmsClose, titleVisibility: .visible) {
                    Button("Закрыть без сохранения", role: .destructive) { dismiss() }
                    Button("Остаться", role: .cancel) {}
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Сохранить", action: save).disabled(operation != nil)
            }
        }
        .interactiveDismissDisabled(isDirty || operation != nil)
        .onAppear { draftPresented.wrappedValue = true }
        .onDisappear {
            operation?.cancel()
            draftPresented.wrappedValue = false
        }
        .onChange(of: store.epoch) { _, _ in dismiss() }
        .alert("Не удалось сохранить изменения", isPresented: .healthError($error)) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
    }

    private func save() {
        guard var fact = record.healthFact else { return }
        fact.reaction = reaction.healthFieldValue
        var updated = record
        updated.body = .fact(fact)

        operation = Task {
            defer { operation = nil }
            do {
                try await store.save([updated], epoch: epoch)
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

extension HealthRecord {
    var healthFact: HealthFact? {
        guard case let .fact(fact) = body else { return nil }
        return fact
    }
}
