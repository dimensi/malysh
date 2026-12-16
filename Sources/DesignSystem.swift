import Foundation
import SwiftUI

/// Shared presentation values for the iPhone, Watch and Home Screen widgets.
/// Native forms, alerts, sheets and system typography keep their platform behavior.
enum AppDesign {
    enum Palette {
        static let accent = Color("AccentColor")
        #if os(watchOS)
            static let onAccent = Color.black
        #else
            static let onAccent = Color("OnAccent")
        #endif
        static let feeding = Color("Feeding")
        static let diaper = Color("Diaper")
        static let sleep = Color("Sleep")
        #if !os(watchOS)
            static let groupedBackground = Color(uiColor: .systemGroupedBackground)
            static let cardBackground = Color(uiColor: .secondarySystemGroupedBackground)
        #endif
        static let primaryText = Color.primary
        static let secondaryText = Color.secondary
        static let error = Color.red
        static let success = Color.green
        static let chartFeeding = Color.orange
        static let chartDiaper = Color.blue
        static let chartSleep = Color.purple

        #if os(iOS)
            static let health = Color("Health")

            /// High-contrast text counterparts of the pastel care fills.
            static let feedingInk = appColorPair(0x885300, 0xFFDC91)
            static let diaperInk = appColorPair(0x075FB9, 0x78D7FF)
            static let sleepInk = appColorPair(0x6835A7, 0xD6B3FF)
            static let healthInk = appColorPair(0x146450, 0xA9F1D9)
        #endif
    }

    #if os(iOS)
        /// Home Screen widget scene and controls tuned for their diagonal gradients.
        /// Shared text and care roles stay in `Palette`.
        enum WidgetPalette {
            static let text = Palette.primaryText
            // Small captions over the pastel gradient need more contrast than the system secondary role.
            static let secondary = Palette.primaryText.opacity(0.76)
            static let axis = appColorPair(0x56516B, 0xBCBDD5)
            static let feeding = Palette.feedingInk
            static let wet = Palette.diaperInk
            static let stool = appColorPair(0x086B60, 0x93F0DF)
            static let sleep = Palette.sleepInk
            static let feedingMark = appColorPair(0xB2730D, 0xFFD166)
            static let wetMark = appColorPair(0x1874D0, 0x5CD2FF)
            static let sleepMark = appColorPair(0x8750CA, 0xB988FF)
            static let ring = appColorPair(0xC7780B, 0xFFD163)
            static let track = appColorPair(0x81512C, 0xFFFFFF, lightAlpha: 0.15, darkAlpha: 0.19)
            static let tick = appColorPair(0x292350, 0xDAD8FF, lightAlpha: 0.30, darkAlpha: 0.40)
            static let divider = appColorPair(0x292350, 0xDAD8FF, lightAlpha: 0.15, darkAlpha: 0.16)
            static let switchFill = appColorPair(0xD9D4EC, 0x46374F)
            static let switchInk = appColorPair(0x201A3B, 0xFFFFFF)
            static let feedStop = appColorPair(0xFFE2AC, 0xFFE3B7)
            static let feedStopInk = appColorPair(0x421F07, 0x281822)
            static let sleepStop = appColorPair(0xE5D5FF, 0xC7A3F2)
            static let sleepStopInk = appColorPair(0x3E2268, 0x20172F)
            static let sleepFill = appColorPair(0xE8DFFF, 0x533B7D)
            static let sleepInk = appColorPair(0x35205D, 0xFFFFFF)
            static let wetFill = appColorPair(0xD9EDFF, 0x203F60)
            static let stoolFill = appColorPair(0xD3F5EC, 0x173F45)
            static let smallWetFill = appColorPair(0xDCE9FA, 0x373963)
            static let smallStoolFill = appColorPair(0xD8F1E9, 0x2C3E53)
            static let plusFill = appColorPair(0xD9DDF1, 0xF5F4FB)
            static let plusInk = appColorPair(0x17152E, 0x16142B)
            static let activePlusFill = appColorPair(0xD9D4EC, 0x403858)
            static let activePlusInk = appColorPair(0x201A3B, 0xF8F3FF)
            static let controlHighlight = appColorPair(0xFFFFFF, 0xE8D5FF, lightAlpha: 0.30, darkAlpha: 0.14)
            static let controlShade = appColorPair(0x292350, 0x0A0B20, lightAlpha: 0.06, darkAlpha: 0.17)
            static let controlEdge = appColorPair(0xFFFFFF, 0xE8D5FF, lightAlpha: 0.64, darkAlpha: 0.32)
            static let upper = appColorPair(0xE5EDFF, 0x1A1C3B)
            static let lower = appColorPair(0xF9F9FF, 0x0D1025)
            static let amber = appColorPair(0xFFD894, 0xF98B35, lightAlpha: 0.34, darkAlpha: 0.62)
            static let violet = appColorPair(0xA872F0, 0x9A58EC, lightAlpha: 0.18, darkAlpha: 0.46)
        }
    #endif

    enum Spacing {
        static let related: CGFloat = 4
        static let group: CGFloat = 8
        static let cardContent: CGFloat = 10
        static let row: CGFloat = 12
        static let actionInset: CGFloat = 16
        static let contentInset: CGFloat = 20
        static let section: CGFloat = 24
    }

    enum Radius {
        static let card: CGFloat = 20
    }

    enum Metrics {
        static let brandMarkSize: CGFloat = 48
        static let brandMarkCornerRadius: CGFloat = 14
        static let minimumTouch: CGFloat = 44
        static let actionMinimumHeight: CGFloat = 78
        static let actionTwoColumnMinimumWidth: CGFloat = 2 * 140 + Spacing.row
    }

    enum Typography {
        static let itemTitle = Font.headline
        static let detail = Font.subheadline
        static let note = Font.caption
    }

    enum Motion {
        static var animationsEnabled: Bool {
            !ProcessInfo.processInfo.arguments.contains("--ui-testing")
        }

        static let press = animationsEnabled
            ? Animation.spring(response: 0.28, dampingFraction: 0.72)
            : Animation.linear(duration: 0)
        static let state = animationsEnabled
            ? Animation.snappy(duration: 0.32)
            : Animation.linear(duration: 0)
        static let flip = animationsEnabled
            ? Animation.spring(response: 0.55, dampingFraction: 0.74)
            : Animation.linear(duration: 0)
        static let entrance = animationsEnabled
            ? Animation.smooth(duration: 0.4)
            : Animation.linear(duration: 0)
        static let reveal = animationsEnabled
            ? Animation.smooth(duration: 0.5)
            : Animation.linear(duration: 0)
    }
}

#if os(iOS)
    private func appColorPair(_ light: UInt32, _ dark: UInt32, lightAlpha: CGFloat = 1,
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
#endif

private struct DiaryCardStyle: ViewModifier {
    let color: Color
    let inset: CGFloat

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(inset)
            .background(color, in: RoundedRectangle(cornerRadius: AppDesign.Radius.card))
    }
}

extension View {
    /// Existing care-card surface; action tiles retain their smaller content inset.
    func diaryCard(color: Color, inset: CGFloat = AppDesign.Spacing.contentInset) -> some View {
        modifier(DiaryCardStyle(color: color, inset: inset))
    }
}
