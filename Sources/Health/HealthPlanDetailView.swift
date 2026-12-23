import SwiftUI

struct HealthPlanDetailView: View {
    let store: HealthStore
    let baby: Baby
    let key: String
    let path: Set<HealthRoute>

    @Environment(\.dismiss) private var dismiss
    @Environment(\.healthDraftPresented) private var draftPresented

    private enum Editor: Identifiable {
        case plan(HealthPlanItem, HealthRecord?)
        case fact(HealthPlanItem)
        case newVisit(HealthPlanItem)
        case existingVisit(HealthPlanItem)
        case deferred(HealthPlanItem)
        case exempt(HealthPlanItem)
        case notApplicable(HealthPlanItem)
        case outcome(HealthRecord, MedicalVisit)

        var id: String {
            switch self {
            case .plan: "plan"
            case .fact: "fact"
            case .newVisit: "newVisit"
            case .existingVisit: "existingVisit"
            case .deferred: "deferred"
            case .exempt: "exempt"
            case .notApplicable: "notApplicable"
            case .outcome: "outcome"
            }
        }
    }

    @State private var editor: Editor?
    @State private var createdVisitID: UUID?
    @State private var openedVisitID: UUID?
    @State private var epoch: UUID
    @State private var operation: Task<Void, Never>?
    @State private var error: String?
    @State private var confirmsReset = false
    @State private var noteEdit: NoteEdit?
    @State private var noteError: String?
    @State private var isSavingNote = false
    @State private var ownsDraftPresentation = false
    @State private var confirmsNoteExit = false
    @State private var isLeavingNote = false

    private var noteNeedsProtection: Bool {
        noteEdit != nil || isSavingNote || isLeavingNote
    }

    private struct NoteEdit {
        let original: String?
        var text: String?
    }

    init(store: HealthStore, baby: Baby, key: String, path: Set<HealthRoute>) {
        self.store = store
        self.baby = baby
        self.key = key
        self.path = path
        _epoch = State(initialValue: store.epoch)
    }

    var body: some View {
        let projection = HealthProjection(baby: baby, records: store.records)
        let legacy = projection.legacyCalendarKeys.contains(key)
        let hasBaseline = projection.calendarBaseline(for: key) != nil
        let resetMessage = if !hasBaseline {
            String(localized: "Пункт больше не входит в актуальный календарь; сохранённые данные пункта будут удалены.")
        } else if legacy {
            String(
                localized: "Старая копия будет удалена; сроки снова будут по календарю. Заметка и клиника сохранятся."
            )
        } else {
            String(localized: "Перенос, медотвод и причина будут сняты. Заметка и клиника сохранятся.")
        }
        Group {
            if store.epoch == epoch, let item = projection.planItem(for: key) {
                details(item, projection: projection)
                    .navigationTitle(shortTitle(item.kind))
            } else if store.epoch == epoch, let text = noteEdit?.text, !text.isEmpty {
                ContentUnavailableView {
                    Label("Пункт недоступен", systemImage: "list.bullet")
                } description: {
                    Text(text)
                        .textSelection(.enabled)
                }
            } else {
                ContentUnavailableView("Пункт недоступен", systemImage: "list.bullet")
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(noteNeedsProtection)
        .interactiveDismissDisabled(noteNeedsProtection)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                if noteNeedsProtection {
                    Button {
                        healthDismissKeyboard()
                        confirmsNoteExit = true
                    } label: {
                        Label("Назад", systemImage: "chevron.backward")
                    }
                    .accessibilityIdentifier("health.plan.note.back")
                    .disabled(isSavingNote)
                    .confirmationDialog(
                        "Закрыть без сохранения?", isPresented: $confirmsNoteExit, titleVisibility: .visible
                    ) {
                        Button("Закрыть без сохранения", role: .destructive) {
                            isLeavingNote = true
                            noteEdit = nil
                            dismiss()
                        }
                        Button("Остаться", role: .cancel) {}
                    }
                }
            }
        }
        .disabled(operation != nil)
        .sheet(item: $editor, onDismiss: openCreatedVisit) { selection in
            HealthFormStack {
                switch selection {
                case let .plan(item, record):
                    HealthPlanEditor(store: store, baby: baby, item: item, record: record)
                case let .fact(item):
                    HealthFactEditor(store: store, baby: baby, kind: item.kind, items: [item])
                case let .newVisit(item):
                    HealthVisitEditor(store: store, baby: baby, items: [item]) { id in
                        createdVisitID = id
                    }
                case let .existingVisit(item):
                    HealthPlanVisitPicker(store: store, baby: baby, item: item)
                case let .deferred(item):
                    HealthPlanPersonalizationEditor(store: store, baby: baby, item: item, mode: .deferred)
                case let .exempt(item):
                    HealthPlanPersonalizationEditor(store: store, baby: baby, item: item, mode: .exempt)
                case let .notApplicable(item):
                    HealthPlanPersonalizationEditor(store: store, baby: baby, item: item, mode: .notApplicable)
                case let .outcome(record, visit):
                    HealthVisitOutcomeEditor(store: store, baby: baby, record: record, visit: visit)
                }
            }
        }
        .navigationDestination(item: $openedVisitID) { id in
            HealthDestinationView(store: store, baby: baby, route: .visit(id), ancestors: path)
        }
        .onAppear { updateDraftProtection() }
        .onChange(of: noteNeedsProtection) { updateDraftProtection() }
        .onChange(of: store.epoch) {
            operation?.cancel()
            noteEdit = nil
            releaseDraftProtection()
        }
        .onDisappear {
            operation?.cancel()
            if isLeavingNote || !noteNeedsProtection || store.epoch != epoch {
                releaseDraftProtection()
            }
        }
        .alert("Вернуть к календарю?", isPresented: $confirmsReset) {
            Button("Вернуть к календарю", role: .destructive) { resetToCalendar() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text(resetMessage)
        }
        .alert("Не удалось сохранить заметку", isPresented: .healthError($noteError)) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(noteError ?? "")
        }
        .alert("Не удалось вернуть пункт к календарю", isPresented: .healthError($error)) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
    }

    private func openCreatedVisit() {
        openedVisitID = createdVisitID
        createdVisitID = nil
    }

    private func updateDraftProtection() {
        guard !isLeavingNote else { return }
        if noteNeedsProtection, store.epoch == epoch {
            if !draftPresented.wrappedValue {
                ownsDraftPresentation = true
                draftPresented.wrappedValue = true
            }
        } else {
            releaseDraftProtection()
        }
    }

    private func releaseDraftProtection() {
        guard ownsDraftPresentation else { return }
        ownsDraftPresentation = false
        draftPresented.wrappedValue = false
    }

    private func shortTitle(_ kind: HealthKind) -> LocalizedStringKey {
        switch kind {
        case .vaccine: "Прививка"
        case .doctor: "Осмотр"
        case .exam: "Обследование"
        }
    }

    private func details(_ item: HealthPlanItem, projection: HealthProjection) -> some View {
        let manual = item.healthIsManualPlan
        let legacy = projection.legacyCalendarKeys.contains(item.key)
        let baseline = projection.calendarBaseline(for: item.key)
        let record = planRecord(item)
        let visits = linkedVisits(item, projection: projection)
        let attachCandidates = projection.visits.filter { record in
            guard let visit = record.healthLinkedVisit else { return false }
            return record.healthCanAttachPlan(item.key)
                && projection.healthOptionalDoseIsActionable(
                    item, visitDate: visit.start,
                    timeZone: TimeZone(identifier: visit.timeZoneID) ?? .current
                )
        }
        let completion: HealthRecord? = if case let .completed(value) = visitState(item, projection: projection) {
            value
        } else {
            nil
        }
        let todayDate = CivilDay(date: Date(), timeZone: .current).healthDate
        let due: Bool = if item.isReferenceOnly {
            true
        } else if let start = item.recommended?.healthDate, let todayDate {
            todayDate >= start
        } else {
            true
        }
        let canSchedule = !item.isReferenceOnly && !item.hasOnlyNewbornAge && !visits.contains { record in
            guard let visit = record.healthLinkedVisit else { return false }

            return (visit.status == .awaiting || visit.status.hasScheduledTime)
                && bookingIsCurrent(item, visit: visit, projection: projection)
        }

        // Keep other destinations and sheets closed until the inline draft is resolved, so their
        // presentation lifetimes cannot clear the shared draft flag while this draft is still alive.
        return List {
            header(item, baseline: baseline, legacy: legacy,
                   showsMoveControl: !manual && !legacy && item.disposition == .deferred && !due && canSchedule)
                .disabled(noteNeedsProtection)
            actions(item, projection: projection, due: due, canSchedule: canSchedule)
                .disabled(noteNeedsProtection)
            infoRow(item, baseline: baseline, projection: projection)
                .disabled(noteNeedsProtection)
            notes(item, manual: manual, legacy: legacy)
            visitsSection(item, visits: visits, candidates: attachCandidates)
                .disabled(noteNeedsProtection)
            history(item, facts: referenceFacts(item, projection: projection), completion: completion)
                .disabled(noteNeedsProtection)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if manual {
                    Button { editor = .plan(item, record) } label: {
                        Label("Изменить", systemImage: "pencil")
                    }
                    .accessibilityIdentifier("health.plan.edit")
                } else if !item.isReferenceOnly, !isOptionalDose(item) {
                    Menu {
                        if !legacy {
                            Button("Перенести срок", systemImage: "calendar.badge.clock") { editor = .deferred(item) }
                            Button("Указать медотвод", systemImage: "cross.case") { editor = .exempt(item) }
                            Button("Отметить как неприменимое", systemImage: "circle.slash") {
                                editor = .notApplicable(item)
                            }
                        }
                        if legacy || projection.personalizedKeys.contains(item.key) {
                            Button("Вернуть к календарю", systemImage: "arrow.counterclockwise") {
                                requestReset()
                            }
                        }
                    } label: {
                        Label("Ещё", systemImage: "ellipsis.circle")
                    }
                    .accessibilityIdentifier("health.plan.more")
                    .disabled(noteNeedsProtection)
                }
            }
        }
    }

    // MARK: - Header

    private func header(
        _ item: HealthPlanItem, baseline: HealthPlanItem?, legacy: Bool, showsMoveControl: Bool
    ) -> some View {
        Section {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                Text(item.displayTitle)
                    .font(.title2.bold())
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                statusBlock(item, baseline: baseline, legacy: legacy, showsMoveControl: showsMoveControl)
            }
        }
    }

    @ViewBuilder
    private func statusBlock(
        _ item: HealthPlanItem, baseline: HealthPlanItem?, legacy: Bool, showsMoveControl: Bool
    ) -> some View {
        if item.kind == .vaccine, let stage = item.displayDose {
            Text(stage)
                .foregroundStyle(.secondary)
        }
        timingRows(item, baseline: baseline)
        if let condition = item.condition, !condition.isEmpty {
            Label(item.displayCondition ?? condition, systemImage: "info.circle")
                .font(.subheadline)
        }
        if let facility = item.facility {
            HealthSavedFacilityRows(snapshot: facility)
        }
        if legacy {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                Label(
                    "Сохранена старая копия пункта календаря. Вернитесь к календарю, чтобы получать актуальные сроки.",
                    systemImage: "exclamationmark.triangle"
                )
                .font(AppDesign.Typography.detail)
                Button("Вернуть к календарю") { requestReset() }
            }
        }
        if showsMoveControl {
            Button("Изменить перенос") { editor = .deferred(item) }
        }
    }

    @ViewBuilder
    private func timingRows(_ item: HealthPlanItem, baseline: HealthPlanItem?) -> some View {
        if item.isReferenceOnly {
            referenceTiming(item)
        } else if item.disposition == .deferred {
            deferredTiming(item, baseline: baseline)
        } else {
            standardTiming(item)
        }
    }

    @ViewBuilder
    private func referenceTiming(_ item: HealthPlanItem) -> some View {
        Text("Сезонная вакцинация")
            .foregroundStyle(.secondary)
        if let age = item.displayAge {
            Text(age)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func deferredTiming(_ item: HealthPlanItem, baseline: HealthPlanItem?) -> some View {
        if let start = baseline?.recommended {
            LabeledContent("По календарю", value: HealthDateFormatting.range(start, baseline?.recommendedUntil))
        }
        if let age = item.displayAge {
            Text(age)
                .foregroundStyle(.secondary)
        }
        if let date = item.recommended {
            LabeledContent("Перенесено на", value: HealthDateFormatting.day(date))
        }
        if let reason = item.reason, !reason.isEmpty {
            LabeledContent("Причина", value: reason)
        }
        if baseline?.approximate == true || item.approximate == true {
            Text("Ориентировочный срок")
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func standardTiming(_ item: HealthPlanItem) -> some View {
        if item.disposition == .exempt {
            exemptionTiming(item)
        } else if item.disposition == .notApplicable {
            Label("Неприменимо", systemImage: "circle.slash")
        }
        if item.disposition != .normal, let reason = item.reason, !reason.isEmpty {
            LabeledContent("Причина", value: reason)
        }
        if isOptionalDose(item) {
            if let start = item.recommended {
                LabeledContent("Не раньше", value: HealthDateFormatting.day(start))
            }
            if let end = item.recommendedUntil {
                LabeledContent("До", value: HealthDateFormatting.day(end))
            }
        } else if let start = item.recommended {
            Text(HealthDateFormatting.range(start, item.recommendedUntil))
                .foregroundStyle(.secondary)
        }
        if let age = item.displayAge {
            Text(age)
                .foregroundStyle(.secondary)
        }
        if item.approximate == true {
            Text("Ориентировочный срок")
                .foregroundStyle(.secondary)
        }
        if item.yearWindow == true {
            Text("До конца календарного года")
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func exemptionTiming(_ item: HealthPlanItem) -> some View {
        Label("Медотвод", systemImage: "cross.case")
        if let until = item.exemptionUntil {
            LabeledContent("Действует до", value: HealthDateFormatting.day(until))
            if HealthExemptionPolicy.isExpired(until) {
                Label(
                    "Срок медотвода истёк. Обсудите с врачом дальнейшие действия; пункт не закрывается автоматически.",
                    systemImage: "exclamationmark.triangle"
                )
                .font(AppDesign.Typography.detail)
                .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Actions

    private enum VisitState {
        case completed(HealthRecord)
        case active(HealthRecord)
        case outcome(HealthRecord, MedicalVisit)
        case none
    }

    @ViewBuilder
    private func actions(
        _ item: HealthPlanItem, projection: HealthProjection, due: Bool, canSchedule: Bool
    ) -> some View {
        let state = visitState(item, projection: projection)
        if case let .completed(record) = state {
            Section {
                recordLink(record.id)
                    .listRowBackground(AppDesign.Palette.accent.opacity(0.16))
            }
        } else if case .none = state, !projection.healthOptionalDoseIsActionable(item) {
            EmptyView()
        } else {
            Section {
                VStack(spacing: AppDesign.Spacing.group) {
                    switch state {
                    case .completed:
                        EmptyView()
                    case let .active(record):
                        primaryLink(String(localized: "Открыть визит"), symbol: "calendar", route: .visit(record.id))
                        if projection.healthOptionalDoseIsActionable(item) {
                            secondaryButton(completionTitle(item.kind), symbol: completionSymbol(item.kind)) {
                                editor = .fact(item)
                            }
                        }
                    case let .outcome(record, visit):
                        if projection.healthOptionalDoseIsActionable(item) {
                            primaryButton(String(localized: "Записать результат"), symbol: "square.and.pencil") {
                                editor = .outcome(record, visit)
                            }
                            secondaryLink(
                                String(localized: "Открыть визит"), symbol: "calendar", route: .visit(record.id)
                            )
                        } else {
                            primaryLink(
                                String(localized: "Открыть визит"), symbol: "calendar", route: .visit(record.id)
                            )
                        }
                    case .none:
                        itemActions(item, projection: projection, due: due, canSchedule: canSchedule)
                    }
                }
            }
        }
    }

    private func isOptionalDose(_ item: HealthPlanItem) -> Bool {
        item.vaccineDose != nil || item.key.hasPrefix("optional-vaccine:")
    }

    private func visitState(_ item: HealthPlanItem, projection: HealthProjection) -> VisitState {
        let completed = projection.completedKeys.contains(item.key)
        let completion = referenceFacts(item, projection: projection).first { record in
            guard completed, case let .fact(fact) = record.body else { return false }

            return fact.items.contains { $0.key == item.key && !$0.isReferenceOnly }
        }
        if let completion {
            return .completed(completion)
        }

        let now = Date()
        let visits = linkedVisits(item, projection: projection)
        if let active = visits.first(where: { record in
            guard let visit = record.healthLinkedVisit else { return false }

            return visit.status.hasScheduledTime && visit.end > now
                && bookingIsCurrent(item, visit: visit, projection: projection)
        }) {
            return .active(active)
        }
        let awaiting = visits.first { record in
            guard let visit = record.healthLinkedVisit else { return false }

            return (visit.status == .awaiting || (visit.status.hasScheduledTime && visit.end <= now))
                && bookingIsCurrent(item, visit: visit, projection: projection)
        }
        if let awaiting, let visit = awaiting.healthLinkedVisit {
            return .outcome(awaiting, visit)
        }

        return .none
    }

    /// A structured-dose booking only counts while the dose is still actionable for that visit;
    /// a stale booking must not hide the scheduling action. The linked visit stays in the list.
    private func bookingIsCurrent(
        _ item: HealthPlanItem, visit: MedicalVisit, projection: HealthProjection
    ) -> Bool {
        guard item.vaccineDose != nil || item.key.hasPrefix("optional-vaccine:") else { return true }

        return projection.healthOptionalDoseIsActionable(
            item, visitDate: visit.start,
            timeZone: TimeZone(identifier: visit.timeZoneID) ?? .current
        )
    }

    @ViewBuilder
    private func itemActions(
        _ item: HealthPlanItem, projection: HealthProjection, due: Bool, canSchedule: Bool
    ) -> some View {
        if isOptionalDose(item) {
            completionActions(item, due: due, canSchedule: canSchedule)
        } else if item.healthIsManualPlan {
            manualActions(item, due: due, canSchedule: canSchedule)
        } else if projection.legacyCalendarKeys.contains(item.key) {
            // Ambiguous legacy copy: completion stays available; management waits for the calendar reset.
            completionActions(item, due: due, canSchedule: canSchedule)
        } else {
            switch item.disposition {
            case .exempt:
                let expired = HealthExemptionPolicy.isExpired(item.exemptionUntil)
                let title = expired
                    ? String(localized: "Пересмотреть медотвод") : String(localized: "Изменить медотвод")
                primaryButton(title, symbol: "cross.case") { editor = .exempt(item) }
                secondaryButton(String(localized: "Вернуть к календарю"), symbol: "arrow.counterclockwise") {
                    requestReset()
                }
            case .notApplicable:
                primaryButton(String(localized: "Изменить статус"), symbol: "circle.slash") {
                    editor = .notApplicable(item)
                }
                secondaryButton(String(localized: "Вернуть к календарю"), symbol: "arrow.counterclockwise") {
                    requestReset()
                }
            case .deferred:
                deferredActions(item, due: due, canSchedule: canSchedule)
            case .normal:
                completionActions(item, due: due, canSchedule: canSchedule)
            }
        }
    }

    @ViewBuilder
    private func manualActions(_ item: HealthPlanItem, due: Bool, canSchedule: Bool) -> some View {
        if due {
            primaryButton(completionTitle(item.kind), symbol: completionSymbol(item.kind)) { editor = .fact(item) }
            secondaryButton(String(localized: "Изменить назначение"), symbol: "pencil") {
                editor = .plan(item, planRecord(item))
            }
        } else if canSchedule {
            primaryButton(String(localized: "Запланировать визит"), symbol: "calendar.badge.plus") {
                editor = .newVisit(item)
            }
            secondaryButton(completionTitle(item.kind), symbol: completionSymbol(item.kind)) { editor = .fact(item) }
        } else {
            primaryButton(completionTitle(item.kind), symbol: completionSymbol(item.kind)) { editor = .fact(item) }
        }
    }

    @ViewBuilder
    private func deferredActions(_ item: HealthPlanItem, due: Bool, canSchedule: Bool) -> some View {
        if due {
            primaryButton(completionTitle(item.kind), symbol: completionSymbol(item.kind)) { editor = .fact(item) }
            secondaryButton(String(localized: "Изменить перенос"), symbol: "calendar.badge.clock") {
                editor = .deferred(item)
            }
        } else if canSchedule {
            primaryButton(String(localized: "Запланировать визит"), symbol: "calendar.badge.plus") {
                editor = .newVisit(item)
            }
            secondaryButton(completionTitle(item.kind), symbol: completionSymbol(item.kind)) { editor = .fact(item) }
        } else {
            primaryButton(completionTitle(item.kind), symbol: completionSymbol(item.kind)) { editor = .fact(item) }
            secondaryButton(String(localized: "Изменить перенос"), symbol: "calendar.badge.clock") {
                editor = .deferred(item)
            }
        }
    }

    @ViewBuilder
    private func completionActions(_ item: HealthPlanItem, due: Bool, canSchedule: Bool) -> some View {
        if due {
            primaryButton(completionTitle(item.kind), symbol: completionSymbol(item.kind)) { editor = .fact(item) }
            if canSchedule {
                secondaryButton(String(localized: "Запланировать визит"), symbol: "calendar.badge.plus") {
                    editor = .newVisit(item)
                }
            }
        } else if canSchedule {
            primaryButton(String(localized: "Запланировать визит"), symbol: "calendar.badge.plus") {
                editor = .newVisit(item)
            }
            secondaryButton(completionTitle(item.kind), symbol: completionSymbol(item.kind)) { editor = .fact(item) }
        } else {
            primaryButton(completionTitle(item.kind), symbol: completionSymbol(item.kind)) { editor = .fact(item) }
        }
    }

    private func completionTitle(_ kind: HealthKind) -> String {
        switch kind {
        case .vaccine: String(localized: "Отметить прививку")
        case .doctor: String(localized: "Отметить посещение")
        case .exam: String(localized: "Отметить обследование")
        }
    }

    private func completionSymbol(_ kind: HealthKind) -> String {
        switch kind {
        case .vaccine: "syringe"
        case .doctor: "stethoscope"
        case .exam: "list.clipboard"
        }
    }

    private func primaryButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        PrimaryCardButton(title, symbol: symbol, action: action)
            .accessibilityLabel(Text(title))
            .accessibilityIdentifier("health.plan.primary")
    }

    private func secondaryButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        SecondaryCardButton(title, symbol: symbol, action: action)
            .accessibilityLabel(Text(title))
            .accessibilityIdentifier("health.plan.secondary")
    }

    private func recordLink(_ id: UUID) -> some View {
        HealthDetailLink(store: store, baby: baby, route: .fact(id), path: path) {
            Label {
                Text("Посмотреть запись")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "doc.text")
                    .foregroundStyle(AppDesign.Palette.accent)
            }
            .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
        }
        .accessibilityIdentifier("health.plan.primary")
    }

    private func primaryLink(_ title: String, symbol: String, route: HealthRoute) -> some View {
        HealthDetailLink(store: store, baby: baby, route: route, path: path) {
            Label(title, systemImage: symbol)
                .fixedSize(horizontal: false, vertical: true)
                .cardButtonSurface(fill: AppDesign.Palette.accent, foreground: AppDesign.Palette.onAccent)
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel(Text(title))
        .accessibilityIdentifier("health.plan.primary")
    }

    private func secondaryLink(_ title: String, symbol: String, route: HealthRoute) -> some View {
        HealthDetailLink(store: store, baby: baby, route: route, path: path) {
            Label(title, systemImage: symbol)
                .fixedSize(horizontal: false, vertical: true)
                .cardButtonSurface(
                    fill: AppDesign.Palette.accent.opacity(0.14),
                    foreground: AppDesign.Palette.accent
                )
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel(Text(title))
        .accessibilityIdentifier("health.plan.secondary")
    }

    // MARK: - Info, notes, visits, history

    @ViewBuilder
    private func infoRow(
        _ item: HealthPlanItem, baseline: HealthPlanItem?, projection: HealthProjection
    ) -> some View {
        let hasContent = item.guidance != nil || item.source != nil
            || baseline?.guidance != nil || baseline?.source != nil
        // Schedule sources disappear when the calendar is off; saved overrides still cite the document.
        let sources = projection.scheduleSources.isEmpty ? HealthSchedule.russian?.sources ?? []
            : projection.scheduleSources
        if hasContent {
            Section {
                NavigationLink {
                    HealthPlanInfoView(item: item, baseline: baseline, sources: sources)
                } label: {
                    Label(infoTitle(item.kind), systemImage: "info.circle")
                }
                .accessibilityIdentifier("health.plan.info")
            }
        }
    }

    private func infoTitle(_ kind: HealthKind) -> LocalizedStringKey {
        switch kind {
        case .vaccine: "О прививке"
        case .doctor: "Об осмотре"
        case .exam: "Об обследовании"
        }
    }

    @ViewBuilder
    private func notes(_ item: HealthPlanItem, manual: Bool, legacy: Bool) -> some View {
        let canEdit = !manual && !legacy && !item.isReferenceOnly && !isOptionalDose(item)
        if canEdit {
            Section {
                HealthInlineNotesField(
                    text: Binding(
                        get: { noteEdit == nil ? item.note : noteEdit?.text },
                        set: { value in
                            if var draft = noteEdit {
                                if (value ?? "") == (draft.original ?? "") {
                                    noteEdit = nil
                                } else {
                                    draft.text = value
                                    noteEdit = draft
                                }
                            } else if value != item.note {
                                noteEdit = NoteEdit(original: item.note, text: value)
                            }
                        }
                    ),
                    accessibilityIdentifier: "health.plan.note"
                )
                if (noteEdit == nil ? item.note : noteEdit?.text)?.healthFieldValue != nil {
                    Button("Очистить заметку") {
                        if var draft = noteEdit {
                            if (draft.original ?? "").isEmpty {
                                noteEdit = nil
                            } else {
                                draft.text = nil
                                noteEdit = draft
                            }
                        } else {
                            noteEdit = NoteEdit(original: item.note, text: nil)
                        }
                    }
                }
                if let noteEdit {
                    Button("Сохранить заметку") { saveNote(item, edit: noteEdit) }
                    Button("Отменить изменения") { self.noteEdit = nil }
                }
            }
        } else if let draft = noteEdit, store.epoch == epoch {
            Section("Заметка") {
                Text(draft.text ?? "")
                    .textSelection(.enabled)
            }
        } else if let note = item.note, !note.isEmpty {
            Section("Заметка") {
                Text(note)
            }
        }
    }

    private func saveNote(_ item: HealthPlanItem, edit: NoteEdit) {
        guard operation == nil, store.epoch == epoch else { return }
        isSavingNote = true
        operation = Task {
            defer {
                operation = nil
                isSavingNote = false
            }
            do {
                let projection = HealthProjection(baby: baby, records: store.records)
                guard store.epoch == epoch,
                      let current = projection.planItem(for: item.key),
                      !current.healthIsManualPlan,
                      !projection.legacyCalendarKeys.contains(item.key),
                      !current.isReferenceOnly,
                      !isOptionalDose(current)
                else { return }
                let target = HealthPlanPersonalizationWriter.target(
                    for: item.key, baby: baby, store: store, fallback: current
                )
                let saved = target.personalization.note?.healthFieldValue
                let proposed = edit.text?.healthFieldValue
                guard saved != proposed else {
                    noteEdit = nil
                    return
                }
                guard saved == edit.original?.healthFieldValue else {
                    noteError =
                        String(
                            localized: "Заметка уже изменилась. Скопируйте свой текст, затем отмените изменения, чтобы увидеть сохранённую версию."
                        )
                    return
                }
                var draft = target.personalization
                draft.note = proposed
                try await HealthPlanPersonalizationWriter.commit(
                    draft, target: target, baby: baby, store: store, epoch: epoch
                )
                try Task.checkCancellation()
                noteEdit = nil
                healthDismissKeyboard()
            } catch is CancellationError {
                // This view or its diary is no longer active.
            } catch {
                noteError = error.localizedDescription
            }
        }
    }

    @ViewBuilder
    private func visitsSection(
        _ item: HealthPlanItem, visits: [HealthRecord], candidates: [HealthRecord]
    ) -> some View {
        let now = Date()
        let current = visits.filter { record in
            guard let visit = record.healthLinkedVisit else { return false }

            return visit.status == .awaiting || (visit.status.hasScheduledTime && visit.end > now)
        }
        if !visits.isEmpty || !candidates.isEmpty {
            Section(current.isEmpty ? String(localized: "Визиты") : String(localized: "Визит")) {
                visitLinks(visits)
                if !candidates.isEmpty {
                    Button("Привязать существующий визит") { editor = .existingVisit(item) }
                }
            }
        }
    }

    private func visitLinks(_ visits: [HealthRecord]) -> some View {
        ForEach(visits) { record in
            if let visit = record.healthLinkedVisit {
                let zone = TimeZone(identifier: visit.timeZoneID) ?? .current
                HealthDetailLink(store: store, baby: baby, route: .visit(record.id), path: path) {
                    LabeledContent(
                        visit.displayTitle,
                        value: visit.start.formatted(
                            Date.FormatStyle(date: .abbreviated, time: .shortened, locale: .current, timeZone: zone)
                        )
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func history(_ item: HealthPlanItem, facts: [HealthRecord], completion: HealthRecord?) -> some View {
        // The completed primary action already links the completion fact; annual items keep the full history.
        let history = facts.filter { item.isReferenceOnly || $0.id != completion?.id }
        if !history.isEmpty {
            Section("История выполнения") {
                ForEach(history) { record in
                    if case let .fact(fact) = record.body {
                        HealthDetailLink(store: store, baby: baby, route: .fact(record.id), path: path) {
                            LabeledContent(fact.displayTitle, value: fact.day.healthDayLabel)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Data

    private func linkedVisits(_ item: HealthPlanItem, projection: HealthProjection) -> [HealthRecord] {
        projection.visits.filter {
            $0.healthLinkedVisit?.items.contains { $0.key == item.key } == true
        }
    }

    private func referenceFacts(_ item: HealthPlanItem, projection: HealthProjection) -> [HealthRecord] {
        projection.facts.filter {
            if case let .fact(fact) = $0.body {
                return fact.items.contains { $0.referenceKey == item.referenceKey }
            }
            return false
        }
    }

    private func planRecord(_ item: HealthPlanItem) -> HealthRecord? {
        store.records.first {
            guard $0.babyID == baby.id, case let .plan(value) = $0.body else { return false }

            return value.key == item.key
        }
    }

    private func requestReset() {
        confirmsReset = true
    }

    private func resetToCalendar() {
        guard operation == nil else { return }
        operation = Task {
            defer { operation = nil }
            do {
                let projection = HealthProjection(baby: baby, records: store.records)
                guard let item = projection.planItem(for: key) else { return }
                let target = HealthPlanPersonalizationWriter.target(
                    for: key, baby: baby, store: store, fallback: item
                )
                try await HealthPlanPersonalizationWriter.reset(
                    target: target, baby: baby, store: store, epoch: epoch
                )
            } catch is CancellationError {
                return
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// Full reference for one plan item: long guidance text and source details.
struct HealthPlanInfoView: View {
    let item: HealthPlanItem
    let baseline: HealthPlanItem?
    let sources: [HealthSchedule.Source]

    var body: some View {
        List {
            if let guidance = item.displayGuidance ?? baseline?.displayGuidance {
                Section {
                    Text(guidance)
                }
            }
            Section {
                if let source = item.source ?? baseline?.source {
                    if let reference = sources.first(where: { $0.id == source }) {
                        let localizedSource = HealthLocalization.localizedScheduleSource(reference)
                        let version = HealthLocalization.localizedScheduleVersion(reference)
                        let checked = HealthLocalization.referenceDate(reference.checked) ?? reference.checked
                        VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                            Link(destination: reference.url) {
                                Label(localizedSource.title, systemImage: "arrow.up.right.square")
                                    .frame(minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
                            }
                            Text("Документ: \(version) · Проверено: \(checked)")
                            if let limitations = localizedSource.limitations {
                                Text(limitations)
                            }
                        }
                        .font(AppDesign.Typography.detail)
                    } else if let dose = item.vaccineDose,
                              let trustedSource = HealthOptionalVaccineCatalog.russian?.product(id: dose.productID)?
                                  .source,
                              let url = URL(string: trustedSource), url.scheme == "https"
                    {
                        Link(destination: url) {
                            Label("Инструкция к препарату", systemImage: "arrow.up.right.square")
                                .frame(minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
                        }
                    } else {
                        LabeledContent("Источник", value: source)
                    }
                }
            } header: {
                Text("Источник")
            } footer: {
                Text("Справочная информация не заменяет приём у врача.")
            }
        }
        .navigationTitle("Справка")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private extension HealthRecord {
    func healthCanAttachPlan(_ key: String) -> Bool {
        guard let visit = healthLinkedVisit,
              visit.status.hasScheduledTime || visit.status == .awaiting else { return false }

        return !visit.items.contains { $0.key == key }
    }
}

private struct HealthPlanVisitPicker: View {
    let store: HealthStore
    let baby: Baby
    let item: HealthPlanItem
    @Environment(\.dismiss) private var dismiss
    @Environment(\.healthDraftPresented) private var draftPresented
    @State private var epoch: UUID
    @State private var operation: Task<Void, Never>?
    @State private var error: String?

    init(store: HealthStore, baby: Baby, item: HealthPlanItem) {
        self.store = store
        self.baby = baby
        self.item = item
        _epoch = State(initialValue: store.epoch)
    }

    var body: some View {
        let projection = HealthProjection(baby: baby, records: store.records)
        let visits = projection.visits.filter { record in
            guard let visit = record.healthLinkedVisit else { return false }
            return record.healthCanAttachPlan(item.key)
                && projection.healthOptionalDoseIsActionable(
                    item, visitDate: visit.start,
                    timeZone: TimeZone(identifier: visit.timeZoneID) ?? .current
                )
        }
        List(visits) { record in
            if let visit = record.healthLinkedVisit {
                Button {
                    attach(record, visit: visit)
                } label: {
                    LabeledContent(
                        visit.displayTitle,
                        value: visit.start.formatted(date: .abbreviated, time: .shortened)
                    )
                }
            }
        }
        .overlay {
            if visits.isEmpty {
                ContentUnavailableView("Нет доступных визитов", systemImage: "calendar")
            }
        }
        .disabled(operation != nil)
        .navigationTitle("Привязать к визиту")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Отмена") { dismiss() }.disabled(operation != nil)
            }
        }
        .interactiveDismissDisabled(operation != nil)
        .onAppear { draftPresented.wrappedValue = true }
        .onDisappear {
            operation?.cancel()
            draftPresented.wrappedValue = false
        }
        .alert("Не удалось привязать пункт", isPresented: .healthError($error)) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
    }

    private func attach(_ record: HealthRecord, visit: MedicalVisit) {
        guard HealthProjection(baby: baby, records: store.records)
            .healthOptionalDoseIsActionable(
                item, visitDate: visit.start,
                timeZone: TimeZone(identifier: visit.timeZoneID) ?? .current
            )
        else { return }
        var updatedVisit = visit
        updatedVisit.items.append(item)
        var updated = record
        updated.body = .visit(updatedVisit)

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
