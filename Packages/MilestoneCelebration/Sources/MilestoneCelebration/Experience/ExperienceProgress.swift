import Foundation

enum ExperienceProgress {
    static let fillStart = 0.8
    static let full = 5.8
    static let burst = 6.3
    static let burstEnd = 7.2

    static func days(at time: Double, total: Int) -> Double {
        let t = Motion.unit((time - fillStart) / (full - fillStart))

        return Double(total) * t * t * (3 - 2 * t)
    }

    static func arrival(after day: Int, total: Int) -> Double {
        // Inverse of the fill curve: impact and the whole-day cue share a boundary.
        let fraction = Double(day) / Double(total)
        let t = 0.5 - sin(asin(1 - 2 * fraction) / 3)

        return fillStart + (full - fillStart) * t
    }

    static func metrics(_ payload: MilestoneCelebrationPayload, at time: Double) -> ExperienceValues {
        if time >= full {
            return ExperienceValues(payload.totals)
        }

        let cursor = days(at: time, total: payload.totalDays)
        let whole = Int(cursor)
        let remainder = cursor - Double(whole)
        var values = ExperienceValues()
        for (index, day) in payload.daily.prefix(whole + 1).enumerated() {
            let fraction = index < whole ? 1 : remainder
            values.feedings += Double(day.feedings) * fraction
            values.sleepSeconds += day.sleepSeconds * fraction
            values.diapers += Double(day.diapers) * fraction
        }

        return values
    }
}

struct ExperienceValues {
    var feedings: Double
    var sleepSeconds: Double
    var diapers: Double

    init(_ metrics: CelebrationMetrics = CelebrationMetrics()) {
        feedings = Double(metrics.feedings)
        sleepSeconds = metrics.sleepSeconds
        diapers = Double(metrics.diapers)
    }
}

enum ExperienceItem: String, CaseIterable {
    case bottle, moon, diaper

    var asset: String {
        "Shared/\(rawValue)"
    }

    var miniAsset: String {
        self == .diaper ? asset : "\(asset)_mini"
    }

    init?(effect: CelebrationEffect?) {
        switch effect {
        case .bottle: self = .bottle
        case .moon: self = .moon
        case .diaper: self = .diaper
        default: return nil
        }
    }

    func value(in values: ExperienceValues) -> Double {
        switch self {
        case .bottle: values.feedings
        case .moon: values.sleepSeconds
        case .diaper: values.diapers
        }
    }

    func load(in day: CelebrationMetrics) -> Double {
        switch self {
        case .bottle: Double(day.feedings) / 8
        case .moon: day.sleepSeconds / (14 * 3600)
        case .diaper: Double(day.diapers) / 7
        }
    }
}
