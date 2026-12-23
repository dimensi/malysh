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
    @Environment(\.scenePhase) private var scenePhase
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

    struct DraftSnapshot: Codable, Equatable, Sendable {
        let recordRevision: UUID?
        let creationID: UUID
        let visit: MedicalVisit
        let end: Date
        let showsCustomEnd: Bool
    }

    @State private var creationID = UUID()
    @State private var didLoadDraft = false
    @State private var skipsDraft = false
    @State private var savedDraft: DraftSnapshot?
    @State private var offersDraft = false
    @State private var dismissAfterRecoveryError = false
    @State private var draftReadFailed = false
    @State private var draftReadMessage: LocalizedStringKey = "Черновик недоступен. Повторите попытку или удалите его."
    @State private var draftDeleteFailed = false
    @State private var failedClosingDraft = false
    @State private var recoveryNotice = false
    @State private var recoveryMessage: LocalizedStringKey = "Связанный визит или доза больше недоступны. Проверьте данные перед сохранением."
    @State private var draftContext: HealthDraftContext

    private var canUpdateUI: Bool {
        !Task.isCancelled && store.canAccessEditor(babyID: baby.id, epoch: epoch)
    }

    private var draftSnapshot: DraftSnapshot {
        DraftSnapshot(
            recordRevision: record?.revision, creationID: creationID,
            visit: visit, end: end, showsCustomEnd: showsCustomEnd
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

    private func queueDraft(_ value: DraftSnapshot?) {
        guard didLoadDraft, !skipsDraft else { return }
        store.queueEditorDraft(value, context: draftContext, creationID: record == nil ? creationID : nil,
                               babyID: baby.id, epoch: epoch)
    }

    private func clearRecoveryDraft(unknownCreation: Bool = false) async throws {
        guard !skipsDraft else { return }
        let id = record == nil && !unknownCreation ? (savedDraft?.creationID ?? creationID) : nil
        try await store.removeEditorDraft(context: draftContext, creationID: id, babyID: baby.id, epoch: epoch)
    }

    private func loadRecoveryDraft() async {
        guard store.isReady, !didLoadDraft, !skipsDraft else { return }
        do {
            let saved = try await store.readEditorDraft(
                DraftSnapshot.self, context: draftContext, babyID: baby.id, epoch: epoch
            )
            guard !Task.isCancelled, store.epoch == epoch else { return }
            didLoadDraft = true
            if let saved, record == nil, store.records.contains(where: { $0.id == saved.creationID }) {
                store.queueEditorDraft(DraftSnapshot?.none, context: draftContext,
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
        store: HealthStore, baby: Baby, items: [HealthPlanItem],
        record: HealthRecord? = nil, rescheduling: Bool = false, onCreated: @escaping (UUID) -> Void = { _ in }
    ) {
        self.store = store
        self.baby = baby
        self.items = items
        self.rescheduling = rescheduling
        self.onCreated = onCreated
        _draftContext = State(initialValue: .visit(recordID: record?.id, rescheduling: rescheduling, items: items))
        _record = State(initialValue: record)
        _epoch = State(initialValue: store.epoch)
        let initialVisit: MedicalVisit
        if let record, case let .visit(visit) = record.body {
            initialVisit = visit
        } else {
            let title = items.first?.title ?? ""
            initialVisit = MedicalVisit(
                title: title, start: Self.defaultStart(for: items), durationMinutes: 60,
                facility: items.first?.facility, items: items,
                titleIsAutomatic: title.healthFieldValue.map { $0 != "Визит" }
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
        let options = visit.items + existing + items + snapshots + projection.linkablePlanItems
        return options.filter { candidate in
            guard seen.insert(candidate.key).inserted else { return false }
            if existing.contains(candidate) || visit.items.contains(where: { $0.key == candidate.key }) {
                return true
            }

            return !projection.completedKeys.contains(candidate.key)
                && projection.healthOptionalDoseIsActionable(candidate)
        }
    }

    var body: some View {
        let choices = choices
        Form {
            Section {
                HealthInputField(
                    label: "Название",
                    text: Binding(
                        get: { visit.displayTitle },
                        set: {
                            visit.title = $0
                            visit.titleIsAutomatic = $0.healthFieldValue == nil
                        }
                    ),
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
                    if visit.items.isEmpty {
                        NavigationLink {
                            visitPlanPicker(choices: choices)
                        } label: {
                            Label("Связать с планом", systemImage: "plus")
                                .frame(minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
                        }
                        .accessibilityIdentifier("health.visit.planLink")
                    } else if visit.items.count == 1, let item = visit.items.first {
                        HealthSelectionRow(label: "По плану", value: planLinkTitle(item)) {
                            visitPlanPicker(choices: choices)
                        }
                        .accessibilityIdentifier("health.visit.planLink")
                    } else {
                        HealthSelectionRow(label: "По плану", value: HealthPlanCount.label(visit.items.count)) {
                            visitPlanPicker(choices: choices)
                        }
                        .accessibilityIdentifier("health.visit.planLink")
                    }
                }
            }

            Section {
                HealthNotesField(text: $visit.note)
            }
        }
        .disabled(operation != nil)
        .navigationTitle(navigationTitle)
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
                    Button("Закрыть без сохранения", role: .destructive) {
                        discardRecoveryDraft(close: true)
                    }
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
        .disabled(!didLoadDraft)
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
                    let itemsValid = canConfirmItems(snapshot.visit)
                    let stalePlanLinks = hasStalePlanLinks(snapshot.visit) || hasUnavailablePlanLinks(snapshot.visit)
                    visit = snapshot.visit
                    end = snapshot.end
                    showsCustomEnd = snapshot.showsCustomEnd
                    creationID = snapshot.creationID
                    savedDraft = nil
                    if !itemsValid || stalePlanLinks {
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
                Button("Закрыть без удаления", role: .destructive) { dismiss() }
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

    private var navigationTitle: LocalizedStringKey {
        if rescheduling {
            return "Перенести визит"
        }
        if record == nil {
            return "Новый визит"
        }
        return "Изменить визит"
    }

    private var doctorPicker: some View {
        let suggestions = HealthDoctorSuggestions.items(store: store, babyID: baby.id, clinicID: visit.facility?.id)

        return HealthValuePicker(
            title: "Врач",
            searchPrompt: "Поиск врача",
            manualSearchHint: "Введите имя или фамилию врача, затем выберите «Использовать …».",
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
        guard (1 ... 1440).contains(minutes) else {
            return String(localized: "\(minutes.formatted()) мин")
        }

        return Duration.seconds(Double(minutes) * 60).formatted(.units(width: .wide))
    }

    private var durationMinutes: Int? {
        let minutes = Int(minute(end) - minute(visit.start))
        guard minutes > 0 else { return nil }
        // Keep an unchanged duration imported from Calendar, even if it exceeds a day.
        guard minutes <= 1440 || (record != nil && minutes == visit.durationMinutes) else { return nil }

        return minutes
    }

    private func visitPlanPicker(choices: [HealthPlanItem]) -> some View {
        HealthPlanLinkPicker(
            title: "Пункты плана",
            choices: choices,
            initialSelection: visit.items,
            key: { $0.key },
            showsKindGroups: true,
            isolatesStructuredDose: false,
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

    private func applyPlanSelection(_ selected: [HealthPlanItem]) {
        visit = Self.applyingPlanSelection(selected, to: visit)
    }

    /// Recomputes only titles explicitly owned by plan selection. Legacy visits without the
    /// provenance flag may carry a user-entered title equal to a linked item and stay untouched.
    static func applyingPlanSelection(_ selected: [HealthPlanItem], to visit: MedicalVisit) -> MedicalVisit {
        var updated = visit
        var seen = Set<String>()
        updated.items = selected.filter { seen.insert($0.key).inserted }
        let hasAutomaticTitle = updated.titleIsAutomatic == true || updated.title.healthFieldValue == nil
        guard hasAutomaticTitle else { return updated }
        if let first = updated.items.first {
            updated.title = first.title
            updated.titleIsAutomatic = first.title != "Визит"
        } else {
            updated.title = "Визит"
            updated.titleIsAutomatic = true
        }
        return updated
    }

    /// Pre-fills a new booking with a future recommended day at 10:00, or the next sensible
    /// daytime half-hour slot for a standalone visit. Saved visits are never changed.
    static func defaultStart(
        for items: [HealthPlanItem], now: Date = Date(), timeZone: TimeZone = .current
    ) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let today = CivilDay(date: now, timeZone: timeZone)
        let recommended = items.compactMap(\.recommended).min {
            ($0.healthDate ?? .distantFuture) < ($1.healthDate ?? .distantFuture)
        }
        if let recommended, let dayDate = recommended.date(calendar: calendar),
           let recommendedDate = recommended.healthDate,
           let todayDate = today.healthDate,
           recommendedDate >= calendar.startOfDay(for: todayDate),
           let candidate = calendar.date(bySettingHour: 10, minute: 0, second: 0, of: dayDate),
           candidate > now
        {
            return candidate
        }

        return nextDaytimeSlot(after: now, calendar: calendar)
    }

    private static func nextDaytimeSlot(after now: Date, calendar: Calendar) -> Date {
        let startOfDay = calendar.startOfDay(for: now)
        let step: TimeInterval = 30 * 60
        let elapsed = now.timeIntervalSince(startOfDay)
        let next = (floor(elapsed / step) + 1) * step
        let candidate = startOfDay.addingTimeInterval(next)
        let candidateDay = calendar.startOfDay(for: candidate)
        let hour = calendar.component(.hour, from: candidate)
        // The documented lower bound is 09:00 local, including the rounded half-hour slot.
        if hour < 9 {
            return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: candidateDay) ?? candidate
        }
        if hour >= 20 {
            let nextDay = calendar.date(byAdding: .day, value: 1, to: candidateDay) ?? candidateDay

            return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: nextDay) ?? candidate
        }

        return candidate
    }

    private func canConfirmItems(_ value: MedicalVisit) -> Bool {
        let projection = HealthProjection(baby: baby, records: store.records)
        let previousItems = record?.healthLinkedVisit?.items ?? []
        let zone = TimeZone(identifier: value.timeZoneID) ?? .current
        return value.items.allSatisfy {
            (value.start == originalStart && previousItems.contains($0))
                || projection.healthOptionalDoseIsActionable($0, visitDate: value.start, timeZone: zone)
        }
    }

    private func hasStalePlanLinks(_ value: MedicalVisit) -> Bool {
        HealthProjection(baby: baby, records: store.records).hasStaleNewPlanLinks(
            value.items, existing: record?.healthLinkedVisit?.items ?? [], excluding: record?.id
        )
    }

    private func hasUnavailablePlanLinks(_ value: MedicalVisit) -> Bool {
        HealthProjection(baby: baby, records: store.records).hasUnavailableNewPlanLinks(
            value.items, existing: record?.healthLinkedVisit?.items ?? []
        )
    }

    private func canCommit(_ value: MedicalVisit) -> Bool {
        store.canAccessEditor(babyID: baby.id, epoch: epoch)
            && canConfirmItems(value) && !hasStalePlanLinks(value) && !hasUnavailablePlanLinks(value)
    }

    private func showSaveError(_ error: Error, value: MedicalVisit) {
        guard canUpdateUI else { return }
        self.error = hasStalePlanLinks(value) || hasUnavailablePlanLinks(value)
            ?
            String(
                localized: "Некоторые связанные пункты недоступны или уже выполнены. Отвяжите их перед сохранением."
            )
            : error.localizedDescription
    }

    private func save() {
        guard let title, let durationMinutes else { return }
        guard canConfirmItems(visit) else {
            error = String(
                localized: "Дата визита вне расчётного периода или доза больше не актуальна. Выберите другую дату либо отвяжите дозу."
            )
            return
        }
        var value = visit
        value.title = title
        if visit.title.healthFieldValue == nil, let planTitle = value.items.first?.title.healthFieldValue {
            value.titleIsAutomatic = planTitle != "Визит"
        }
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
        let checkpoint = skipsDraft ? nil : store.queueEditorDraft(
            draftSnapshot, context: draftContext, creationID: record == nil ? creationID : nil,
            babyID: baby.id, epoch: epoch
        )
        let validatedValue = value
        operation = Task {
            defer { operation = nil }
            do {
                await checkpoint?.value
                try Task.checkCancellation()
                let validate: @MainActor @Sendable () -> Bool = {
                    canCommit(validatedValue)
                }
                let createdID: UUID?
                if var record {
                    record.body = .visit(value)
                    try await store.commit(creating: [], updating: [record], epoch: epoch, validating: validate)
                    createdID = nil
                } else {
                    let created = HealthRecord(id: creationID, babyID: baby.id, body: .visit(value))
                    try await store.commit(creating: [created], updating: [], epoch: epoch, validating: validate)
                    createdID = created.id
                }
                didLoadDraft = false
                try? await clearRecoveryDraft()
                guard canUpdateUI else { return }
                if let createdID {
                    onCreated(createdID)
                }
                dismiss()
            } catch is CancellationError {
                return
            } catch {
                showSaveError(error, value: validatedValue)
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
