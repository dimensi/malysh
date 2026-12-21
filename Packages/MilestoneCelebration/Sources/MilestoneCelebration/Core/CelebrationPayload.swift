import Foundation

public struct MilestoneCelebrationPayload: Decodable, Equatable, Sendable {
    public let kind: String
    public let babyName: String
    public let period: String
    public let totalDays: Int
    public let livedDays: Int
    public let daily: [CelebrationMetrics]
    public let totals: CelebrationMetrics
    public let yearlyStatistics: CelebrationMetrics?

    public init(
        kind: String,
        babyName: String,
        period: String,
        totalDays: Int,
        livedDays: Int,
        daily: [CelebrationMetrics],
        totals: CelebrationMetrics,
        yearlyStatistics: CelebrationMetrics? = nil
    ) {
        self.kind = kind
        self.babyName = babyName
        self.period = period
        self.totalDays = totalDays
        self.livedDays = livedDays
        self.daily = daily
        self.totals = totals
        self.yearlyStatistics = yearlyStatistics
    }

    public static func decode(_ data: Data, locale: Locale = .current) throws -> Self {
        let decoder = JSONDecoder()
        decoder.userInfo[.milestoneLocale] = locale
        return try decoder.decode(Self.self, from: data)
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard try values.decode(Int.self, forKey: .schemaVersion) == 1 else {
            throw DecodingError.dataCorruptedError(
                forKey: .schemaVersion, in: values, debugDescription: "Unsupported milestone payload version"
            )
        }

        let locale = decoder.userInfo[.milestoneLocale] as? Locale ?? .current
        let window = try values.decode(Window.self, forKey: .window)
        let zone = window.timeZoneIdentifier.flatMap(TimeZone.init(identifier:)) ?? .gmt
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        try self.init(
            kind: window.id.kind,
            babyName: values.decode(String.self, forKey: .babyName),
            period: "\(window.period.startDay.label(locale: locale, calendar: calendar)) – "
                + "\(window.period.endDayExclusive.label(locale: locale, calendar: calendar))",
            totalDays: values.decode(Int.self, forKey: .totalDays),
            livedDays: values.decode(Int.self, forKey: .livedDays),
            daily: values.decode([Day].self, forKey: .daily).map(\.metrics.projection),
            totals: values.decode(Metrics.self, forKey: .totals).projection,
            yearlyStatistics: values.decodeIfPresent(Metrics.self, forKey: .yearlyStatistics)?.projection
        )
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, window, babyName, totalDays, livedDays, daily, totals, yearlyStatistics
    }

    private struct CivilDay: Decodable {
        let year: Int
        let month: Int
        let day: Int

        func label(locale: Locale, calendar: Calendar) -> String {
            guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)) else {
                return String(format: "%02d.%02d.%04d", day, month, year)
            }
            return date.formatted(Date.FormatStyle(
                date: .numeric, time: .omitted, locale: locale, calendar: calendar, timeZone: calendar.timeZone
            ))
        }
    }

    private struct Window: Decodable {
        struct ID: Decodable { let kind: String }
        struct Period: Decodable {
            let startDay: CivilDay
            let endDayExclusive: CivilDay
        }

        let id: ID
        let timeZoneIdentifier: String?
        let period: Period
    }

    private struct Day: Decodable { let metrics: Metrics }

    private struct Metrics: Decodable {
        struct Feeding: Decodable {
            let breastCount: Int
            let formulaCount: Int
            let expressedCount: Int
        }

        struct Diapers: Decodable {
            let wetOnlyCount: Int
            let dirtyOnlyCount: Int
            let mixedCount: Int
        }

        struct Sleep: Decodable { let totalSeconds: Double }

        struct Growth: Decodable {
            struct Measurement: Decodable {
                struct Point: Decodable { let value: Double }
                let count: Int
                let first: Point?
                let last: Point?

                var gain: Double? {
                    guard count >= 2, let first, let last else { return nil }

                    return last.value - first.value
                }
            }

            let weight: Measurement
            let height: Measurement
        }

        let feeding: Feeding
        let diapers: Diapers
        let sleep: Sleep
        let growth: Growth

        var projection: CelebrationMetrics {
            CelebrationMetrics(
                feedings: feeding.breastCount + feeding.formulaCount + feeding.expressedCount,
                sleepSeconds: sleep.totalSeconds,
                diapers: diapers.wetOnlyCount + diapers.dirtyOnlyCount + diapers.mixedCount,
                weightGrams: growth.weight.gain,
                heightCM: growth.height.gain
            )
        }
    }
}

public struct CelebrationMetrics: Equatable, Sendable {
    public let feedings: Int
    public let sleepSeconds: Double
    public let diapers: Int
    /// Change in weight in grams (last minus first), or nil with fewer than two measurements.
    public let weightGrams: Double?
    /// Change in height in centimeters (last minus first), or nil with fewer than two measurements.
    public let heightCM: Double?

    public init(
        feedings: Int = 0,
        sleepSeconds: Double = 0,
        diapers: Int = 0,
        weightGrams: Double? = nil,
        heightCM: Double? = nil
    ) {
        self.feedings = feedings
        self.sleepSeconds = sleepSeconds
        self.diapers = diapers
        self.weightGrams = weightGrams
        self.heightCM = heightCM
    }
}


private extension CodingUserInfoKey {
    static let milestoneLocale = CodingUserInfoKey(rawValue: "MilestoneCelebration.locale")!
}
