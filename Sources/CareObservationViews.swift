import SwiftUI

private extension CareObservationCategory {
    var kind: EventKind {
        switch self {
        case .breast: .breast
        case .bottle: .bottle
        }
    }

    var observationTitle: String {
        switch self {
        case .breast: String(localized: "Кормления грудью стали отмечаться чаще")
        case .bottle: String(localized: "Кормления из бутылочки стали отмечаться чаще")
        }
    }

    var coverageQuestion: String {
        switch self {
        case .breast: String(localized: "Обычно вы отмечаете каждое кормление грудью?")
        case .bottle: String(localized: "Обычно вы отмечаете каждое кормление из бутылочки?")
        }
    }
}

private extension CareObservationCoverage {
    var label: String {
        switch self {
        case .all: String(localized: "Да, стараемся отмечать все")
        case .some: String(localized: "Только некоторые")
        }
    }
}

enum CareObservationRoute: Hashable {
    case detail(CareObservation)
    case events(CareObservation)
    case history(babyID: UUID?)
    case missingDays(category: CareObservationCategory, babyID: UUID?, initialDate: Date? = nil)
    case settings(babyID: UUID?)
}

struct CareObservationDestination: View {
    let store: AppStore
    let route: CareObservationRoute
    let edit: (CareEvent) -> Void

    var body: some View {
        switch route {
        case let .detail(reference):
            CareObservationDetail(store: store, reference: reference)
        case let .events(reference):
            CareObservationEvents(store: store, reference: reference, edit: edit)
        case let .history(babyID):
            if let babyID, store.selectedID == babyID {
                CareObservationHistory(store: store)
            } else {
                CareObservationUnavailable()
            }
        case let .missingDays(category, babyID, initialDate):
            CareObservationMissingDays(store: store, category: category, babyID: babyID, initialDate: initialDate)
        case let .settings(babyID):
            if let babyID, store.selectedID == babyID {
                CareObservationSettings(store: store, babyID: babyID)
            } else {
                CareObservationUnavailable()
            }
        }
    }
}

struct CareObservationHomeCard: View {
    let observation: CareObservation

    var body: some View {
        NavigationLink(value: CareObservationRoute.detail(observation)) {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                Text("Наблюдение")
                    .font(AppDesign.Typography.note)
                    .foregroundStyle(.secondary)
                Text(observation.category.observationTitle)
                    .font(AppDesign.Typography.itemTitle)
                VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                    Text(
                        "Обычно за сутки — \(observation.baselineMedian, format: .number.precision(.fractionLength(0 ... 1)))"
                    )
                    Text(recentSummary)
                }
                .font(AppDesign.Typography.detail)
                .monospacedDigit()
                Text("По записям дневника · Подробнее")
                    .font(AppDesign.Typography.detail)
                    .foregroundStyle(.secondary)
            }
            .diaryCard(color: AppDesign.Palette.cardBackground)
            .contentShape(Rectangle())
        }
        .buttonStyle(CardPressStyle(pressedScale: 0.985))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("observations.home")
    }

    private var recentSummary: String {
        let counts = observation.recentCounts
        guard let first = counts.first, let last = counts.last else { return "" }
        if first == last {
            return String(localized: "Два последних завершённых дня — по \(first) в сутки")
        }
        return String(localized: "Два последних завершённых дня — \(first) и \(last)")
    }
}

struct CareObservationSection: View {
    let store: AppStore

    var body: some View {
        let enabled = store.careObservationPreferences.isEnabled
        let snapshot = store.careObservationSnapshot
        Section("Наблюдения") {
            if enabled {
                if snapshot.active.isEmpty {
                    emptyState(hasComparableDays: !snapshot.eligibleCategories.isEmpty)
                }
                ForEach(snapshot.active) { observation in
                    CareObservationLink(observation: observation, calendar: store.careObservationCalendar)
                        .accessibilityIdentifier("observations.active.\(observation.category.rawValue)")
                }
                NavigationLink("История наблюдений", value: CareObservationRoute.history(babyID: store.selectedID))
                    .accessibilityIdentifier("observations.history")
            }
            NavigationLink(
                enabled ? "Настройки наблюдений" : "Настроить наблюдения",
                value: CareObservationRoute.settings(babyID: store.selectedID)
            )
            .accessibilityIdentifier("observations.settings")
        }
    }

    private func emptyState(hasComparableDays: Bool) -> some View {
        let coverage = CareObservationCategory.allCases.map { store.careObservationPreferences.coverage(for: $0) }
        let title: String
        let description: String
        if !coverage.contains(.all) {
            title = coverage.contains(nil)
                ? String(localized: "Укажите полноту записей")
                : String(localized: "Сравнение выключено")
            description = String(
                localized: "Сравнение доступно для видов кормления, которые вы обычно записываете полностью."
            )
        } else if hasComparableDays {
            title = String(localized: "Пока нет новых наблюдений")
            description = String(localized: "Здесь появятся заметные изменения в частоте записей.")
        } else {
            title = String(localized: "Пока недостаточно данных для сравнения")
            description = String(
                localized: "Когда накопится достаточно сопоставимых записей, здесь смогут появляться наблюдения."
            )
        }
        return VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
            Text(title).font(AppDesign.Typography.itemTitle)
            Text(description).font(AppDesign.Typography.detail).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("observations.empty")
    }
}

private struct CareObservationHistory: View {
    let store: AppStore

    var body: some View {
        let history = store.careObservationSnapshot.history
        List {
            if history.isEmpty {
                ContentUnavailableView(
                    "Пока нет прошлых наблюдений",
                    systemImage: "clock",
                    description: Text(
                        "Здесь будут видны прошлые изменения, которые можно сравнить по записям дневника."
                    )
                )
            }
            ForEach(history) { observation in
                CareObservationLink(observation: observation, calendar: store.careObservationCalendar)
            }
        }
        .navigationTitle("История наблюдений")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct CareObservationLink: View {
    let observation: CareObservation
    let calendar: Calendar

    var body: some View {
        NavigationLink(value: CareObservationRoute.detail(observation)) {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                Text(observation.category.observationTitle).font(AppDesign.Typography.itemTitle)
                Text(observation.dateRange(calendar: calendar))
                    .font(AppDesign.Typography.detail)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct CareObservationSettings: View {
    let store: AppStore
    let babyID: UUID

    var body: some View {
        Form {
            Section {
                Toggle("Показывать наблюдения", isOn: Binding(
                    get: { store.careObservationPreferences.isEnabled },
                    set: { store.setCareObservationsEnabled($0) }
                ))
                .accessibilityIdentifier("observations.enabled")
            } footer: {
                Text(
                    """
                    Приложение сравнивает частоту записей в дневнике. Настройки и отметки о пропусках сохраняются \
                    на этом iPhone. Записи дневника синхронизируются как обычно.
                    """
                )
            }
            if store.careObservationPreferences.isEnabled {
                Section {
                    CareObservationCoverageButton(store: store, category: .breast)
                    CareObservationCoverageButton(store: store, category: .bottle)
                } header: {
                    Text("Полнота записей")
                } footer: {
                    let timeZone = store.careObservationCalendar.timeZone
                    let name = timeZone.localizedName(for: .generic, locale: .current) ?? timeZone.identifier
                    Text(
                        """
                        Для сравнения нужны дни, в которые вы обычно записываете все кормления выбранного вида. \
                        Часовой пояс сравнения — \(name).
                        """
                    )
                }
                Section("Дни с пропусками") {
                    ForEach(CareObservationCategory.allCases, id: \.self) { category in
                        NavigationLink(
                            category.kind.label,
                            value: CareObservationRoute.missingDays(category: category, babyID: babyID)
                        )
                        .accessibilityIdentifier("observations.missing.\(category.rawValue)")
                    }
                }
                Section("Стали записывать подробнее") {
                    ForEach(CareObservationCategory.allCases, id: \.self) { category in
                        CareObservationRestartButton(
                            store: store, category: category, title: category.kind.label,
                            identifier: "observations.restart.\(category.rawValue)"
                        )
                    }
                }
            }
        }
        .navigationTitle("Настройки наблюдений")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct CareObservationCoverageButton: View {
    let store: AppStore
    let category: CareObservationCategory
    @State private var asksAboutCoverage = false

    var body: some View {
        Button {
            asksAboutCoverage = true
        } label: {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                Text(category.kind.label)
                    .foregroundStyle(.primary)
                Text(
                    store.careObservationPreferences.coverage(for: category)?.label
                        ?? String(localized: "Указать полноту записей")
                )
                .font(AppDesign.Typography.detail)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("observations.coverage.\(category.rawValue)")
        .confirmationDialog(category.coverageQuestion, isPresented: $asksAboutCoverage, titleVisibility: .visible) {
            Button(CareObservationCoverage.all.label) {
                store.setCareObservationCoverage(.all, for: category)
            }
            .accessibilityIdentifier("observations.coverage.all")
            Button(CareObservationCoverage.some.label) {
                store.setCareObservationCoverage(.some, for: category)
            }
            .accessibilityIdentifier("observations.coverage.some")
            Button("Отмена", role: .cancel) {}
        }
    }
}

private struct CareObservationDetail: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let store: AppStore
    let reference: CareObservation

    var body: some View {
        List {
            if let observation = currentCareObservation(in: store, matching: reference) {
                let calendar = store.careObservationCalendar
                let days = observation.days(calendar: calendar)
                Section {
                    Text(observation.category.observationTitle)
                        .font(.title3.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text(observation.dateRange(calendar: calendar))
                        .foregroundStyle(.secondary)
                    comparisonValue(
                        label: Text("Обычно за сутки"),
                        value: Text(observation.baselineMedian, format: .number.precision(.fractionLength(0 ... 1)))
                    )
                    ForEach(days.indices, id: \.self) { index in
                        comparisonValue(
                            label: Text(days[index], format: careObservationDateFormat(in: calendar)),
                            value: Text(observation.recentCounts[index], format: .number)
                        )
                    }
                    NavigationLink(
                        "Посмотреть записи кормлений",
                        value: CareObservationRoute.events(observation)
                    )
                    .accessibilityIdentifier("observations.events")
                }
                Section("Как мы это определили") {
                    let explanation: LocalizedStringKey = if observation.isActive {
                        """
                        Мы сравнили последние два дня с предыдущими записями кормлений. Частота зарегистрированных \
                        кормлений стала выше привычной. Это наблюдение не определяет причину изменений.
                        """
                    } else {
                        """
                        Мы сравнили два указанных дня с предыдущими записями кормлений. Частота зарегистрированных \
                        кормлений стала выше привычной. Это наблюдение не определяет причину изменений.
                        """
                    }
                    Text(explanation)
                    Text(
                        """
                        Обычное значение — медиана за \(observation.baselineDayCount) предыдущих дней, которые подошли \
                        для сравнения. Используем от 10 до 14 таких дней и учитываем привычный разброс.
                        """
                    )
                    .foregroundStyle(.secondary)
                }
                Section {
                    NavigationLink(
                        "Отметить день с пропусками",
                        value: CareObservationRoute.missingDays(
                            category: observation.category, babyID: observation.babyID, initialDate: days.last
                        )
                    )
                    .accessibilityIdentifier("observations.missing.\(observation.category.rawValue)")
                    CareObservationRestartButton(
                        store: store, category: observation.category,
                        title: String(localized: "Стали записывать подробнее"),
                        identifier: "observations.restart", afterRestart: { dismiss() }
                    )
                    Button("Скрыть наблюдение") {
                        store.hideCareObservation(observation)
                        dismiss()
                    }
                    .accessibilityIdentifier("observations.hide")
                } footer: {
                    Text("Если вас беспокоит состояние ребёнка, обратитесь к врачу.")
                }
            } else {
                CareObservationUnavailable()
            }
        }
        .navigationTitle("Наблюдение")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("observations.detail")
    }

    private func comparisonValue(label: Text, value: Text) -> some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                    label
                    value.monospacedDigit().foregroundStyle(.secondary)
                }
            } else {
                LabeledContent { value.monospacedDigit() } label: { label }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct CareObservationRestartButton: View {
    let store: AppStore
    let category: CareObservationCategory
    let title: String
    let identifier: String
    var afterRestart: () -> Void = {}
    @State private var confirmsRestart = false

    var body: some View {
        Button(title) { confirmsRestart = true }
            .accessibilityIdentifier(identifier)
            .confirmationDialog(
                "Начать сравнение заново?",
                isPresented: $confirmsRestart,
                titleVisibility: .visible
            ) {
                Button("Начать сравнение заново") {
                    store.restartCareObservationComparison(for: category)
                    afterRestart()
                }
                .accessibilityIdentifier("observations.restart.confirm")
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("Наблюдения этого вида будут очищены. Новое сравнение начнётся со следующего полного дня.")
            }
    }
}

private struct CareObservationEvents: View {
    let store: AppStore
    let reference: CareObservation
    let edit: (CareEvent) -> Void
    @State private var selectedEventID: UUID?

    private var matchingEvents: [CareEvent] {
        guard let observation = currentCareObservation(in: store, matching: reference) else { return [] }
        return observation.matchingEvents(in: store.events, now: store.careObservationSnapshot.evaluatedAt)
    }

    private var selectedEvent: CareEvent? {
        guard let selectedEventID else { return nil }
        return matchingEvents.first { $0.id == selectedEventID }
    }

    var body: some View {
        DiaryAdaptiveLayout { isExpanded in
            DiaryPanes(isExpanded: isExpanded) {
                eventsList(isExpanded: isExpanded)
            } detail: {
                detailPane
            }
        }
        .navigationTitle("Записи кормлений")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("observations.eventList")
        .onChange(of: selectedEvent?.id) {
            if selectedEvent == nil {
                selectedEventID = nil
            }
        }
        // Rows and the detail pane format dates with the observation calendar,
        // matching the pinned section headers.
        .environment(\.timeZone, store.careObservationCalendar.timeZone)
        .environment(\.calendar, store.careObservationCalendar)
    }

    private func eventsList(isExpanded: Bool) -> some View {
        let calendar = store.careObservationCalendar
        let events = matchingEvents
        return List {
            if let observation = currentCareObservation(in: store, matching: reference) {
                ForEach(observation.days(calendar: calendar), id: \.self) { date in
                    Section(date.formatted(careObservationDateFormat(in: calendar))) {
                        ForEach(events.filter { calendar.isDate($0.start, inSameDayAs: date) }) { event in
                            eventRow(event, isExpanded: isExpanded)
                        }
                    }
                }
            } else {
                CareObservationUnavailable()
            }
        }
    }

    @ViewBuilder
    private var detailPane: some View {
        if let selectedEvent {
            let isPending = store.isPendingPartnerEvent(selectedEvent.id)
            DiaryEventDetail(store: store, event: selectedEvent, edit: edit, isPending: isPending)
                .id(selectedEvent.id)
        } else {
            ContentUnavailableView(
                "Запись не выбрана",
                systemImage: "clock",
                description: Text("Выберите запись кормления.")
            )
            .accessibilityIdentifier("observations.eventList.detail.empty")
        }
    }

    private func eventRow(_ event: CareEvent, isExpanded: Bool) -> some View {
        let isSelected = isExpanded && event.id == selectedEventID
        return EventRow(event: event, authorLabel: store.eventAuthorLabel(for: event)) {
            selectedEventID = event.id
            if !isExpanded {
                edit(event)
            }
        }
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: AppDesign.Radius.card)
                    .fill(AppDesign.Palette.accent.opacity(0.12))
                    .padding(.horizontal, -AppDesign.Spacing.group)
            }
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint(isExpanded ? "Показывает подробности справа" : "Открыть запись")
        .id(event.id)
    }
}

private struct CareObservationMissingDays: View {
    let store: AppStore
    let category: CareObservationCategory
    let babyID: UUID?
    @State private var selectedDate: Date

    init(store: AppStore, category: CareObservationCategory, babyID: UUID?, initialDate: Date? = nil) {
        self.store = store
        self.category = category
        self.babyID = babyID
        _selectedDate = State(initialValue: initialDate ?? Self.lastCompletedDay(in: store.careObservationCalendar))
    }

    var body: some View {
        Group {
            if let babyID, store.selectedID == babyID {
                editor(calendar: store.careObservationCalendar)
            } else {
                CareObservationUnavailable()
            }
        }
        .navigationTitle("Дни с пропусками")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func editor(calendar: Calendar) -> some View {
        let day = CivilDay(date: selectedDate, timeZone: calendar.timeZone)
        let preferences = store.careObservationPreferences
        let isMissing = preferences.isMissing(day, category: category)
        return Form {
            Section {
                DatePicker(
                    "Дата",
                    selection: $selectedDate,
                    in: ...Self.lastCompletedDay(in: calendar),
                    displayedComponents: .date
                )
                .accessibilityIdentifier("observations.missing.date")
                Button(isMissing ? "Вернуть день в сравнение" : "Отметить пропуски") {
                    store.setCareObservationMissing(!isMissing, day: day, category: category)
                }
                .accessibilityIdentifier("observations.missing.toggle")
            } header: {
                Text(category.kind.label)
            } footer: {
                Text(
                    "Если часть кормлений в этот день не попала в дневник, исключите день из сравнения. Сами записи сохранятся."
                )
            }
            let missingDays = preferences.missingDays(for: category).compactMap { $0.date(calendar: calendar) }
            if !missingDays.isEmpty {
                Section("Исключённые дни") {
                    ForEach(missingDays, id: \.self) { date in
                        Button {
                            selectedDate = date
                        } label: {
                            Text(date, format: careObservationDateFormat(in: calendar))
                        }
                    }
                }
            }
        }
        .environment(\.calendar, calendar)
        .environment(\.timeZone, calendar.timeZone)
    }

    private static func lastCompletedDay(in calendar: Calendar) -> Date {
        let today = calendar.startOfDay(for: .now)
        return calendar.date(byAdding: .day, value: -1, to: today) ?? today
    }
}

private struct CareObservationUnavailable: View {
    var body: some View {
        ContentUnavailableView(
            "Наблюдение недоступно",
            systemImage: "list.bullet",
            description: Text("Данные для этого сравнения изменились. Актуальные наблюдения видны в статистике.")
        )
    }
}

private extension CareObservation {
    func days(calendar: Calendar) -> [Date] {
        recentCounts.indices.compactMap {
            calendar.date(byAdding: .day, value: $0, to: recentInterval.start)
        }
    }

    func dateRange(calendar: Calendar) -> String {
        let format = careObservationDateFormat(in: calendar, month: .abbreviated)
        let start = recentInterval.start.formatted(format)
        let end = lastDay.formatted(format)
        return String(localized: "\(start) — \(end)")
    }
}

private func careObservationDateFormat(
    in calendar: Calendar,
    month: Date.FormatStyle.Symbol.Month = .wide
) -> Date.FormatStyle {
    var format = Date.FormatStyle.dateTime.day().month(month).year()
    format.calendar = calendar
    format.timeZone = calendar.timeZone
    return format
}

@MainActor
private func currentCareObservation(in store: AppStore, matching reference: CareObservation) -> CareObservation? {
    guard store.selectedID == reference.babyID else { return nil }
    let snapshot = store.careObservationSnapshot
    let observations = snapshot.active + snapshot.history
    return observations.first { $0.id == reference.id } ?? observations.first {
        $0.category == reference.category && $0.episodeDays.overlaps(reference.episodeDays)
    }
}
