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
        .padding(.vertical, verticalPadding)
        .invalidatableContent()
    }

    private var verticalPadding: CGFloat {
        if typeSize >= .accessibility3 {
            // Largest sizes get a hairline inset so three totals still fit the 148–158 pt medium.
            return 2
        }
        return typeSize.isAccessibilitySize ? AppDesign.Spacing.group : AppDesign.Spacing.actionInset
    }
}

struct DayDialView: View {
    let scene: WidgetScene
    var dashboard = false
    @Environment(\.dynamicTypeSize) private var typeSize

    private var idle: Bool {
        !dashboard && scene.breast == nil && scene.sleep == nil
    }

    var body: some View {
        GeometryReader { geometry in
            let day = scene.summary.day
            if typeSize.isAccessibilitySize {
                DayTotals(day: day, allowsStackedUnits: true)
            } else {
                HStack(spacing: AppDesign.Spacing.group) {
                    DayDial(day: day, dashboard: dashboard, idle: idle, avatarJPEG: scene.snapshot.avatarJPEG)
                        .frame(width: geometry.size.width * 0.52)
                        .accessibilityHidden(true)
                    DayTotals(day: day, allowsStackedUnits: true, dashboard: dashboard, idle: idle)
                }
            }
        }
        .invalidatableContent()
    }
}

private struct DayTotals: View {
    let day: WidgetDayProjection
    let allowsStackedUnits: Bool
    var dashboard = false
    var idle = false
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .largeTitle) private var symbolSize = 20.0
    @ScaledMetric(relativeTo: .largeTitle) private var symbolColumn = 24.0

    var body: some View {
        Group {
            if idle {
                ViewThatFits(in: .vertical) {
                    totals(stacked: true)
                        .fixedSize(horizontal: false, vertical: true)
                    totals(stacked: false)
                }
            } else {
                totals(stacked: false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func totals(stacked: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            let feeds = day.feedingHours.count
            let wet = day.wetHours.count
            accessibleRow(label: String(localized: "Кормлений сегодня: \(feeds)")) {
                let phrase = AttributedString(
                    localized: "\(feeds) кормлений", options: .applyReplacementIndexAttribute
                )
                countMetric(feeds, phrase: phrase, symbol: "heart", color: SceneColor.feeding, stacked: stacked)
            }
            accessibleRow(label: String(localized: "Мокрых подгузников сегодня: \(wet)")) {
                let phrase = if allowsStackedUnits {
                    AttributedString(localized: "\(wet) мокрых", options: .applyReplacementIndexAttribute)
                } else {
                    AttributedString(localized: "\(wet) подгузников", options: .applyReplacementIndexAttribute)
                }
                countMetric(wet, phrase: phrase, symbol: "drop", color: SceneColor.wet, stacked: stacked)
            }
            sleepRow
        }
    }

    private var sleepRow: some View {
        let minutes = Int(day.sleepSeconds / 60)
        let hours = minutes / 60
        let duration = Duration.seconds(minutes * 60)
        let spoken = duration.formatted(
            .units(allowed: [.hours, .minutes], width: .wide)
        )
        let clock = duration.formatted(.time(pattern: .hourMinute))
        let spokenValue = duration.formatted(
            .units(allowed: [.hours, .minutes], width: .abbreviated)
        )
        let compactValue = duration.formatted(
            .units(allowed: [.hours, .minutes], width: .narrow)
        )
        let dashboardValue = duration.formatted(
            .units(allowed: [.hours, .minutes], width: .abbreviated)
        )
        let durationSize = symbolSize + (allowsStackedUnits && !dashboard ? 1 : 4)

        return accessibleRow(label: String(localized: "Сон сегодня: \(spoken)")) {
            if typeSize.isAccessibilitySize {
                symbolMetric(clock, symbol: "moon", color: SceneColor.sleep)
            } else {
                ViewThatFits(in: .horizontal) {
                    if dashboard {
                        if hours == 0 {
                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                numeral(minutes.formatted(), color: SceneColor.sleep)
                                unitText(String(localized: "мин сна"))
                            }
                            .fixedSize()
                        } else {
                            numeral(dashboardValue, color: SceneColor.sleep)
                        }
                    }
                    numeral(spokenValue, color: SceneColor.sleep, size: durationSize)
                    if hours > 0 {
                        numeral(compactValue, color: SceneColor.sleep, size: durationSize)
                    }
                    symbolMetric(clock, symbol: "moon", color: SceneColor.sleep)
                }
            }
        }
    }

    @ViewBuilder
    private func countMetric(
        _ count: Int, phrase: AttributedString, symbol: String, color: Color, stacked: Bool
    ) -> some View {
        let value = count.formatted()
        if typeSize.isAccessibilitySize {
            symbolMetric(value, symbol: symbol, color: color)
        } else {
            ViewThatFits(in: .horizontal) {
                if !stacked {
                    styledCountPhrase(phrase, color: color)
                        .fixedSize()
                }
                if stacked || (allowsStackedUnits && !idle && typeSize < .xxLarge) {
                    let parts = WidgetLocalizedPhrase.components(phrase)
                    VStack(alignment: .leading, spacing: 0) {
                        numeral(parts.number, color: color)
                        unitText(parts.unit)
                    }
                    .fixedSize()
                }
                symbolMetric(value, symbol: symbol, color: color)
            }
        }
    }

    private func styledCountPhrase(_ phrase: AttributedString, color: Color) -> some View {
        let ink = !allowsStackedUnits || idle ? SceneColor.text : SceneColor.secondary
        let unitColor = renderingMode == .fullColor ? ink : Color.secondary
        let numberColor = renderingMode == .fullColor ? color : Color.primary
        let unitFont = (!allowsStackedUnits ? Font.subheadline : .footnote).weight(.medium)
        let styled = WidgetLocalizedPhrase.styled(
            phrase,
            numberFont: .system(size: symbolSize + 4, weight: .heavy, design: .rounded),
            unitFont: unitFont,
            numberColor: numberColor,
            unitColor: unitColor
        )
        return Text(styled).monospacedDigit()
    }

    private func accessibleRow(label: String, @ViewBuilder content: () -> some View) -> some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
    }

    private func symbolMetric(_ value: String, symbol: String, color: Color) -> some View {
        HStack(spacing: AppDesign.Spacing.group) {
            Image(systemName: symbol)
                .font(.system(size: symbolSize, weight: .semibold))
                .imageScale(.small)
                .foregroundStyle(renderingMode == .fullColor ? color : .primary)
                .widgetAccentable()
                .frame(width: symbolColumn)
            numeral(value, color: color)
        }
        .fixedSize()
    }

    private func numeral(_ value: String, color: Color, size: CGFloat? = nil) -> some View {
        Text(value)
            // A fixed boost keeps three rows compact while the base size scales with Dynamic Type.
            .font(.system(size: size ?? (symbolSize + 4), weight: .heavy, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(renderingMode == .fullColor ? color : .primary)
            .widgetAccentable()
            .fixedSize()
    }

    private func unitText(_ unit: String) -> some View {
        let ink = !allowsStackedUnits || idle ? SceneColor.text : SceneColor.secondary
        return Text(unit)
            .font((!allowsStackedUnits ? Font.subheadline : .footnote).weight(.medium))
            .foregroundStyle(renderingMode == .fullColor ? ink : .secondary)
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
            let sleepY = 3 * row - 11
            let sleepSpans = day.sleepHours.map { span in
                (start: position(span.lowerBound, in: plot), end: position(span.upperBound, in: plot))
            }
            ZStack(alignment: .topLeading) {
                Path { path in
                    for hour in stride(from: 0, through: 24, by: 6) {
                        let x = position(Double(hour), in: plot)
                        path.move(to: CGPoint(x: x, y: plot.minY))
                        path.addLine(to: CGPoint(x: x, y: plot.maxY))
                    }
                }
                .stroke(renderingMode == .fullColor ? SceneColor.axis.opacity(0.24) : Color.primary.opacity(0.25),
                        lineWidth: 0.5)

                ForEach(0 ..< 3) { lane in
                    let y = row * CGFloat(lane + 1) - 3
                    let color = [SceneColor.feedingMark, SceneColor.wetMark, SceneColor.sleepMark][lane]
                    Path { path in
                        path.move(to: CGPoint(x: plot.minX, y: y))
                        path.addLine(to: CGPoint(x: plot.maxX, y: y))
                    }
                    .stroke(renderingMode == .fullColor ? color.opacity(0.75) : axisColor,
                            style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [0.5, 4]))
                }

                Path { path in
                    for hour in Set(day.feedingHours) {
                        let x = position(hour, in: plot)
                        path.addRoundedRect(in: CGRect(x: x - 2.25, y: row - 19, width: 4.5, height: 16),
                                            cornerSize: CGSize(width: 2.25, height: 2.25))
                    }
                }
                .fill(markColor(SceneColor.feedingMark))
                .widgetAccentable()

                Path { path in
                    for hour in Set(day.wetHours) {
                        path.addEllipse(in: CGRect(x: position(hour, in: plot) - 3.5, y: 2 * row - 15,
                                                   width: 7, height: 7))
                    }
                }
                .fill(markColor(SceneColor.wetMark))
                .widgetAccentable()

                Path { path in
                    for span in sleepSpans where span.end - span.start >= 1 {
                        path.move(to: CGPoint(x: span.start, y: sleepY))
                        path.addLine(to: CGPoint(x: span.end, y: sleepY))
                    }
                }
                .stroke(markColor(SceneColor.sleepMark), style: StrokeStyle(lineWidth: 7, lineCap: .butt))
                .widgetAccentable()

                Path { path in
                    // Flat caps would erase a subpixel span; it stays visible
                    // as a 1 pt sliver at its actual start time.
                    for span in sleepSpans where span.end - span.start < 1 {
                        path.move(to: CGPoint(x: span.start, y: sleepY - 3.5))
                        path.addLine(to: CGPoint(x: span.start, y: sleepY + 3.5))
                    }
                }
                .stroke(markColor(SceneColor.sleepMark), style: StrokeStyle(lineWidth: 1, lineCap: .butt))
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
    private static let sleepLineWidth: CGFloat = 6
    private static let avatarScale: CGFloat = 1.25

    let day: WidgetDayProjection
    var dashboard = false
    var idle = false
    var avatarJPEG: Data?
    @Environment(\.widgetRenderingMode) private var renderingMode
    @ScaledMetric(relativeTo: .caption2) private var hourLabelInset = 7.0

    var body: some View {
        GeometryReader { geometry in
            let center = CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2)
            let verticalLabelOffset: CGFloat = dashboard ? 10 : 6.5
            let radius = dashboard
                ? min(geometry.size.width - 43, geometry.size.height * 0.76) / 2
                : min(center.x - 24, center.y - hourLabelInset - verticalLabelOffset)
            let horizontalLabelOffset: CGFloat = idle ? 15 : 20
            let horizontalLabelRadius = dashboard
                ? radius + 10
                : min(radius + horizontalLabelOffset, center.x - hourLabelInset)
            // Data lanes run from the tick ring inward — sleep, feeding marks, wet dots —
            // with 1.5 pt between bands so pauses between sleep spans stay readable.
            let sleepRadius = radius - 8.5
            let feedingRadius = radius - 14.75
            let wetRadius = radius - 23.25
            ZStack(alignment: .topLeading) {
                if idle {
                    idleTicks(radius: radius, center: center)
                } else {
                    ticks(radius: radius, center: center, major: false)
                    ticks(radius: radius, center: center, major: true)
                }

                Path { path in
                    for hour in Set(day.feedingHours) {
                        path.move(to: point(hour, radius: feedingRadius - 2.5, center: center))
                        path.addLine(to: point(hour, radius: feedingRadius, center: center))
                    }
                }
                .stroke(markColor(SceneColor.feedingMark), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                .widgetAccentable()

                Path { path in
                    for hour in Set(day.wetHours) {
                        let dot = point(hour, radius: wetRadius, center: center)
                        path.addEllipse(in: CGRect(x: dot.x - 2.75, y: dot.y - 2.75, width: 5.5, height: 5.5))
                    }
                }
                .fill(markColor(SceneColor.wetMark))
                .widgetAccentable()

                ForEach(day.sleepHours, id: \.self) { span in
                    sleepMark(span, radius: sleepRadius, center: center)
                }

                if dashboard {
                    avatar(radius: radius, center: center)
                }

                ForEach(0 ..< 4) { index in
                    let labelRadius = index.isMultiple(of: 2) ? radius + verticalLabelOffset : horizontalLabelRadius
                    Text(["00", "06", "12", "18"][index])
                        .font(.caption2.weight(idle ? .medium : .semibold)).monospacedDigit()
                        .foregroundStyle(renderingMode == .fullColor ? SceneColor.text : .primary)
                        .position(point(Double(index * 6), radius: labelRadius, center: center))
                }
            }
        }
    }

    private func idleTicks(radius: CGFloat, center: CGPoint) -> some View {
        let ink = renderingMode == .fullColor ? SceneColor.tick : Color.primary.opacity(0.4)
        return Path { path in
            for quarterHour in 0 ..< 96 {
                let hour = Double(quarterHour) / 4
                let length: CGFloat = quarterHour.isMultiple(of: 4) ? 4.5 : 3
                path.move(to: point(hour, radius: radius - length, center: center))
                path.addLine(to: point(hour, radius: radius, center: center))
            }
        }
        .stroke(ink, style: StrokeStyle(lineWidth: 0.6, lineCap: .round))
    }

    private func ticks(radius: CGFloat, center: CGPoint, major: Bool) -> some View {
        let ink = renderingMode == .fullColor ? SceneColor.feedingMark : .primary
        let inset: CGFloat = major ? 3.5 : 2.5

        return Path { path in
            for hour in 0 ..< 24 where hour.isMultiple(of: 6) == major {
                let extensionLength: CGFloat = !dashboard && hour % 12 == 6 ? 5 : 0
                path.move(to: point(Double(hour), radius: radius - inset, center: center))
                path.addLine(to: point(Double(hour), radius: radius + extensionLength, center: center))
            }
        }
        .stroke(ink.opacity(major ? 1 : 0.68), style: StrokeStyle(lineWidth: major ? 1.5 : 1, lineCap: .round))
    }

    private func avatar(radius: CGFloat, center: CGPoint) -> some View {
        let diameter = (radius - 19) * Self.avatarScale
        return Group {
            if let data = avatarJPEG, let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .widgetAccentedRenderingMode(.desaturated)
                    .scaledToFill()
            } else {
                Image("BabyBear")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .padding(diameter * 0.1)
                    .foregroundStyle(renderingMode == .fullColor ? SceneColor.text : .primary)
            }
        }
        .frame(width: diameter, height: diameter)
        .background {
            if renderingMode == .fullColor {
                Circle().fill(SceneColor.switchFill)
            } else {
                Circle().fill(.primary.opacity(0.16))
            }
        }
        .clipShape(.circle)
        .position(center)
    }

    @ViewBuilder
    private func sleepMark(_ span: Range<Double>, radius: CGFloat, center: CGPoint) -> some View {
        let hours = span.upperBound - span.lowerBound
        let diameter = radius * 2
        let ink = markColor(SceneColor.sleepMark)

        if hours >= 24 {
            Circle()
                .stroke(ink, lineWidth: Self.sleepLineWidth)
                .frame(width: diameter, height: diameter)
                .position(center)
                .widgetAccentable()
        } else if CGFloat(hours / 24) * .pi * diameter < 1 {
            // A subpixel span would vanish under a flat cap, so it stays visible
            // as a 1 pt radial sliver at its actual start time.
            Path { path in
                path.move(to: point(span.lowerBound, radius: radius - Self.sleepLineWidth / 2, center: center))
                path.addLine(to: point(span.lowerBound, radius: radius + Self.sleepLineWidth / 2, center: center))
            }
            .stroke(ink, style: StrokeStyle(lineWidth: 1, lineCap: .butt))
            .widgetAccentable()
        } else {
            // trim sweeps clockwise from 3 o'clock; the −90° rotation puts 00 at the top
            // and 06 on the right, with flat ends exactly at the span boundaries.
            Circle()
                .trim(from: CGFloat(span.lowerBound / 24), to: CGFloat(span.upperBound / 24))
                .stroke(ink, style: StrokeStyle(lineWidth: Self.sleepLineWidth, lineCap: .butt))
                .frame(width: diameter, height: diameter)
                .rotationEffect(.degrees(-90))
                .position(center)
                .widgetAccentable()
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
