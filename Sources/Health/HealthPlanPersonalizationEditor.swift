import SwiftUI

/// Shared save path for plan personalization: personal fields are merged over the fresh calendar
/// baseline and stored in exactly one saved `.plan` record per key.
@MainActor
enum HealthPlanPersonalizationWriter {
    struct Target {
        /// The saved record holding this key, if any.
        let record: HealthRecord?
        /// Fresh baseline when the calendar still covers the key; otherwise the stored snapshot.
        let base: HealthPlanItem
        /// Personal fields currently in effect: a stored overlay or fields derived from a legacy copy.
        let personalization: HealthPlanPersonalization
        /// False when the key no longer exists in the current schedule.
        let hasBaseline: Bool
    }

    /// Collects the saved record, base item and current personalization for one plan key.
    static func target(
        for key: String, baby: Baby, store: HealthStore, fallback: HealthPlanItem
    ) -> Target {
        let projection = HealthProjection(baby: baby, records: store.records)
        let record = store.records.first {
            guard $0.babyID == baby.id, case let .plan(item) = $0.body else { return false }
            return item.key == key
        }
        let savedItem = record.flatMap { record -> HealthPlanItem? in
            guard case let .plan(item) = record.body else { return nil }
            return item
        }
        let baseline = projection.calendarBaseline(for: key)
        let base = baseline ?? savedItem ?? fallback

        return Target(
            record: record, base: base,
            personalization: personalization(of: savedItem ?? fallback, base: base),
            hasBaseline: baseline != nil
        )
    }

    /// Reads the personal fields of an item; a moved date becomes an explicit deferral date.
    private static func personalization(
        of item: HealthPlanItem, base: HealthPlanItem
    ) -> HealthPlanPersonalization {
        if let personalization = item.personalization {
            return personalization
        }

        var personalization = HealthPlanPersonalization(
            disposition: item.disposition, reason: item.reason, note: item.note, facility: item.facility,
            exemptionUntil: item.disposition == .exempt ? item.exemptionUntil : nil
        )
        if item.disposition == .deferred, item.recommended != nil, item.recommended != base.recommended {
            personalization.date = item.recommended
        }

        return personalization
    }

    /// Applies only the personal fields over the base; calendar-managed fields stay dynamic.
    static func item(
        _ personalization: HealthPlanPersonalization, base: HealthPlanItem
    ) -> HealthPlanItem {
        var item = base
        item.disposition = personalization.disposition
        item.reason = personalization.reason
        item.note = personalization.note
        item.facility = personalization.facility
        item.exemptionUntil = personalization.disposition == .exempt
            ? personalization.exemptionUntil : nil
        if personalization.disposition == .deferred, let date = personalization.date {
            item.recommended = date
            item.recommendedUntil = nil
        } else {
            item.recommended = base.recommended
            item.recommendedUntil = base.recommendedUntil
        }
        item.personalization = personalization.isEmpty ? nil : personalization

        return item
    }

    /// Deletes the saved record when personalization becomes empty, otherwise stores one merged overlay.
    static func commit(
        _ personalization: HealthPlanPersonalization, target: Target, baby: Baby,
        store: HealthStore, epoch: UUID
    ) async throws {
        guard !target.base.isReferenceOnly else { return }
        if personalization.isEmpty {
            if let record = target.record {
                try await store.delete(record, epoch: epoch)
            }
            return
        }

        let value = item(personalization, base: target.base)
        if let record = target.record {
            var updated = record
            updated.body = .plan(value)
            try await store.save([updated], epoch: epoch)
        } else {
            try await store.create([HealthRecord(babyID: baby.id, body: .plan(value))], epoch: epoch)
        }
    }

    /// Returns the item to the calendar: disposition, date and reason reset while note and facility stay.
    static func reset(
        target: Target, baby: Baby, store: HealthStore, epoch: UUID
    ) async throws {
        guard target.hasBaseline else {
            if let record = target.record {
                try await store.delete(record, epoch: epoch)
            }
            return
        }
        var personalization = target.personalization
        personalization.disposition = .normal
        personalization.date = nil
        personalization.reason = nil
        personalization.exemptionUntil = nil
        try await commit(personalization, target: target, baby: baby, store: store, epoch: epoch)
    }
}

/// Sheet editor for one personal field of a calendar plan item: deferral, medical exemption,
/// not-applicable status or a note.
struct HealthPlanPersonalizationEditor: View {
    enum Mode {
        case deferred, exempt, notApplicable, note
    }

    let store: HealthStore
    let baby: Baby
    let item: HealthPlanItem
    let mode: Mode

    @Environment(\.dismiss) private var dismiss
    @Environment(\.healthDraftPresented) private var draftPresented
    @State private var epoch: UUID
    @State private var personalization: HealthPlanPersonalization
    @State private var date: CivilDay
    @State private var reason: String?
    @State private var note: String?
    @State private var exemptionUntil: CivilDay?
    private let initialDate: CivilDay
    private let initialReason: String?
    private let initialNote: String?
    private let initialExemptionUntil: CivilDay?
    @State private var operation: Task<Void, Never>?
    @State private var error: String?
    @State private var showsCancelConfirmation = false

    init(store: HealthStore, baby: Baby, item: HealthPlanItem, mode: Mode) {
        self.store = store
        self.baby = baby
        self.item = item
        self.mode = mode
        _epoch = State(initialValue: store.epoch)
        let target = HealthPlanPersonalizationWriter.target(for: item.key, baby: baby, store: store, fallback: item)
        _personalization = State(initialValue: target.personalization)
        initialDate = target.personalization.date ?? item.recommended ?? target.base.recommended
            ?? CivilDay(date: Date())
        initialReason = target.personalization.reason
        initialNote = target.personalization.note
        initialExemptionUntil = target.personalization.exemptionUntil
        _date = State(initialValue: initialDate)
        _reason = State(initialValue: target.personalization.reason)
        _note = State(initialValue: target.personalization.note)
        _exemptionUntil = State(initialValue: target.personalization.exemptionUntil)
    }

    private var isDirty: Bool {
        switch mode {
        case .deferred:
            date != initialDate || reason != initialReason
        case .exempt:
            reason != initialReason || exemptionUntil != initialExemptionUntil
        case .notApplicable:
            reason != initialReason
        case .note:
            note != initialNote
        }
    }

    /// A deferral that keeps the calendar date changes nothing; Save stays disabled until the date moves.
    private var deferredDateUnchanged: Bool {
        guard mode == .deferred,
              let baseline = HealthProjection(baby: baby, records: store.records)
                  .calendarBaseline(for: item.key)?.recommended else { return false }

        return date == baseline
    }

    private var title: LocalizedStringKey {
        switch mode {
        case .deferred: "Перенести срок"
        case .exempt: "Медотвод"
        case .notApplicable: "Неприменимо"
        case .note: "Заметка"
        }
    }

    var body: some View {
        Form {
            switch mode {
            case .deferred:
                deferredSection
            case .exempt:
                Section {
                    Text("Освобождение от процедуры по медицинским показаниям.")
                        .foregroundStyle(.secondary)
                    HealthInputField(label: "Причина", text: $reason.healthField, prompt: "Необязательно")
                    Toggle("Указать дату окончания", isOn: exemptionEndBinding)
                        .accessibilityIdentifier("health.plan.exempt.hasEnd")
                    if exemptionUntil != nil {
                        DatePicker("Действует до", selection: exemptionDateBinding, displayedComponents: .date)
                            .environment(\.calendar, CivilDay.healthCalendar)
                            .environment(\.timeZone, CivilDay.healthCalendar.timeZone)
                            .accessibilityIdentifier("health.plan.exempt.until")
                    }
                } footer: {
                    Text(
                        exemptionUntil == nil
                            ? "Без даты окончания медотвод действует бессрочно."
                            : "После окончания срока пункт не закроется автоматически; приложение предложит обсудить дальнейшие действия с врачом."
                    )
                }
            case .notApplicable:
                Section {
                    HealthInputField(label: "Причина", text: $reason.healthField, prompt: "Почему пункт не подходит")
                }
            case .note:
                Section {
                    HealthNotesField(text: $note, alwaysShowsField: true)
                }
            }
        }
        .disabled(operation != nil)
        .navigationTitle(title)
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
                .disabled(operation != nil || deferredDateUnchanged)
            }
        }
        .interactiveDismissDisabled(operation != nil || isDirty)
        .onAppear { draftPresented.wrappedValue = true }
        .onDisappear {
            operation?.cancel()
            draftPresented.wrappedValue = false
        }
        .alert("Не удалось сохранить изменения пункта", isPresented: .healthError($error)) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
    }

    @ViewBuilder
    private var deferredSection: some View {
        let baseline = HealthProjection(baby: baby, records: store.records).calendarBaseline(for: item.key)
        Section {
            DatePicker("Новая дата", selection: dateBinding, displayedComponents: .date)
            HealthInputField(
                label: "Причина", text: $reason.healthField, prompt: "Например, по рекомендации педиатра"
            )
        } header: {
            Text("Перенос")
        } footer: {
            if deferredDateUnchanged {
                Text("Выберите дату, отличную от даты по календарю.")
            } else if let start = baseline?.recommended {
                Text("По календарю: \(HealthDateFormatting.range(start, baseline?.recommendedUntil))")
            }
        }
        .environment(\.calendar, CivilDay.healthCalendar)
        .environment(\.timeZone, CivilDay.healthCalendar.timeZone)
    }

    private var exemptionEndBinding: Binding<Bool> {
        Binding {
            exemptionUntil != nil
        } set: { enabled in
            exemptionUntil = enabled ? HealthExemptionPolicy.defaultEnd() : nil
        }
    }

    private var exemptionDateBinding: Binding<Date> {
        Binding {
            (exemptionUntil ?? HealthExemptionPolicy.defaultEnd()).healthPickerDate
        } set: { value in
            exemptionUntil = CivilDay(date: value, timeZone: CivilDay.healthCalendar.timeZone)
        }
    }

    private var dateBinding: Binding<Date> {
        Binding {
            date.healthPickerDate
        } set: { value in
            date = CivilDay(date: value, timeZone: CivilDay.healthCalendar.timeZone)
        }
    }

    private func save() {
        guard operation == nil else { return }
        var draft = personalization
        switch mode {
        case .deferred:
            draft.disposition = .deferred
            draft.date = date
            draft.reason = reason?.healthFieldValue
            draft.exemptionUntil = nil
        case .exempt:
            draft.disposition = .exempt
            draft.date = nil
            draft.reason = reason?.healthFieldValue
            draft.exemptionUntil = exemptionUntil
        case .notApplicable:
            draft.disposition = .notApplicable
            draft.date = nil
            draft.reason = reason?.healthFieldValue
            draft.exemptionUntil = nil
        case .note:
            draft.note = note?.healthFieldValue
        }

        operation = Task {
            defer { operation = nil }
            do {
                let target = HealthPlanPersonalizationWriter.target(
                    for: item.key, baby: baby, store: store, fallback: item
                )
                try await HealthPlanPersonalizationWriter.commit(
                    draft, target: target, baby: baby, store: store, epoch: epoch
                )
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
