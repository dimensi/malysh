import SwiftUI

struct ConfirmationBanner: View {
    struct Actions {
        let openDetails: () -> Void
        let dismiss: () -> Void
    }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let color: Color
    let title: String
    let detail: String
    let accessibilityIdentifier: String
    var actions: Actions?

    var body: some View {
        HStack(alignment: .center, spacing: AppDesign.Spacing.cardContent) {
            Image(systemName: "checkmark.circle")
                .font(.title3)
                .foregroundStyle(AppDesign.Palette.primaryText)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .accessibilityLabel(Text("\(title) · \(detail)"))
                    .accessibilityIdentifier(accessibilityIdentifier)
                if dynamicTypeSize.isAccessibilitySize {
                    detailText
                    if let actions {
                        detailsButton(openDetails: actions.openDetails, fillsWidth: true)
                    }
                } else if let actions {
                    HStack(alignment: .firstTextBaseline, spacing: AppDesign.Spacing.related) {
                        detailText
                        Spacer(minLength: 0)
                        detailsButton(openDetails: actions.openDetails)
                    }
                } else {
                    detailText
                }
            }
            .frame(minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)

            if let actions {
                Button(action: actions.dismiss) {
                    Image(systemName: "xmark")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: AppDesign.Metrics.minimumTouch,
                               height: AppDesign.Metrics.minimumTouch)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(CardAppearance.meta)
                .accessibilityLabel("Закрыть")
                .padding(.trailing, -AppDesign.Spacing.group)
            }
        }
        .diaryCard(color: color, inset: AppDesign.Spacing.row)
    }

    private var detailText: some View {
        Text(detail)
            .font(.footnote)
            .foregroundStyle(CardAppearance.meta)
            .accessibilityHidden(true)
    }

    private func detailsButton(openDetails: @escaping () -> Void, fillsWidth: Bool = false) -> some View {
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
