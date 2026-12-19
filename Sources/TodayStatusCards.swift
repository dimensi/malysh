import SwiftUI

private let todayStatusMetaColor = AppDesign.Palette.primaryText.opacity(0.72)
private let todayStatusButtonShape = RoundedRectangle(cornerRadius: 14, style: .continuous)
private let todayStatusButtonMinHeight: CGFloat = 50

private extension View {
    /// Форма главных кнопок карточек: continuous radius 14, высота от 50 pt, боковые отступы 16 pt.
    func todayStatusButtonSurface(fill: Color, foreground: Color) -> some View {
        font(.subheadline.weight(.semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, AppDesign.Spacing.actionInset)
            .padding(.vertical, AppDesign.Spacing.group)
            .frame(maxWidth: .infinity, minHeight: todayStatusButtonMinHeight)
            .background(fill, in: todayStatusButtonShape)
            .contentShape(todayStatusButtonShape)
    }

    /// Ячейка двухколоночной сводки: при нехватке ширины вся сводка переходит в столбец.
    func todayStatusSummaryCell(color: Color) -> some View {
        fixedSize(horizontal: true, vertical: false)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .diaryCard(color: color, inset: AppDesign.Spacing.row)
    }
}

struct TodayStatusHeading: View {
    @ScaledMetric(relativeTo: .title3) private var iconColumnWidth: CGFloat = 24

    let symbol: String
    let title: String
    var subtitle: String?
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
                        .foregroundStyle(todayStatusMetaColor)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

private struct TodayStatusTimerHeading: View {
    @ScaledMetric(relativeTo: .title3) private var iconColumnWidth: CGFloat = 24

    let event: CareEvent
    let symbol: String
    let title: String
    var subtitle: String?
    let isPending: Bool
    let editStart: (() -> Void)?
    let now: Date

    var body: some View {
        HStack(alignment: .center, spacing: AppDesign.Spacing.group) {
            Image(systemName: symbol)
                .font(.title3)
                .frame(minWidth: iconColumnWidth, alignment: .leading)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(AppDesign.Typography.itemTitle)
                if let subtitle {
                    Text(subtitle)
                        .font(AppDesign.Typography.detail)
                        .foregroundStyle(todayStatusMetaColor)
                }
            }
            Spacer(minLength: 0)
            if let editStart, !isPending {
                ActiveTimerEditButton(
                    start: event.start,
                    now: now,
                    identifier: "timer.start.\(event.id.uuidString)",
                    action: editStart
                )
            }
        }
    }
}

private struct TodayStatusPendingLabel: View {
    var body: some View {
        Label("Ожидает синхронизации", systemImage: "icloud")
            .font(AppDesign.Typography.note)
            .foregroundStyle(AppDesign.Palette.secondaryText)
    }
}

struct TodayStatusValue: View {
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

private struct TodayStatusSideStats: View {
    let left: String
    let right: String
    var showsRows = false

    var body: some View {
        if showsRows {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                sideRow(title: "Левая", value: left)
                sideRow(title: "Правая", value: right)
            }
        } else {
            HStack(alignment: .bottom, spacing: AppDesign.Spacing.contentInset) {
                side(title: "Левая", value: left)
                side(title: "Правая", value: right)
            }
        }
    }

    private func side(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(todayStatusMetaColor)
            Text(value)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
        }
    }

    private func sideRow(title: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AppDesign.Spacing.group) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(todayStatusMetaColor)
            Spacer(minLength: 0)
            Text(value)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
        }
    }
}

private struct TodayStatusPrimaryButton: View {
    @Environment(\.isEnabled) private var isEnabled
    let title: String
    let symbol: String
    var tint: Color = AppDesign.Palette.accent
    var inlineLabel = false
    var accessibilityTitle: String?
    let identifier: String
    let action: () -> Void

    init(
        _ title: String,
        symbol: String,
        tint: Color = AppDesign.Palette.accent,
        inlineLabel: Bool = false,
        accessibilityTitle: String? = nil,
        identifier: String,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.symbol = symbol
        self.tint = tint
        self.inlineLabel = inlineLabel
        self.accessibilityTitle = accessibilityTitle
        self.identifier = identifier
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .fixedSize(horizontal: inlineLabel, vertical: false)
                .todayStatusButtonSurface(
                    fill: tint,
                    foreground: AppDesign.Palette.onAccent
                )
                .opacity(isEnabled ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(accessibilityTitle ?? title))
        .accessibilityIdentifier(identifier)
    }
}

private struct TodayStatusSecondaryButton: View {
    let title: String
    let symbol: String
    var inlineLabel = false
    let accessibilityTitle: String
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .fixedSize(horizontal: inlineLabel, vertical: false)
                .todayStatusButtonSurface(
                    fill: AppDesign.Palette.accent.opacity(0.14),
                    foreground: AppDesign.Palette.accent
                )
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel(Text(accessibilityTitle))
        .accessibilityIdentifier(identifier)
    }
}

struct TodayStatusFeedingActions: View {
    let isPending: Bool
    let finish: () -> Void
    let switchSide: () -> Void
    let finishIdentifier: String
    let switchIdentifier: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: AppDesign.Spacing.group) {
                switchSideButton(title: "Сменить", inlineLabel: true)
                TodayStatusPrimaryButton(
                    "Завершить",
                    symbol: "checkmark.circle.fill",
                    inlineLabel: true,
                    accessibilityTitle: "Завершить кормление",
                    identifier: finishIdentifier,
                    action: finish
                )
            }
            VStack(spacing: AppDesign.Spacing.row) {
                switchSideButton(title: "Сменить грудь", inlineLabel: false)
                TodayStatusPrimaryButton(
                    "Завершить кормление",
                    symbol: "checkmark.circle.fill",
                    identifier: finishIdentifier,
                    action: finish
                )
            }
        }
    }

    private func switchSideButton(title: String, inlineLabel: Bool) -> some View {
        TodayStatusSecondaryButton(
            title: title,
            symbol: "arrow.left.arrow.right",
            inlineLabel: inlineLabel,
            accessibilityTitle: "Сменить грудь",
            identifier: switchIdentifier,
            action: switchSide
        )
        .disabled(isPending)
    }
}

struct TodayStatusStateCard<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: AppDesign.Spacing.group) {
            content()
        }
        .diaryCard(color: AppDesign.Palette.cardBackground, inset: AppDesign.Spacing.group)
    }
}

/// «через» меньше цифр: в двух колонках значения остаются одного размера.
struct TodayStatusCountdown: View {
    let value: String

    init(_ value: String) {
        self.value = value
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: AppDesign.Spacing.related) {
            Text("через")
                .font(.footnote)
                .foregroundStyle(todayStatusMetaColor)
            TodayStatusValue(value, compact: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("today.feeding.countdown")
    }
}

struct TodayStatusAwakeSummary: View {
    var title = "Бодрствует"
    var duration = "14 мин"
    var caption: String?
    var compactHeading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TodayStatusHeading(symbol: "sun.max.fill", title: title, compact: compactHeading)
            TodayStatusValue(duration, compact: true)
                .padding(.top, AppDesign.Spacing.group)
            if let caption {
                Text(caption)
                    .font(.footnote)
                    .foregroundStyle(todayStatusMetaColor)
            }
        }
    }
}

struct TodayStatusNextFeedingSummary: View {
    var value = "49 мин"
    var due = "16:00"
    var footnote: String?
    var compactHeading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TodayStatusHeading(symbol: "heart.fill", title: "Кормление", compact: compactHeading)
            TodayStatusCountdown(value)
                .padding(.top, AppDesign.Spacing.group)
            Text("в \(due)")
                .font(.footnote)
                .foregroundStyle(todayStatusMetaColor)
            if let footnote {
                Text(footnote)
                    .font(.subheadline)
                    .foregroundStyle(todayStatusMetaColor)
                    .padding(.top, AppDesign.Spacing.related)
            }
        }
    }
}

/// «Бодрствует» и «Кормление» рядом: заголовки, значения и подписи стоят на одних линиях.
struct TodayStatusShortSummary: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let awakeDuration: String
    let awakeStart: String
    let countdown: String
    let due: String
    let lastFeedingAgo: String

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
                TodayStatusAwakeSummary(
                    title: "Бодрствует",
                    duration: awakeDuration,
                    caption: awakeStart,
                    compactHeading: true
                )
                .todayStatusSummaryCell(color: AppDesign.Palette.sleep)
                TodayStatusNextFeedingSummary(
                    value: countdown,
                    due: due,
                    compactHeading: true
                )
                .todayStatusSummaryCell(color: AppDesign.Palette.feeding)
            }
            Text(lastFeedingText)
                .font(.subheadline)
                .foregroundStyle(todayStatusMetaColor)
                .padding(.horizontal, AppDesign.Spacing.row)
        }
    }

    private var column: some View {
        VStack(spacing: AppDesign.Spacing.row) {
            TodayStatusAwakeSummary(
                title: "Бодрствует",
                duration: awakeDuration,
                caption: awakeStart
            )
            .diaryCard(color: AppDesign.Palette.sleep, inset: AppDesign.Spacing.actionInset)
            TodayStatusNextFeedingSummary(
                value: countdown,
                due: due,
                footnote: lastFeedingText
            )
            .diaryCard(color: AppDesign.Palette.feeding, inset: AppDesign.Spacing.actionInset)
        }
    }

    private var lastFeedingText: String {
        "Последнее кормление \(lastFeedingAgo) назад"
    }
}

/// Компактное сопутствующее состояние: заголовок и значение в одну строку, под ними подпись и действие.
struct TodayStatusCompanion: View {
    let color: Color
    let symbol: String
    let title: String
    var value: String?
    var showsCountdown = false
    var caption: String?
    var actionTitle: String?
    var actionSymbol = "plus"
    var actionIdentifier: String?
    var action: () -> Void = {}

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
        TodayStatusHeading(symbol: symbol, title: title)
    }

    @ViewBuilder private var valueView: some View {
        if let value {
            if showsCountdown {
                TodayStatusCountdown(value)
            } else {
                TodayStatusValue(value, compact: true)
            }
        }
    }

    @ViewBuilder private var details: some View {
        if let caption {
            Text(caption)
                .font(.footnote)
                .foregroundStyle(todayStatusMetaColor)
        }
        if let actionTitle {
            TodayStatusPrimaryButton(
                actionTitle,
                symbol: actionSymbol,
                identifier: actionIdentifier ?? "",
                action: action
            )
            .padding(.top, AppDesign.Spacing.group)
        }
    }
}

struct TodayStatusFeedingReminder: View {
    let duration: String
    let action: () -> Void
    let actionIdentifier: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TodayStatusHeading(symbol: "bell.fill", title: "Время кормления")
            TodayStatusValue(duration)
                .padding(.top, AppDesign.Spacing.group)
            Text("после последнего кормления")
                .font(.subheadline)
                .foregroundStyle(todayStatusMetaColor)
            TodayStatusPrimaryButton(
                "Записать кормление",
                symbol: "plus",
                identifier: actionIdentifier,
                action: action
            )
            .padding(.top, AppDesign.Spacing.contentInset)
        }
        .diaryCard(color: AppDesign.Palette.feeding)
    }
}

struct TodayStatusFeedingTimer: View {
    let event: CareEvent
    let isPending: Bool
    let editStart: (() -> Void)?
    let finish: () -> Void
    let switchSide: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let sides = event.breastDurations(now: context.date)
            VStack(alignment: .leading, spacing: 0) {
                TodayStatusTimerHeading(
                    event: event,
                    symbol: "heart.fill",
                    title: "Кормление",
                    subtitle: "\(event.side.label.lowercased()) грудь",
                    isPending: isPending,
                    editStart: editStart,
                    now: context.date
                )
                if isPending {
                    TodayStatusPendingLabel()
                        .padding(.top, AppDesign.Spacing.related)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .bottom, spacing: AppDesign.Spacing.row) {
                        timerText(context)
                        Spacer(minLength: AppDesign.Spacing.group)
                        TodayStatusSideStats(left: durationText(sides.left), right: durationText(sides.right))
                    }
                    VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                        timerText(context)
                        TodayStatusSideStats(
                            left: durationText(sides.left),
                            right: durationText(sides.right),
                            showsRows: true
                        )
                    }
                }
                .padding(.top, AppDesign.Spacing.group)
                ActiveTimerStartLine(start: event.start, now: context.date)
                    .padding(.top, AppDesign.Spacing.related)
                TodayStatusFeedingActions(
                    isPending: isPending,
                    finish: finish,
                    switchSide: switchSide,
                    finishIdentifier: "timer.finish.\(event.id.uuidString)",
                    switchIdentifier: "timer.switch.\(event.id.uuidString)"
                )
                .padding(.top, AppDesign.Spacing.contentInset)
            }
            .diaryCard(color: AppDesign.Palette.feeding)
        }
    }

    private func timerText(_ context: TimelineViewDefaultContext) -> some View {
        Text(event.start, style: .timer)
            .font(.largeTitle.bold())
            .monospacedDigit()
            .accessibilityLabel("Прошло \(durationText(event.elapsed(now: context.date)))")
    }
}

struct TodayStatusSleepTimer: View {
    let event: CareEvent
    let isPending: Bool
    let editStart: (() -> Void)?
    let finish: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(alignment: .leading, spacing: 0) {
                TodayStatusTimerHeading(
                    event: event,
                    symbol: "moon.zzz.fill",
                    title: "Малыш спит",
                    isPending: isPending,
                    editStart: editStart,
                    now: context.date
                )
                if isPending {
                    TodayStatusPendingLabel()
                        .padding(.top, AppDesign.Spacing.related)
                }
                Text(event.start, style: .timer)
                    .font(.largeTitle.bold())
                    .monospacedDigit()
                    .padding(.top, AppDesign.Spacing.group)
                    .accessibilityLabel("Прошло \(durationText(event.elapsed(now: context.date)))")
                ActiveTimerStartLine(start: event.start, now: context.date)
                    .padding(.top, AppDesign.Spacing.related)
                TodayStatusPrimaryButton(
                    "Завершить сон",
                    symbol: "sun.max.fill",
                    identifier: "timer.finish.\(event.id.uuidString)",
                    action: finish
                )
                .padding(.top, AppDesign.Spacing.contentInset)
            }
            .diaryCard(color: AppDesign.Palette.sleep)
        }
    }
}

struct TodayStatusCheckup: View {
    let subtitle: String
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TodayStatusHeading(symbol: "stethoscope", title: "Плановый осмотр")
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(todayStatusMetaColor)
                .padding(.top, AppDesign.Spacing.related)
            Button(action: action) {
                HStack(spacing: AppDesign.Spacing.related) {
                    Text("Посмотреть список")
                    Image(systemName: "arrow.right")
                        .accessibilityHidden(true)
                }
                .todayStatusButtonSurface(
                    fill: AppDesign.Palette.healthInk,
                    foreground: AppDesign.Palette.onAccent
                )
            }
            .buttonStyle(.plain)
            .padding(.top, AppDesign.Spacing.contentInset)
            .accessibilityLabel("Посмотреть список")
        }
        .diaryCard(color: AppDesign.Palette.health)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("health.today.card")
    }
}

struct TodayStatusConfirmation: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let color: Color
    let title: String
    let detail: String
    let accessibilityIdentifier: String
    var offersDetails = false
    var openDetails: () -> Void = {}
    var dismiss: () -> Void = {}

    var body: some View {
        HStack(alignment: .center, spacing: AppDesign.Spacing.cardContent) {
            Image(systemName: "checkmark.circle")
                .font(.title3)
                .foregroundStyle(AppDesign.Palette.primaryText)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier(accessibilityIdentifier)
                if dynamicTypeSize.isAccessibilitySize {
                    detailText
                    if offersDetails {
                        detailsButton(fillsWidth: true)
                    }
                } else if offersDetails {
                    HStack(alignment: .firstTextBaseline, spacing: AppDesign.Spacing.related) {
                        detailText
                        Spacer(minLength: 0)
                        detailsButton()
                    }
                } else {
                    detailText
                }
            }
            .frame(minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)

            if offersDetails {
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: AppDesign.Metrics.minimumTouch,
                               height: AppDesign.Metrics.minimumTouch)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(todayStatusMetaColor)
                .accessibilityLabel("Закрыть")
                .padding(.trailing, -AppDesign.Spacing.group)
            }
        }
        .diaryCard(color: color, inset: AppDesign.Spacing.row)
    }

    private var detailText: some View {
        Text(detail)
            .font(.footnote)
            .foregroundStyle(todayStatusMetaColor)
    }

    private func detailsButton(fillsWidth: Bool = false) -> some View {
        Button(action: openDetails) {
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
        .accessibilityIdentifier("today.stool.details")
    }
}
