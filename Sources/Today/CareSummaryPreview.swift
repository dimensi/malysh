#if DEBUG
    import SwiftUI

    // Демонстрация дизайна по issue #131 «Поработать над версткой карточек».
    // Песочницы используют ту же композицию CareSummary и state-модель, что и production.

    private let cardDesignMetaColor = CardAppearance.meta
    private let cardDesignPreviewNow = Calendar.current.date(
        from: DateComponents(year: 2026, month: 12, day: 19, hour: 15, minute: 11)
    )!
    private let cardDesignPreviewBabyID = UUID(uuidString: "D0000000-0000-4000-8000-000000000001")!
    private let cardDesignPreviewSleepID = UUID(uuidString: "D0000000-0000-4000-8000-000000000011")!
    private let cardDesignPreviewSecondSleepID = UUID(uuidString: "D0000000-0000-4000-8000-000000000012")!
    private let cardDesignPreviewFeedingID = UUID(uuidString: "D0000000-0000-4000-8000-000000000021")!

    private func cardDesignPreviewSleep(elapsed: TimeInterval = 48 * 60, id: UUID? = nil) -> CareEvent {
        CareEvent(
            id: id ?? cardDesignPreviewSleepID,
            babyID: cardDesignPreviewBabyID,
            kind: .sleep,
            start: cardDesignPreviewNow.addingTimeInterval(-elapsed)
        )
    }

    private func cardDesignPreviewFeeding() -> CareEvent {
        CareEvent(
            id: cardDesignPreviewFeedingID,
            babyID: cardDesignPreviewBabyID,
            kind: .breast,
            start: cardDesignPreviewNow.addingTimeInterval(-(12 * 60 + 24)),
            side: .right,
            sideStartedAt: cardDesignPreviewNow.addingTimeInterval(-4 * 60),
            leftSeconds: 8 * 60,
            rightSeconds: 0
        )
    }

    private func cardDesignPreviewSchedule(
        lastFeedingAgo: TimeInterval, dueIn: TimeInterval
    ) -> FeedingSchedule {
        let lastFeeding = cardDesignPreviewNow.addingTimeInterval(-lastFeedingAgo)
        return FeedingSchedule(
            lastFeeding: lastFeeding,
            anchor: lastFeeding,
            dueAt: cardDesignPreviewNow.addingTimeInterval(dueIn)
        )
    }

    private func cardDesignPreviewState(
        sleep: SleepState, feeding: FeedingState, includesBreastfeeding: Bool = true
    ) -> CareSummaryState {
        CareSummaryState(
            now: cardDesignPreviewNow,
            includesBreastfeeding: includesBreastfeeding,
            sleep: sleep,
            feeding: feeding
        )
    }

    private func cardDesignPreviewAwake() -> SleepState {
        .awake(since: cardDesignPreviewNow.addingTimeInterval(-14 * 60))
    }

    private func cardDesignPreviewSleeping() -> SleepState {
        .sleeping([cardDesignPreviewSleep()])
    }

    private func cardDesignPreviewLastFeeding(minutesAgo: TimeInterval = 4) -> FeedingState {
        .last(at: cardDesignPreviewNow.addingTimeInterval(-minutesAgo * 60))
    }

    private func cardDesignPreviewUpcoming(
        lastFeedingMinutesAgo: TimeInterval, dueInMinutes: TimeInterval
    ) -> FeedingState {
        .upcoming(
            cardDesignPreviewSchedule(
                lastFeedingAgo: lastFeedingMinutesAgo * 60,
                dueIn: dueInMinutes * 60
            )
        )
    }

    private func cardDesignPreviewOverdue() -> FeedingState {
        .overdue(cardDesignPreviewSchedule(lastFeedingAgo: 175 * 60, dueIn: 0))
    }

    @MainActor
    private extension CareSummaryActions {
        static let preview = CareSummaryActions(
            isPending: { _ in false },
            finish: { _ in },
            switchSide: { _ in },
            editStart: { _ in },
            openFeedingReminder: {},
            activityVisibilityChanged: { _, _ in }
        )

        static let previewPending = CareSummaryActions(
            isPending: { _ in true },
            finish: { _ in },
            switchSide: { _ in },
            editStart: { _ in },
            openFeedingReminder: {},
            activityVisibilityChanged: { _, _ in }
        )
    }

    @MainActor
    private func cardDesignPreviewSummary(
        _ state: CareSummaryState, actions: CareSummaryActions = .preview
    ) -> some View {
        CareSummary(state: state, actions: actions, fixedNow: cardDesignPreviewNow)
    }

    @MainActor
    private func cardDesignPreviewSection(
        _ title: LocalizedStringKey,
        sleep: SleepState,
        feeding: FeedingState,
        actions: CareSummaryActions = .preview
    ) -> some View {
        CardDesignSection(title) {
            cardDesignPreviewSummary(cardDesignPreviewState(sleep: sleep, feeding: feeding), actions: actions)
        }
    }

    private struct CardDesignConfirmations: View {
        var body: some View {
            VStack(spacing: AppDesign.Spacing.row) {
                ConfirmationBanner(
                    color: AppDesign.Palette.sleep,
                    title: String(localized: "Сон сохранён"),
                    detail: String(localized: "≈8 мин"),
                    accessibilityIdentifier: "sandbox.sleep.saved"
                )
                ConfirmationBanner(
                    color: AppDesign.Palette.feeding,
                    title: String(localized: "Кормление сохранено"),
                    detail: String(localized: "Левая 12 мин · Правая 8 мин"),
                    accessibilityIdentifier: "sandbox.breast.saved"
                )
                ConfirmationBanner(
                    color: AppDesign.Palette.feeding,
                    title: String(localized: "Бутылочка сохранена"),
                    detail: String(localized: "Смесь · 60 мл"),
                    accessibilityIdentifier: "sandbox.bottle.saved"
                )
                ConfirmationBanner(
                    color: AppDesign.Palette.diaper,
                    title: String(localized: "Подгузник записан"),
                    detail: String(localized: "Мокрый"),
                    accessibilityIdentifier: "sandbox.diaper.saved"
                )
                ConfirmationBanner(
                    color: AppDesign.Palette.diaper,
                    title: String(localized: "Подгузник записан"),
                    detail: String(localized: "Стул"),
                    accessibilityIdentifier: "sandbox.stool.saved",
                    actions: .init(openDetails: {}, dismiss: {})
                )
                ConfirmationBanner(
                    color: AppDesign.Palette.diaper,
                    title: String(localized: "Подгузник записан"),
                    detail: String(localized: "Смешанный"),
                    accessibilityIdentifier: "sandbox.mixed.saved",
                    actions: .init(openDetails: {}, dismiss: {})
                )
            }
        }
    }

    private struct CardDesignSection<Content: View>: View {
        let title: LocalizedStringKey
        @ViewBuilder let content: () -> Content

        init(_ title: LocalizedStringKey, @ViewBuilder content: @escaping () -> Content) {
            self.title = title
            self.content = content
        }

        var body: some View {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(cardDesignMetaColor)
                    .accessibilityAddTraits(.isHeader)
                content()
            }
        }
    }

    struct CardDesignGallery: View {
        var initialAnchor: UnitPoint?

        var body: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.section) {
                    cardDesignPreviewSection(
                        "Активный таймер",
                        sleep: cardDesignPreviewSleeping(),
                        feeding: .empty
                    )
                    cardDesignPreviewSection(
                        "Активный таймер",
                        sleep: .empty,
                        feeding: .active([cardDesignPreviewFeeding()])
                    )
                    cardDesignPreviewSection(
                        "Активный таймер + короткая сводка",
                        sleep: cardDesignPreviewAwake(),
                        feeding: .active([cardDesignPreviewFeeding()])
                    )
                    cardDesignPreviewSection(
                        "Короткая сводка",
                        sleep: cardDesignPreviewAwake(),
                        feeding: cardDesignPreviewUpcoming(lastFeedingMinutesAgo: 101, dueInMinutes: 49)
                    )
                    cardDesignPreviewSection(
                        "Пора кормить",
                        sleep: .empty,
                        feeding: cardDesignPreviewOverdue()
                    )
                    CardDesignSection("Плановый осмотр") {
                        CheckupCard(subtitle: String(localized: "В 1 месяц · 3 специалиста")) {}
                    }
                    CardDesignSection("Подтверждение сохранения") {
                        CardDesignConfirmations()
                    }
                }
                .padding(AppDesign.Spacing.contentInset)
            }
            .tint(AppDesign.Palette.accent)
            .defaultScrollAnchor(initialAnchor)
            .background(AppDesign.Palette.groupedBackground)
        }
    }

    // MARK: - Матрица состояний CareSummaryState

    struct CardDesignStateMatrix: View {
        var initialAnchor: UnitPoint?

        var body: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.section) {
                    header
                    noSleepStates
                    sleepStates
                    awakeStates
                    extraStates
                }
                .padding(AppDesign.Spacing.contentInset)
            }
            .defaultScrollAnchor(initialAnchor)
            .tint(AppDesign.Palette.accent)
            .background(AppDesign.Palette.groupedBackground)
        }

        private var header: some View {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                Text("Матрица состояний")
                    .font(.title2.bold())
                Text("Состояния CareSummaryState. Композиция — production CareSummary.")
                    .font(.footnote)
                    .foregroundStyle(cardDesignMetaColor)
                Text("S0 — нет сна · S1 — сон · S2 — бодрствует")
                    .font(.footnote)
                    .foregroundStyle(cardDesignMetaColor)
                Text("F0 — нет · F1 — активное · F2 — последнее · F3 — > 90 · F4 — 30–90 · F5 — < 30 · F6 — просрочено")
                    .font(.footnote)
                    .foregroundStyle(cardDesignMetaColor)
            }
            .accessibilityAddTraits(.isHeader)
        }

        private var noSleepStates: some View {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.section) {
                CardDesignSection("S0 F0 · Нет сна, нет кормления") {
                    VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                        Text("ГВ включено")
                            .font(.caption)
                            .foregroundStyle(cardDesignMetaColor)
                        cardDesignPreviewSummary(cardDesignPreviewState(sleep: .empty, feeding: .empty))
                        Text("ГВ выключено")
                            .font(.caption)
                            .foregroundStyle(cardDesignMetaColor)
                        cardDesignPreviewSummary(cardDesignPreviewState(
                            sleep: .empty, feeding: .empty, includesBreastfeeding: false
                        ))
                    }
                }
                cardDesignPreviewSection(
                    "S0 F1 · Нет сна, активное кормление",
                    sleep: .empty,
                    feeding: .active([cardDesignPreviewFeeding()])
                )
                cardDesignPreviewSection(
                    "S0 F2 · Нет сна, последнее кормление",
                    sleep: .empty,
                    feeding: cardDesignPreviewLastFeeding()
                )
                cardDesignPreviewSection(
                    "S0 F3 · Нет сна, следующее > 90 мин",
                    sleep: .empty,
                    feeding: cardDesignPreviewUpcoming(lastFeedingMinutesAgo: 4, dueInMinutes: 146)
                )
                cardDesignPreviewSection(
                    "S0 F4 · Нет сна, следующее 30–90 мин",
                    sleep: .empty,
                    feeding: cardDesignPreviewUpcoming(lastFeedingMinutesAgo: 101, dueInMinutes: 49)
                )
                cardDesignPreviewSection(
                    "S0 F5 · Нет сна, следующее < 30 мин",
                    sleep: .empty,
                    feeding: cardDesignPreviewUpcoming(lastFeedingMinutesAgo: 138, dueInMinutes: 12)
                )
                cardDesignPreviewSection(
                    "S0 F6 · Нет сна, время кормления",
                    sleep: .empty,
                    feeding: cardDesignPreviewOverdue()
                )
            }
        }

        private var sleepStates: some View {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.section) {
                cardDesignPreviewSection(
                    "S1 F0 · Сон идёт, нет кормления",
                    sleep: cardDesignPreviewSleeping(),
                    feeding: .empty
                )
                cardDesignPreviewSection(
                    "S1 F1 · Сон идёт, активное кормление",
                    sleep: cardDesignPreviewSleeping(),
                    feeding: .active([cardDesignPreviewFeeding()])
                )
                cardDesignPreviewSection(
                    "S1 F2 · Сон идёт, последнее кормление",
                    sleep: cardDesignPreviewSleeping(),
                    feeding: cardDesignPreviewLastFeeding(minutesAgo: 56)
                )
                cardDesignPreviewSection(
                    "S1 F3 · Сон идёт, следующее > 90 мин",
                    sleep: cardDesignPreviewSleeping(),
                    feeding: cardDesignPreviewUpcoming(lastFeedingMinutesAgo: 56, dueInMinutes: 94)
                )
                cardDesignPreviewSection(
                    "S1 F4 · Сон идёт, следующее 30–90 мин",
                    sleep: cardDesignPreviewSleeping(),
                    feeding: cardDesignPreviewUpcoming(lastFeedingMinutesAgo: 101, dueInMinutes: 49)
                )
                cardDesignPreviewSection(
                    "S1 F5 · Сон идёт, следующее < 30 мин",
                    sleep: cardDesignPreviewSleeping(),
                    feeding: cardDesignPreviewUpcoming(lastFeedingMinutesAgo: 138, dueInMinutes: 12)
                )
                cardDesignPreviewSection(
                    "S1 F6 · Сон идёт, время кормления",
                    sleep: cardDesignPreviewSleeping(),
                    feeding: cardDesignPreviewOverdue()
                )
            }
        }

        private var awakeStates: some View {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.section) {
                cardDesignPreviewSection(
                    "S2 F0 · Бодрствует, нет кормления",
                    sleep: cardDesignPreviewAwake(),
                    feeding: .empty
                )
                cardDesignPreviewSection(
                    "S2 F1 · Бодрствует, активное кормление",
                    sleep: cardDesignPreviewAwake(),
                    feeding: .active([cardDesignPreviewFeeding()])
                )
                cardDesignPreviewSection(
                    "S2 F2 · Бодрствует, последнее кормление",
                    sleep: cardDesignPreviewAwake(),
                    feeding: cardDesignPreviewLastFeeding()
                )
                cardDesignPreviewSection(
                    "S2 F3 · Бодрствует, следующее > 90 мин",
                    sleep: cardDesignPreviewAwake(),
                    feeding: cardDesignPreviewUpcoming(lastFeedingMinutesAgo: 56, dueInMinutes: 94)
                )
                cardDesignPreviewSection(
                    "S2 F4 · Бодрствует, следующее 30–90 мин",
                    sleep: cardDesignPreviewAwake(),
                    feeding: cardDesignPreviewUpcoming(lastFeedingMinutesAgo: 101, dueInMinutes: 49)
                )
                cardDesignPreviewSection(
                    "S2 F5 · Бодрствует, следующее < 30 мин",
                    sleep: cardDesignPreviewAwake(),
                    feeding: cardDesignPreviewUpcoming(lastFeedingMinutesAgo: 138, dueInMinutes: 12)
                )
                cardDesignPreviewSection(
                    "S2 F6 · Бодрствует, время кормления",
                    sleep: cardDesignPreviewAwake(),
                    feeding: cardDesignPreviewOverdue()
                )
            }
        }

        private var extraStates: some View {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.section) {
                cardDesignPreviewSection(
                    "Несколько снов + 30–90 мин",
                    sleep: .sleeping([
                        cardDesignPreviewSleep(),
                        cardDesignPreviewSleep(elapsed: 12 * 60, id: cardDesignPreviewSecondSleepID),
                    ]),
                    feeding: cardDesignPreviewUpcoming(lastFeedingMinutesAgo: 101, dueInMinutes: 49)
                )
                cardDesignPreviewSection(
                    "Ожидает синхронизации · оба таймера",
                    sleep: cardDesignPreviewSleeping(),
                    feeding: .active([cardDesignPreviewFeeding()]),
                    actions: .previewPending
                )
                CardDesignSection("Плановый осмотр") {
                    CheckupCard(subtitle: String(localized: "В 1 месяц · 3 специалиста")) {}
                }
                CardDesignSection("Подтверждения · все виды") {
                    CardDesignConfirmations()
                }
            }
        }
    }

    // MARK: - Песочница действий

    struct CardDesignActionSandbox: View {
        @State private var lastAction: String?
        let initialAnchor: UnitPoint?

        init(initialAnchor: UnitPoint? = nil) {
            self.initialAnchor = initialAnchor
        }

        var body: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.section) {
                    VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                        Text("Песочница действий")
                            .font(.title2.bold())
                        Text("Кнопки и состояния из макета #131. Нажми, чтобы проверить действие.")
                            .font(.footnote)
                            .foregroundStyle(cardDesignMetaColor)
                    }
                    CardDesignSection("Главное действие") {
                        VStack(spacing: AppDesign.Spacing.row) {
                            PrimaryCardButton(
                                String(localized: "Завершить кормление"),
                                symbol: "checkmark.circle.fill"
                            ) {
                                lastAction = String(localized: "Завершить кормление")
                            }
                            .accessibilityIdentifier("sandbox.primary.finish-feeding")
                            PrimaryCardButton(String(localized: "Завершить сон"), symbol: "sun.max.fill") {
                                lastAction = String(localized: "Завершить сон")
                            }
                            .accessibilityIdentifier("sandbox.primary.finish-sleep")
                            PrimaryCardButton(String(localized: "Записать кормление"), symbol: "plus") {
                                lastAction = String(localized: "Записать кормление")
                            }
                            .accessibilityIdentifier("sandbox.primary.log-feeding")
                        }
                    }
                    CardDesignSection("Действия кормления") {
                        FeedingTimerActions(
                            isPending: false,
                            finish: { lastAction = String(localized: "Завершить кормление") },
                            switchSide: { lastAction = String(localized: "Сменить грудь") },
                            finishIdentifier: "sandbox.feeding.finish",
                            switchIdentifier: "sandbox.feeding.switch"
                        )
                        .diaryCard(color: AppDesign.Palette.feeding)
                    }
                    CardDesignSection("Вторичное действие") {
                        VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
                            SecondaryCardButton(
                                String(localized: "Сменить грудь"),
                                symbol: "arrow.left.arrow.right"
                            ) { lastAction = String(localized: "Сменить грудь") }
                                .accessibilityIdentifier("sandbox.secondary.switch")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .diaryCard(color: AppDesign.Palette.feeding)
                    }
                    CardDesignSection("Карандаш · icon-only") {
                        HStack(spacing: AppDesign.Spacing.row) {
                            SecondaryCardButton(
                                symbol: "pencil",
                                accessibilityLabel: String(localized: "Изменить время начала")
                            ) { lastAction = String(localized: "Изменить время начала") }
                                .accessibilityValue(Text(activeTimerStartText(
                                    for: cardDesignPreviewNow.addingTimeInterval(-600),
                                    now: cardDesignPreviewNow
                                )))
                                .accessibilityHint(Text("Открыть изменение времени начала"))
                                .accessibilityIdentifier("sandbox.pencil")
                            Text("Квадрат 44 × 44, accent 14%, radius 14, иконка .title3.")
                                .font(.footnote)
                                .foregroundStyle(cardDesignMetaColor)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .diaryCard(color: AppDesign.Palette.sleep)
                    }
                    CardDesignSection("Недоступное состояние") {
                        VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                            FeedingTimerActions(
                                isPending: true,
                                finish: {},
                                switchSide: {},
                                finishIdentifier: "sandbox.disabled.finish",
                                switchIdentifier: "sandbox.disabled.switch"
                            )
                            .disabled(true)
                            Text("Оба действия недоступны.")
                                .font(.footnote)
                                .foregroundStyle(cardDesignMetaColor)
                        }
                    }
                    if let lastAction {
                        Text("Нажато: \(lastAction)")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(cardDesignMetaColor)
                    }
                }
                .padding(AppDesign.Spacing.contentInset)
            }
            .defaultScrollAnchor(initialAnchor)
            .tint(AppDesign.Palette.accent)
            .background(AppDesign.Palette.groupedBackground)
        }
    }

    // MARK: - Песочница экрана «Сегодня»

    private enum CardDesignTodayScenario: String, CaseIterable, Identifiable {
        case balanced
        case activeFeeding
        case sleepLong
        case sleepBalanced
        case overdue
        case empty

        var id: String {
            rawValue
        }

        var title: String {
            switch self {
            case .balanced: String(localized: "Пробуждение + 30–90")
            case .activeFeeding: String(localized: "Кормление идёт")
            case .sleepLong: String(localized: "Сон + > 90")
            case .sleepBalanced: String(localized: "Сон + 30–90")
            case .overdue: String(localized: "Просрочено")
            case .empty: String(localized: "Пусто")
            }
        }

        var feedingIsActive: Bool {
            self == .activeFeeding
        }

        var sleepIsActive: Bool {
            self == .sleepLong || self == .sleepBalanced
        }

        var state: CareSummaryState {
            switch self {
            case .balanced:
                cardDesignPreviewState(
                    sleep: cardDesignPreviewAwake(),
                    feeding: cardDesignPreviewUpcoming(lastFeedingMinutesAgo: 101, dueInMinutes: 49)
                )
            case .activeFeeding:
                cardDesignPreviewState(
                    sleep: cardDesignPreviewAwake(),
                    feeding: .active([cardDesignPreviewFeeding()])
                )
            case .sleepLong:
                cardDesignPreviewState(
                    sleep: cardDesignPreviewSleeping(),
                    feeding: cardDesignPreviewUpcoming(lastFeedingMinutesAgo: 56, dueInMinutes: 94)
                )
            case .sleepBalanced:
                cardDesignPreviewState(
                    sleep: cardDesignPreviewSleeping(),
                    feeding: cardDesignPreviewUpcoming(lastFeedingMinutesAgo: 101, dueInMinutes: 49)
                )
            case .overdue:
                cardDesignPreviewState(
                    sleep: cardDesignPreviewAwake(),
                    feeding: cardDesignPreviewOverdue()
                )
            case .empty:
                cardDesignPreviewState(sleep: .empty, feeding: .empty, includesBreastfeeding: false)
            }
        }
    }

    struct CardDesignTodaySandbox: View {
        @State private var scenario: CardDesignTodayScenario = .balanced

        init() {
            let prefix = "--card-design-today-scenario="
            let rawValue = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix(prefix) })
                .map { String($0.dropFirst(prefix.count)) }
            _scenario = State(
                initialValue: rawValue.flatMap { CardDesignTodayScenario(rawValue: $0) } ?? .balanced
            )
        }

        var body: some View {
            NavigationStack {
                DiaryRootScroll {
                    VStack(alignment: .leading, spacing: AppDesign.Spacing.section) {
                        ChildHeader(diaryIsShared: true, identityAction: nil) {
                            RoundedRectangle(cornerRadius: AppDesign.Metrics.brandMarkCornerRadius)
                                .fill(AppDesign.Palette.sleep)
                                .frame(width: AppDesign.Metrics.brandMarkSize,
                                       height: AppDesign.Metrics.brandMarkSize)
                                .overlay {
                                    Image(systemName: "teddybear.fill")
                                        .font(.title3)
                                        .foregroundStyle(AppDesign.Palette.sleepInk)
                                }
                        } name: {
                            Text(verbatim: "Андрей")
                        } details: {
                            Text("2 нед. 1 дн.")
                        } trailing: {
                            Button {} label: {
                                Image(systemName: "camera.fill")
                                    .font(.title3)
                                    .frame(width: AppDesign.Metrics.minimumTouch,
                                           height: AppDesign.Metrics.minimumTouch)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(AppDesign.Palette.accent)
                            .accessibilityLabel("Фотографии малыша")
                        }

                        cardDesignPreviewSummary(scenario.state)

                        ActionTileGrid {
                            ActionTile(
                                title: String(localized: "Кормление"),
                                subtitle: scenario.feedingIsActive
                                    ? String(localized: "Таймер уже идёт")
                                    : String(localized: "Грудь или бутылочка"),
                                symbol: "heart.fill",
                                color: AppDesign.Palette.feeding,
                                id: "today.sandbox.feed"
                            ) {}
                                .disabled(scenario.feedingIsActive)

                            ActionTile(
                                title: String(localized: "Подгузник"),
                                subtitle: String(localized: "Записать смену"),
                                symbol: "drop.fill",
                                color: AppDesign.Palette.diaper,
                                id: "today.sandbox.diaper"
                            ) {}

                            ActionTile(
                                title: String(localized: "Сон"),
                                subtitle: scenario.sleepIsActive
                                    ? String(localized: "Таймер уже идёт")
                                    : String(localized: "Начать таймер"),
                                symbol: "moon.zzz.fill",
                                color: AppDesign.Palette.sleep,
                                id: "today.sandbox.sleep"
                            ) {}
                                .disabled(scenario.sleepIsActive)

                            ActionTile(
                                title: String(localized: "Сводка"),
                                subtitle: String(localized: "Как прошёл день"),
                                symbol: "chart.bar.fill",
                                color: AppDesign.Palette.cardBackground,
                                id: "today.sandbox.summary"
                            ) {}
                        }

                        CheckupCard(subtitle: String(localized: "В 1 месяц · 3 специалиста")) {}
                    }
                }
                .navigationTitle("Сегодня")
                .navigationBarTitleDisplayMode(.large)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Menu {
                            Picker("Сценарий", selection: $scenario) {
                                ForEach(CardDesignTodayScenario.allCases) { item in
                                    Text(item.title).tag(item)
                                }
                            }
                        } label: {
                            Label("Сценарий", systemImage: "slider.horizontal.3")
                        }
                        .accessibilityLabel("Сценарий")
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button("Кормление вручную") {}
                            Button("Подгузник вручную") {}
                            Button("Сон вручную") {}
                        } label: {
                            Image(systemName: "plus")
                        }
                        .accessibilityLabel("Добавить запись за прошлое время")
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {} label: { Image(systemName: "gearshape") }
                            .accessibilityLabel("Настройки")
                    }
                }
            }
            .tint(AppDesign.Palette.accent)
        }
    }

    // MARK: - Xcode Preview

    #Preview("0 · Вся галерея #131") {
        CardDesignGallery()
    }

    #Preview("1 · Активный таймер") {
        ScrollView {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.section) {
                cardDesignPreviewSection(
                    "Активное кормление",
                    sleep: .empty,
                    feeding: .active([cardDesignPreviewFeeding()])
                )
                cardDesignPreviewSection(
                    "Активный сон",
                    sleep: cardDesignPreviewSleeping(),
                    feeding: .empty
                )
                cardDesignPreviewSection(
                    "Активное кормление + пробуждение",
                    sleep: cardDesignPreviewAwake(),
                    feeding: .active([cardDesignPreviewFeeding()])
                )
                CardDesignSection("Подтверждения") { CardDesignConfirmations() }
            }
            .padding(AppDesign.Spacing.contentInset)
        }
        .tint(AppDesign.Palette.accent)
        .background(AppDesign.Palette.groupedBackground)
    }

    #Preview("2 · Короткая сводка") {
        ScrollView {
            CardDesignSection("Бодрствует · следующее кормление") {
                cardDesignPreviewSummary(cardDesignPreviewState(
                    sleep: cardDesignPreviewAwake(),
                    feeding: cardDesignPreviewUpcoming(lastFeedingMinutesAgo: 101, dueInMinutes: 49)
                ))
            }
            .padding(AppDesign.Spacing.contentInset)
        }
        .tint(AppDesign.Palette.accent)
        .background(AppDesign.Palette.groupedBackground)
    }

    #Preview("3 · Время кормления") {
        ScrollView {
            cardDesignPreviewSummary(cardDesignPreviewState(
                sleep: .empty,
                feeding: cardDesignPreviewOverdue()
            ))
            .padding(AppDesign.Spacing.contentInset)
        }
        .tint(AppDesign.Palette.accent)
        .background(AppDesign.Palette.groupedBackground)
    }

    #Preview("4 · Подтверждения") {
        ScrollView {
            CardDesignConfirmations()
                .padding(AppDesign.Spacing.contentInset)
        }
        .tint(AppDesign.Palette.accent)
        .background(AppDesign.Palette.groupedBackground)
    }

    #Preview("5 · Активный таймер + сводка") {
        ScrollView {
            VStack(spacing: AppDesign.Spacing.section) {
                cardDesignPreviewSummary(cardDesignPreviewState(
                    sleep: cardDesignPreviewAwake(),
                    feeding: .active([cardDesignPreviewFeeding()])
                ))
                cardDesignPreviewSummary(cardDesignPreviewState(
                    sleep: cardDesignPreviewSleeping(),
                    feeding: cardDesignPreviewUpcoming(lastFeedingMinutesAgo: 101, dueInMinutes: 49)
                ))
            }
            .padding(AppDesign.Spacing.contentInset)
        }
        .tint(AppDesign.Palette.accent)
        .background(AppDesign.Palette.groupedBackground)
    }

    #Preview("6 · Плановый осмотр") {
        ScrollView {
            CheckupCard(subtitle: String(localized: "В 1 месяц · 3 специалиста")) {}
                .padding(AppDesign.Spacing.contentInset)
        }
        .tint(AppDesign.Palette.accent)
        .background(AppDesign.Palette.groupedBackground)
    }

    #Preview("Кнопки · песочница") {
        CardDesignActionSandbox()
    }

    #Preview("Матрица · S0–S2 · F0–F6") {
        CardDesignStateMatrix()
    }

    #Preview("Матрица · тёмная") {
        CardDesignStateMatrix()
            .preferredColorScheme(.dark)
    }

    #Preview("Сегодня · обычный экран") {
        CardDesignTodaySandbox()
    }

    #Preview("Сегодня · тёмная") {
        CardDesignTodaySandbox()
            .preferredColorScheme(.dark)
    }

    #Preview("Тёмная тема") {
        CardDesignGallery()
            .preferredColorScheme(.dark)
    }
#endif
