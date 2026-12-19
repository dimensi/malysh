#if DEBUG
    import SwiftUI

    // Демонстрация предложения по issue #131 «Поработать над версткой карточек».
    // Это только макет для Xcode Preview: экран «Сегодня» пока использует прежние представления.
    //
    // Демоданные сходятся к одному моменту: «сейчас» 15:11, интервал кормления 2 ч 30 мин (пресет приложения).
    // Пробуждение в 14:57 (14 мин), сон с 14:23 (48:00), кормление с 14:58 (12:24: левая 8 мин, правая 4 мин).
    // Последние кормления: 15:07 — следующее в 17:37 (> 90 мин, малыш бодрствует); 14:15 — в 16:45 (> 90 мин,
    // малыш спит); 13:30 — в 16:00 (30–90 мин); 12:53 — в 15:23 (< 30 мин); 12:16 — срок 14:46 прошёл на 25 мин.

    private let cardDesignMetaColor = AppDesign.Palette.primaryText.opacity(0.72)
    private let cardDesignButtonShape = RoundedRectangle(cornerRadius: 14, style: .continuous)
    private let cardDesignButtonMinHeight: CGFloat = 50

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
                        CardDesignStateBalancedSleep()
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

    // MARK: - Карточки

    private struct CardDesignFeedingTimer: View {
        var isPending = false

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                CardDesignHeading(
                    symbol: "heart.fill",
                    title: "Кормление",
                    subtitle: "правая грудь",
                    showsStartEditor: !isPending
                )
                if isPending {
                    CardDesignPendingLabel()
                        .padding(.top, AppDesign.Spacing.related)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .bottom, spacing: AppDesign.Spacing.row) {
                        CardDesignValue("12:24")
                        Spacer(minLength: AppDesign.Spacing.group)
                        CardDesignSideStats()
                    }
                    VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                        CardDesignValue("12:24")
                        CardDesignSideStats(showsRows: true)
                    }
                }
                .padding(.top, AppDesign.Spacing.group)
                Text("Начало в 14:58")
                    .font(.subheadline)
                    .foregroundStyle(cardDesignMetaColor)
                    .padding(.top, AppDesign.Spacing.related)
                CardDesignFeedingActions(isPending: isPending)
                    .padding(.top, AppDesign.Spacing.contentInset)
            }
            .diaryCard(color: AppDesign.Palette.feeding)
        }
    }

    private struct CardDesignSleepTimer: View {
        var value = "48:00"
        var start = "14:23"
        var isPending = false

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                CardDesignHeading(
                    symbol: "moon.zzz.fill",
                    title: "Малыш спит",
                    showsStartEditor: !isPending
                )
                if isPending {
                    CardDesignPendingLabel()
                        .padding(.top, AppDesign.Spacing.related)
                }
                CardDesignValue(value)
                    .padding(.top, AppDesign.Spacing.group)
                Text("Начало в \(start)")
                    .font(.subheadline)
                    .foregroundStyle(cardDesignMetaColor)
                CardDesignPrimaryButton("Завершить сон", symbol: "sun.max.fill")
                    .padding(.top, AppDesign.Spacing.contentInset)
            }
            .diaryCard(color: AppDesign.Palette.sleep)
        }
    }

    /// Содержимое сводки без подложки: цвет и отступ задаёт состояние, которое её показывает.
    private struct CardDesignAwakeSummary: View {
        var title = "Бодрствует"
        var caption: String? = "с 14:57"
        var compactHeading = false

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                CardDesignHeading(symbol: "sun.max.fill", title: title, compact: compactHeading)
                CardDesignValue("14 мин", compact: true)
                    .padding(.top, AppDesign.Spacing.group)
                if let caption {
                    Text(caption)
                        .font(.footnote)
                        .foregroundStyle(cardDesignMetaColor)
                }
            }
        }
    }

    private struct CardDesignNextFeedingSummary: View {
        var value = "49 мин"
        var due = "16:00"
        var footnote: String?
        var compactHeading = false

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                CardDesignHeading(symbol: "heart.fill", title: "Кормление", compact: compactHeading)
                CardDesignCountdown(value)
                    .padding(.top, AppDesign.Spacing.group)
                Text("в \(due)")
                    .font(.footnote)
                    .foregroundStyle(cardDesignMetaColor)
                if let footnote {
                    Text(footnote)
                        .font(.subheadline)
                        .foregroundStyle(cardDesignMetaColor)
                        .padding(.top, AppDesign.Spacing.related)
                }
            }
        }
    }

    /// «через» меньше цифр: в двух колонках значения остаются одного размера.
    private struct CardDesignCountdown: View {
        let value: String

        init(_ value: String) {
            self.value = value
        }

        var body: some View {
            HStack(alignment: .firstTextBaseline, spacing: AppDesign.Spacing.related) {
                Text("через")
                    .font(.footnote)
                    .foregroundStyle(cardDesignMetaColor)
                CardDesignValue(value, compact: true)
            }
        }
    }

    /// «Бодрствует» и «Кормление» рядом: заголовки, значения и подписи стоят на одних линиях.
    private struct CardDesignShortSummary: View {
        @Environment(\.dynamicTypeSize) private var dynamicTypeSize

        private let lastFeedingAgo = "1 ч 41 мин"

        var body: some View {
            Group {
                if dynamicTypeSize <= .large {
                    // «через» сохраняется всегда: при нехватке ширины сводка сразу становится столбцом.
                    ViewThatFits(in: .horizontal) {
                        columns
                        column
                    }
                } else {
                    column
                }
            }
            .diaryCard(color: AppDesign.Palette.cardBackground, inset: AppDesign.Spacing.group)
        }

        private var columns: some View {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
                HStack(alignment: .top, spacing: AppDesign.Spacing.row) {
                    CardDesignAwakeSummary(compactHeading: true)
                        .cardDesignSummaryCell(color: AppDesign.Palette.sleep)
                    CardDesignNextFeedingSummary(compactHeading: true)
                        .cardDesignSummaryCell(color: AppDesign.Palette.feeding)
                }
                Text(lastFeedingText)
                    .font(.subheadline)
                    .foregroundStyle(cardDesignMetaColor)
                    .padding(.horizontal, AppDesign.Spacing.row)
            }
        }

        private var column: some View {
            VStack(spacing: AppDesign.Spacing.row) {
                CardDesignAwakeSummary()
                    .diaryCard(color: AppDesign.Palette.sleep, inset: AppDesign.Spacing.actionInset)
                CardDesignNextFeedingSummary(footnote: lastFeedingText)
                    .diaryCard(color: AppDesign.Palette.feeding, inset: AppDesign.Spacing.actionInset)
            }
        }

        private var lastFeedingText: String {
            "Последнее кормление \(lastFeedingAgo) назад"
        }
    }

    private struct CardDesignActiveWithSummary: View {
        var body: some View {
            CardDesignStateCard {
                CardDesignAwakeCompanion()
                CardDesignFeedingTimer()
            }
        }
    }

    /// Компактное сопутствующее состояние: заголовок и значение в одну строку, под ними подпись и действие.
    private struct CardDesignCompanion: View {
        let color: Color
        let symbol: String
        let title: String
        var value: String?
        var showsCountdown = false
        var caption: String?
        var actionTitle: String?
        var actionSymbol = "plus"

        var body: some View {
            ViewThatFits(in: .horizontal) {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                    HStack(spacing: AppDesign.Spacing.group) {
                        heading
                        valueView
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    details
                }
                VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                    heading
                    valueView
                    details
                }
            }
            .diaryCard(color: color, inset: AppDesign.Spacing.actionInset)
        }

        private var heading: some View {
            CardDesignHeading(symbol: symbol, title: title)
        }

        @ViewBuilder private var valueView: some View {
            if let value {
                if showsCountdown {
                    CardDesignCountdown(value)
                } else {
                    CardDesignValue(value, compact: true)
                }
            }
        }

        @ViewBuilder private var details: some View {
            if let caption {
                Text(caption)
                    .font(.footnote)
                    .foregroundStyle(cardDesignMetaColor)
            }
            if let actionTitle {
                CardDesignPrimaryButton(actionTitle, symbol: actionSymbol)
                    .padding(.top, AppDesign.Spacing.group)
            }
        }
    }

    private struct CardDesignAwakeCompanion: View {
        var body: some View {
            CardDesignCompanion(
                color: AppDesign.Palette.sleep,
                symbol: "sun.max.fill",
                title: "Бодрствует",
                value: "14 мин",
                caption: "с 14:57"
            )
        }
    }

    private struct CardDesignFeedingCompanion: View {
        var value = "49 мин"
        var caption = "в 16:00 · Последнее 1 ч 41 мин назад"

        var body: some View {
            CardDesignCompanion(
                color: AppDesign.Palette.feeding,
                symbol: "heart.fill",
                title: "Кормление",
                value: value,
                showsCountdown: true,
                caption: caption
            )
        }
    }

    /// «После пробуждения» отдельной карточкой: сам по себе или над карточкой кормления.
    private struct CardDesignAwakeCard: View {
        var inset = AppDesign.Spacing.contentInset

        var body: some View {
            CardDesignAwakeSummary(title: "После пробуждения", caption: "с 14:57")
                .diaryCard(color: AppDesign.Palette.sleep, inset: inset)
        }
    }

    private struct CardDesignFeedingReminder: View {
        var inset = AppDesign.Spacing.contentInset

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                CardDesignHeading(symbol: "bell.fill", title: "Время кормления")
                CardDesignValue("2 ч 55 мин")
                    .padding(.top, AppDesign.Spacing.group)
                Text("после последнего кормления")
                    .font(.subheadline)
                    .foregroundStyle(cardDesignMetaColor)
                CardDesignPrimaryButton("Записать кормление", symbol: "plus")
                    .padding(.top, AppDesign.Spacing.contentInset)
            }
            .diaryCard(color: AppDesign.Palette.feeding, inset: inset)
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
                    .cardDesignButtonSurface(
                        fill: AppDesign.Palette.healthInk,
                        foreground: AppDesign.Palette.onAccent
                    )
                }
                .buttonStyle(.plain)
                .padding(.top, AppDesign.Spacing.contentInset)
            }
            .diaryCard(color: AppDesign.Palette.health)
        }
    }

    /// Две строки: что произошло и деталь. Действие и крестик — только у предложения дополнить подгузник.
    private struct CardDesignConfirmation: View {
        @Environment(\.dynamicTypeSize) private var dynamicTypeSize

        let color: Color
        let title: String
        let detail: String
        var offersDetails = false

        var body: some View {
            HStack(alignment: .center, spacing: AppDesign.Spacing.cardContent) {
                Image(systemName: "checkmark.circle")
                    .font(.title3)
                    .foregroundStyle(AppDesign.Palette.primaryText)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                    if dynamicTypeSize.isAccessibilitySize {
                        detailText
                        if offersDetails {
                            CardDesignDetailsButton(fillsWidth: true)
                        }
                    } else if offersDetails {
                        HStack(alignment: .firstTextBaseline, spacing: AppDesign.Spacing.related) {
                            detailText
                            Spacer(minLength: 0)
                            CardDesignDetailsButton()
                        }
                    } else {
                        detailText
                    }
                }
                .frame(minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)

                if offersDetails {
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
                    .padding(.trailing, -AppDesign.Spacing.group)
                }
            }
            .diaryCard(color: color, inset: AppDesign.Spacing.row)
        }

        private var detailText: some View {
            Text(detail)
                .font(.footnote)
                .foregroundStyle(cardDesignMetaColor)
        }
    }

    private struct CardDesignConfirmations: View {
        var body: some View {
            VStack(spacing: AppDesign.Spacing.row) {
                CardDesignConfirmation(
                    color: AppDesign.Palette.sleep,
                    title: "Сон сохранён",
                    detail: "≈8 мин"
                )
                CardDesignConfirmation(
                    color: AppDesign.Palette.feeding,
                    title: "Кормление сохранено",
                    detail: "Левая 12 мин · Правая 8 мин"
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
                    offersDetails: true
                )
                CardDesignConfirmation(
                    color: AppDesign.Palette.diaper,
                    title: "Подгузник записан",
                    detail: "Смешанный",
                    offersDetails: true
                )
            }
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
                    CardDesignSecondaryButton(
                        symbol: "pencil",
                        accessibilityTitle: "Изменить время начала"
                    )
                }
            }
        }
    }

    private struct CardDesignPendingLabel: View {
        var body: some View {
            Label("Ожидает синхронизации", systemImage: "icloud")
                .font(AppDesign.Typography.note)
                .foregroundStyle(AppDesign.Palette.secondaryText)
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

    private struct CardDesignSideStats: View {
        var showsRows = false

        var body: some View {
            if showsRows {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                    sideRow(title: "Левая", value: "8 мин")
                    sideRow(title: "Правая", value: "4 мин")
                }
            } else {
                HStack(alignment: .bottom, spacing: AppDesign.Spacing.contentInset) {
                    side(title: "Левая", value: "8 мин")
                    side(title: "Правая", value: "4 мин")
                }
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

    /// Как в проде: рядом короткие «Сменить» и «Завершить» одной формы, при нехватке ширины — столбцом.
    private struct CardDesignFeedingActions: View {
        var isPending = false
        var finish: () -> Void = {}
        var switchSide: () -> Void = {}

        var body: some View {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: AppDesign.Spacing.group) {
                    switchSideButton(title: "Сменить", inlineLabel: true)
                    CardDesignPrimaryButton(
                        "Завершить",
                        symbol: "checkmark.circle.fill",
                        inlineLabel: true,
                        accessibilityTitle: "Завершить кормление",
                        action: finish
                    )
                }
                VStack(spacing: AppDesign.Spacing.row) {
                    switchSideButton(title: "Сменить грудь", inlineLabel: false)
                    CardDesignPrimaryButton("Завершить кормление", symbol: "checkmark.circle.fill", action: finish)
                }
            }
        }

        private func switchSideButton(title: String, inlineLabel: Bool) -> some View {
            CardDesignSecondaryButton(
                title: title,
                symbol: "arrow.left.arrow.right",
                inlineLabel: inlineLabel,
                accessibilityTitle: "Сменить грудь",
                action: switchSide
            )
            .disabled(isPending)
        }
    }

    private struct CardDesignSecondaryButton: View {
        let title: String?
        let symbol: String
        let inlineLabel: Bool
        let accessibilityTitle: String?
        let action: () -> Void

        init(
            title: String? = nil,
            symbol: String,
            inlineLabel: Bool = false,
            accessibilityTitle: String? = nil,
            action: @escaping () -> Void = {}
        ) {
            self.title = title
            self.symbol = symbol
            self.inlineLabel = inlineLabel
            self.accessibilityTitle = accessibilityTitle
            self.action = action
        }

        var body: some View {
            Button(action: action) {
                label
            }
            .buttonStyle(CardPressStyle())
            .accessibilityLabel(Text(accessibilityTitle ?? title ?? ""))
        }

        @ViewBuilder private var label: some View {
            if let title {
                Label(title, systemImage: symbol)
                    .fixedSize(horizontal: inlineLabel, vertical: false)
                    .cardDesignButtonSurface(
                        fill: AppDesign.Palette.accent.opacity(0.14),
                        foreground: AppDesign.Palette.accent
                    )
            } else {
                Image(systemName: symbol)
                    .font(.title3)
                    .foregroundStyle(AppDesign.Palette.accent)
                    .frame(minWidth: AppDesign.Metrics.minimumTouch,
                           minHeight: AppDesign.Metrics.minimumTouch)
                    .background(
                        AppDesign.Palette.accent.opacity(0.14),
                        in: cardDesignButtonShape
                    )
                    .contentShape(cardDesignButtonShape)
            }
        }
    }

    /// Зона касания 44 pt у действия остаётся, но высоту строки баннера не увеличивает.
    private struct CardDesignDetailsButton: View {
        @Environment(\.dynamicTypeSize) private var dynamicTypeSize
        var fillsWidth = false
        var action: () -> Void = {}

        var body: some View {
            Button(action: action) {
                Text("Дополнить")
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: fillsWidth ? .infinity : nil, alignment: .leading)
                    .frame(minHeight: AppDesign.Metrics.minimumTouch)
                    .contentShape(Rectangle())
            }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.borderless)
            .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 0 : -AppDesign.Spacing.row)
            .accessibilityLabel("Дополнить")
        }
    }

    private struct CardDesignPrimaryButton: View {
        @Environment(\.isEnabled) private var isEnabled
        let title: String
        let symbol: String
        let tint: Color
        let inlineLabel: Bool
        let accessibilityTitle: String?
        let action: () -> Void

        init(
            _ title: String,
            symbol: String,
            tint: Color = AppDesign.Palette.accent,
            inlineLabel: Bool = false,
            accessibilityTitle: String? = nil,
            action: @escaping () -> Void = {}
        ) {
            self.title = title
            self.symbol = symbol
            self.tint = tint
            self.inlineLabel = inlineLabel
            self.accessibilityTitle = accessibilityTitle
            self.action = action
        }

        var body: some View {
            Button(action: action) {
                Label(title, systemImage: symbol)
                    .fixedSize(horizontal: inlineLabel, vertical: false)
                    .cardDesignButtonSurface(
                        fill: tint,
                        foreground: AppDesign.Palette.onAccent
                    )
                    .opacity(isEnabled ? 1 : 0.45)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(accessibilityTitle ?? title))
        }
    }

    /// Общая подложка состояния: вложенные цветные карточки, каждая — одной категории ухода.
    private struct CardDesignStateCard<Content: View>: View {
        @ViewBuilder let content: () -> Content

        var body: some View {
            VStack(spacing: AppDesign.Spacing.group) {
                content()
            }
            .diaryCard(color: AppDesign.Palette.cardBackground, inset: AppDesign.Spacing.group)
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

    private extension View {
        /// Ячейка двухколоночной сводки: строки не переносятся, поэтому при нехватке ширины
        /// вся сводка переходит в столбец, а высота тянется до соседней карточки.
        func cardDesignSummaryCell(color: Color) -> some View {
            fixedSize(horizontal: true, vertical: false)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .diaryCard(color: color, inset: AppDesign.Spacing.row)
        }

        /// Форма главных кнопок макета: continuous radius 14 вместо капсулы, высота от 50 pt, боковые отступы 16 pt.
        func cardDesignButtonSurface(fill: Color, foreground: Color) -> some View {
            font(.subheadline.weight(.semibold))
                .foregroundStyle(foreground)
                .padding(.horizontal, AppDesign.Spacing.actionInset)
                .padding(.vertical, AppDesign.Spacing.group)
                .frame(maxWidth: .infinity, minHeight: cardDesignButtonMinHeight)
                .background(fill, in: cardDesignButtonShape)
                .contentShape(cardDesignButtonShape)
        }
    }

    // MARK: - Матрица состояний currentCareSummary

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
                Text("Ветки currentCareSummary из main. Визуально — макет #131; к экрану «Сегодня» не подключено.")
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
                    VStack(spacing: AppDesign.Spacing.row) {
                        CardDesignStateEmpty()
                        CardDesignStateEmpty(includesBreastfeeding: true)
                    }
                }
                CardDesignSection("S0 F1 · Нет сна, активное кормление") {
                    CardDesignFeedingTimer()
                }
                CardDesignSection("S0 F2 · Нет сна, последнее кормление") {
                    CardDesignStateLastFeeding()
                }
                CardDesignSection("S0 F3 · Нет сна, следующее > 90 мин") {
                    CardDesignNextFeedingSummary(
                        value: "2 ч 26 мин",
                        due: "17:37",
                        footnote: "Последнее кормление 4 мин назад"
                    )
                    .diaryCard(color: AppDesign.Palette.feeding)
                }
                CardDesignSection("S0 F4 · Нет сна, следующее 30–90 мин") {
                    CardDesignNextFeedingSummary(
                        value: "49 мин",
                        due: "16:00",
                        footnote: "Последнее кормление 1 ч 41 мин назад"
                    )
                    .diaryCard(color: AppDesign.Palette.feeding)
                }
                CardDesignSection("S0 F5 · Нет сна, следующее < 30 мин") {
                    CardDesignNextFeedingSummary(
                        value: "12 мин",
                        due: "15:23",
                        footnote: "Последнее кормление 2 ч 18 мин назад"
                    )
                    .diaryCard(color: AppDesign.Palette.feeding)
                }
                CardDesignSection("S0 F6 · Нет сна, время кормления") {
                    CardDesignFeedingReminder()
                }
            }
        }

        private var sleepStates: some View {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.section) {
                CardDesignSection("S1 F0 · Сон идёт, нет кормления") {
                    CardDesignSleepTimer()
                }
                CardDesignSection("S1 F1 · Сон идёт, активное кормление") {
                    CardDesignStateCard {
                        CardDesignSleepTimer()
                        CardDesignFeedingTimer()
                    }
                }
                CardDesignSection("S1 F2 · Сон идёт, последнее кормление") {
                    CardDesignSleepWithFeeding {
                        CardDesignCompanion(
                            color: AppDesign.Palette.feeding,
                            symbol: "heart.fill",
                            title: "Последнее кормление",
                            caption: "56 мин назад"
                        )
                    }
                }
                CardDesignSection("S1 F3 · Сон идёт, следующее > 90 мин") {
                    CardDesignStateSleepLongCountdown()
                }
                CardDesignSection("S1 F4 · Сон идёт, следующее 30–90 мин") {
                    CardDesignStateBalancedSleep()
                }
                CardDesignSection("S1 F5 · Сон идёт, следующее < 30 мин") {
                    CardDesignStateSleepShortCountdown()
                }
                CardDesignSection("S1 F6 · Сон идёт, время кормления") {
                    CardDesignStateSleepOverdue()
                }
            }
        }

        private var awakeStates: some View {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.section) {
                CardDesignSection("S2 F0 · Бодрствует, нет кормления") {
                    CardDesignAwakeCard()
                }
                CardDesignSection("S2 F1 · Бодрствует, активное кормление") {
                    CardDesignActiveWithSummary()
                }
                CardDesignSection("S2 F2 · Бодрствует, последнее кормление") {
                    CardDesignStateCard {
                        CardDesignAwakeCard(inset: AppDesign.Spacing.actionInset)
                        CardDesignCompanion(
                            color: AppDesign.Palette.feeding,
                            symbol: "heart.fill",
                            title: "Последнее кормление",
                            caption: "4 мин назад"
                        )
                    }
                }
                CardDesignSection("S2 F3 · Бодрствует, следующее > 90 мин") {
                    CardDesignStateCard {
                        CardDesignAwakeCard(inset: AppDesign.Spacing.actionInset)
                        CardDesignFeedingCompanion(value: "2 ч 26 мин", caption: "в 17:37 · Последнее 4 мин назад")
                    }
                }
                CardDesignSection("S2 F4 · Бодрствует, следующее 30–90 мин") {
                    CardDesignShortSummary()
                }
                CardDesignSection("S2 F5 · Бодрствует, следующее < 30 мин") {
                    CardDesignStateCard {
                        CardDesignAwakeCompanion()
                        CardDesignNextFeedingSummary(
                            value: "12 мин",
                            due: "15:23",
                            footnote: "Последнее кормление 2 ч 18 мин назад"
                        )
                        .diaryCard(color: AppDesign.Palette.feeding, inset: AppDesign.Spacing.actionInset)
                    }
                }
                CardDesignSection("S2 F6 · Бодрствует, время кормления") {
                    CardDesignStateAwakeOverdue()
                }
            }
        }

        private var extraStates: some View {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.section) {
                CardDesignSection("Несколько снов + 30–90 мин") {
                    CardDesignStateCard {
                        CardDesignSleepTimer(value: "48:00", start: "14:23")
                        CardDesignSleepTimer(value: "12:00", start: "14:59")
                        CardDesignFeedingCompanion()
                    }
                }
                CardDesignSection("Ожидает синхронизации · оба таймера") {
                    CardDesignStateCard {
                        CardDesignSleepTimer(isPending: true)
                        CardDesignFeedingTimer(isPending: true)
                    }
                }
                CardDesignSection("Плановый осмотр") { CardDesignCheckup() }
                CardDesignSection("Подтверждения · все виды") {
                    CardDesignConfirmations()
                }
            }
        }
    }

    private struct CardDesignStateEmpty: View {
        var includesBreastfeeding = false

        var body: some View {
            Label(
                includesBreastfeeding
                    ? "Пока нет записей о сне и кормлении"
                    : "Пока нет записей о сне и кормлении из бутылочки",
                systemImage: "heart.fill"
            )
            .font(.headline)
            .frame(maxWidth: .infinity, alignment: .leading)
            .diaryCard(color: AppDesign.Palette.cardBackground)
        }
    }

    private struct CardDesignStateLastFeeding: View {
        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                CardDesignHeading(symbol: "heart.fill", title: "Последнее кормление")
                CardDesignValue("4 мин назад")
                    .padding(.top, AppDesign.Spacing.group)
            }
            .diaryCard(color: AppDesign.Palette.feeding)
        }
    }

    private struct CardDesignStateAwakeOverdue: View {
        var body: some View {
            CardDesignStateCard {
                CardDesignAwakeCompanion()
                CardDesignFeedingReminder(inset: AppDesign.Spacing.actionInset)
            }
        }
    }

    /// Активный сон всегда одной карточкой на всю ширину; меняется только компактная сводка кормления под ним.
    private struct CardDesignSleepWithFeeding<Feeding: View>: View {
        @ViewBuilder let feeding: () -> Feeding

        var body: some View {
            CardDesignStateCard {
                CardDesignSleepTimer()
                feeding()
            }
        }
    }

    private struct CardDesignStateSleepLongCountdown: View {
        var body: some View {
            CardDesignSleepWithFeeding {
                CardDesignFeedingCompanion(value: "1 ч 34 мин", caption: "в 16:45 · Последнее 56 мин назад")
            }
        }
    }

    private struct CardDesignStateBalancedSleep: View {
        var body: some View {
            CardDesignSleepWithFeeding {
                CardDesignFeedingCompanion()
            }
        }
    }

    private struct CardDesignStateSleepShortCountdown: View {
        var body: some View {
            CardDesignSleepWithFeeding {
                CardDesignFeedingCompanion(value: "12 мин", caption: "в 15:23 · Последнее 2 ч 18 мин назад")
            }
        }
    }

    private struct CardDesignStateSleepOverdue: View {
        var body: some View {
            CardDesignSleepWithFeeding {
                CardDesignCompanion(
                    color: AppDesign.Palette.feeding,
                    symbol: "bell.fill",
                    title: "Время кормления",
                    value: "2 ч 55 мин",
                    caption: "после последнего кормления",
                    actionTitle: "Записать кормление"
                )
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
                    CardDesignSection("Действия кормления") {
                        CardDesignFeedingActions(
                            finish: { lastAction = "Завершить кормление" },
                            switchSide: { lastAction = "Сменить грудь" }
                        )
                        .diaryCard(color: AppDesign.Palette.feeding)
                    }
                    CardDesignSection("Вторичное действие") {
                        VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
                            CardDesignSecondaryButton(
                                title: "Сменить грудь",
                                symbol: "arrow.left.arrow.right",
                                accessibilityTitle: "Сменить грудь"
                            ) { lastAction = "Сменить грудь" }
                            CardDesignDetailsButton { lastAction = "Дополнить" }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .diaryCard(color: AppDesign.Palette.feeding)
                    }
                    CardDesignSection("Карандаш · icon-only") {
                        HStack(spacing: AppDesign.Spacing.row) {
                            CardDesignSecondaryButton(
                                symbol: "pencil",
                                accessibilityTitle: "Изменить время начала"
                            ) { lastAction = "Изменить время начала" }
                            Text("Квадрат 44 × 44, accent 14%, radius 14, иконка .title3.")
                                .font(.footnote)
                                .foregroundStyle(cardDesignMetaColor)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .diaryCard(color: AppDesign.Palette.sleep)
                    }
                    CardDesignSection("Недоступное состояние") {
                        VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                            CardDesignFeedingActions()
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
                    CardDesignStateBalancedSleep()
                }
                CardDesignSection("Подтверждения") {
                    CardDesignConfirmations()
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
            CardDesignConfirmations()
                .padding(AppDesign.Spacing.contentInset)
        }
        .tint(AppDesign.Palette.accent)
        .background(AppDesign.Palette.groupedBackground)
    }

    #Preview("5 · Активный таймер + сводка") {
        ScrollView {
            VStack(spacing: AppDesign.Spacing.section) {
                CardDesignActiveWithSummary()
                CardDesignStateBalancedSleep()
            }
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
