import SwiftUI

struct HealthVisitDetailView: View {
    let store: HealthStore
    let baby: Baby
    let id: UUID
    @Environment(\.healthDraftPresented) private var draftPresented
    @Environment(\.healthVisitMeasurement) private var visitMeasurement
    @State private var epoch: UUID
    @State private var sheet: Sheet?
    @State private var calendarSheet: HealthCalendarIntegrationView.CalendarSheet?
    @State private var calendarDismissals = 0
    @State private var confirmsCancellation = false
    @State private var choosesMeasurement = false
    @State private var operation: Task<Void, Never>?
    @State private var error: String?

    private enum Sheet: String, Identifiable {
        case edit, reschedule, outcome, vaccine

        var id: Self {
            self
        }
    }

    init(store: HealthStore, baby: Baby, id: UUID) {
        self.store = store
        self.baby = baby
        self.id = id
        _epoch = State(initialValue: store.epoch)
    }

    private var projection: HealthProjection {
        HealthProjection(baby: baby, records: store.records)
    }

    var body: some View {
        if store.epoch == epoch, let record = projection.visits.first(where: { $0.id == id }),
           case let .visit(visit) = record.body
        {
            let facts = projection.facts.filter { record in
                guard case let .fact(fact) = record.body else { return false }

                return fact.visitID == id
            }
            Form {
                Section {
                    Text(visit.title)
                        .font(.title.bold())
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                }
                if awaitsOutcome(visit) {
                    Section {
                        Button("Записать итог") { show(.outcome) }
                            .font(.headline)
                    }
                }
                summary(visit)
                calendar(record, visit: visit)
                if !visit.items.isEmpty {
                    Section("Пункты плана") {
                        ForEach(visit.items) { item in
                            NavigationLink(value: HealthRoute.plan(item.key)) {
                                Text(item.title)
                            }
                        }
                    }
                }
                if !facts.isEmpty {
                    Section("Записанные результаты") {
                        ForEach(facts) { record in
                            if case let .fact(fact) = record.body {
                                NavigationLink(value: HealthRoute.fact(record.id)) {
                                    Text(fact.title)
                                }
                            }
                        }
                    }
                }
                actions(record, visit: visit)
            }
            .navigationTitle("Визит")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Изменить") { show(.edit) }
                }
            }
            .disabled(operation != nil)
            .sheet(item: $calendarSheet, onDismiss: { calendarDismissals += 1 }) { sheet in
                switch sheet {
                case let .copy(visit, completion):
                    HealthCalendarCopyEditor(visit: visit, completion: completion)
                case let .picker(visit, link):
                    HealthCalendarEventPicker(visit: visit, link: link)
                }
            }
            .sheet(item: $sheet, onDismiss: { draftPresented.wrappedValue = false }) { sheet in
                NavigationStack {
                    switch sheet {
                    case .edit, .reschedule:
                        HealthVisitEditor(
                            store: store, baby: baby, items: visit.items,
                            record: record, rescheduling: sheet == .reschedule
                        )
                    case .outcome:
                        HealthVisitOutcomeEditor(store: store, baby: baby, record: record, visit: visit)
                    case .vaccine:
                        HealthFactEditor(
                            store: store, baby: baby, kind: .vaccine, items: [], visitID: id
                        )
                    }
                }
            }
            .onDisappear { operation?.cancel() }
            .healthVisitError($error)
        } else {
            ContentUnavailableView("Визит недоступен", systemImage: "calendar")
        }
    }

    private func summary(_ visit: MedicalVisit) -> some View {
        let zone = TimeZone(identifier: visit.timeZoneID) ?? .current
        return Section("Запись") {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                Text(visit.start.formatted(Date.FormatStyle(date: .complete, time: .omitted, timeZone: zone)))
                    .font(.headline)
                Text(healthCalendarTime(start: visit.start, end: visit.end, timeZone: zone))
                    .foregroundStyle(.secondary)
            }
            .healthCalendarCard(color: .accentColor)
            LabeledContent("Статус") {
                Text(status(visit)).foregroundStyle(.primary)
            }
            LabeledContent("Часовой пояс", value: zoneLabel(zone, at: visit.start))
            LabeledContent("Длительность", value: "\(visit.durationMinutes) мин")
            if let reminder = visit.reminderMinutes {
                LabeledContent("Напоминание", value: "За \(reminder) мин")
            }
            if let day = visit.actualDay?.healthDate {
                LabeledContent("Фактическая дата") {
                    Text(day.formatted(
                        Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: CivilDay.healthCalendar.timeZone)
                    ))
                }
            }
            if let snooze = visit.snoozeUntil, snooze > Date(), awaitsOutcome(visit) {
                LabeledContent("Вопрос отложен до", value: snooze.formatted(date: .abbreviated, time: .shortened))
            }
            if let doctor = visit.doctor {
                LabeledContent("Врач", value: doctor)
            }
            if let room = visit.room {
                LabeledContent("Кабинет", value: room)
            }
            if let facility = visit.facility?.facility {
                LabeledContent("Клиника") {
                    Text(facility.name).foregroundStyle(.primary)
                }
                if let address = facility.address {
                    Text(address)
                }
                HealthFacilityRouteButton(facility: facility)
            }
            if let note = visit.note {
                Text(note)
            }
        }
    }

    private func zoneLabel(_ zone: TimeZone, at date: Date) -> String {
        let seconds = zone.secondsFromGMT(for: date)
        let minutes = abs(seconds) / 60
        let sign = seconds < 0 ? "−" : "+"
        let offset = if minutes == 0 {
            "UTC"
        } else if minutes % 60 == 0 {
            "UTC\(sign)\(minutes / 60)"
        } else {
            "UTC\(sign)\(minutes / 60):\(String(format: "%02d", minutes % 60))"
        }
        let style: TimeZone.NameStyle = zone.isDaylightSavingTime(for: date) ? .daylightSaving : .standard
        guard let name = zone.localizedName(for: style, locale: .current) else { return offset }

        return "\(name) (\(offset))"
    }

    private func actions(_ record: HealthRecord, visit: MedicalVisit) -> some View {
        Section("Действия") {
            if !awaitsOutcome(visit), visit.status == .partial || visit.status == .completed {
                Button("Уточнить итог") { show(.outcome) }
            }
            if awaitsOutcome(visit) || visit.status == .partial || visit.status == .completed {
                Button("Записать прививку") { show(.vaccine) }
            }
            if awaitsOutcome(visit) {
                Button("Спросить завтра") {
                    change(record, visit: visit) {
                        $0.status = .awaiting
                        $0.snoozeUntil = Calendar.current.date(byAdding: .day, value: 1, to: Date())
                    }
                }
            }
            if visit.status != .completed && visit.status != .partial {
                Button("Перенести визит") { show(.reschedule) }
            }
            if visit.status.hasScheduledTime || visit.status == .awaiting {
                Button("Отменить визит", role: .destructive) { confirmsCancellation = true }
                    .alert("Отменить визит?", isPresented: $confirmsCancellation) {
                        Button("Отменить визит", role: .destructive) {
                            change(record, visit: visit) {
                                $0.status = .cancelled
                                $0.snoozeUntil = nil
                            }
                        }
                        Button("Оставить визит", role: .cancel) {}
                    } message: {
                        Text("Пункты останутся в плане, а сохранённые результаты не изменятся.")
                    }
            }
            if let actualDay = visit.actualDay {
                Button("Добавить измерение") { choosesMeasurement = true }
                    .confirmationDialog("Что измерили?", isPresented: $choosesMeasurement, titleVisibility: .visible) {
                        ForEach(MeasurementType.allCases, id: \.self) { type in
                            Button(type.label) {
                                visitMeasurement.wrappedValue = MeasurementPresentation(
                                    measurement: ChildMeasurement(
                                        babyID: baby.id, type: type,
                                        measuredAt: actualDay.date(calendar: .current) ?? Date(), value: 0
                                    ),
                                    isNew: true
                                )
                            }
                        }
                        Button("Отмена", role: .cancel) {}
                    }
            }
        }
    }

    private func calendar(_ record: HealthRecord, visit: MedicalVisit) -> some View {
        HealthCalendarIntegrationView(
            babyID: baby.id, visitID: id, title: visit.title, doctor: visit.doctor ?? "",
            facility: visit.facility?.facility.name ?? "", start: visit.start, durationMinutes: visit.durationMinutes,
            timeZoneID: visit.timeZoneID, calendarSheet: $calendarSheet, calendarDismissals: calendarDismissals
        ) { start, duration in
            var updated = visit
            updated.start = start
            updated.durationMinutes = duration
            if updated.status.hasScheduledTime || updated.status == .awaiting {
                if updated.end <= Date() {
                    updated.status = .awaiting
                } else if start != visit.start || updated.status == .awaiting {
                    updated.status = .rescheduled
                }
                updated.snoozeUntil = nil
            }
            var replacement = record
            replacement.body = .visit(updated)
            try await store.save([replacement], epoch: epoch)
        }
    }

    private func show(_ value: Sheet) {
        draftPresented.wrappedValue = true
        sheet = value
    }

    private func awaitsOutcome(_ visit: MedicalVisit) -> Bool {
        visit.status == .awaiting || (visit.status.hasScheduledTime && visit.end <= Date())
    }

    private func status(_ visit: MedicalVisit) -> String {
        if awaitsOutcome(visit) {
            return "Ожидает подтверждения"
        }

        return switch visit.status {
        case .planned: "Запланирован"
        case .awaiting: "Ожидает подтверждения"
        case .completed: "Завершён"
        case .partial: "Выполнен частично"
        case .cancelled: "Отменён"
        case .rescheduled: "Перенесён"
        case .needsPlanning: "Нужна запись"
        }
    }

    private func change(_ record: HealthRecord, visit: MedicalVisit, update: (inout MedicalVisit) -> Void) {
        var value = visit
        update(&value)
        var replacement = record
        replacement.body = .visit(value)
        operation = Task {
            defer { operation = nil }
            do {
                try await store.save([replacement], epoch: epoch)
            } catch is CancellationError {
                return
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

extension EnvironmentValues {
    @Entry var healthVisitMeasurement: Binding<MeasurementPresentation?> = .constant(nil)
}
