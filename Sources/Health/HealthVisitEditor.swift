import SwiftUI

struct HealthVisitEditor: View {
    let store: HealthStore
    let baby: Baby
    let items: [HealthPlanItem]
    private let rescheduling: Bool
    private let onCreated: (UUID) -> Void

    private enum TimeField {
        case start, end
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.healthDraftPresented) private var draftPresented
    @State private var record: HealthRecord?
    @State private var epoch: UUID
    @State private var visit: MedicalVisit
    @State private var end: Date
    @State private var timeField: TimeField?
    @State private var choosingFacility = false
    @State private var showsDetails = false
    @State private var showsPlan = false
    @State private var operation: Task<Void, Never>?
    @State private var error: String?

    init(
        store: HealthStore, baby: Baby, items: [HealthPlanItem],
        record: HealthRecord? = nil, rescheduling: Bool = false, onCreated: @escaping (UUID) -> Void = { _ in }
    ) {
        self.store = store
        self.baby = baby
        self.items = items
        self.rescheduling = rescheduling
        self.onCreated = onCreated
        _record = State(initialValue: record)
        _epoch = State(initialValue: store.epoch)
        let initialVisit: MedicalVisit = if let record, case let .visit(visit) = record.body {
            visit
        } else {
            MedicalVisit(
                title: items.first?.title ?? "", start: Date(), durationMinutes: 60,
                facility: items.first?.facility, items: items
            )
        }
        _visit = State(initialValue: initialVisit)
        _end = State(initialValue: initialVisit.end)
    }

    private var timeZone: TimeZone {
        TimeZone(identifier: visit.timeZoneID) ?? .current
    }

    private var choices: [HealthPlanItem] {
        var seen = Set<String>()
        let projection = HealthProjection(baby: baby, records: store.records)

        let snapshots = record?.healthLinkedVisit?.items ?? items
        let existing = record?.healthLinkedVisit?.items ?? []
        return (items + projection.visiblePlanItems + snapshots + visit.items).filter {
            let candidate = $0
            return (existing.contains(candidate) || projection.healthOptionalDoseIsActionable(candidate))
                && seen.insert(candidate.key).inserted
        }
    }

    var body: some View {
        let choices = choices
        Form {
            Section {
                TextField("Название", text: $visit.title)
                timeRow("Начало", field: .start, selection: Binding(
                    get: { visit.start },
                    set: { start in
                        end = start.addingTimeInterval(end.timeIntervalSince(visit.start))
                        visit.start = start
                    }
                ))
                timeRow("Конец", field: .end, selection: Binding(
                    get: { end },
                    set: { date in
                        // The wheels select minutes; keep the start's seconds in the stored interval.
                        let seconds = visit.start.timeIntervalSinceReferenceDate - minute(visit.start) * 60
                        end = Date(timeIntervalSinceReferenceDate: minute(date) * 60 + seconds)
                    }
                ))
                if timeZone != .current {
                    LabeledContent("Часовой пояс", value: timeZone.identifier)
                }
                Picker("Напоминание", selection: $visit.reminderMinutes) {
                    Text("Нет").tag(nil as Int?)
                    ForEach(reminderChoices, id: \.self) { minutes in
                        Text(reminderLabel(minutes))
                            .tag(Optional(minutes))
                    }
                }
            } header: {
                Text("Запись")
            } footer: {
                if durationMinutes == nil {
                    Text("Конец должен быть позже начала. Максимальная длительность — 24 часа.")
                } else if record == nil, !rescheduling, !items.isEmpty {
                    Text("Сначала запишитесь в клинике, затем укажите здесь дату и время приёма.")
                }
            }

            Section {
                Button {
                    choosingFacility = true
                } label: {
                    LabeledContent("Клиника", value: visit.facility?.facility.name ?? "Не выбрана")
                }
                .sheet(isPresented: $choosingFacility) {
                    NavigationStack {
                        HealthFacilityPicker(
                            store: store, selection: $visit.facility.healthPickerRecord(in: store, babyID: baby.id)
                        )
                    }
                }
            } footer: {
                Text("Клинику можно не указывать.")
            }

            if !choices.isEmpty {
                Section {
                    HealthPlanChoices(
                        title: "Пункты плана", choices: choices, selected: visit.items,
                        identity: \.key, groupsByKind: true, isExpanded: $showsPlan
                    ) { item, selected in
                        if selected {
                            visit.items.append(item)
                            if visit.title.healthFieldValue == nil {
                                visit.title = item.title
                            }
                        } else {
                            visit.items.removeAll { $0.key == item.key }
                        }
                    }
                }
            }

            Section {
                DisclosureGroup("Дополнительные сведения", isExpanded: $showsDetails) {
                    if timeZone != .current {
                        Button("Использовать текущий часовой пояс") {
                            visit.timeZoneID = TimeZone.current.identifier
                        }
                    }
                    TextField("Врач", text: $visit.doctor.healthField)
                    TextField("Кабинет", text: $visit.room.healthField)
                    TextField("Заметка", text: $visit.note.healthField, axis: .vertical)
                }
            }
        }
        .disabled(operation != nil)
        .navigationTitle(rescheduling ? "Перенести визит" : record == nil ? "Новый визит" : "Изменить визит")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Отмена") { dismiss() }
                    .disabled(operation != nil)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Сохранить", action: save)
                    .disabled(
                        operation != nil || title == nil
                            || durationMinutes == nil
                            || (rescheduling && (visit.start <= Date() || visit.start == originalStart))
                    )
            }
        }
        .interactiveDismissDisabled(operation != nil)
        .onAppear { draftPresented.wrappedValue = true }
        .onDisappear {
            operation?.cancel()
            draftPresented.wrappedValue = false
        }
        .onChange(of: store.epoch) { dismiss() }
        .healthVisitError($error)
    }

    @ViewBuilder
    private func timeRow(_ label: String, field: TimeField, selection: Binding<Date>) -> some View {
        Button {
            timeField = timeField == field ? nil : field
        } label: {
            LabeledContent(label, value: selection.wrappedValue.formatted(
                Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: timeZone)
            ))
        }
        if timeField == field {
            DatePicker(label, selection: selection)
                .datePickerStyle(.wheel)
                .labelsHidden()
                .environment(\.timeZone, timeZone)
        }
    }

    private var title: String? {
        visit.title.healthFieldValue ?? visit.items.first?.title.healthFieldValue
    }

    private func minute(_ date: Date) -> Double {
        floor(date.timeIntervalSinceReferenceDate / 60)
    }

    private var originalStart: Date? {
        guard let record, case let .visit(original) = record.body else { return nil }

        return original.start
    }

    private var reminderChoices: [Int] {
        Set([15, 30, 60, 120, 1440] + [visit.reminderMinutes].compactMap(\.self)).sorted()
    }

    private func reminderLabel(_ minutes: Int) -> String {
        guard (1 ... 1440).contains(minutes) else { return "\(minutes.formatted()) мин" }

        return Duration.seconds(Double(minutes) * 60).formatted(.units(width: .wide))
    }

    private var durationMinutes: Int? {
        let minutes = Int(minute(end) - minute(visit.start))
        guard minutes > 0 else { return nil }
        // Keep an unchanged duration imported from Calendar, even if it exceeds a day.
        guard minutes <= 1440 || (record != nil && minutes == visit.durationMinutes) else { return nil }

        return minutes
    }

    private func save() {
        guard let title, let durationMinutes else { return }
        let projection = HealthProjection(baby: baby, records: store.records)
        let previousItems = record?.healthLinkedVisit?.items ?? []
        guard visit.items.allSatisfy({
            (visit.start == originalStart && previousItems.contains($0))
                || projection.healthOptionalDoseIsActionable($0, visitDate: visit.start, timeZone: timeZone)
        }) else {
            error = "Дата визита вне расчётного периода или доза больше не актуальна. Выберите другую дату либо отвяжите дозу."
            return
        }
        var value = visit
        value.title = title
        value.durationMinutes = durationMinutes
        value.doctor = value.doctor?.healthFieldValue
        value.room = value.room?.healthFieldValue
        value.note = value.note?.healthFieldValue
        let now = Date()
        let movedScheduledVisit = value.start != originalStart
            && (value.status.hasScheduledTime || value.status == .awaiting)
        let extendedAwaitingVisit = value.status == .awaiting
            && durationMinutes != visit.durationMinutes && value.end > now
        if record == nil || rescheduling || movedScheduledVisit || extendedAwaitingVisit {
            if value.end <= now {
                value.status = .awaiting
            } else {
                value.status = record == nil ? .planned : .rescheduled
            }
            value.snoozeUntil = nil
        }
        operation = Task {
            defer { operation = nil }
            do {
                let createdID: UUID?
                if var record {
                    record.body = .visit(value)
                    try await store.save([record], epoch: epoch)
                    createdID = nil
                } else {
                    let created = HealthRecord(babyID: baby.id, body: .visit(value))
                    try await store.create([created], epoch: epoch)
                    createdID = created.id
                }
                try Task.checkCancellation()
                if let createdID {
                    onCreated(createdID)
                }
                dismiss()
            } catch is CancellationError {
                return
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

extension View {
    func healthVisitError(_ message: Binding<String?>) -> some View {
        alert("Не удалось сохранить изменения", isPresented: .healthError(message)) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }
}
