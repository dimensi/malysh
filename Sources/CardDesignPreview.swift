#if DEBUG
    import SwiftUI

    // Демонстрация предложения по issue #131 «Поработать над версткой карточек».
    // Это только макет для Xcode Preview: экран «Сегодня» пока использует прежние представления.

    private let cardDesignMetaColor = AppDesign.Palette.primaryText.opacity(0.72)

    struct CardDesignGallery: View {
        var initialAnchor: UnitPoint?

        var body: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.section) {
                    CardDesignSection("Активный таймер") {
                        CardDesignFeedingTimer()
                        CardDesignSleepTimer()
                    }
                    CardDesignSection("Активный таймер + короткая сводка") {
                        CardDesignActiveWithSummary()
                    }
                    CardDesignSection("Короткая сводка") {
                        CardDesignShortSummary()
                    }
                    CardDesignSection("Пора кормить") {
                        CardDesignFeedingReminder()
                    }
                    CardDesignSection("Плановый осмотр") {
                        CardDesignCheckup()
                    }
                    CardDesignSection("Подтверждение сохранения") {
                        CardDesignConfirmation(
                            color: AppDesign.Palette.sleep,
                            title: "Сон сохранён",
                            detail: "≈8 мин"
                        )
                        CardDesignConfirmation(
                            color: AppDesign.Palette.diaper,
                            title: "Подгузник записан",
                            detail: "Стул",
                            actionTitle: "Указать подробности",
                            showsClose: true
                        )
                        CardDesignConfirmation(
                            color: AppDesign.Palette.feeding,
                            title: "Кормление сохранено",
                            detail: "Левая 0 мин · Правая 0 мин"
                        )
                    }
                }
                .padding(AppDesign.Spacing.contentInset)
            }
            .tint(AppDesign.Palette.accent)
            .defaultScrollAnchor(initialAnchor)
            .background(AppDesign.Palette.groupedBackground)
        }
    }

    // MARK: - Карточки

    private struct CardDesignFeedingTimer: View {
        @Environment(\.dynamicTypeSize) private var dynamicTypeSize

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                CardDesignHeading(
                    symbol: "heart.fill",
                    title: "Кормление",
                    subtitle: "правая грудь",
                    showsStartEditor: true
                )
                if dynamicTypeSize.isAccessibilitySize {
                    CardDesignValue("0:11")
                        .padding(.top, AppDesign.Spacing.group)
                    startText
                    CardDesignSides()
                        .padding(.top, AppDesign.Spacing.contentInset)
                } else {
                    HStack(alignment: .bottom, spacing: AppDesign.Spacing.row) {
                        CardDesignValue("0:11")
                        Spacer(minLength: AppDesign.Spacing.group)
                        CardDesignSideStats()
                    }
                    .padding(.top, AppDesign.Spacing.group)
                    HStack(alignment: .center, spacing: AppDesign.Spacing.group) {
                        startText
                        Spacer(minLength: 0)
                        CardDesignSwitchSideButton()
                    }
                    .padding(.top, AppDesign.Spacing.related)
                }
                CardDesignPrimaryButton("Завершить кормление", symbol: "checkmark.circle.fill")
                    .padding(.top, AppDesign.Spacing.contentInset)
            }
            .diaryCard(color: AppDesign.Palette.feeding)
        }

        private var startText: some View {
            Text("Начало в 13:14")
                .font(.subheadline)
                .foregroundStyle(cardDesignMetaColor)
        }
    }

    private struct CardDesignSleepTimer: View {
        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                CardDesignHeading(
                    symbol: "moon.zzz.fill",
                    title: "Малыш спит",
                    showsStartEditor: true
                )
                CardDesignValue("7:42")
                    .padding(.top, AppDesign.Spacing.group)
                Text("Начало в 13:05")
                    .font(.subheadline)
                    .foregroundStyle(cardDesignMetaColor)
                CardDesignPrimaryButton("Завершить сон", symbol: "sun.max.fill")
                    .padding(.top, AppDesign.Spacing.contentInset)
            }
            .diaryCard(color: AppDesign.Palette.sleep)
        }
    }

    private struct CardDesignAwakeSummary: View {
        var stretch = false
        var title = "Бодрствует"
        var caption: String? = "с 14:57"
        var compactHeading = false
        var inset = AppDesign.Spacing.actionInset

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                CardDesignHeading(symbol: "sun.max", title: title, compact: compactHeading)
                CardDesignValue("14 мин", compact: true)
                    .padding(.top, AppDesign.Spacing.group)
                if let caption {
                    Text(caption)
                        .font(.footnote)
                        .foregroundStyle(cardDesignMetaColor)
                }
            }
            .frame(
                maxWidth: .infinity,
                maxHeight: stretch ? .infinity : nil,
                alignment: .topLeading
            )
            .diaryCard(color: AppDesign.Palette.sleep, inset: inset)
        }
    }

    private struct CardDesignNextFeedingSummary: View {
        var stretch = false
        var value = "49 мин"
        var due = "15:45"
        var footnote: String? = "Последнее · 1 ч 41 мин назад"
        var compactHeading = false
        var inset = AppDesign.Spacing.actionInset

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                CardDesignHeading(
                    symbol: "heart.fill",
                    title: "Кормление",
                    subtitle: "следующее",
                    compact: compactHeading
                )
                CardDesignValue(value, compact: true)
                    .padding(.top, AppDesign.Spacing.group)
                Text("в \(due)")
                    .font(.footnote)
                    .foregroundStyle(cardDesignMetaColor)
                if let footnote {
                    Text(footnote)
                        .font(.caption)
                        .foregroundStyle(cardDesignMetaColor)
                        .padding(.top, AppDesign.Spacing.related)
                }
            }
            .frame(
                maxWidth: .infinity,
                maxHeight: stretch ? .infinity : nil,
                alignment: .topLeading
            )
            .diaryCard(color: AppDesign.Palette.feeding, inset: inset)
        }
    }

    private struct CardDesignShortSummary: View {
        @Environment(\.dynamicTypeSize) private var dynamicTypeSize

        var body: some View {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: AppDesign.Spacing.row) {
                    CardDesignAwakeSummary()
                    CardDesignNextFeedingSummary()
                }
                .diaryCard(color: AppDesign.Palette.cardBackground, inset: AppDesign.Spacing.group)
            } else {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
                    Grid(horizontalSpacing: AppDesign.Spacing.row, verticalSpacing: AppDesign.Spacing.row) {
                        GridRow {
                            CardDesignAwakeSummary(
                                stretch: true,
                                compactHeading: true,
                                inset: AppDesign.Spacing.row
                            )
                            CardDesignNextFeedingSummary(
                                stretch: true,
                                footnote: nil,
                                compactHeading: true,
                                inset: AppDesign.Spacing.row
                            )
                        }
                    }
                    Text("Последнее кормление 1 ч 41 мин назад")
                        .font(.subheadline)
                        .foregroundStyle(cardDesignMetaColor)
                        .padding(.horizontal, AppDesign.Spacing.row)
                }
                .diaryCard(color: AppDesign.Palette.cardBackground, inset: AppDesign.Spacing.group)
            }
        }
    }

    private struct CardDesignActiveWithSummary: View {
        var body: some View {
            VStack(spacing: AppDesign.Spacing.group) {
                CardDesignAwakeSummary()
                CardDesignFeedingTimer()
            }
            .diaryCard(color: AppDesign.Palette.cardBackground, inset: AppDesign.Spacing.group)
        }
    }

    private struct CardDesignFeedingReminder: View {
        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                CardDesignHeading(symbol: "bell.fill", title: "Время кормления")
                CardDesignValue("35 ч 25 мин")
                    .padding(.top, AppDesign.Spacing.group)
                Text("после последнего кормления")
                    .font(.subheadline)
                    .foregroundStyle(cardDesignMetaColor)
                CardDesignPrimaryButton("Записать кормление", symbol: "plus")
                    .padding(.top, AppDesign.Spacing.contentInset)
            }
            .diaryCard(color: AppDesign.Palette.feeding)
        }
    }

    private struct CardDesignCheckup: View {
        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                CardDesignHeading(symbol: "stethoscope", title: "Плановый осмотр")
                Text("В 1 месяц · 3 специалиста")
                    .font(.subheadline)
                    .foregroundStyle(cardDesignMetaColor)
                    .padding(.top, AppDesign.Spacing.related)
                Button {} label: {
                    HStack(spacing: AppDesign.Spacing.related) {
                        Text("Посмотреть список")
                        Image(systemName: "arrow.right")
                            .accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(AppDesign.Palette.healthInk)
                .foregroundStyle(AppDesign.Palette.onAccent)
                .padding(.top, AppDesign.Spacing.contentInset)
            }
            .diaryCard(color: AppDesign.Palette.health)
        }
    }

    private struct CardDesignConfirmation: View {
        @Environment(\.dynamicTypeSize) private var dynamicTypeSize

        let color: Color
        let title: String
        let detail: String
        var actionTitle: String?
        var showsClose = false

        var body: some View {
            HStack(alignment: .top, spacing: AppDesign.Spacing.cardContent) {
                Image(systemName: "checkmark.circle")
                    .font(.title3)
                    .foregroundStyle(AppDesign.Palette.primaryText)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                    if dynamicTypeSize.isAccessibilitySize {
                        detailText
                        if let actionTitle {
                            actionButton(actionTitle, fillsWidth: true)
                        }
                    } else if let actionTitle {
                        HStack(alignment: .firstTextBaseline, spacing: AppDesign.Spacing.related) {
                            detailText
                            Spacer(minLength: 0)
                            actionButton(actionTitle)
                        }
                    } else {
                        detailText
                    }
                }

                Spacer(minLength: 0)

                if showsClose {
                    Button {} label: {
                        Image(systemName: "xmark")
                            .font(.subheadline.weight(.semibold))
                            .frame(width: AppDesign.Metrics.minimumTouch,
                                   height: AppDesign.Metrics.minimumTouch)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(cardDesignMetaColor)
                    .accessibilityLabel("Закрыть")
                    .offset(x: AppDesign.Spacing.cardContent, y: -AppDesign.Spacing.cardContent)
                }
            }
            .diaryCard(
                color: color,
                inset: AppDesign.Spacing.contentInset - AppDesign.Spacing.related
            )
        }

        private var detailText: some View {
            Text(detail)
                .font(.footnote)
                .foregroundStyle(cardDesignMetaColor)
        }

        private func actionButton(_ title: String, fillsWidth: Bool = false) -> some View {
            Button {} label: {
                Text(title)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: fillsWidth ? .infinity : nil, alignment: .leading)
            }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.borderless)
            .frame(minHeight: AppDesign.Metrics.minimumTouch)
            .accessibilityLabel(title)
        }
    }

    // MARK: - Общие части макета

    private struct CardDesignHeading: View {
        @ScaledMetric(relativeTo: .title3) private var iconColumnWidth: CGFloat = 24

        let symbol: String
        let title: String
        var subtitle: String?
        var showsStartEditor = false
        var compact = false

        var body: some View {
            HStack(alignment: .center, spacing: compact ? AppDesign.Spacing.related : AppDesign.Spacing.group) {
                Image(systemName: symbol)
                    .font(compact ? .body : .title3)
                    .frame(minWidth: compact ? 20 : iconColumnWidth, alignment: .leading)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(AppDesign.Typography.itemTitle)
                    if let subtitle {
                        Text(subtitle)
                            .font(AppDesign.Typography.detail)
                            .foregroundStyle(cardDesignMetaColor)
                    }
                }
                Spacer(minLength: 0)
                if showsStartEditor {
                    CardDesignEditButton()
                }
            }
        }
    }

    private struct CardDesignEditButton: View {
        @ScaledMetric(relativeTo: .title3) private var buttonSize: CGFloat = 40
        var action: () -> Void = {}

        var body: some View {
            Button(action: action) {
                Image(systemName: "pencil")
                    .font(.title3.weight(.semibold))
                    .frame(width: buttonSize, height: buttonSize)
                    .background(
                        AppDesign.Palette.primaryText.opacity(0.10),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
            .frame(minWidth: AppDesign.Metrics.minimumTouch,
                   minHeight: AppDesign.Metrics.minimumTouch)
            .contentShape(Rectangle())
            .accessibilityLabel("Изменить время начала")
        }
    }

    private struct CardDesignValue: View {
        let text: String
        var compact = false

        init(_ text: String, compact: Bool = false) {
            self.text = text
            self.compact = compact
        }

        var body: some View {
            Text(text)
                .font(compact ? .title2.bold() : .largeTitle.bold())
                .monospacedDigit()
        }
    }

    private struct CardDesignSides: View {
        @Environment(\.dynamicTypeSize) private var dynamicTypeSize
        @State private var usesNarrowLayout = false

        var body: some View {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                        sideRow(title: "Левая", value: "0 мин")
                        sideRow(title: "Правая", value: "0 мин")
                        switchSideButton
                    }
                } else if usesNarrowLayout {
                    VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                        HStack(alignment: .bottom, spacing: AppDesign.Spacing.contentInset) {
                            side(title: "Левая", value: "0 мин")
                            side(title: "Правая", value: "0 мин")
                            Spacer(minLength: 0)
                        }
                        switchSideButton
                    }
                } else {
                    HStack(alignment: .bottom, spacing: AppDesign.Spacing.contentInset) {
                        side(title: "Левая", value: "0 мин")
                        side(title: "Правая", value: "0 мин")
                        Spacer(minLength: AppDesign.Spacing.group)
                        switchSideButton
                    }
                }
            }
            .onGeometryChange(for: Bool.self) { geometry in
                geometry.size.width < 312
            } action: { isNarrow in
                usesNarrowLayout = isNarrow && !dynamicTypeSize.isAccessibilitySize
            }
        }

        private var switchSideButton: some View {
            Button {} label: {
                Label("Сменить грудь", systemImage: "arrow.left.arrow.right")
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: AppDesign.Metrics.minimumTouch)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(AppDesign.Palette.accent)
            .accessibilityLabel("Сменить грудь")
        }

        private func side(title: String, value: String) -> some View {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(cardDesignMetaColor)
                Text(value)
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
            }
        }

        private func sideRow(title: String, value: String) -> some View {
            HStack(alignment: .firstTextBaseline, spacing: AppDesign.Spacing.group) {
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(cardDesignMetaColor)
                Spacer(minLength: 0)
                Text(value)
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
            }
        }
    }

    private struct CardDesignSideStats: View {
        var body: some View {
            HStack(alignment: .bottom, spacing: AppDesign.Spacing.contentInset) {
                side(title: "Левая", value: "0 мин")
                side(title: "Правая", value: "0 мин")
            }
        }

        private func side(title: String, value: String) -> some View {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(cardDesignMetaColor)
                Text(value)
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
            }
        }
    }

    private struct CardDesignSwitchSideButton: View {
        var action: () -> Void = {}

        var body: some View {
            Button(action: action) {
                Label("Сменить грудь", systemImage: "arrow.left.arrow.right")
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: AppDesign.Metrics.minimumTouch)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(AppDesign.Palette.accent)
            .accessibilityLabel("Сменить грудь")
        }
    }

    private struct CardDesignPrimaryButton: View {
        let title: String
        let symbol: String
        let action: () -> Void

        init(_ title: String, symbol: String, action: @escaping () -> Void = {}) {
            self.title = title
            self.symbol = symbol
            self.action = action
        }

        var body: some View {
            Button(action: action) {
                Label(title, systemImage: symbol)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(AppDesign.Palette.accent)
            .foregroundStyle(AppDesign.Palette.onAccent)
        }
    }

    private struct CardDesignSection<Content: View>: View {
        let title: String
        @ViewBuilder let content: () -> Content

        init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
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

    // MARK: - Матрица состояний currentCareSummary

    struct CardDesignStateMatrix: View {
        var initialAnchor: UnitPoint?

        var body: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.section) {
                    header
                    summaryStates
                    sleepWithFeedingStates
                    remainingStates
                    confirmationStates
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
                Text("Ветки currentCareSummary из main. Визуально — макет #131; к экрану «Сегодня» не подключено.")
                    .font(.footnote)
                    .foregroundStyle(cardDesignMetaColor)
            }
            .accessibilityAddTraits(.isHeader)
        }

        private var summaryStates: some View {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.section) {
                CardDesignSection("01 · Нет записей") { CardDesignStateEmpty() }
                CardDesignSection("02 · Сон идёт") { CardDesignSleepTimer() }
                CardDesignSection("03 · После пробуждения") { CardDesignStateAwakeOnly() }
                CardDesignSection("04 · Только последнее кормление") { CardDesignStateLastFeeding() }
                CardDesignSection("05 · Активное кормление") { CardDesignFeedingTimer() }
                CardDesignSection("06 · После пробуждения + последнее кормление") {
                    CardDesignStateAwakeLastFeeding()
                }
                CardDesignSection("07 · После пробуждения + следующее > 90 мин") {
                    CardDesignStateAwakeLongCountdown()
                }
                CardDesignSection("08 · После пробуждения + следующее 30–90 мин") {
                    CardDesignShortSummary()
                }
                CardDesignSection("09 · После пробуждения + следующее < 30 мин") {
                    CardDesignStateAwakeShortCountdown()
                }
                CardDesignSection("10 · После пробуждения + время кормления") {
                    CardDesignStateAwakeOverdue()
                }
            }
        }

        private var sleepWithFeedingStates: some View {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.section) {
                CardDesignSection("11 · Активное кормление + после пробуждения") {
                    CardDesignActiveWithSummary()
                }
                CardDesignSection("12 · Активное кормление + сон идёт") {
                    VStack(spacing: AppDesign.Spacing.group) {
                        CardDesignSleepTimer()
                        CardDesignFeedingTimer()
                    }
                    .diaryCard(color: AppDesign.Palette.cardBackground, inset: AppDesign.Spacing.group)
                }
                CardDesignSection("13 · Сон идёт + следующее > 90 мин") {
                    CardDesignStateSleepLongCountdown()
                }
                CardDesignSection("14 · Сон идёт + следующее 30–90 мин") {
                    CardDesignStateBalancedSleep()
                }
                CardDesignSection("15 · Сон идёт + следующее < 30 мин") {
                    CardDesignStateSleepShortCountdown()
                }
                CardDesignSection("16 · Сон идёт + время кормления") {
                    CardDesignStateSleepOverdue()
                }
                CardDesignSection("17 · Ожидает синхронизации") {
                    CardDesignStatePendingTimer()
                }
                CardDesignSection("18 · Плановый осмотр") { CardDesignCheckup() }
            }
        }

        private var confirmationStates: some View {
            CardDesignSection("Подтверждения · все виды") {
                VStack(spacing: AppDesign.Spacing.row) {
                    CardDesignConfirmation(
                        color: AppDesign.Palette.sleep,
                        title: "Сон сохранён",
                        detail: "≈8 мин"
                    )
                    CardDesignConfirmation(
                        color: AppDesign.Palette.feeding,
                        title: "Кормление сохранено",
                        detail: "Левая 0 мин · Правая 0 мин"
                    )
                    CardDesignConfirmation(
                        color: AppDesign.Palette.feeding,
                        title: "Бутылочка сохранена",
                        detail: "Смесь · 60 мл"
                    )
                    CardDesignConfirmation(
                        color: AppDesign.Palette.diaper,
                        title: "Подгузник записан",
                        detail: "Мокрый"
                    )
                    CardDesignConfirmation(
                        color: AppDesign.Palette.diaper,
                        title: "Подгузник записан",
                        detail: "Стул",
                        actionTitle: "Указать подробности",
                        showsClose: true
                    )
                    CardDesignConfirmation(
                        color: AppDesign.Palette.diaper,
                        title: "Подгузник записан",
                        detail: "Смешанный",
                        actionTitle: "Указать подробности",
                        showsClose: true
                    )
                }
            }
        }

        private var remainingStates: some View {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.section) {
                CardDesignSection("19 · Без сна + следующее кормление") {
                    CardDesignStateNoSleepCountdown()
                }
                CardDesignSection("20 · Без сна + время кормления") {
                    CardDesignFeedingReminder()
                }
                CardDesignSection("21 · Сон идёт + последнее кормление") {
                    CardDesignStateSleepLastFeeding()
                }
            }
        }
    }

    private struct CardDesignStateEmpty: View {
        var body: some View {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                Label("Пока нет записей о сне и кормлении из бутылочки", systemImage: "heart.fill")
                    .font(.headline)
                Text("С включённым грудным вскармливанием: «Пока нет записей о сне и кормлении».")
                    .font(.footnote)
                    .foregroundStyle(cardDesignMetaColor)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .diaryCard(color: AppDesign.Palette.cardBackground)
        }
    }

    private struct CardDesignStateAwakeOnly: View {
        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                CardDesignHeading(symbol: "sun.max", title: "После пробуждения")
                CardDesignValue("14 мин")
                    .padding(.top, AppDesign.Spacing.group)
            }
            .diaryCard(color: AppDesign.Palette.sleep)
        }
    }

    private struct CardDesignStateLastFeeding: View {
        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                CardDesignHeading(symbol: "heart.fill", title: "Последнее кормление")
                CardDesignValue("14 мин назад")
                    .padding(.top, AppDesign.Spacing.group)
            }
            .diaryCard(color: AppDesign.Palette.feeding)
        }
    }

    private struct CardDesignStateAwakeLastFeeding: View {
        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                CardDesignHeading(symbol: "sun.max", title: "После пробуждения")
                CardDesignValue("14 мин")
                    .padding(.top, AppDesign.Spacing.group)
                Text("Последнее кормление 14 мин назад")
                    .font(.subheadline)
                    .foregroundStyle(cardDesignMetaColor)
                    .padding(.top, AppDesign.Spacing.related)
            }
            .diaryCard(color: AppDesign.Palette.sleep)
        }
    }

    private struct CardDesignStateAwakeLongCountdown: View {
        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                CardDesignHeading(symbol: "sun.max", title: "После пробуждения")
                CardDesignValue("14 мин")
                    .padding(.top, AppDesign.Spacing.group)
                Text("Кормление через 2 ч 30 мин")
                    .font(.subheadline.weight(.semibold))
                    .padding(.top, AppDesign.Spacing.contentInset)
                Text("в 15:43")
                    .font(.subheadline)
                    .foregroundStyle(cardDesignMetaColor)
                Text("Последнее кормление 0 мин назад")
                    .font(.subheadline)
                    .foregroundStyle(cardDesignMetaColor)
            }
            .diaryCard(color: AppDesign.Palette.sleep)
        }
    }

    private struct CardDesignStateAwakeShortCountdown: View {
        var body: some View {
            VStack(spacing: AppDesign.Spacing.group) {
                CardDesignAwakeSummary(title: "После пробуждения", caption: nil)
                CardDesignNextFeedingSummary(
                    value: "12 мин",
                    due: "15:58",
                    footnote: "Последнее · 0 мин назад"
                )
            }
            .diaryCard(color: AppDesign.Palette.cardBackground, inset: AppDesign.Spacing.group)
        }
    }

    private struct CardDesignStateAwakeOverdue: View {
        var body: some View {
            VStack(spacing: AppDesign.Spacing.group) {
                CardDesignAwakeSummary(title: "После пробуждения", caption: nil)
                CardDesignFeedingReminder()
            }
            .diaryCard(color: AppDesign.Palette.cardBackground, inset: AppDesign.Spacing.group)
        }
    }

    private struct CardDesignStateSleepLongCountdown: View {
        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                CardDesignHeading(
                    symbol: "moon.zzz.fill",
                    title: "Малыш спит",
                    showsStartEditor: true
                )
                CardDesignValue("7:42")
                    .padding(.top, AppDesign.Spacing.group)
                Text("Начало в 13:05")
                    .font(.subheadline)
                    .foregroundStyle(cardDesignMetaColor)
                Text("Кормление через 2 ч 30 мин")
                    .font(.subheadline.weight(.semibold))
                    .padding(.top, AppDesign.Spacing.contentInset)
                Text("в 15:43")
                    .font(.subheadline)
                    .foregroundStyle(cardDesignMetaColor)
                Text("Последнее кормление 0 мин назад")
                    .font(.subheadline)
                    .foregroundStyle(cardDesignMetaColor)
                CardDesignPrimaryButton("Завершить сон", symbol: "sun.max.fill")
                    .padding(.top, AppDesign.Spacing.contentInset)
            }
            .diaryCard(color: AppDesign.Palette.sleep)
        }
    }

    private struct CardDesignStateBalancedSleep: View {
        var body: some View {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
                Grid(horizontalSpacing: AppDesign.Spacing.row, verticalSpacing: AppDesign.Spacing.row) {
                    GridRow {
                        VStack(alignment: .leading, spacing: 0) {
                            CardDesignHeading(symbol: "moon.zzz.fill", title: "Малыш спит")
                            CardDesignValue("7:42", compact: true)
                                .padding(.top, AppDesign.Spacing.related)
                            Text("с 13:05")
                                .font(.footnote)
                                .foregroundStyle(cardDesignMetaColor)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .diaryCard(color: AppDesign.Palette.sleep, inset: AppDesign.Spacing.row)

                        VStack(alignment: .leading, spacing: 0) {
                            CardDesignHeading(symbol: "heart.fill", title: "Кормление")
                            CardDesignValue("49 мин", compact: true)
                                .padding(.top, AppDesign.Spacing.related)
                            Text("в 15:45")
                                .font(.footnote)
                                .foregroundStyle(cardDesignMetaColor)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .diaryCard(color: AppDesign.Palette.feeding, inset: AppDesign.Spacing.row)
                    }
                }
                CardDesignPrimaryButton("Завершить сон", symbol: "sun.max.fill")
                Text("Последнее кормление 1 ч 41 мин назад")
                    .font(.subheadline)
                    .foregroundStyle(cardDesignMetaColor)
                    .padding(.horizontal, AppDesign.Spacing.row)
            }
            .diaryCard(color: AppDesign.Palette.cardBackground, inset: AppDesign.Spacing.group)
        }
    }

    private struct CardDesignStateSleepShortCountdown: View {
        var body: some View {
            VStack(spacing: AppDesign.Spacing.group) {
                CardDesignSleepTimer()
                CardDesignNextFeedingSummary(
                    value: "12 мин",
                    due: "15:58",
                    footnote: "Последнее · 0 мин назад"
                )
            }
            .diaryCard(color: AppDesign.Palette.cardBackground, inset: AppDesign.Spacing.group)
        }
    }

    private struct CardDesignStateSleepOverdue: View {
        var body: some View {
            VStack(spacing: AppDesign.Spacing.group) {
                CardDesignSleepTimer()
                CardDesignFeedingReminder()
            }
            .diaryCard(color: AppDesign.Palette.cardBackground, inset: AppDesign.Spacing.group)
        }
    }

    private struct CardDesignStatePendingTimer: View {
        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                CardDesignHeading(symbol: "moon.zzz.fill", title: "Малыш спит")
                Label("Ожидает синхронизации", systemImage: "icloud")
                    .font(AppDesign.Typography.note)
                    .foregroundStyle(AppDesign.Palette.secondaryText)
                    .padding(.top, AppDesign.Spacing.related)
                CardDesignValue("7:42")
                    .padding(.top, AppDesign.Spacing.group)
                CardDesignPrimaryButton("Завершить сон", symbol: "sun.max.fill")
                    .padding(.top, AppDesign.Spacing.contentInset)
            }
            .diaryCard(color: AppDesign.Palette.sleep)
        }
    }

    private struct CardDesignStateNoSleepCountdown: View {
        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                CardDesignHeading(symbol: "heart.fill", title: "Кормление через 2 ч 30 мин")
                Text("в 15:43")
                    .font(.subheadline)
                    .foregroundStyle(cardDesignMetaColor)
                    .padding(.top, AppDesign.Spacing.related)
                Text("Последнее кормление 0 мин назад")
                    .font(.subheadline)
                    .foregroundStyle(cardDesignMetaColor)
            }
            .diaryCard(color: AppDesign.Palette.feeding)
        }
    }

    private struct CardDesignStateSleepLastFeeding: View {
        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                CardDesignHeading(
                    symbol: "moon.zzz.fill",
                    title: "Малыш спит",
                    showsStartEditor: true
                )
                CardDesignValue("7:42")
                    .padding(.top, AppDesign.Spacing.group)
                Text("Начало в 13:05")
                    .font(.subheadline)
                    .foregroundStyle(cardDesignMetaColor)
                Text("Последнее кормление 14 мин назад")
                    .font(.subheadline)
                    .foregroundStyle(cardDesignMetaColor)
                    .padding(.top, AppDesign.Spacing.contentInset)
                CardDesignPrimaryButton("Завершить сон", symbol: "sun.max.fill")
                    .padding(.top, AppDesign.Spacing.contentInset)
            }
            .diaryCard(color: AppDesign.Palette.sleep)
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
                            CardDesignPrimaryButton(
                                "Завершить кормление",
                                symbol: "checkmark.circle.fill"
                            ) { lastAction = "Завершить кормление" }
                            CardDesignPrimaryButton("Завершить сон", symbol: "sun.max.fill") {
                                lastAction = "Завершить сон"
                            }
                            CardDesignPrimaryButton("Записать кормление", symbol: "plus") {
                                lastAction = "Записать кормление"
                            }
                        }
                    }
                    CardDesignSection("Вторичное действие") {
                        VStack(alignment: .leading, spacing: 0) {
                            CardDesignSwitchSideButton { lastAction = "Сменить грудь" }
                            Button("Указать подробности") {
                                lastAction = "Указать подробности"
                            }
                            .font(.subheadline.weight(.semibold))
                            .buttonStyle(.borderless)
                            .frame(minHeight: AppDesign.Metrics.minimumTouch)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .diaryCard(color: AppDesign.Palette.feeding)
                    }
                    CardDesignSection("Карандаш 40 × 40") {
                        HStack(spacing: AppDesign.Spacing.row) {
                            CardDesignEditButton { lastAction = "Изменить время начала" }
                            Text("Кнопка 40 × 40, фон 10%, radius 8, иконка 20.")
                                .font(.footnote)
                                .foregroundStyle(cardDesignMetaColor)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .diaryCard(color: AppDesign.Palette.sleep)
                    }
                    CardDesignSection("Недоступное состояние") {
                        VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                            CardDesignPrimaryButton(
                                "Завершить кормление",
                                symbol: "checkmark.circle.fill"
                            )
                            .disabled(true)
                            CardDesignSwitchSideButton()
                                .disabled(true)
                            Text("Пока партнёрский таймер ожидает синхронизации.")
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
            case .balanced: "Пробуждение + 30–90"
            case .activeFeeding: "Кормление идёт"
            case .sleepLong: "Сон + > 90"
            case .sleepBalanced: "Сон + 30–90"
            case .overdue: "Просрочено"
            case .empty: "Пусто"
            }
        }

        var feedingIsActive: Bool {
            self == .activeFeeding
        }

        var sleepIsActive: Bool {
            self == .sleepLong || self == .sleepBalanced
        }

        @ViewBuilder
        func summary() -> some View {
            switch self {
            case .balanced: CardDesignShortSummary()
            case .activeFeeding: CardDesignActiveWithSummary()
            case .sleepLong: CardDesignStateSleepLongCountdown()
            case .sleepBalanced: CardDesignStateBalancedSleep()
            case .overdue: CardDesignStateAwakeOverdue()
            case .empty: CardDesignStateEmpty()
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
                            Text("Андрей")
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

                        scenario.summary()

                        ActionTileGrid {
                            ActionTile(
                                title: "Кормление",
                                subtitle: scenario.feedingIsActive ? "Таймер уже идёт" : "Грудь или бутылочка",
                                symbol: "heart.fill",
                                color: AppDesign.Palette.feeding,
                                id: "today.sandbox.feed"
                            ) {}
                                .disabled(scenario.feedingIsActive)

                            ActionTile(
                                title: "Подгузник",
                                subtitle: "Записать смену",
                                symbol: "drop.fill",
                                color: AppDesign.Palette.diaper,
                                id: "today.sandbox.diaper"
                            ) {}

                            ActionTile(
                                title: "Сон",
                                subtitle: scenario.sleepIsActive ? "Таймер уже идёт" : "Начать таймер",
                                symbol: "moon.zzz.fill",
                                color: AppDesign.Palette.sleep,
                                id: "today.sandbox.sleep"
                            ) {}
                                .disabled(scenario.sleepIsActive)

                            ActionTile(
                                title: "Сводка",
                                subtitle: "Как прошёл день",
                                symbol: "chart.bar.fill",
                                color: AppDesign.Palette.cardBackground,
                                id: "today.sandbox.summary"
                            ) {}
                        }

                        CardDesignCheckup()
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
                CardDesignSection("Кормление идёт") {
                    CardDesignFeedingTimer()
                }
                CardDesignSection("Сон идёт") {
                    CardDesignSleepTimer()
                }
                CardDesignSection("Активный таймер + короткая сводка") {
                    CardDesignActiveWithSummary()
                }
                CardDesignSection("Подтверждения") {
                    CardDesignConfirmation(
                        color: AppDesign.Palette.sleep,
                        title: "Сон сохранён",
                        detail: "≈8 мин"
                    )
                    CardDesignConfirmation(
                        color: AppDesign.Palette.diaper,
                        title: "Подгузник записан",
                        detail: "Стул",
                        actionTitle: "Указать подробности",
                        showsClose: true
                    )
                    CardDesignConfirmation(
                        color: AppDesign.Palette.feeding,
                        title: "Кормление сохранено",
                        detail: "Левая 0 мин · Правая 0 мин"
                    )
                }
            }
            .padding(AppDesign.Spacing.contentInset)
        }
        .tint(AppDesign.Palette.accent)
        .background(AppDesign.Palette.groupedBackground)
    }

    #Preview("2 · Короткая сводка") {
        ScrollView {
            CardDesignSection("Бодрствует · следующее кормление") {
                CardDesignShortSummary()
            }
            .padding(AppDesign.Spacing.contentInset)
        }
        .tint(AppDesign.Palette.accent)
        .background(AppDesign.Palette.groupedBackground)
    }

    #Preview("3 · Время кормления") {
        ScrollView {
            CardDesignFeedingReminder()
                .padding(AppDesign.Spacing.contentInset)
        }
        .tint(AppDesign.Palette.accent)
        .background(AppDesign.Palette.groupedBackground)
    }

    #Preview("4 · Подтверждения") {
        ScrollView {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
                CardDesignConfirmation(
                    color: AppDesign.Palette.sleep,
                    title: "Сон сохранён",
                    detail: "≈8 мин"
                )
                CardDesignConfirmation(
                    color: AppDesign.Palette.diaper,
                    title: "Подгузник записан",
                    detail: "Стул",
                    actionTitle: "Указать подробности",
                    showsClose: true
                )
                CardDesignConfirmation(
                    color: AppDesign.Palette.feeding,
                    title: "Кормление сохранено",
                    detail: "Левая 0 мин · Правая 0 мин"
                )
            }
            .padding(AppDesign.Spacing.contentInset)
        }
        .tint(AppDesign.Palette.accent)
        .background(AppDesign.Palette.groupedBackground)
    }

    #Preview("5 · Активный таймер + сводка") {
        ScrollView {
            CardDesignActiveWithSummary()
                .padding(AppDesign.Spacing.contentInset)
        }
        .tint(AppDesign.Palette.accent)
        .background(AppDesign.Palette.groupedBackground)
    }

    #Preview("6 · Плановый осмотр") {
        ScrollView {
            CardDesignCheckup()
                .padding(AppDesign.Spacing.contentInset)
        }
        .tint(AppDesign.Palette.accent)
        .background(AppDesign.Palette.groupedBackground)
    }

    #Preview("Кнопки · песочница") {
        CardDesignActionSandbox()
    }

    #Preview("Матрица · current main") {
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
