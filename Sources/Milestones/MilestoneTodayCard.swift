import ImageIO
import SwiftUI

struct MilestoneTodayCard: View {
    let snapshot: MilestoneSnapshot
    let open: () -> Void
    let dismiss: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var star: CGImage?

    var body: some View {
        let kind = snapshot.id.kind
        let name = snapshot.payload.babyName.trimmingCharacters(in: .whitespacesAndNewlines)
        let headline = name.isEmpty
            ? String(localized: "\(kind.ageTitle)!")
            : String(localized: "\(name) · \(kind.ageTitle)!")
        HStack(alignment: .center, spacing: AppDesign.Spacing.related) {
            Button(action: open) {
                HStack(spacing: AppDesign.Spacing.group) {
                    if !dynamicTypeSize.isAccessibilitySize {
                        artwork(kind: kind)
                    }
                    VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                        Text(headline)
                            .font(.headline)
                            .foregroundStyle(AppDesign.Palette.primaryText)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: AppDesign.Spacing.related) {
                                Text("Открыть")
                                Image(systemName: "arrow.right")
                                    .accessibilityHidden(true)
                            }
                            .fixedSize(horizontal: true, vertical: false)
                            Text("Открыть")
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppDesign.Palette.accent)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: AppDesign.Metrics.minimumTouch)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Открыть поздравление")
            .accessibilityValue(Text(headline))
            .accessibilityIdentifier("milestone.today.open")
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(minWidth: AppDesign.Metrics.minimumTouch, minHeight: AppDesign.Metrics.minimumTouch)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Скрыть")
            .accessibilityIdentifier("milestone.today.dismiss")
        }
        .padding(AppDesign.Spacing.group)
        .background { MilestoneSurface(kind: kind) }
        .clipShape(.rect(cornerRadius: AppDesign.Radius.card))
    }

    private func artwork(kind: MilestoneKind) -> some View {
        MilestoneBear(kind: kind)
            .frame(width: 72, height: 66)
            .overlay(alignment: .topLeading) {
                if let star {
                    Image(decorative: star, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 13, height: 13)
                        .rotationEffect(.degrees(-12))
                        .opacity(0.8)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let star {
                    Image(decorative: star, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 9, height: 9)
                        .rotationEffect(.degrees(16))
                        .opacity(0.7)
                }
            }
            .accessibilityHidden(true)
            .task {
                star = await Self.loadStar()
            }
    }

    @concurrent
    private static func loadStar() async -> CGImage? {
        guard let url = Bundle.main.url(
            forResource: "star", withExtension: "webp", subdirectory: "Milestones/Cards/Scenes/Shared"
        ), let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 48,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }
}
