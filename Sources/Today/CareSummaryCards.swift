import SwiftUI

private extension View {
    /// Ячейка двухколоночной сводки: при нехватке ширины вся сводка переходит в столбец.
    func balancedSummaryCell(color: Color) -> some View {
        fixedSize(horizontal: true, vertical: false)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .diaryCard(color: color, inset: AppDesign.Spacing.row)
    }
}

struct CardHeading: View {
    @ScaledMetric(relativeTo: .title3) private var iconColumnWidth: CGFloat = 24

    let symbol: String
    let title: LocalizedStringKey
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
                        .foregroundStyle(CardAppearance.meta)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

struct CardValue: View {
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

struct CareSummaryGroup<Content: View>: View {
    /// Меняет только общий фон и отступы, не структуру дерева карточек:
    /// так соседняя сводка не пересоздаёт активный таймер.
    var grouped = true
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: grouped ? AppDesign.Spacing.group : AppDesign.Spacing.section) {
            content()
        }
        .diaryCard(
            color: grouped ? AppDesign.Palette.cardBackground : .clear,
            inset: grouped ? AppDesign.Spacing.group : 0
        )
    }
}

// «через» меньше цифр: в двух колонках значения остаются одного размера.

struct FeedingCountdown: View {
    let value: String

    init(_ value: String) {
        self.value = value
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: AppDesign.Spacing.related) {
            Text("через")
                .font(.footnote)
                .foregroundStyle(CardAppearance.meta)
            CardValue(value, compact: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("today.feeding.countdown")
    }
}

struct EmptySummary: View {
    let includesBreastfeeding: Bool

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

struct LastFeedingSummary: View {
    let ago: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CardHeading(symbol: "heart.fill", title: "Последнее кормление")
            CardValue(ago)
                .padding(.top, AppDesign.Spacing.group)
        }
        .diaryCard(color: AppDesign.Palette.feeding)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("today.feeding.last")
    }
}

struct AwakeSummary: View {
    let title: LocalizedStringKey
    let duration: String
    var caption: String?
    var compactHeading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CardHeading(symbol: "sun.max.fill", title: title, compact: compactHeading)
            CardValue(duration, compact: true)
                .padding(.top, AppDesign.Spacing.group)
            if let caption {
                Text(caption)
                    .font(.footnote)
                    .foregroundStyle(CardAppearance.meta)
            }
        }
    }
}

struct NextFeedingSummary: View {
    let value: String
    let due: String
    var footnote: String?
    var compactHeading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CardHeading(symbol: "heart.fill", title: "Кормление", compact: compactHeading)
            FeedingCountdown(value)
                .padding(.top, AppDesign.Spacing.group)
            Text("в \(due)")
                .font(.footnote)
                .foregroundStyle(CardAppearance.meta)
            if let footnote {
                Text(footnote)
                    .font(.subheadline)
                    .foregroundStyle(CardAppearance.meta)
                    .padding(.top, AppDesign.Spacing.related)
            }
        }
    }
}

// «Бодрствует» и «Кормление» рядом: заголовки, значения и подписи стоят на одних линиях.

struct BalancedCareSummary: View {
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
                AwakeSummary(
                    title: "Бодрствует",
                    duration: awakeDuration,
                    caption: awakeStart,
                    compactHeading: true
                )
                .balancedSummaryCell(color: AppDesign.Palette.sleep)
                NextFeedingSummary(
                    value: countdown,
                    due: due,
                    compactHeading: true
                )
                .balancedSummaryCell(color: AppDesign.Palette.feeding)
            }
            Text(lastFeedingText)
                .font(.subheadline)
                .foregroundStyle(CardAppearance.meta)
                .padding(.horizontal, AppDesign.Spacing.row)
        }
    }

    private var column: some View {
        VStack(spacing: AppDesign.Spacing.row) {
            AwakeSummary(
                title: "Бодрствует",
                duration: awakeDuration,
                caption: awakeStart
            )
            .diaryCard(color: AppDesign.Palette.sleep, inset: AppDesign.Spacing.actionInset)
            NextFeedingSummary(
                value: countdown,
                due: due,
                footnote: lastFeedingText
            )
            .diaryCard(color: AppDesign.Palette.feeding, inset: AppDesign.Spacing.actionInset)
        }
    }

    private var lastFeedingText: String {
        String(localized: "Последнее кормление \(lastFeedingAgo) назад")
    }
}

/// Компактная строка состояния — без выбора действия и диалогов.
struct CompactStatusCard: View {
    enum Kind {
        case awake(duration: String, caption: String)
        case feedingCountdown(value: String, caption: String)
        case lastFeeding(caption: String)
    }

    let kind: Kind

    var body: some View {
        ViewThatFits(in: .horizontal) {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                HStack(spacing: AppDesign.Spacing.group) {
                    heading
                    valueView
                        .fixedSize(horizontal: true, vertical: false)
                }
                captionView
            }
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                heading
                valueView
                captionView
            }
        }
        .diaryCard(color: color, inset: AppDesign.Spacing.actionInset)
    }

    private var color: Color {
        switch kind {
        case .awake: AppDesign.Palette.sleep
        case .feedingCountdown, .lastFeeding: AppDesign.Palette.feeding
        }
    }

    private var symbol: String {
        switch kind {
        case .awake: "sun.max.fill"
        case .feedingCountdown, .lastFeeding: "heart.fill"
        }
    }

    private var title: LocalizedStringKey {
        switch kind {
        case .awake: "Бодрствует"
        case .feedingCountdown: "Кормление"
        case .lastFeeding: "Последнее кормление"
        }
    }

    private var caption: String {
        switch kind {
        case let .awake(_, caption), let .feedingCountdown(_, caption), let .lastFeeding(caption):
            caption
        }
    }

    private var heading: some View {
        CardHeading(symbol: symbol, title: title)
    }

    @ViewBuilder private var valueView: some View {
        switch kind {
        case let .awake(duration, _):
            CardValue(duration, compact: true)
        case let .feedingCountdown(value, _):
            FeedingCountdown(value)
        case .lastFeeding:
            EmptyView()
        }
    }

    private var captionView: some View {
        Text(caption)
            .font(.footnote)
            .foregroundStyle(CardAppearance.meta)
    }
}

struct CheckupCard: View {
    let subtitle: String
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CardHeading(symbol: "stethoscope", title: "Плановый осмотр")
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(CardAppearance.meta)
                .padding(.top, AppDesign.Spacing.related)
            Button(action: action) {
                HStack(spacing: AppDesign.Spacing.related) {
                    Text("Посмотреть список")
                    Image(systemName: "arrow.right")
                        .accessibilityHidden(true)
                }
                .cardButtonSurface(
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
