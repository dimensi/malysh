import SwiftUI

struct HealthVisitEditor: View {
    let store: HealthStore
    let baby: Baby
    let items: [HealthPlanItem]
    private let rescheduling: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.healthDraftPresented) private var draftPresented
    @State private var record: HealthRecord?
    @State private var epoch: UUID
    @State private var visit: MedicalVisit
    @State private var duration: String
    @State private var choosingFacility = false
    @State private var showsDetails = false
    @State private var showsPlan = false
    @State private var operation: Task<Void, Never>?
    @State private var error: String?

    init(
        store: HealthStore, baby: Baby, items: [HealthPlanItem],
        record: HealthRecord? = nil, rescheduling: Bool = false
    ) {
        self.store = store
        self.baby = baby
        self.items = items
        self.rescheduling = rescheduling
        _record = State(initialValue: record)
        _epoch = State(initialValue: store.epoch)
        let initialVisit: MedicalVisit = if let record, case let .visit(visit) = record.body {
            visit
        } else {
            MedicalVisit(
                title: items.first?.title ?? "", start: Date(), facility: items.first?.facility, items: items
            )
        }
        _visit = State(initialValue: initialVisit)
        _duration = State(initialValue: String(initialVisit.durationMinutes))
    }

    private var timeZone: TimeZone {
        TimeZone(identifier: visit.timeZoneID) ?? .current
    }

    private var choices: [HealthPlanItem] {
        var seen = Set<String>()
        let plan = HealthProjection(baby: baby, records: store.records).planItems

        return (items + plan + visit.items).filter { seen.insert($0.key).inserted }
    }

    var body: some View {
        let choices = choices
        Form {
            Section("Запись") {
                TextField("Название", text: $visit.title)
                DatePicker("Дата и время", selection: $visit.start)
                    .environment(\.timeZone, timeZone)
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
                    DisclosureGroup("Пункты плана", isExpanded: $showsPlan) {
                        ForEach(choices) { item in
                            Toggle(item.title, isOn: Binding {
                                visit.items.contains { $0.key == item.key }
                            } set: { selected in
                                if selected {
                                    visit.items.append(item)
                                } else {
                                    visit.items.removeAll { $0.key == item.key }
                                }
                            })
                        }
                    }
                    if !showsPlan, !visit.items.isEmpty {
                        ForEach(visit.items) { item in
                            Text(item.title)
                                .foregroundStyle(.secondary)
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
                    LabeledContent("Длительность, мин") {
                        TextField("Длительность, мин", text: $duration)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                    }
                    TextField("Врач", text: $visit.doctor.healthField)
                    TextField("Кабинет", text: $visit.room.healthField)
                    TextField("Заметка", text: $visit.note.healthField, axis: .vertical)
                }
            } footer: {
                if durationMinutes == nil {
                    Text("Введите длительность от 1 до 1440 минут.")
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
                        operation != nil || visit.title.healthFieldValue == nil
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
        guard let minutes = Int(duration), minutes > 0 else { return nil }
        // Keep an unchanged duration imported from Calendar, even if it exceeds a day.
        guard minutes <= 1440 || (record != nil && minutes == visit.durationMinutes) else { return nil }

        return minutes
    }

    private func save() {
        guard let title = visit.title.healthFieldValue, let durationMinutes else { return }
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
                if var record {
                    record.body = .visit(value)
                    try await store.save([record], epoch: epoch)
                } else {
                    try await store.create([HealthRecord(babyID: baby.id, body: .visit(value))], epoch: epoch)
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

extension View {
    func healthVisitError(_ message: Binding<String?>) -> some View {
        alert("Не удалось сохранить изменения", isPresented: .healthError(message)) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }
}
