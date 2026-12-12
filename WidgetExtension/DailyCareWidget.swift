import SwiftUI
import WidgetKit

struct DailyCareWidget: View {
    let scene: WidgetScene
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        GeometryReader { geometry in
            let day = scene.summary.day
            if typeSize.isAccessibilitySize {
                DayTotals(day: day, allowsStackedUnits: false)
            } else {
                HStack(spacing: 10) {
                    DayTotals(day: day, allowsStackedUnits: false)
                        .padding(.bottom, DayTimeline.axisHeight)
                        .frame(width: geometry.size.width * 0.44)
                    DayTimeline(day: day)
                        .accessibilityHidden(true)
                }
            }
        }
        .padding(.horizontal, AppDesign.Spacing.actionInset)
        .padding(.vertical, typeSize >= .accessibility3 ? AppDesign.Spacing.group : AppDesign.Spacing.actionInset)
        .invalidatableContent()
    }
}

struct DayDialView: View {
    let scene: WidgetScene
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        GeometryReader { geometry in
            let day = scene.summary.day
            if typeSize.isAccessibilitySize {
                DayTotals(day: day, allowsStackedUnits: true)
            } else {
                HStack(spacing: AppDesign.Spacing.group) {
                    DayDial(day: day)
                        .frame(width: geometry.size.width * 0.52)
                        .accessibilityHidden(true)
                    DayTotals(day: day, allowsStackedUnits: true)
                }
            }
        }
        .invalidatableContent()
    }
}

private struct DayTotals: View {
    let day: WidgetDayProjection
    let allowsStackedUnits: Bool
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = usesColumns ? AnyLayout(HStackLayout(spacing: 8)) :
            AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
        layout {
            let feeds = day.feedingHours.count
            let wet = day.wetHours.count
            countRow(feeds, unit: plural(feeds, "кормление", "кормления", "кормлений"),
                     symbol: "heart", label: "Кормлений сегодня: \(feeds)", color: SceneColor.feeding)
            countRow(wet, unit: allowsStackedUnits
                ? plural(wet, "мокрый", "мокрых", "мокрых")
                : plural(wet, "подгузник", "подгузника", "подгузников"),
                symbol: "drop", label: "Мокрых подгузников сегодня: \(wet)", color: SceneColor.wet)
            sleepRow
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var usesColumns: Bool {
        typeSize >= .accessibility3
    }

    private var sleepRow: some View {
        let minutes = Int(day.sleepSeconds / 60)
        let hours = minutes / 60
        let remainder = minutes % 60
        let spokenMinutes = "\(remainder) \(plural(remainder, "минута", "минуты", "минут"))"
        let spoken = hours == 0 ? spokenMinutes :
            "\(hours) \(plural(hours, "час", "часа", "часов")) \(spokenMinutes)"
        let clock = "\(hours):\(String(format: "%02d", remainder))"

        return accessibleRow(label: "Сон сегодня: \(spoken)") {
            if typeSize.isAccessibilitySize {
                symbolMetric(clock, symbol: "moon", color: SceneColor.sleep)
            } else {
                ViewThatFits(in: .horizontal) {
                    numeral(hours == 0 ? "\(minutes) мин" : "\(hours) ч \(remainder) мин", color: SceneColor.sleep)
                    if hours > 0 {
                        numeral("\(hours) ч \(remainder) м", color: SceneColor.sleep)
                    }
                    symbolMetric(clock, symbol: "moon", color: SceneColor.sleep)
                }
            }
        }
    }

    private func countRow(_ count: Int, unit: String, symbol: String, label: String, color: Color) -> some View {
        let value = String(count)
        return accessibleRow(label: label) {
            if typeSize.isAccessibilitySize {
                symbolMetric(value, symbol: symbol, color: color)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        numeral(value, color: color)
                        unitText(unit)
                    }
                    .fixedSize()
                    if allowsStackedUnits, typeSize < .xxLarge {
                        VStack(alignment: .leading, spacing: 0) {
                            numeral(value, color: color)
                            unitText(unit)
                        }
                        .fixedSize()
                    }
                    symbolMetric(value, symbol: symbol, color: color)
                }
            }
        }
    }

    private func accessibleRow(label: String, @ViewBuilder content: () -> some View) -> some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: usesColumns ? .center : .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
    }

    private var valueFont: Font {
        if typeSize >= .accessibility3 {
            return .caption2
        }
        return typeSize.isAccessibilitySize ? .subheadline : .title2
    }

    private func symbolMetric(_ value: String, symbol: String, color: Color) -> some View {
        let layout = usesColumns ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            Image(systemName: symbol)
                .font(valueFont.weight(.semibold))
                .imageScale(.small)
                .foregroundStyle(renderingMode == .fullColor ? color : .primary)
                .widgetAccentable()
                .frame(width: typeSize.isAccessibilitySize ? 36 : 24)
            numeral(value, color: color)
        }
        .fixedSize()
    }

    private func numeral(_ value: String, color: Color) -> some View {
        Text(value)
            .font(valueFont.bold())
            .fontDesign(.rounded)
            .monospacedDigit()
            .foregroundStyle(renderingMode == .fullColor ? color : .primary)
            .widgetAccentable()
            .fixedSize()
    }

    private func unitText(_ unit: String) -> some View {
        Text(unit)
            .font(.footnote.weight(.medium))
            .foregroundStyle(renderingMode == .fullColor ? SceneColor.text : .primary)
    }

    private func plural(_ count: Int, _ singular: String, _ few: String, _ many: String) -> String {
        if (11 ... 14).contains(count % 100) {
            return many
        }
        switch count % 10 {
        case 1: return singular
        case 2 ... 4: return few
        default: return many
        }
    }
}

private struct DayTimeline: View {
    static let axisHeight: CGFloat = 17
    let day: WidgetDayProjection
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        GeometryReader { geometry in
            let plot = CGRect(x: 7, y: 0, width: geometry.size.width - 14,
                              height: geometry.size.height - Self.axisHeight)
            let row = plot.height / 3
            ZStack(alignment: .topLeading) {
                Path { path in
                    for hour in stride(from: 0, through: 24, by: 6) {
                        let x = position(Double(hour), in: plot)
                        path.move(to: CGPoint(x: x, y: plot.minY))
                        path.addLine(to: CGPoint(x: x, y: plot.maxY))
                    }
                }
                .stroke(renderingMode == .fullColor ? SceneColor.divider : Color.primary.opacity(0.25),
                        lineWidth: 0.5)

                Path { path in
                    for lane in 1 ... 3 {
                        let y = row * CGFloat(lane) - 3
                        path.move(to: CGPoint(x: plot.minX, y: y))
                        path.addLine(to: CGPoint(x: plot.maxX, y: y))
                    }
                }
                .stroke(axisColor, style: StrokeStyle(lineWidth: 0.75, lineCap: .round, dash: [0.5, 3]))

                Path { path in
                    for hour in Set(day.feedingHours) {
                        let x = position(hour, in: plot)
                        path.addRoundedRect(in: CGRect(x: x - 1.5, y: row - 13, width: 3, height: 10),
                                            cornerSize: CGSize(width: 1.5, height: 1.5))
                    }
                }
                .fill(markColor(SceneColor.feedingMark))
                .widgetAccentable()

                Path { path in
                    for hour in Set(day.wetHours) {
                        path.addEllipse(in: CGRect(x: position(hour, in: plot) - 2.5, y: 2 * row - 13,
                                                   width: 5, height: 5))
                    }
                }
                .fill(markColor(SceneColor.wetMark))
                .widgetAccentable()

                Path { path in
                    let y = 3 * row - 10
                    for span in day.sleepHours {
                        path.move(to: CGPoint(x: position(span.lowerBound, in: plot), y: y))
                        path.addLine(to: CGPoint(x: position(span.upperBound, in: plot), y: y))
                    }
                }
                .stroke(markColor(SceneColor.sleepMark), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .widgetAccentable()

                ForEach(0 ..< 4) { index in
                    Text(["00", "06", "12", "18"][index])
                        .font(.caption2.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(axisColor)
                        .position(x: position(Double(index * 6), in: plot),
                                  y: plot.maxY + Self.axisHeight / 2)
                }
            }
        }
    }

    private var axisColor: Color {
        renderingMode == .fullColor ? SceneColor.axis : .secondary
    }

    private func markColor(_ color: Color) -> Color {
        renderingMode == .fullColor ? color : .primary
    }

    private func position(_ hour: Double, in plot: CGRect) -> CGFloat {
        plot.minX + CGFloat(hour / 24) * plot.width
    }
}

private struct DayDial: View {
    let day: WidgetDayProjection
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        GeometryReader { geometry in
            let center = CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2)
            let radius = min(geometry.size.width - 43, geometry.size.height * 0.76) / 2
            ZStack(alignment: .topLeading) {
                Path { path in
                    for hour in 0 ..< 24 {
                        path.move(to: point(Double(hour), radius: radius - 2.5, center: center))
                        path.addLine(to: point(Double(hour), radius: radius, center: center))
                    }
                }
                .stroke(renderingMode == .fullColor ? SceneColor.tick : Color.primary.opacity(0.45), lineWidth: 0.75)

                Path { path in
                    for hour in Set(day.feedingHours) {
                        path.move(to: point(hour, radius: radius - 7, center: center))
                        path.addLine(to: point(hour, radius: radius - 2, center: center))
                    }
                }
                .stroke(markColor(SceneColor.feedingMark), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .widgetAccentable()

                Path { path in
                    for hour in Set(day.wetHours) {
                        let dot = point(hour, radius: radius - 12, center: center)
                        path.addEllipse(in: CGRect(x: dot.x - 2, y: dot.y - 2, width: 4, height: 4))
                    }
                }
                .fill(markColor(SceneColor.wetMark))
                .widgetAccentable()

                sleepArcs(radius: radius - 19, center: center)
                    .stroke(markColor(SceneColor.sleepMark), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .widgetAccentable()

                ForEach(0 ..< 4) { index in
                    Text(["00", "06", "12", "18"][index])
                        .font(.caption2.weight(.medium)).monospacedDigit()
                        .foregroundStyle(renderingMode == .fullColor ? SceneColor.axis : .secondary)
                        .position(point(Double(index * 6), radius: radius + 10, center: center))
                }
            }
        }
    }

    private func sleepArcs(radius: CGFloat, center: CGPoint) -> Path {
        if day.sleepHours == [0 ..< 24] {
            return Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                          width: 2 * radius, height: 2 * radius))
        }

        return Path { path in
            for span in day.sleepHours {
                path.move(to: point(span.lowerBound, radius: radius, center: center))
                path.addArc(center: center, radius: radius, startAngle: angle(span.lowerBound),
                            endAngle: angle(span.upperBound), clockwise: false)
            }
        }
    }

    private func markColor(_ color: Color) -> Color {
        renderingMode == .fullColor ? color : .primary
    }

    private func angle(_ hour: Double) -> Angle {
        .degrees(hour * 15 - 90)
    }

    private func point(_ hour: Double, radius: CGFloat, center: CGPoint) -> CGPoint {
        let radians = angle(hour).radians
        return CGPoint(x: center.x + radius * CGFloat(cos(radians)), y: center.y + radius * CGFloat(sin(radians)))
    }
}
