import SwiftUI

struct CelebrationTheme {
    struct Ornament {
        let asset: String
        let symbol: String
        let x: Double
        let y: Double
        let width: Double
        let angle: Double

        init(_ asset: String, _ symbol: String, _ x: Double, _ y: Double, _ width: Double, _ angle: Double = 0) {
            self.asset = asset
            self.symbol = symbol
            self.x = x
            self.y = y
            self.width = width
            self.angle = angle
        }
    }

    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    let unit: LocalizedStringKey
    let digits: String
    let sky: Color
    let horizon: Color
    let tint: Color
    let intensity: Double
    let ascent: Double
    let ornaments: [Ornament]

    init(kind: String, name: String) {
        let month = Int(kind.dropFirst(5)) ?? 1
        digits = kind == "week01" || kind == "month12"
            ? "1"
            : month.formatted(.number.grouping(.never).locale(Locale(identifier: "en_US")))
        switch kind {
        case "week01":
            title = "Первая неделя"
            subtitle = "\(name), с первой неделей!"
            unit = "неделя"
        case "month01":
            title = "Первый месяц"
            subtitle = "\(name), с первым месяцем!"
            unit = "месяц"
        case "month02":
            title = "Второй месяц"
            subtitle = "\(name), со вторым месяцем!"
            unit = "месяца"
        case "month03":
            title = "Третий месяц"
            subtitle = "\(name), с третьим месяцем!"
            unit = "месяца"
        case "month04":
            title = "Четвёртый месяц"
            subtitle = "\(name), с четвёртым месяцем!"
            unit = "месяца"
        case "month05":
            title = "Пятый месяц"
            subtitle = "\(name), с пятым месяцем!"
            unit = "месяцев"
        case "month06":
            title = "Шестой месяц"
            subtitle = "\(name), с шестым месяцем!"
            unit = "месяцев"
        case "month07":
            title = "Седьмой месяц"
            subtitle = "\(name), с седьмым месяцем!"
            unit = "месяцев"
        case "month08":
            title = "Восьмой месяц"
            subtitle = "\(name), с восьмым месяцем!"
            unit = "месяцев"
        case "month09":
            title = "Девятый месяц"
            subtitle = "\(name), с девятым месяцем!"
            unit = "месяцев"
        case "month10":
            title = "Десятый месяц"
            subtitle = "\(name), с десятым месяцем!"
            unit = "месяцев"
        case "month11":
            title = "Одиннадцатый месяц"
            subtitle = "\(name), с одиннадцатым месяцем!"
            unit = "месяцев"
        case "month12":
            title = "Двенадцатый месяц"
            subtitle = name.isEmpty ? "С первым днём рождения!" : "\(name), с первым днём рождения!"
            unit = "год"
        default:
            title = "Двенадцатый месяц"
            subtitle = "\(name), с двенадцатым месяцем!"
            unit = "месяцев"
        }

        let style = Self.styles[kind] ?? Self.flight
        sky = Self.color(style.sky)
        horizon = Self.color(style.horizon)
        tint = Self.color(style.tint)
        intensity = style.intensity
        ascent = style.ascent
        ornaments = style.ornaments
    }

    private typealias Style = (
        sky: UInt32, horizon: UInt32, tint: UInt32,
        intensity: Double, ascent: Double, ornaments: [Ornament]
    )

    private static let flight: Style = (0x34258A, 0x653EB6, 0xFFD995, 1, 1.25, [
        Ornament("bottle", "baby.bottle.fill", 0.15, 0.11, 0.18, 12),
        Ornament("moon", "moon.fill", 0.11, 0.34, 0.16, -12),
        Ornament("diaper", "heart.fill", 0.88, 0.23, 0.16, -15),
        Ornament("bottle", "baby.bottle.fill", 0.77, 0.39, 0.15, 12),
    ])

    private static let styles: [String: Style] = [
        "week01": (0x252454, 0x574691, 0xFDE8B6, 0.65, 1.50, [
            Ornament("moon_sleep", "moon.stars.fill", 0.77, 0.13, 0.18, 10),
            Ornament("cloud", "cloud.fill", 0.2, 0.37, 0.22),
        ]),
        "month02": (0x562752, 0x943E75, 0xFFD1D8, 0.80, 1.35, [
            Ornament("heart", "heart.fill", 0.16, 0.15, 0.15, -22),
            Ornament("heart", "heart.fill", 0.85, 0.13, 0.16, 17),
            Ornament("heart", "heart.fill", 0.89, 0.35, 0.13, 20),
        ]),
        "month03": (0x263875, 0x5361A7, 0xD6D9FF, 0.76, 1.42, [
            Ornament("stars", "sparkles", 0.16, 0.14, 0.17),
            Ornament("moon", "moon.fill", 0.85, 0.29, 0.16, -15),
        ]),
        "month04": (0x333064, 0x6750A0, 0xF2CDFF, 0.85, 1.33, [
            Ornament("bow", "bow.fill", 0.14, 0.17, 0.19, -17),
            Ornament("star", "star.fill", 0.86, 0.31, 0.11, 14),
        ]),
        "month05": (0x263E66, 0x4B6195, 0xFFE1AB, 0.91, 1.28, [
            Ornament("rattle", "music.note", 0.14, 0.19, 0.14, -24),
            Ornament("bow", "bow.fill", 0.86, 0.28, 0.15, 16),
        ]),
        "month06": (0x683554, 0xA2596C, 0xFFDDB1, 0.95, 1.25, [
            Ornament("heart", "heart.fill", 0.86, 0.16, 0.13, 16),
            Ornament("star", "star.fill", 0.13, 0.32, 0.11, -13),
        ]),
        "month07": (0x28565E, 0x537C85, 0xBAF2DE, 0.82, 1.32, [
            Ornament("cloud", "cloud.fill", 0.18, 0.34, 0.18),
            Ornament("star", "leaf.fill", 0.84, 0.16, 0.12, 20),
        ]),
        "month08": (0x3D316D, 0x7051AA, 0xE7D0FF, 0.89, 1.30, [
            Ornament("ribbon_lilac", "sparkles", 0.12, 0.24, 0.12, -14),
            Ornament("stars", "sparkles", 0.85, 0.20, 0.16, 10),
        ]),
        "month09": (0x603458, 0x944974, 0xFFD0AD, 0.97, 1.23, [
            Ornament("gift", "gift.fill", 0.85, 0.34, 0.15, 13),
            Ornament("heart", "heart.fill", 0.16, 0.18, 0.12, -12),
        ]),
        "month10": (0x26377C, 0x5D52AB, 0xD8F0FF, 1.03, 1.20, [
            Ornament("balloon_lilac", "balloon.fill", 0.15, 0.23, 0.15, -15),
            Ornament("stars", "sparkles", 0.84, 0.16, 0.16, 12),
        ]),
        "month11": (0x603D44, 0x9B5D66, 0xFFE4A5, 1.07, 1.17, [
            Ornament("bow_gold", "bow.fill", 0.16, 0.29, 0.16, -16),
            Ornament("balloon_gold", "balloon.fill", 0.83, 0.18, 0.15, 16),
        ]),
        "month12": (0x382051, 0x72458C, 0xFFD693, 1.15, 1.14, [
            Ornament("crown", "crown.fill", 0.79, 0.12, 0.17, 14),
            Ornament("gift", "gift.fill", 0.15, 0.32, 0.15, -13),
            Ornament("balloon_gold", "balloon.fill", 0.89, 0.33, 0.12, 15),
        ]),
    ]

    private static func color(_ rgb: UInt32) -> Color {
        Color(
            red: Double((rgb >> 16) & 255) / 255,
            green: Double((rgb >> 8) & 255) / 255,
            blue: Double(rgb & 255) / 255
        )
    }
}
