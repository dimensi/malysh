import SwiftUI

struct MilestoneDetailMetrics: View {
    let metrics: MilestoneMetrics
    let window: MilestoneWindow

    var body: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
            feeding
            diapers
            sleep
            growth
        }
    }

    private var feeding: some View {
        let feeding = metrics.feeding
        return VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
            Text("Кормления").font(.headline).accessibilityAddTraits(.isHeader)
            Text("Грудь: \(feeding.breastCount)")
            Text("Левая сторона: \(duration(feeding.breastLeftSeconds))")
            Text("Правая сторона: \(duration(feeding.breastRightSeconds))")
            Text("Смесь: \(feeding.formulaCount), \(feeding.formulaML) мл")
            Text("Сцеженное молоко: \(feeding.expressedCount), \(feeding.expressedML) мл")
        }
    }

    private var diapers: some View {
        let diapers = metrics.diapers
        return VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
            Text("Подгузники").font(.headline).accessibilityAddTraits(.isHeader)
            Text("Только мокрые: \(diapers.wetOnlyCount)")
            Text("Только стул: \(diapers.dirtyOnlyCount)")
            Text("Мокрые со стулом: \(diapers.mixedCount)")
            ForEach(diapers.stoolColors.keys.sorted(), id: \.self) { code in
                let label = (StoolColor.allCases.first { $0.code == code } ?? .unknown(code)).label
                Text("Цвет — \(label): \(diapers.stoolColors[code, default: 0])")
            }
            ForEach(diapers.stoolConsistencies.keys.sorted(), id: \.self) { code in
                let label = (StoolConsistency.allCases.first { $0.code == code } ?? .unknown(code)).label
                Text("Консистенция — \(label): \(diapers.stoolConsistencies[code, default: 0])")
            }
            Text("Отмечена кровь: \(diapers.bloodReportedCount)")
            Text("Отмечена слизь: \(diapers.mucusReportedCount)")
        }
    }

    private var sleep: some View {
        let sleep = metrics.sleep
        return VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
            Text("Сон").font(.headline).accessibilityAddTraits(.isHeader)
            Text("Записей сна: \(sleep.count)")
            Text("Всего: \(duration(sleep.totalSeconds))")
            Text("Самый долгий сон: \(duration(sleep.longestSeconds))")
        }
    }

    private var growth: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
            Text("Измерения").font(.headline).accessibilityAddTraits(.isHeader)
            measurement(.weight, summary: metrics.growth.weight)
            measurement(.height, summary: metrics.growth.height)
            measurement(.headCircumference, summary: metrics.growth.headCircumference)
        }
    }

    private func measurement(_ type: MeasurementType, summary: MilestoneMeasurementSummary) -> some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
            Text("\(type.label): \(summary.count)").fontWeight(.semibold)
            if let first = summary.first {
                Text("Первое: \(measurementLabel(first, unit: type.unit))")
            }
            if let last = summary.last, summary.count > 1 {
                Text("Последнее: \(measurementLabel(last, unit: type.unit))")
            }
        }
    }

    private func measurementLabel(_ point: MilestoneMeasurementPoint, unit: String) -> String {
        let value = point.value.formatted(.number.precision(.fractionLength(0 ... 2)))
        return "\(value) \(unit) · \(window.displayDate(point.measuredAt))"
    }

    private func duration(_ seconds: Double) -> String {
        Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
    }
}
