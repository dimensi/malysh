import SwiftUI

struct MilestoneDetailMetrics: View {
    let metrics: MilestoneMetrics
    let window: MilestoneWindow

    var body: some View {
        let feeding = metrics.feeding
        let feedCount = feeding.breastCount + feeding.formulaCount + feeding.expressedCount
        let nursing = feeding.breastLeftSeconds + feeding.breastRightSeconds
        let hasFeeding = feedCount > 0 || nursing > 0
        let diapers = metrics.diapers
        let diaperCount = diapers.wetOnlyCount + diapers.dirtyOnlyCount + diapers.mixedCount
        let sleep = metrics.sleep
        let hasSleep = sleep.totalSeconds > 0 || sleep.count > 0
        let growth = metrics.growth
        let hasGrowth = growth.weight.last != nil || growth.height.last != nil || growth.headCircumference.last != nil

        VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
            if hasFeeding {
                card("Кормления", artwork: "WidgetFeedingArt", color: AppDesign.Palette.feeding) {
                    if feedCount > 0 {
                        value("\(feedCount)", label: "Записей")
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
                    } else {
                        value("\(sleep.count)", label: "Записей сна")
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
            if !hasFeeding, diaperCount == 0, !hasSleep, !hasGrowth {
                Label("Пока нет записей за этот период", systemImage: "book.closed")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .diaryCard(color: AppDesign.Palette.cardBackground)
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
                        .frame(width: 48, height: 42)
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
        VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
            Text(text)
                .font(.system(.title3, design: .rounded, weight: .bold))
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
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
