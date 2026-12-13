import SwiftUI
import WidgetKit

struct CurrentCareWidget: View {
    let scene: WidgetScene
    var dashboard = false

    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .largeTitle) private var valueSize = 26.0
    @ScaledMetric(relativeTo: .largeTitle) private var dashboardValueSize = 28.0

    private var showsArt: Bool {
        typeSize < .xLarge
    }

    private var showsClouds: Bool {
        showsArt && renderingMode == .fullColor
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let usesDashboard = dashboard && !typeSize.isAccessibilitySize
            ZStack {
                if showsArt {
                    Group {
                        if dashboard {
                            dashboardArt(size)
                        } else {
                            landscape(size)
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                if typeSize.isAccessibilitySize {
                    VStack(spacing: 0) {
                        links(width: size.width, height: size.height / 2)
                    }
                } else if usesDashboard {
                    HStack(spacing: 0) {
                        dashboardLinks(width: size.width / 2, height: size.height)
                    }
                } else {
                    HStack(spacing: 0) {
                        links(width: size.width / 2, height: size.height)
                    }
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped()
        }
    }

    @ViewBuilder private func links(width: CGFloat, height: CGFloat) -> some View {
        statusLink(feeding, active: scene.breast, destination: .breast, tint: SceneColor.feeding)
            .frame(width: width, height: height)
        statusLink(sleep, active: scene.sleep, destination: .today, tint: SceneColor.sleep)
            .frame(width: width, height: height)
    }

    @ViewBuilder private func dashboardLinks(width: CGFloat, height: CGFloat) -> some View {
        dashboardLink(feeding, active: scene.breast, destination: .breast)
            .frame(width: width, height: height)
        dashboardLink(sleep, active: scene.sleep, destination: .today)
            .frame(width: width, height: height)
    }

    private struct Status {
        let value: Text
        var detail: Text?
        var isTimer = false
        var symbol: String?
        var side: String?
    }

    private var feeding: Status {
        if let breast = scene.breast {
            return Status(value: careSessionTimer(breast.start),
                          detail: breast.side == .left ? Text("Левая грудь") : Text("Правая грудь"), isTimer: true,
                          symbol: "heart", side: breast.side == .left ? "Л" : "П")
        }
        guard let last = scene.summary.lastFeeding else {
            return Status(value: Text("Нет кормлений"))
        }
        if let due = scene.snapshot.nextFeedingAt, scene.summary.feedingProgress != nil {
            if due <= scene.entry.date {
                return Status(value: Text("Пора кормить"))
            }
            let roundedDue = due.addingTimeInterval(59)
            return Status(value: Text(.dateRange(endingAt: roundedDue), format: careClockFormat),
                          detail: Text("До кормления"), isTimer: true, symbol: "timer")
        }

        return Status(value: careElapsedTimer(last.end), detail: Text("После кормления"), isTimer: true,
                      symbol: "waterbottle")
    }

    private var sleep: Status {
        if let sleep = scene.sleep {
            let detail = dashboard
                ? Text("Спит с \(sleep.start.formatted(date: .omitted, time: .shortened))")
                : Text("Спит")
            return Status(value: careSessionTimer(sleep.start), detail: detail, isTimer: true, symbol: "moon")
        }
        if let last = scene.summary.lastSleep {
            return Status(value: careElapsedTimer(last.end), detail: Text("Бодрствует"), isTimer: true,
                          symbol: "sun.max")
        }

        return Status(value: Text("Сон не записан"))
    }

    private func statusLink(
        _ status: Status,
        active: WidgetActiveEvent?,
        destination: WidgetRoute.Destination,
        tint: Color
    ) -> some View {
        Link(destination: linkURL(active, destination: destination)) {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            layout {
                if status.isTimer {
                    CareClock(value: status.value, font: valueFont(status))
                        .foregroundStyle(renderingMode == .fullColor ? tint : .primary)
                        .layoutPriority(1)
                } else if typeSize.isAccessibilitySize {
                    // A single-line rounded value, narrowed only when the row is too tight.
                    ViewThatFits(in: .horizontal) {
                        status.value.font(valueFont(status))
                            .lineLimit(1)
                        status.value.font(condensedValueFont(status))
                            .lineLimit(1)
                    }
                    .foregroundStyle(renderingMode == .fullColor ? tint : .primary)
                } else {
                    status.value.font(valueFont(status))
                        .foregroundStyle(renderingMode == .fullColor ? tint : .primary)
                }
                if typeSize.isAccessibilitySize, let symbol = status.symbol, let detail = status.detail {
                    HStack(spacing: 4) {
                        Image(systemName: symbol)
                        if let side = status.side {
                            Text(verbatim: side)
                        }
                    }
                    .font(.system(size: 19, weight: .semibold))
                    .fixedSize()
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(detail)
                } else if let detail = status.detail {
                    detail
                        .font((typeSize.isAccessibilitySize ? Font.caption2 : .footnote).weight(.medium))
                        .foregroundStyle(renderingMode == .fullColor ? SceneColor.secondary : .primary)
                }
            }
            .padding(.leading, typeSize.isAccessibilitySize ? 11 : 14)
            .padding(.trailing, 6)
            .padding(.vertical, typeSize.isAccessibilitySize ? 2 : 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: showsArt ? .topLeading : .leading)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
    }

    private func dashboardLink(
        _ status: Status,
        active: WidgetActiveEvent?,
        destination: WidgetRoute.Destination
    ) -> some View {
        Link(destination: linkURL(active, destination: destination)) {
            VStack(spacing: 2) {
                if status.isTimer {
                    CareClock(value: status.value, font: valueFont(status), alignment: .center)
                } else {
                    status.value
                        .font(valueFont(status))
                        .lineLimit(2)
                }
                if let detail = status.detail {
                    detail
                        .font(.subheadline.weight(.medium))
                        .lineLimit(2)
                }
            }
            .multilineTextAlignment(.center)
            .foregroundStyle(renderingMode == .fullColor ? SceneColor.text : .primary)
            .padding(.horizontal, 6)
            .padding(.top, 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: showsArt ? .top : .center)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
    }

    private func linkURL(_ active: WidgetActiveEvent?, destination: WidgetRoute.Destination) -> URL {
        let route = active.map { WidgetRoute(.activity, babyID: scene.babyID, eventID: $0.id) }
            ?? WidgetRoute(destination, babyID: scene.babyID)

        return route.url
    }

    private func isActive(_ status: Status) -> Bool {
        status.symbol == "heart" || status.symbol == "moon"
    }

    private func valueFont(_ status: Status) -> Font {
        .system(size: valuePointSize(status), weight: .bold, design: .rounded)
    }

    /// Rounded has no narrower widths, so the fallback keeps the size but narrows the glyphs.
    private func condensedValueFont(_ status: Status) -> Font {
        .system(size: valuePointSize(status), weight: .bold, design: .default)
            .width(.condensed)
    }

    /// One continuous scaling curve per widget type; the XL base stays 28 pt in accessibility sizes.
    private func valuePointSize(_ status: Status) -> CGFloat {
        if dashboard {
            return isActive(status) ? dashboardValueSize : dashboardValueSize * 24 / 28
        }

        return isActive(status) ? valueSize : valueSize * 22 / 26
    }

    private func landscape(_ size: CGSize) -> some View {
        let height = size.height
        let width = size.width
        let bottle = CGPoint(x: width * 0.248, y: height * 0.63)
        let sky = CGPoint(x: width * 0.755, y: height * 0.65)
        let ringDiameter = height * 0.45
        let awake = scene.sleep == nil && scene.summary.lastSleep != nil

        return ZStack {
            if showsClouds {
                CareCloud(name: "SceneCloudBack", width: width)
                    .opacity(colorScheme == .dark ? 0.72 : 0.80)
                    .position(x: width / 2, y: height - width * 3 / 16 - 5)
            }
            if scene.breast != nil {
                SceneArt("SceneHeart", symbol: "heart", size: height * 0.31)
                    .position(bottle)
            } else {
                SceneArt("SceneBottle", symbol: "waterbottle", size: ringDiameter * 0.87)
                    .position(bottle)
            }
            SceneArt(awake ? "SceneSun" : "SceneMoon", symbol: awake ? "sun.max" : "moon",
                     size: height * (awake ? 0.43 : 0.49))
                .position(sky)
            if showsClouds, !awake {
                SceneArt("SceneStars", symbol: "sparkles", size: height * 0.18)
                    .position(x: sky.x + height * 0.14, y: sky.y - height * 0.12)
            }
            if showsClouds {
                CareCloud(name: "SceneCloudFront", width: width)
                    .position(x: width / 2, y: height - width * 3 / 16 + 3)
                    .mask {
                        if scene.summary.feedingProgress != nil {
                            // Keep foreground cloud pixels out of the feeding dial, not out of the whole left zone.
                            Rectangle()
                                .overlay {
                                    Circle()
                                        .frame(width: ringDiameter + 3, height: ringDiameter + 3)
                                        .position(bottle)
                                        .blendMode(.destinationOut)
                                }
                                .compositingGroup()
                        } else {
                            Rectangle()
                        }
                    }
            }
            if let progress = scene.summary.feedingProgress {
                CareFeedingRing(progress: progress, diameter: ringDiameter)
                    .position(bottle)
            }
        }
    }

    private func dashboardArt(_ size: CGSize) -> some View {
        let height = size.height
        let width = size.width
        let bottle = CGPoint(x: width * 0.25, y: height * 0.71)
        let sky = CGPoint(x: width * 0.75, y: height * 0.71)
        let ringDiameter = min(height * 0.45, width * 0.23)
        let awake = scene.sleep == nil && scene.summary.lastSleep != nil

        return ZStack {
            if renderingMode == .fullColor {
                glow(SceneColor.ring, x: 0.25, y: 0.78, radius: height * 0.72,
                     opacity: colorScheme == .dark ? 0.55 : 0.34)
                glow(SceneColor.sleepMark, x: 0.75, y: 0.70, radius: height * 0.70,
                     opacity: colorScheme == .dark ? 0.45 : 0.20)
            }
            if showsClouds {
                CareCloud(name: "SceneCloudBack", width: width)
                    .opacity(colorScheme == .dark ? 0.72 : 0.80)
                    .position(x: width / 2, y: height - width * 3 / 16 - 5)
                    .mask { cloudFade }
            }
            if scene.breast != nil {
                SceneArt("SceneHeart", symbol: "heart", size: ringDiameter * 0.69)
                    .position(bottle)
            } else {
                SceneArt("SceneBottle", symbol: "waterbottle", size: ringDiameter * 0.87)
                    .position(bottle)
            }
            SceneArt(awake ? "SceneSun" : "SceneMoon", symbol: awake ? "sun.max" : "moon",
                     size: height * (awake ? 0.40 : 0.46))
                .position(sky)
            if showsClouds, !awake {
                SceneArt("SceneStars", symbol: "sparkles", size: height * 0.16)
                    .position(x: sky.x + height * 0.13, y: sky.y - height * 0.10)
            }
            if showsClouds {
                CareCloud(name: "SceneCloudFront", width: width)
                    .position(x: width / 2, y: height - width * 3 / 16 + 3)
                    .mask {
                        if scene.summary.feedingProgress != nil {
                            Rectangle()
                                .overlay {
                                    Circle()
                                        .frame(width: ringDiameter + 3, height: ringDiameter + 3)
                                        .position(bottle)
                                        .blendMode(.destinationOut)
                                }
                                .compositingGroup()
                        } else {
                            Rectangle()
                        }
                    }
                    .mask { cloudFade }
            }
            if let progress = scene.summary.feedingProgress {
                CareFeedingRing(progress: progress, diameter: ringDiameter)
                    .position(bottle)
            }
        }
    }

    private func glow(_ color: Color, x: CGFloat, y: CGFloat, radius: CGFloat, opacity: Double) -> some View {
        RadialGradient(colors: [color.opacity(opacity), color.opacity(0)],
                       center: UnitPoint(x: x, y: y), startRadius: 0, endRadius: radius)
    }

    private var cloudFade: LinearGradient {
        LinearGradient(stops: [.init(color: .white, location: 0.80),
                               .init(color: .clear, location: 1)],
                       startPoint: .top, endPoint: .bottom)
    }
}

struct CareFeedingRing: View {
    let progress: Double
    let diameter: CGFloat

    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        let style = StrokeStyle(lineWidth: diameter * 0.042, lineCap: .round)
        let ink: Color = renderingMode == .fullColor ? SceneColor.ring : .primary

        ZStack {
            Circle().stroke(renderingMode == .fullColor ? SceneColor.track : .primary.opacity(0.23), style: style)
            if progress == 1 {
                Circle().stroke(ink, style: style)
            } else if progress > 0 {
                Circle().trim(from: 0, to: progress).stroke(ink, style: style)
                    .rotationEffect(.degrees(-90))
            }
        }
        .frame(width: diameter, height: diameter)
        .accessibilityHidden(true)
    }
}

struct CareCloud: View {
    let name: String
    let width: CGFloat

    var body: some View {
        Image(name)
            .resizable()
            .scaledToFit()
            .frame(width: width, height: width * 3 / 8)
    }
}

func careSessionTimer(_ start: Date) -> Text {
    Text(start, style: .timer)
}

private let careClockFormat = Date.ComponentsFormatStyle(style: .abbreviated, fields: [.hour, .minute])

func careElapsedTimer(_ start: Date) -> Text {
    Text(.dateRange(startingAt: start), format: careClockFormat)
}

struct CareClock: View {
    let value: Text
    let font: Font
    var alignment: Alignment = .leading

    private var textAlignment: TextAlignment {
        alignment == .center ? .center : .leading
    }

    var body: some View {
        value
            .font(font)
            .monospacedDigit()
            .lineLimit(1)
            .multilineTextAlignment(textAlignment)
            .frame(maxWidth: .infinity, alignment: alignment)
            .invalidatableContent()
    }
}
