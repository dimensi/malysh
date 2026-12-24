import Foundation

struct MilestoneFeedingMetrics: Codable, Equatable, Sendable {
    let breastCount: Int
    let breastLeftSeconds: Double
    let breastRightSeconds: Double
    let formulaCount: Int
    let formulaML: Int
    let expressedCount: Int
    let expressedML: Int
}

struct MilestoneDiaperMetrics: Codable, Equatable, Sendable {
    let wetOnlyCount: Int
    let dirtyOnlyCount: Int
    let mixedCount: Int
    let stoolColors: [String: Int]
    let stoolConsistencies: [String: Int]
    let bloodReportedCount: Int
    let mucusReportedCount: Int
}

struct MilestoneSleepMetrics: Codable, Equatable, Sendable {
    let count: Int
    let totalSeconds: Double
    let longestSeconds: Double
}

struct MilestoneMeasurementPoint: Codable, Equatable, Sendable {
    let measuredAt: Date
    let value: Double
}

struct MilestoneMeasurementSummary: Codable, Equatable, Sendable {
    let count: Int
    let first: MilestoneMeasurementPoint?
    let last: MilestoneMeasurementPoint?
}

struct MilestoneGrowthMetrics: Codable, Equatable, Sendable {
    let weight: MilestoneMeasurementSummary
    let height: MilestoneMeasurementSummary
    let headCircumference: MilestoneMeasurementSummary
}

struct MilestoneMetrics: Codable, Equatable, Sendable {
    let feeding: MilestoneFeedingMetrics
    let diapers: MilestoneDiaperMetrics
    let sleep: MilestoneSleepMetrics
    let growth: MilestoneGrowthMetrics
}

struct MilestoneDaySummary: Codable, Equatable, Sendable {
    let dayIndex: Int
    let day: CivilDay
    let metrics: MilestoneMetrics
}

struct MilestoneCoverage: Codable, Equatable, Sendable {
    let daysWithEvents: Int
    let daysWithMeasurements: Int
    let daysWithAnyData: Int
    let eventCount: Int
    let measurementCount: Int
}

struct MilestoneMonthSummary: Codable, Equatable, Sendable {
    let ageMonth: Int
    let period: MilestonePeriod
    let metrics: MilestoneMetrics
}
