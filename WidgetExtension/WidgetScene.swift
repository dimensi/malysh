import SwiftUI
import WidgetKit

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

/// UIColors resolve the handoff's sRGB palette against the system appearance.
/// Outside fullColor, WidgetKit remaps foreground groups to its system palette.
enum SceneColor {
    static let text = pair(0x14122E, 0xFFFFFF)
    static let secondary = pair(0x484564, 0xD7D6E8)
    static let axis = pair(0x56516B, 0xBCBDD5)
    static let feeding = pair(0x885300, 0xFFDC91)
    static let wet = pair(0x075FB9, 0x78D7FF)
    static let stool = pair(0x086B60, 0x93F0DF)
    static let sleep = pair(0x6835A7, 0xD6B3FF)
    static let feedingMark = pair(0xB2730D, 0xFFD166)
    static let wetMark = pair(0x1874D0, 0x5CD2FF)
    static let sleepMark = pair(0x8750CA, 0xB988FF)
    static let ring = pair(0xC7780B, 0xFFD163)
    static let track = pair(0x81512C, 0xFFFFFF, lightAlpha: 0.15, darkAlpha: 0.19)
    static let tick = pair(0x292350, 0xDAD8FF, lightAlpha: 0.30, darkAlpha: 0.40)
    static let divider = pair(0x292350, 0xDAD8FF, lightAlpha: 0.15, darkAlpha: 0.16)
    static let switchFill = pair(0xDADAF0, 0xFFFFFF, darkAlpha: 0.16)
    static let switchInk = pair(0x201A3B, 0xFFFFFF)
    static let feedStop = pair(0xFFE2AC, 0xFFE3B7)
    static let feedStopInk = pair(0x421F07, 0x281822)
    static let sleepStop = pair(0xE5D5FF, 0xDDC5FF)
    static let sleepStopInk = pair(0x3E2268, 0x20172F)
    static let sleepFill = pair(0xE8DFFF, 0x533B7D)
    static let sleepInk = pair(0x35205D, 0xFFFFFF)
    static let wetFill = pair(0xD9EDFF, 0x203F60)
    static let stoolFill = pair(0xD3F5EC, 0x173F45)
    static let plusFill = pair(0xE1E3F5, 0xF5F4FB)
    static let plusInk = pair(0x17152E, 0x16142B)

    fileprivate static let upper = pair(0xE0E8FF, 0x242442)
    fileprivate static let lower = pair(0xF9F9FF, 0x141226)
    fileprivate static let amber = pair(0xFFD18A, 0xFF7A26, lightAlpha: 0.46, darkAlpha: 0.72)
    fileprivate static let violet = pair(0xA159F0, 0xA159F0, lightAlpha: 0.22, darkAlpha: 0.59)

    private static func pair(_ light: UInt32, _ dark: UInt32, lightAlpha: CGFloat = 1,
                             darkAlpha: CGFloat = 1) -> Color
    {
        Color(uiColor: UIColor { traits in
            let isDark = traits.userInterfaceStyle == .dark
            let hex = isDark ? dark : light
            return UIColor(
                red: CGFloat((hex >> 16) & 255) / 255,
                green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255,
                alpha: isDark ? darkAlpha : lightAlpha
            )
        })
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
