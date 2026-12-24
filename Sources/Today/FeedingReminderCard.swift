import SwiftUI

/// Карточка просроченного кормления. Действие передаётся снаружи,
/// чтобы `confirmationDialog` оставался привязан непосредственно к кнопке.
enum FeedingReminderStyle: Equatable {
    case full
    case compact
}

struct FeedingReminderCard<Action: View>: View {
    let duration: String
    var style: FeedingReminderStyle = .full
    @ViewBuilder let action: () -> Action

    var body: some View {
        switch style {
        case .full:
            fullCard
        case .compact:
            compactCard
        }
    }

    private var fullCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            CardHeading(symbol: "bell.fill", title: "Время кормления")
            CardValue(duration)
                .padding(.top, AppDesign.Spacing.group)
            caption
            paddedAction
                .padding(.top, AppDesign.Spacing.contentInset)
        }
        .diaryCard(color: AppDesign.Palette.feeding)
    }

    private var compactCard: some View {
        ViewThatFits(in: .horizontal) {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                HStack(spacing: AppDesign.Spacing.group) {
                    heading
                    CardValue(duration, compact: true)
                        .fixedSize(horizontal: true, vertical: false)
                }
                caption
                paddedAction
            }
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                heading
                CardValue(duration, compact: true)
                caption
                paddedAction
            }
        }
        .diaryCard(color: AppDesign.Palette.feeding, inset: AppDesign.Spacing.actionInset)
    }

    private var heading: some View {
        CardHeading(symbol: "bell.fill", title: "Время кормления")
    }

    private var caption: some View {
        Text("после последнего кормления")
            .font(style == .full ? .subheadline : .footnote)
            .foregroundStyle(CardAppearance.meta)
    }

    private var paddedAction: some View {
        action()
            .padding(.top, style == .full ? 0 : AppDesign.Spacing.group)
    }
}
