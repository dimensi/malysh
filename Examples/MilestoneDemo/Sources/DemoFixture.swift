import Foundation
import MilestoneCelebration

enum DemoFixture: String, CaseIterable {
    case standard, week, days28, days29, days30, days31, half, year, leap, empty, partial, large, long, missing

    static let kinds = ["week01"] + (1 ... 12).map { String(format: "month%02d", $0) }

    var suggestedKind: String? {
        switch self {
        case .week: "week01"
        case .half: "month06"
        case .year, .leap: "month12"
        default: nil
        }
    }

    func payload(kind: String) -> MilestoneCelebrationPayload {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let birthComponents = switch self {
        case .days28: DateComponents(year: 2027, month: 2, day: 1)
        case .days29: DateComponents(year: 2028, month: 2, day: 1)
        case .days30: DateComponents(year: 2027, month: 4, day: 4)
        case .leap: DateComponents(year: 2027, month: 3, day: 4)
        default: DateComponents(year: 2026, month: 12, day: 4)
        }
        let birth = calendar.date(from: birthComponents)!
        let month = kind == "week01" ? 0 : Int(kind.suffix(2))!
        let start = calendar.date(byAdding: .month, value: max(0, month - 1), to: birth)!
        let end = month == 0
            ? calendar.date(byAdding: .day, value: 7, to: birth)!
            : calendar.date(byAdding: .month, value: month, to: birth)!
        let days = calendar.dateComponents([.day], from: start, to: end).day!
        let lived = calendar.dateComponents([.day], from: birth, to: end).day!
        let recorded = self == .empty ? 0 : self == .partial ? days / 3 : days
        let magnitude = self == .large ? 50000 : 1
        let feeds = 284 * recorded / 31
        let sleep = 456 * 3600 * recorded / 31
        let diapers = 238 * recorded / 31

        // Allocate exact totals by cumulative weights, with deliberately varied days.
        let weights = (0 ..< recorded).map { 8 + (15 * $0 + $0 / 4) % 9 }
        let weightSum = weights.reduce(0, +)
        var previous = 0
        let daily = weights.map { weight in
            let current = previous + weight
            let metrics = CelebrationMetrics(
                feedings: (feeds * current / weightSum - feeds * previous / weightSum) * magnitude,
                sleepSeconds: Double(sleep * current / weightSum - sleep * previous / weightSum),
                diapers: (diapers * current / weightSum - diapers * previous / weightSum) * magnitude
            )
            previous = current

            return metrics
        } + Array(repeating: CelebrationMetrics(), count: days - recorded)
        let totals = CelebrationMetrics(
            feedings: daily.reduce(0) { $0 + $1.feedings },
            sleepSeconds: daily.reduce(0) { $0 + $1.sleepSeconds },
            diapers: daily.reduce(0) { $0 + $1.diapers },
            weightGrams: recorded == 0 ? nil : 920,
            heightCM: self == .partial || recorded == 0 ? nil : 3
        )
        let year = month == 12 ? CelebrationMetrics(
            feedings: totals.feedings * 12,
            sleepSeconds: totals.sleepSeconds * 12,
            diapers: totals.diapers * 12,
            weightGrams: totals.weightGrams.map { $0 * 8 },
            heightCM: totals.heightCM.map { $0 * 9 }
        ) : nil
        let dateFormat = DateFormatter()
        dateFormat.locale = Locale(identifier: "ru_RU")
        dateFormat.timeZone = calendar.timeZone
        dateFormat.setLocalizedDateFormatFromTemplate("dMMMM")
        let period = "\(dateFormat.string(from: start)) — \(dateFormat.string(from: end))"

        return MilestoneCelebrationPayload(
            kind: kind,
            babyName: self == .long ? "Андрей Константин Александрович Воскресенский" : "Андрей",
            period: period,
            totalDays: days,
            livedDays: lived,
            daily: daily,
            totals: totals,
            yearlyStatistics: year
        )
    }
}

struct DemoLaunch {
    let scene: CelebrationScene?
    let effect: CelebrationEffect?
    let fixture: DemoFixture
    let kind: String
    let autoAdvance: Bool
    let reduceMotion: Bool
    let time: Double?

    init(arguments: [String] = ProcessInfo.processInfo.arguments) {
        func value(_ flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
            return arguments[index + 1]
        }

        let demo = value("-demo")
        fixture = value("-fixture").flatMap(DemoFixture.init(rawValue:)) ?? .standard
        let override = value("-kind").flatMap { DemoFixture.kinds.contains($0) ? $0 : nil }
        kind = override ?? (demo == "year" ? "month12" : fixture.suggestedKind ?? "month01")
        effect = value("-effect").flatMap(CelebrationEffect.init(rawValue:))
        let namedScene: CelebrationScene? = switch demo {
        case "month": .greeting
        case "year": .birthday
        default: demo.flatMap(CelebrationScene.init(rawValue:))
        }
        scene = effect?.demoScene(kind: kind) ?? namedScene
        autoAdvance = demo == "month" || demo == "year"
        reduceMotion = arguments.contains("-reduceMotion")
        time = value("-time").flatMap(Double.init).flatMap { $0.isFinite ? $0 : nil }
    }
}

extension CelebrationEffect {
    func demoScene(kind: String) -> CelebrationScene {
        switch self {
        case .cake: kind == "month12" ? .birthday : .greeting
        case .fireworks, .confetti, .number, .trumpets: .greeting
        case .bar, .bottle, .moon, .diaper, .explosion, .hero: .experience
        }
    }

    var demoStartTime: Double? {
        self == .explosion ? 5.8 : nil
    }
}
