import SwiftUI

@MainActor struct MilestoneCelebrationView: View {
    let payload: MilestonePayload
    let onClose: @MainActor () -> Void
    let onCreatePostcard: @MainActor () -> Void
    let onReplay: @MainActor () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        ScrollView {
            VStack(spacing: AppDesign.Spacing.section) {
                Button {
                    onClose()
                } label: {
                    Label("Закрыть", systemImage: "xmark")
                        .labelStyle(.iconOnly)
                        .frame(minWidth: AppDesign.Metrics.minimumTouch, minHeight: AppDesign.Metrics.minimumTouch)
                        .contentShape(Rectangle())
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .accessibilityIdentifier("milestone.celebration.close")
                if !dynamicTypeSize.isAccessibilitySize {
                    artwork
                }
                Text(payload.id.kind.displayTitle)
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                Text(payload.babyName)
                    .font(.title2)
                Text(payload.window.displayDate(payload.window.period.endExclusive))
                    .foregroundStyle(.secondary)
                Button {
                    onCreatePostcard()
                } label: {
                    Label("Создать открытку", systemImage: "photo")
                        .foregroundStyle(AppDesign.Palette.onAccent)
                        .frame(minWidth: AppDesign.Metrics.minimumTouch, minHeight: AppDesign.Metrics.minimumTouch)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("milestone.celebration.postcard")
                Button {
                    onReplay()
                } label: {
                    Label(
                        dynamicTypeSize.isAccessibilitySize ? "Повторить" : "Повторить поздравление",
                        systemImage: "arrow.counterclockwise"
                    )
                    .frame(minWidth: AppDesign.Metrics.minimumTouch, minHeight: AppDesign.Metrics.minimumTouch)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Повторить поздравление")
                .accessibilityIdentifier("milestone.celebration.replay")
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 560)
            .padding(AppDesign.Spacing.contentInset)
            .frame(maxWidth: .infinity)
        }
        .background(AppDesign.Palette.groupedBackground)
    }

    private var artwork: some View {
        AppDesign.Palette.cardBackground
            .aspectRatio(480.0 / 400, contentMode: .fit)
            .overlay {
                MilestoneArtView(kind: payload.id.kind, role: .postcard)
            }
            .clipShape(.rect(cornerRadius: AppDesign.Radius.card))
            .frame(maxWidth: 320)
            .accessibilityHidden(true)
    }
}
