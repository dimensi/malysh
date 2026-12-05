import SwiftUI

struct DiaryAdaptiveLayout<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var minimumPaneWidth = 300.0

    var paneInset: CGFloat = 0
    @ViewBuilder let content: (Bool) -> Content

    var body: some View {
        GeometryReader { geometry in
            let fits = geometry.size.width >= 2 * (minimumPaneWidth + paneInset) + AppDesign.Spacing.row
            content(fits && !dynamicTypeSize.isAccessibilitySize)
        }
    }
}

struct DiaryPanes<Primary: View, Detail: View>: View {
    let isExpanded: Bool
    @ViewBuilder let primary: () -> Primary
    @ViewBuilder let detail: () -> Detail

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            // Keep the primary scroll view mounted while the detail pane comes and goes.
            primary()
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .accessibilityElement(children: .contain)
                .accessibilitySortPriority(1)
            if isExpanded {
                Divider().accessibilityHidden(true)
                detail()
                    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .accessibilityElement(children: .contain)
            }
        }
        .background(AppDesign.Palette.groupedBackground)
    }
}
