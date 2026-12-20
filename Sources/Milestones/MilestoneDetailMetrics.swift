import SwiftUI

extension MilestoneMetrics {
    var hasDetailMetrics: Bool {
        detailFeedingCount > 0 || feeding.breastLeftSeconds + feeding.breastRightSeconds > 0
            || feeding.formulaML > 0 || feeding.expressedML > 0 || detailDiaperCount > 0
            || sleep.totalSeconds > 0 || sleep.count > 0
            || growth.weight.last != nil || growth.height.last != nil || growth.headCircumference.last != nil
    }

    fileprivate var detailFeedingCount: Int {
        feeding.breastCount + feeding.formulaCount + feeding.expressedCount
    }

    fileprivate var detailDiaperCount: Int {
        diapers.wetOnlyCount + diapers.dirtyOnlyCount + diapers.mixedCount
    }
}

struct MilestoneDetailMetrics: View {
    let metrics: MilestoneMetrics
    let window: MilestoneWindow

    var body: some View {
        let feeding = metrics.feeding
        let feedCount = metrics.detailFeedingCount
        let nursing = feeding.breastLeftSeconds + feeding.breastRightSeconds
        let diaperCount = metrics.detailDiaperCount
        let sleep = metrics.sleep
        let hasSleep = sleep.totalSeconds > 0 || sleep.count > 0
        let growth = metrics.growth
        let hasGrowth = growth.weight.last != nil || growth.height.last != nil || growth.headCircumference.last != nil

        VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
            if feedCount > 0 || nursing > 0 || feeding.formulaML > 0 || feeding.expressedML > 0 {
                card("Кормления", artwork: "WidgetFeedingArt", color: AppDesign.Palette.feeding) {
                    if feedCount > 0 {
                        value("\(feedCount)", label: "Кормлений")
                    }
                    if nursing > 0 {
                        value(duration(nursing), label: "Грудное вскармливание")
                    }
                    if feeding.formulaML > 0 {
                        value("\(feeding.formulaML) мл", label: "Смесь")
                    }
                    if feeding.expressedML > 0 {
                        value("\(feeding.expressedML) мл", label: "Сцеженное молоко")
                    }
                }
            }
            if diaperCount > 0 {
                card("Подгузники", artwork: "WidgetDiaperArt", color: AppDesign.Palette.diaper) {
                    value("\(diaperCount)", label: "Смен подгузника")
                }
            }
            if hasSleep {
                card("Сон", artwork: "WidgetSleepArt", color: AppDesign.Palette.sleep) {
                    if sleep.totalSeconds > 0 {
                        value(duration(sleep.totalSeconds), label: "Всего сна")
                    }
                    if sleep.count > 0 {
                        value("\(sleep.count)", label: "Снов")
                    }
                    if sleep.longestSeconds > 0, sleep.longestSeconds < sleep.totalSeconds {
                        value(duration(sleep.longestSeconds), label: "Самый долгий сон")
                    }
                }
            }
            if hasGrowth {
                card("Как растёт малыш", symbol: "ruler", color: AppDesign.Palette.health) {
                    measurement(.weight, summary: growth.weight)
                    measurement(.height, summary: growth.height)
                    measurement(.headCircumference, summary: growth.headCircumference)
                }
            }
        }
    }

    private func card(
        _ title: LocalizedStringKey,
        artwork: String? = nil,
        symbol: String? = nil,
        color: Color,
        @ViewBuilder content: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
            HStack {
                Text(title)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: AppDesign.Spacing.group)
                if let artwork {
                    Image(artwork)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 36, height: 32)
                        .accessibilityHidden(true)
                } else if let symbol {
                    Image(systemName: symbol)
                        .font(.title3)
                        .foregroundStyle(AppDesign.Palette.healthInk)
                        .accessibilityHidden(true)
                }
            }
            content()
        }
        .diaryCard(color: color, inset: AppDesign.Spacing.actionInset)
    }

    private func value(_ text: String, label: LocalizedStringKey) -> some View {
        let title = Text(label)
            .font(.subheadline)
            .foregroundStyle(.secondary)
        let amount = Text(text)
            .font(.system(.title3, design: .rounded, weight: .bold))
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: AppDesign.Spacing.group) {
                title
                Spacer(minLength: AppDesign.Spacing.group)
                amount
            }
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                title
                amount
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func measurement(_ type: MeasurementType, summary: MilestoneMeasurementSummary) -> some View {
        if let last = summary.last {
            let latest = last.value.formatted(.number.precision(.fractionLength(0 ... 2)))
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                value("\(latest) \(type.unit)", label: LocalizedStringKey(type.label))
                if summary.count > 1, let first = summary.first, first.value != last.value {
                    let start = first.value.formatted(.number.precision(.fractionLength(0 ... 2)))
                    Text("Было \(start) \(type.unit) · \(window.displayDate(first.measuredAt))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func duration(_ seconds: Double) -> String {
        Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
    }
}
