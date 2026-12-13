import SwiftUI
import WidgetKit

/// Full-color widget roles live in the shared design system; WidgetKit remaps
/// foreground groups to its system palette outside fullColor.
typealias SceneColor = AppDesign.WidgetPalette

struct WidgetScene {
    let entry: DiaryWidgetEntry
    let surface: DiaryWidgetSurface
    let snapshot: WidgetSnapshot
    let summary: WidgetSummary
    let babyID: UUID
    let age: String?

    var breast: WidgetActiveEvent? {
        summary.activeEvents.first { $0.kind == .breast }
    }

    var sleep: WidgetActiveEvent? {
        summary.activeEvents.first { $0.kind == .sleep }
    }
}

struct SceneBackground: View {
    let surface: DiaryWidgetSurface
    let activeFeed: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { geometry in
            let height = geometry.size.height
            ZStack {
                LinearGradient(colors: [SceneColor.upper, SceneColor.lower],
                               startPoint: .topTrailing, endPoint: .bottomLeading)
                switch surface {
                case .feeding:
                    glow(SceneColor.amber, x: activeFeed ? 0.80 : 0.73, y: activeFeed ? 0.20 : 0.23,
                         radius: height * (activeFeed ? 0.60 : 0.76))
                        .opacity(colorScheme == .dark ? 0.6 : 1)
                case .sleep:
                    glow(SceneColor.violet, x: 0.78, y: 0.25, radius: height * 0.63)
                case .now:
                    glow(SceneColor.amber, x: 0.24, y: 0.82, radius: height * 0.76)
                    glow(SceneColor.violet, x: 0.77, y: 0.70, radius: height * 0.73)
                default:
                    EmptyView()
                }
            }
        }
    }

    private func glow(_ color: Color, x: CGFloat, y: CGFloat, radius: CGFloat) -> some View {
        RadialGradient(colors: [color, color.opacity(0)], center: UnitPoint(x: x, y: y),
                       startRadius: 0, endRadius: radius)
    }
}

struct SceneArt: View {
    let name: String
    let symbol: String
    let size: CGFloat
    @Environment(\.widgetRenderingMode) private var renderingMode

    init(_ name: String, symbol: String, size: CGFloat) {
        self.name = name
        self.symbol = symbol
        self.size = size
    }

    var body: some View {
        Group {
            if renderingMode == .fullColor {
                Image(name).resizable()
            } else {
                Image(systemName: symbol).resizable().foregroundStyle(.secondary)
            }
        }
        .scaledToFit()
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}
