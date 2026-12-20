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

/// Russian plural wording for the number of linked plan points.
enum HealthPlanCount {
    static func label(_ count: Int) -> String {
        let tens = count % 100
        let ones = count % 10
        let noun = if (11 ... 14).contains(tens) {
            "пунктов"
        } else if ones == 1 {
            "пункт"
        } else if (2 ... 4).contains(ones) {
            "пункта"
        } else {
            "пунктов"
        }

        return "\(count) \(noun)"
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

/// A past visit typed directly in the vaccination editor; committed together with the fact on save.
struct HealthPastVisitDraft: Identifiable, Equatable {
    let id: UUID
    var title: String
    var day: CivilDay
    var facility: HealthFacilitySnapshot?
    var doctor: String?

    /// Midday of the chosen civil day, or the current moment for today before noon.
    static func start(for day: CivilDay) -> Date {
        let now = Date()
        let calendar = Calendar.current
        let noon = day.date(calendar: calendar)
            .flatMap { calendar.date(bySettingHour: 12, minute: 0, second: 0, of: $0) } ?? now

        return min(noon, now)
    }
}

/// Pushed quick editor for a past visit; nothing is stored until the host form is saved.
struct HealthPastVisitDraftEditor: View {
    let initialDraft: HealthPastVisitDraft?
    let defaultDay: CivilDay
    let defaultFacility: HealthFacilitySnapshot?
    let defaultDoctor: String?
    let onSave: (HealthPastVisitDraft) -> Void
    var onRemove: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var day: CivilDay

    init(
        initialDraft: HealthPastVisitDraft?, defaultDay: CivilDay,
        defaultFacility: HealthFacilitySnapshot?, defaultDoctor: String?,
        defaultTitle: String = "", onSave: @escaping (HealthPastVisitDraft) -> Void, onRemove: (() -> Void)? = nil
    ) {
        self.initialDraft = initialDraft
        self.defaultDay = defaultDay
        self.defaultFacility = defaultFacility
        self.defaultDoctor = defaultDoctor
        self.onSave = onSave
        self.onRemove = onRemove
        _title = State(initialValue: initialDraft?.title ?? defaultTitle)
        _day = State(initialValue: initialDraft?.day ?? defaultDay)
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
                HealthInputField(label: "Название", text: $title, prompt: "Например, осмотр педиатра")
                DatePicker("Дата", selection: $day.healthPickerDate, in: ...today.healthPickerDate,
                           displayedComponents: .date)
                    .environment(\.calendar, CivilDay.healthCalendar)
                    .environment(\.timeZone, CivilDay.healthCalendar.timeZone)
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
            doctor: initialDraft?.doctor ?? defaultDoctor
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
                Text(visit.title)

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
