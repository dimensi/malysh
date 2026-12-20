import SwiftUI

struct HealthVisitEditor: View {
    let store: HealthStore
    let baby: Baby
    let items: [HealthPlanItem]
    private let rescheduling: Bool
    private let onCreated: (UUID) -> Void

    private static let durationPresets = [15, 30, 45, 60, 90, 120]
    private static let customDuration = -1

    @Environment(\.dismiss) private var dismiss
    @Environment(\.healthDraftPresented) private var draftPresented
    @State private var record: HealthRecord?
    @State private var epoch: UUID
    @State private var visit: MedicalVisit
    @State private var initialVisit: MedicalVisit
    @State private var end: Date
    @State private var initialEnd: Date
    @State private var showsCustomEnd: Bool
    @State private var confirmsClose = false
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
                title: items.first?.title ?? "", start: Self.defaultStart(for: items), durationMinutes: 60,
                facility: items.first?.facility, items: items
            )
        }
        _visit = State(initialValue: initialVisit)
        _initialVisit = State(initialValue: initialVisit)
        _end = State(initialValue: initialVisit.end)
        _initialEnd = State(initialValue: initialVisit.end)
        _showsCustomEnd = State(initialValue: !Self.durationPresets.contains(initialVisit.durationMinutes))
    }

    private var timeZone: TimeZone {
        TimeZone(identifier: visit.timeZoneID) ?? .current
    }

    private var zoneCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone

        return calendar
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
                HealthInputField(
                    label: "Название",
                    text: $visit.title,
                    prompt: record == nil ? "Например, осмотр педиатра" : ""
                )
                DatePicker("Дата", selection: startDateBinding, displayedComponents: .date)
                    .environment(\.calendar, zoneCalendar)
                    .environment(\.timeZone, timeZone)
                DatePicker("Время", selection: startTimeBinding, displayedComponents: .hourAndMinute)
                    .environment(\.calendar, zoneCalendar)
                    .environment(\.timeZone, timeZone)
                Picker("Продолжительность", selection: durationPresetBinding) {
                    ForEach(Self.durationPresets, id: \.self) { minutes in
                        Text(durationLabel(minutes)).tag(minutes)
                    }
                    Text("Другое…").tag(Self.customDuration)
                }
                if showsCustomEnd {
                    DatePicker("Окончание", selection: endTimeBinding, in: visit.start...,
                               displayedComponents: [.date, .hourAndMinute])
                        .environment(\.calendar, zoneCalendar)
                        .environment(\.timeZone, timeZone)
                }
                Picker("Напоминание", selection: $visit.reminderMinutes) {
                    Text("Нет").tag(nil as Int?)
                    ForEach(reminderChoices, id: \.self) { minutes in
                        Text(durationLabel(minutes))
                            .tag(Optional(minutes))
                    }
                }
                if timeZone != .current {
                    LabeledContent("Часовой пояс", value: timeZone.identifier)
                    Button("Использовать текущий часовой пояс") {
                        visit.timeZoneID = TimeZone.current.identifier
                    }
                }
            } header: {
                Text("Запись")
            } footer: {
                if durationMinutes == nil {
                    Text("Конец должен быть позже начала. Максимальная длительность — 24 часа.")
                }
            }

            Section("Место") {
                HealthSelectionRow(
                    label: "Клиника",
                    value: visit.facility?.facility.name ?? "",
                    placeholder: "Выбрать"
                ) {
                    HealthFacilityPicker(
                        store: store, selection: $visit.facility.healthPickerRecord(in: store, babyID: baby.id)
                    )
                }
                HealthSelectionRow(label: "Врач", value: visit.doctor ?? "", placeholder: "Выбрать или ввести") {
                    doctorPicker
                }
                HealthInputField(label: "Кабинет", text: $visit.room.healthOptionalText(), prompt: "Необязательно")
            }

            if !choices.isEmpty {
                Section {
                    NavigationLink {
                        HealthPlanLinkPicker(
                            title: "Связанные назначения",
                            choices: choices,
                            selected: visit.items,
                            key: { $0.key },
                            showsKindGroups: true,
                            onToggle: togglePlanItem
                        )
                    } label: {
                        LabeledContent("Связанные назначения", value: "\(visit.items.count)")
                    }
                    .accessibilityIdentifier("health.visit.planLink")
                }
            }

            Section {
                HealthNotesField(text: $visit.note)
            }
        }
        .disabled(operation != nil)
        .navigationTitle(rescheduling ? "Перенести визит" : record == nil ? "Новый визит" : "Изменить визит")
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
                    save()
                } label: {
                    Image(systemName: "checkmark")
                }
                .accessibilityLabel("Сохранить")
                .disabled(
                    operation != nil || title == nil
                        || durationMinutes == nil
                        || (rescheduling && (visit.start <= Date() || visit.start == originalStart))
                )
            }
        }
        .interactiveDismissDisabled(hasChanges || operation != nil)
        .onAppear { draftPresented.wrappedValue = true }
        .onDisappear {
            operation?.cancel()
            draftPresented.wrappedValue = false
        }
        .onChange(of: store.epoch) { _, _ in dismiss() }
        .healthVisitError($error)
    }

    private var doctorPicker: some View {
        let suggestions = HealthDoctorSuggestions.items(store: store, babyID: baby.id, clinicID: visit.facility?.id)

        return HealthValuePicker(
            title: "Врач",
            searchPrompt: "Поиск врача",
            knownTitle: "Из истории",
            recentTitle: "Из истории",
            known: suggestions,
            recent: [],
            selection: $visit.doctor
        )
    }

    // MARK: - Date and duration bindings

    private var startDateBinding: Binding<Date> {
        Binding {
            visit.start
        } set: { date in
            var components = zoneCalendar.dateComponents([.year, .month, .day], from: date)
            let time = zoneCalendar.dateComponents([.hour, .minute, .second], from: visit.start)
            components.hour = time.hour
            components.minute = time.minute
            components.second = time.second
            let newStart = zoneCalendar.date(from: components) ?? date
            end = end.addingTimeInterval(newStart.timeIntervalSince(visit.start))
            visit.start = newStart
        }
    }

    private var startTimeBinding: Binding<Date> {
        Binding {
            visit.start
        } set: { time in
            // The wheels select minutes; keep the start's seconds in the stored interval.
            let seconds = visit.start.timeIntervalSinceReferenceDate - minute(visit.start) * 60
            let newStart = Date(timeIntervalSinceReferenceDate: minute(time) * 60 + seconds)
            end = end.addingTimeInterval(newStart.timeIntervalSince(visit.start))
            visit.start = newStart
        }
    }

    private var endTimeBinding: Binding<Date> {
        Binding {
            end
        } set: { date in
            // The wheels select minutes; keep the start's seconds in the stored interval.
            let seconds = visit.start.timeIntervalSinceReferenceDate - minute(visit.start) * 60
            end = Date(timeIntervalSinceReferenceDate: minute(date) * 60 + seconds)
        }
    }

    private var durationPresetBinding: Binding<Int> {
        Binding {
            if let preset = Self.durationPresets.first(where: { $0 == selectedDurationMinutes }) {
                return preset
            }

            return Self.customDuration
        } set: { newValue in
            if newValue == Self.customDuration {
                showsCustomEnd = true
            } else {
                showsCustomEnd = false
                end = visit.start.addingTimeInterval(Double(newValue) * 60)
            }
        }
    }

    private var selectedDurationMinutes: Int? {
        let minutes = Int(minute(end) - minute(visit.start))
        guard minutes > 0 else { return nil }

        return minutes
    }

    private func minute(_ date: Date) -> Double {
        floor(date.timeIntervalSinceReferenceDate / 60)
    }

    // MARK: - Values

    private var hasChanges: Bool {
        visit != initialVisit || end != initialEnd
    }

    private var title: String? {
        visit.title.healthFieldValue ?? visit.items.first?.title.healthFieldValue
    }

    private var originalStart: Date? {
        guard let record, case let .visit(original) = record.body else { return nil }

        return original.start
    }

    private var reminderChoices: [Int] {
        Set([15, 30, 60, 120, 1440] + [visit.reminderMinutes].compactMap(\.self)).sorted()
    }

    private func durationLabel(_ minutes: Int) -> String {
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

    private func togglePlanItem(_ item: HealthPlanItem, selected: Bool) {
        if selected {
            visit.items.append(item)
            if visit.title.healthFieldValue == nil {
                visit.title = item.title
            }
        } else {
            visit.items.removeAll { $0.key == item.key }
        }
    }

    /// A new booking pre-fills the recommended civil day at 10:00 local when it is still ahead; otherwise now.
    private static func defaultStart(for items: [HealthPlanItem]) -> Date {
        let calendar = Calendar.current
        let now = Date()
        guard let recommended = items.compactMap(\.recommended).min(by: {
            ($0.healthDate ?? .distantFuture) < ($1.healthDate ?? .distantFuture)
        }) else { return now }
        var components = DateComponents()
        components.year = recommended.year
        components.month = recommended.month
        components.day = recommended.day
        components.hour = 10

        guard let candidate = calendar.date(from: components), candidate > now else { return now }

        return candidate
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
