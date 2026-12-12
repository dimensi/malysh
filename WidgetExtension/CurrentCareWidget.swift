import SwiftUI
import UIKit
import WidgetKit

struct CurrentCareWidget: View {
    private enum Category { case sleep, feeding }

    private struct Status {
        let title: LocalizedStringKey
        let symbol: String
        var value: Text?
        var detail: Text?
        var side: LocalizedStringKey?

        var accessibilityValue: Text {
            if let value, let detail {
                return Text("\(value), \(detail)")
            }
            return value ?? detail ?? Text(verbatim: "")
        }
    }

    let entry: DiaryWidgetEntry
    let summary: WidgetSummary
    let snapshot: WidgetSnapshot
    let age: String?

    @Environment(\.calendar) private var calendar
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.widgetRenderingMode) private var renderingMode

    private var compact: Bool {
        typeSize >= .xxLarge
    }

    private var stacked: Bool {
        typeSize >= .accessibility3
    }

    private var activeSleep: WidgetActiveEvent? {
        summary.activeEvents.first { $0.kind == .sleep }
    }

    private var activeFeeding: WidgetActiveEvent? {
        summary.activeEvents.first { $0.kind == .breast }
    }

    private var emphasizesSleep: Bool {
        guard activeFeeding == nil, activeSleep != nil || summary.lastSleep != nil,
              let next = snapshot.nextFeedingAt else { return false }
        return next.timeIntervalSince(entry.date) > 90 * 60
    }

    private var emphasizesFeeding: Bool {
        if activeFeeding != nil {
            return activeSleep == nil
        }
        guard let next = snapshot.nextFeedingAt else { return false }
        return next.timeIntervalSince(entry.date) <= 30 * 60
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
            if !stacked {
                WidgetDiaryHeader(snapshot: snapshot, age: age)
            }
            let layout = stacked
                ? AnyLayout(VStackLayout(spacing: AppDesign.Spacing.related))
                : AnyLayout(HStackLayout(spacing: AppDesign.Spacing.group))
            layout {
                statusField(sleepStatus, category: .sleep)
                statusField(feedingStatus, category: .feeding)
            }
        }
    }

    private var sleepStatus: Status {
        if let activeSleep {
            Status(title: "Спит", symbol: "moon.fill", value: elapsed(since: activeSleep.start),
                   detail: sinceTime(activeSleep.start))
        } else if let lastSleep = summary.lastSleep {
            Status(title: "Бодрствует", symbol: "sun.max.fill", value: elapsed(since: lastSleep.end),
                   detail: sinceTime(lastSleep.end))
        } else {
            Status(title: "Записей о сне нет", symbol: "moon.fill")
        }
    }

    private var feedingStatus: Status {
        if let activeFeeding {
            let title: LocalizedStringKey = activeFeeding.side == .left ? "Левая грудь" : "Правая грудь"
            let side: LocalizedStringKey = activeFeeding.side == .left ? "Л" : "П"
            return Status(title: title, symbol: "fork.knife", value: elapsed(since: activeFeeding.start),
                          detail: sinceTime(activeFeeding.start), side: side)
        } else if let due = snapshot.nextFeedingAt {
            if due > entry.date {
                return Status(
                    title: "До кормления", symbol: "timer",
                    value: Text(timerInterval: entry.date ... due, countsDown: true, showsHours: true),
                    detail: feedingTime(due)
                )
            }
            let date = calendar.isDate(due, inSameDayAs: entry.date)
                ? nil : Text(due, format: .dateTime.day().month(.abbreviated))
            return Status(title: "Пора кормить", symbol: "alarm.fill",
                          value: Text(due, format: .dateTime.hour().minute()), detail: date)
        } else if let lastFeeding = summary.lastFeeding {
            return Status(title: "После кормления", symbol: "fork.knife", value: elapsed(since: lastFeeding.end),
                          detail: feedingTime(lastFeeding.end))
        } else {
            return Status(title: "Кормлений ещё нет", symbol: "fork.knife")
        }
    }

    private func statusField(_ status: Status, category: Category) -> some View {
        let active = category == .sleep ? activeSleep : activeFeeding
        let destination: WidgetRoute.Destination = category == .sleep ? .today : .breast
        let tint = category == .sleep ? AppDesign.Palette.sleep : AppDesign.Palette.feeding
        let prominent = category == .sleep ? emphasizesSleep : emphasizesFeeding
        let route = active.map { WidgetRoute(.activity, babyID: snapshot.babyID, eventID: $0.id) }
            ?? WidgetRoute(destination, babyID: snapshot.babyID)
        let shape = RoundedRectangle(cornerRadius: 15)

        return Link(destination: route.url) {
            let layout = stacked
                ? AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: AppDesign.Spacing.group))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            layout {
                statusHeading(status)
                    .font((compact ? Font.caption2 : .caption).weight(prominent ? .bold : .semibold))

                if let value = status.value ?? (compact ? Text(verbatim: "—") : nil) {
                    value
                        .font((stacked ? Font.caption2 : compact ? .caption : .title2).weight(.semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .invalidatableContent()
                        .layoutPriority(1)
                }
                if let detail = status.detail, !compact {
                    detail
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.primary)
                        .monospacedDigit()
                        .lineLimit(1)
                }
            }
            .padding(compact ? AppDesign.Spacing.related : AppDesign.Spacing.group)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: stacked ? .leading : .topLeading)
            .background {
                if renderingMode == .fullColor {
                    shape.fill(tint.opacity(prominent ? 0.8 : 0.4))
                }
            }
            .overlay {
                shape.strokeBorder(.primary.opacity(prominent ? 0.23 : 0.11))
            }
            .contentShape(shape)
        }
        .accessibilityLabel(Text(status.title))
        .accessibilityValue(status.accessibilityValue)
        .privacySensitive()
    }

    @ViewBuilder private func statusHeading(_ status: Status) -> some View {
        let symbol = Image(systemName: status.symbol).widgetAccentable()
        if compact {
            HStack(spacing: AppDesign.Spacing.related) {
                symbol
                if let side = status.side {
                    Text(side)
                }
            }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: AppDesign.Spacing.related) {
                    symbol
                    Text(status.title)
                }
                .fixedSize(horizontal: true, vertical: false)
                Text(status.title)
                    .lineLimit(2)
            }
        }
    }

    private func elapsed(since start: Date) -> Text {
        Text(timerInterval: start ... Date.distantFuture, countsDown: false, showsHours: true)
    }

    private func sinceTime(_ date: Date) -> Text {
        Text("с \(clockTime(date))")
    }

    private func feedingTime(_ date: Date) -> Text {
        if calendar.isDate(date, inSameDayAs: entry.date) {
            Text("в \(clockTime(date))")
        } else {
            clockTime(date)
        }
    }

    private func clockTime(_ date: Date) -> Text {
        if calendar.isDate(date, inSameDayAs: entry.date) {
            Text(date, format: .dateTime.hour().minute())
        } else {
            Text(date, format: .dateTime.day().month(.abbreviated).hour().minute())
        }
    }
}

struct WidgetDiaryHeader: View {
    let snapshot: WidgetSnapshot
    let age: String?

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: AppDesign.Spacing.group) {
            if !typeSize.isAccessibilitySize {
                avatar.accessibilityHidden(true)
            }
            Group {
                if let name = snapshot.babyName {
                    Text(verbatim: name)
                } else {
                    Text("Малыш")
                }
            }
            .font(.headline)
            .lineLimit(1)
            .accessibilityAddTraits(.isHeader)

            Spacer(minLength: 0)
            if let age, !typeSize.isAccessibilitySize {
                Text(verbatim: age)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
        .privacySensitive()
    }

    private var avatar: some View {
        Group {
            if let data = snapshot.avatarJPEG, let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .widgetAccentedRenderingMode(.desaturated)
                    .scaledToFill()
            } else {
                Image("BabyBear")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
            }
        }
        .frame(width: 28, height: 28)
        .clipShape(.circle)
    }
}
