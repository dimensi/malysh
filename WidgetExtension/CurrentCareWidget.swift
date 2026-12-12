import SwiftUI
import WidgetKit

struct CurrentCareWidget: View {
    let scene: WidgetScene

    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .title2) private var valueSize = 26.0

    private var showsArt: Bool {
        typeSize < .xLarge
    }

    private var showsClouds: Bool {
        showsArt && renderingMode == .fullColor
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack {
                if showsArt {
                    landscape(size)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                if typeSize.isAccessibilitySize {
                    VStack(spacing: 0) {
                        links(width: size.width, height: size.height / 2)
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
            return Status(value: careSessionTimer(sleep.start), detail: Text("Спит"), isTimer: true, symbol: "moon")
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
        let route = active.map { WidgetRoute(.activity, babyID: scene.babyID, eventID: $0.id) }
            ?? WidgetRoute(destination, babyID: scene.babyID)

        return Link(destination: route.url) {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            layout {
                if status.isTimer {
                    ViewThatFits(in: .horizontal) {
                        status.value.font(valueFont(isTimer: true)).fixedSize()
                        status.value.font(.system(size: 20, weight: .bold, design: .rounded)).fixedSize()
                    }
                    .monospacedDigit()
                    .foregroundStyle(renderingMode == .fullColor ? tint : .primary)
                    .layoutPriority(1)
                    .invalidatableContent()
                } else {
                    status.value.font(valueFont(isTimer: false))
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
            .padding(.vertical, typeSize.isAccessibilitySize ? 4 : 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: showsArt ? .topLeading : .leading)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
    }

    private func valueFont(isTimer: Bool) -> Font {
        if typeSize >= .accessibility3 {
            return .system(.caption2, design: .rounded, weight: .bold)
        }
        if typeSize.isAccessibilitySize {
            return .system(isTimer ? .body : .callout, design: .rounded, weight: .bold)
        }

        return .system(size: isTimer ? valueSize : valueSize * 20 / 26, weight: .bold, design: .rounded)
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
    Text(timerInterval: start ... Date.distantFuture, countsDown: false, showsHours: true)
}

private let careClockFormat = Date.ComponentsFormatStyle(style: .abbreviated, fields: [.hour, .minute])

func careElapsedTimer(_ start: Date) -> Text {
    Text(.dateRange(startingAt: start), format: careClockFormat)
}
