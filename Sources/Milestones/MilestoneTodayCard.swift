import SwiftUI

struct MilestoneTodayCard: View {
    let snapshot: MilestoneSnapshot
    let open: () -> Void
    let dismiss: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
            Label(snapshot.id.kind.displayTitle, systemImage: "sparkles")
                .font(AppDesign.Typography.itemTitle)
                .accessibilityAddTraits(.isHeader)
            Button(action: open) {
                Text(dynamicTypeSize.isAccessibilitySize ? "Открыть" : "Открыть поздравление")
                    .frame(minWidth: AppDesign.Metrics.minimumTouch, minHeight: AppDesign.Metrics.minimumTouch)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Открыть поздравление")
            .accessibilityIdentifier("milestone.today.open")
            Button(action: dismiss) {
                Text("Скрыть")
                    .frame(minWidth: AppDesign.Metrics.minimumTouch, minHeight: AppDesign.Metrics.minimumTouch)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("milestone.today.dismiss")
        }
        .diaryCard(color: AppDesign.Palette.cardBackground)
    }
}
