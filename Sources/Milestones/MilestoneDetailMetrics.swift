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
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let feeding = metrics.feeding
        let feedCount = metrics.detailFeedingCount
        let nursing = feeding.breastLeftSeconds + feeding.breastRightSeconds
        let diaperCount = metrics.detailDiaperCount
        let sleep = metrics.sleep
        let growth = metrics.growth
        let hasFeeding = feedCount > 0 || nursing > 0 || feeding.formulaML > 0 || feeding.expressedML > 0
        let hasSleep = sleep.totalSeconds > 0 || sleep.count > 0

        VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
            if hasFeeding || hasSleep || diaperCount > 0 {
                VStack(spacing: 0) {
                    if feedCount > 0 {
                        value(feedCount.formatted(), label: "Кормления", artwork: "WidgetFeedingArt")
                    } else if nursing > 0 {
                        value(compactDuration(nursing), label: "Грудное вскармливание", artwork: "WidgetFeedingArt")
                    } else if feeding.formulaML > 0 {
                        value(String(localized: "\(feeding.formulaML) мл"), label: "Смесь", artwork: "WidgetFeedingArt")
                    } else if feeding.expressedML > 0 {
                        value(String(localized: "\(feeding.expressedML) мл"), label: "Сцеженное молоко",
                              artwork: "WidgetFeedingArt")
                    }
                    if hasFeeding, hasSleep || diaperCount > 0 {
                        Divider().padding(.horizontal, AppDesign.Spacing.actionInset)
                    }
                    if sleep.totalSeconds > 0 {
                        value(compactDuration(sleep.totalSeconds), label: "Сон", artwork: "WidgetSleepArt")
                    } else if sleep.count > 0 {
                        value(sleep.count.formatted(), label: "Снов", artwork: "WidgetSleepArt")
                    }
                    if diaperCount > 0 {
                        if hasSleep {
                            Divider().padding(.horizontal, AppDesign.Spacing.actionInset)
                        }
                        value(diaperCount.formatted(), label: "Подгузники", artwork: "WidgetDiaperArt")
                    }
                    if nursing > 0 || feeding.formulaML > 0 || feeding.expressedML > 0 || sleep.totalSeconds > 0 {
                        Divider().padding(.horizontal, AppDesign.Spacing.actionInset)
                        details(nursing: nursing)
                    }
                }
                .diaryCard(color: AppDesign.Palette.cardBackground, inset: 0)
            }
            if growth.weight.last != nil || growth.height.last != nil || growth.headCircumference.last != nil {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                    Label("Как растёт малыш", systemImage: "ruler")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    measurement(.weight, summary: growth.weight)
                    measurement(.height, summary: growth.height)
                    measurement(.headCircumference, summary: growth.headCircumference)
                }
                .diaryCard(color: AppDesign.Palette.cardBackground, inset: AppDesign.Spacing.actionInset)
            }
        }
    }

    private func details(nursing: Double) -> some View {
        let feeding = metrics.feeding
        let sleep = metrics.sleep
        return DisclosureGroup {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                if nursing > 0 {
                    value(duration(nursing), label: "Грудное вскармливание", detail: true)
                }
                if feeding.formulaML > 0 {
                    value(String(localized: "\(feeding.formulaML) мл"), label: "Смесь", detail: true)
                }
                if feeding.expressedML > 0 {
                    value(String(localized: "\(feeding.expressedML) мл"), label: "Сцеженное молоко", detail: true)
                }
                if sleep.totalSeconds > 0 {
                    value(duration(sleep.totalSeconds), label: "Всего сна", detail: true)
                }
                if sleep.totalSeconds > 0, sleep.count > 0 {
                    value(sleep.count.formatted(), label: "Снов", detail: true)
                }
                if sleep.longestSeconds > 0, sleep.longestSeconds < sleep.totalSeconds {
                    value(duration(sleep.longestSeconds), label: "Самый долгий сон", detail: true)
                }
            }
            .padding(.top, AppDesign.Spacing.related)
            .padding(.bottom, AppDesign.Spacing.actionInset)
        } label: {
            Text("Подробнее")
                .font(AppDesign.Typography.detail.weight(.semibold))
                .foregroundStyle(AppDesign.Palette.accent)
                .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
                .contentShape(.rect)
        }
        .tint(AppDesign.Palette.accent)
        .padding(.horizontal, AppDesign.Spacing.actionInset)
    }

    private func value(_ text: String, label: LocalizedStringKey, artwork: String? = nil,
                       detail: Bool = false) -> some View
    {
        let title = HStack(spacing: AppDesign.Spacing.group) {
            if let artwork {
                Image(artwork)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 44, height: 42)
                    .accessibilityHidden(true)
            }
            Text(label)
                .font(artwork == nil ? .subheadline : .body.weight(.medium))
                .foregroundStyle(detail ? AppDesign.Palette.secondaryText : AppDesign.Palette.primaryText)
        }
        let amount = Text(text)
            .font((artwork == nil ? Font.subheadline : .title2).weight(detail ? .semibold : .bold).monospacedDigit())
        return ViewThatFits(in: .horizontal) {
            if !detail || !dynamicTypeSize.isAccessibilitySize {
                HStack(spacing: AppDesign.Spacing.group) {
                    title.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: AppDesign.Spacing.group)
                    amount.fixedSize(horizontal: true, vertical: false)
                }
            }
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                title
                amount
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, artwork == nil ? 0 : AppDesign.Spacing.actionInset)
        .padding(.vertical, artwork == nil ? 0 : AppDesign.Spacing.related)
        .frame(minHeight: artwork == nil ? nil : 56)
        .accessibilityElement(children: .combine)
    }

    private func compactDuration(_ seconds: Double) -> String {
        guard seconds >= 3600 else { return duration(seconds) }
        return Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }

    @ViewBuilder private func measurement(_ type: MeasurementType, summary: MilestoneMeasurementSummary) -> some View {
        if let last = summary.last {
            let latest = last.value.formatted(.number.precision(.fractionLength(0 ... 2)))
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                value(String(localized: "\(latest) \(type.unit)"), label: LocalizedStringKey(type.label))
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
