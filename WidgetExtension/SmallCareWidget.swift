import SwiftUI
import WidgetKit

struct SmallCareWidget: View {
    let scene: WidgetScene

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.calendar) private var calendar
    @ScaledMetric(relativeTo: .title) private var timerSize = 25.0
    @ScaledMetric(relativeTo: .title) private var sceneTimerSize = 26.0
    @ScaledMetric(relativeTo: .title2) private var durationSize = 22.0
    @ScaledMetric(relativeTo: .title2) private var wakeDurationSize = 24.0
    @ScaledMetric(relativeTo: .title) private var countSize = 34.0

    private var showsArt: Bool {
        typeSize <= .xLarge
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let diameter: CGFloat = size.height >= 158 ? 48 : 44
            let inset: CGFloat = size.width >= 158 ? 14 : 11

            Group {
                if scene.surface.isReadOnlyScene {
                    statusScene(size: size, inset: inset)
                } else {
                    interactiveContent(size: size, diameter: diameter, inset: inset)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped()
        }
    }

    private func interactiveContent(size: CGSize, diameter: CGFloat, inset: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            status(
                artSize: min(36, size.height * 0.22),
                sleepArtSize: min(46, size.height * 0.30),
                diaperArtSize: size.width >= 158 ? 45 : 42,
                bottleArtSize: size.width >= 158 ? 49.5 : 45
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.horizontal, inset)
            .accessibilityElement(children: .combine)
            .invalidatableContent()
            actions(diameter: diameter)
        }
        .padding(.vertical, 11)
        .padding(.top, 3)
    }

    private func statusScene(size: CGSize, inset: CGFloat) -> some View {
        let showsSceneArt = typeSize <= .large
        let feeding = scene.surface == .feedingScene

        return ZStack(alignment: showsSceneArt ? .bottomLeading : .leading) {
            if showsSceneArt {
                if feeding {
                    feedingSceneArt(size: size)
                } else {
                    let awake = scene.sleep == nil && scene.summary.lastSleep != nil
                    sleepArt(awake: awake, diameter: min(size.width, size.height) * (awake ? 0.42 : 0.50), scenic: true)
                        .padding(.top, 9)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                if feeding {
                    feedingSceneStatus
                } else {
                    sleepSceneStatus
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, inset)
            .padding(.bottom, showsSceneArt ? inset : 0)
            .accessibilityElement(children: .combine)
            .invalidatableContent()
        }
        .frame(width: size.width, height: size.height, alignment: showsSceneArt ? .bottomLeading : .leading)
    }

    @ViewBuilder private var sleepSceneStatus: some View {
        if let sleep = scene.sleep {
            let caption = Text("Спит с \(sleep.start, format: .dateTime.hour().minute())")
            sessionClock(sleep.start, size: sceneTimerSize, narrow: typeSize == .xLarge)
            sceneCaption(typeSize.isAccessibilitySize ? Text("Спит") : caption)
                .accessibilityLabel(caption)
        } else if let last = scene.summary.lastSleep {
            let endTime = calendar.isDate(last.end, inSameDayAs: scene.entry.date)
                ? Text("Сон до \(last.end, format: .dateTime.hour().minute())")
                : Text("Сон до \(last.end, format: .dateTime.day().month(.abbreviated).hour().minute())")
            sleepElapsedClock(last.end)
            if typeSize.isAccessibilitySize {
                statusSymbol("sun.max", label: "Бодрствует. \(endTime)")
            } else {
                sceneCaption(Text("Бодрствует"))
                sceneCaption(endTime)
            }
        } else {
            sceneCaption(Text("Сон не записан"))
        }
    }

    @ViewBuilder private var feedingSceneStatus: some View {
        if let breast = scene.breast {
            let side: LocalizedStringKey = breast.side == .left ? "Левая грудь" : "Правая грудь"
            sessionClock(breast.start, size: sceneTimerSize, narrow: typeSize == .xLarge)
            if typeSize.isAccessibilitySize {
                statusSymbol("heart", label: "Кормление, \(Text(side))")
            } else {
                sceneCaption(Text(side))
                    .accessibilityLabel(Text("Кормление, \(Text(side))"))
            }
        } else if let last = scene.summary.lastFeeding {
            clock(compactTime(last.end), size: sceneTimerSize, tint: SceneColor.text)
                .accessibilityLabel(feedingElapsedAccessibility(since: last.end))
            let time = recordedTime(last.end)
            if typeSize.isAccessibilitySize {
                statusSymbol("waterbottle", label: "Последнее кормление: \(time)")
            } else {
                sceneCaption(Text("Кормление \(time)"))
            }
        } else {
            sceneCaption(Text("Нет кормлений"))
        }
    }

    private func feedingElapsedAccessibility(since end: Date) -> Text {
        let elapsed = careElapsedTimer(end)
        guard scene.summary.feedingProgress != nil, let deadline = scene.snapshot.nextFeedingAt else {
            return Text("После кормления: \(elapsed)")
        }
        if deadline <= scene.entry.date {
            return Text("После кормления: \(elapsed). Пора кормить")
        }

        return Text("После кормления: \(elapsed). Напоминание \(recordedTime(deadline))")
    }

    private func feedingSceneArt(size: CGSize) -> some View {
        let diameter = min(size.width, size.height) * 0.57

        return ZStack {
            if scene.breast != nil {
                SceneArt("SceneHeart", symbol: "heart", size: diameter * 0.91)
            } else {
                let bottleSize = diameter * (renderingMode == .fullColor ? 0.87 : 0.56)
                SceneArt("SceneBottle", symbol: "waterbottle", size: bottleSize)
                if let progress = scene.summary.feedingProgress {
                    CareFeedingRing(progress: progress, diameter: diameter)
                }
            }
        }
        .widgetAccentable()
        .position(x: size.width * 0.64, y: size.height * 0.36)
    }

    private func sceneCaption(_ text: Text) -> some View {
        text.font(.footnote.weight(.medium))
            .foregroundStyle(renderingMode == .fullColor ? SceneColor.text : .primary)
    }

    private func status(artSize: CGFloat, sleepArtSize: CGFloat, diaperArtSize: CGFloat, bottleArtSize: CGFloat)
        -> some View
    {
        VStack(alignment: .leading, spacing: 2) {
            switch scene.surface {
            case .sleep:
                sleepStatus(artSize: sleepArtSize)
            case .diaper:
                diaperStatus(artSize: diaperArtSize)
            default:
                feedingStatus(artSize: artSize, bottleArtSize: bottleArtSize)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func feedingStatus(artSize: CGFloat, bottleArtSize: CGFloat) -> some View {
        if let breast = scene.breast {
            HStack(spacing: 4) {
                if typeSize.isAccessibilitySize {
                    statusSymbol(
                        "heart",
                        label: breast.side == .left ? "Кормление, левая грудь" : "Кормление, правая грудь"
                    )
                    Text(breast.side == .left ? "Л" : "П").font(.system(size: 18, weight: .semibold))
                        .accessibilityHidden(true)
                } else {
                    heading(breast.side == .left ? "Левая" : "Правая")
                        .accessibilityLabel(breast
                            .side == .left ? Text("Кормление, левая грудь") : Text("Кормление, правая грудь"))
                    Spacer(minLength: 0)
                    if showsArt {
                        SceneArt("SceneHeart", symbol: "heart", size: artSize * 0.87)
                    }
                }
            }
            sessionClock(breast.start)
        } else if let last = scene.summary.lastFeeding {
            HStack(spacing: 4) {
                if typeSize.isAccessibilitySize {
                    statusSymbol("waterbottle", label: "Последнее кормление").accessibilityHidden(true)
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        heading(last.kind == .breast ? "Закончили" : "Кормили")
                        if !showsCompactClocks {
                            note(recordedTime(last.end))
                        }
                    }
                    .accessibilityHidden(true)
                    Spacer(minLength: 0)
                    if typeSize <= .large {
                        bottle(artSize: artSize, ringDiameter: bottleArtSize)
                    }
                }
            }
            elapsedClock(last.end, tint: SceneColor.feeding)
                .accessibilityLabel(Text("После кормления: \(careElapsedTimer(last.end)), \(recordedTime(last.end))"))
        } else {
            emptyStatus("Нет кормлений", symbol: "waterbottle", art: "SceneBottle", size: artSize,
                        enlargedArtSize: bottleArtSize * 0.87)
        }
    }

    @ViewBuilder private func sleepStatus(artSize: CGFloat) -> some View {
        if let sleep = scene.sleep {
            sleepHeading("Спит", awake: false, artSize: artSize)
            sessionClock(sleep.start)
        } else if let last = scene.summary.lastSleep {
            sleepHeading("Бодрствует", awake: true, artSize: artSize)
            sleepElapsedClock(last.end)
        } else {
            sleepHeading("Сон не записан", awake: false, artSize: artSize)
        }
    }

    private func diaperStatus(artSize: CGFloat) -> some View {
        let count = scene.summary.wetDiapers

        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    diaperCount(count)
                }
                if typeSize <= .large, count < 10 {
                    Spacer(minLength: 0)
                    // The Shared artwork carries wide transparent margins: scale the full-color
                    // image so the drawn object keeps the extracted-Small visual footprint.
                    SceneArt("SceneDiaper", symbol: "drop", size: renderingMode == .fullColor ? artSize : 28)
                        .scaleEffect(renderingMode == .fullColor ? 1.28 : 1)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 5 }
                        .padding(.trailing, -3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Мокрых подгузников сегодня: \(scene.summary.wetDiapers)")

            if let last = scene.summary.lastWetDiaper, !typeSize.isAccessibilitySize {
                let time = recordedTime(last.start)
                ViewThatFits(in: .horizontal) {
                    note(Text("Последний \(time)")).fixedSize()
                    note(time)
                }
                .accessibilityLabel(Text("Последний мокрый подгузник \(time)"))
            }
        }
    }

    @ViewBuilder private func diaperCount(_ count: Int) -> some View {
        if typeSize.isAccessibilitySize {
            metric(Text(count.formatted()), size: countSize, tint: SceneColor.wet)
            statusSymbol("drop", label: "Мокрые подгузники")
        } else {
            let phrase = AttributedString(
                localized: "\(count) мокрых", options: .applyReplacementIndexAttribute
            )
            let styled = WidgetLocalizedPhrase.styled(
                phrase,
                numberFont: .system(size: countSize, weight: .bold, design: .rounded),
                unitFont: (typeSize >= .accessibility3 ? Font.caption2 : .subheadline).weight(.semibold),
                numberColor: renderingMode == .fullColor ? SceneColor.wet : .primary,
                unitColor: renderingMode == .fullColor ? SceneColor.text : .primary
            )
            Text(styled)
                .monospacedDigit()
                .fixedSize()
        }
    }

    @ViewBuilder private func actions(diameter: CGFloat) -> some View {
        switch scene.surface {
        case .sleep:
            sleepButton(diameter: diameter)
                .padding(.horizontal, 11)
        case .diaper:
            let discDiameter: CGFloat = diameter == 48 ? 54 : 48
            HStack(spacing: 8) {
                diaperButton(.wet, name: "SceneDrop", symbol: "drop",
                             fill: SceneColor.smallWetFill, diameter: discDiameter)
                    .frame(maxWidth: .infinity)
                diaperButton(.stool, name: "SceneStool", symbol: "circle.hexagongrid",
                             fill: SceneColor.smallStoolFill, diameter: discDiameter)
                    .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 11)
        default:
            HStack(spacing: 0) {
                SceneCircle(scene.breast == nil ? .left : .switchSide, scene: scene, diameter: diameter)
                    .frame(maxWidth: .infinity)
                SceneCircle(scene.breast == nil ? .right : .finishFeed, scene: scene, diameter: diameter)
                    .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 11)
        }
    }

    private func sleepButton(diameter: CGFloat) -> some View {
        let active = scene.sleep != nil

        return SceneButton(.sleep, scene: scene) {
            ViewThatFits(in: .horizontal) {
                if !typeSize.isAccessibilitySize {
                    Label(active ? "Завершить" : "Начать сон", systemImage: active ? "stop.fill" : "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .fixedSize()
                }
                Image(systemName: active ? "stop.fill" : "play.fill")
                    .font(.system(size: 16, weight: .semibold))
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: diameter)
            .foregroundStyle(renderingMode == .fullColor ? SceneColor.sleepInk : .primary)
            .modifier(SmallControlSurface(fullColor: renderingMode == .fullColor,
                                          fill: SceneColor.sleepFill, shape: Capsule()))
            .contentShape(Capsule())
        }
    }

    private func diaperButton(_ action: SceneAction, name: String, symbol: String, fill: Color, diameter: CGFloat)
        -> some View
    {
        let artScale: CGFloat = action == .wet ? 1.32 : 1.2

        return SceneButton(action, scene: scene) {
            ZStack {
                // The Shared drop and stool carry transparent margins around the drawn object;
                // only the full-color image scales up to the visible footprint of the button art.
                SceneArt(name, symbol: symbol, size: 26)
                    .scaleEffect(renderingMode == .fullColor ? artScale : 1)
                    .position(x: diameter * 0.43, y: diameter * 0.51)
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .bold))
                    .position(x: diameter * 0.72, y: diameter * 0.42)
            }
            .frame(width: diameter, height: diameter)
            .foregroundStyle(renderingMode == .fullColor ? SceneColor.text : .primary)
            .modifier(SmallControlSurface(fullColor: renderingMode == .fullColor, fill: fill, shape: Circle()))
            .contentShape(Circle())
        }
    }

    /// Bottle with the reminder ring; the enlarged ring bleeds into the trailing inset and keeps
    /// the stroke width of the caption slot.
    private func bottle(artSize: CGFloat, ringDiameter: CGFloat) -> some View {
        Color.clear
            .frame(width: artSize, height: artSize)
            .overlay(alignment: .trailing) {
                ZStack {
                    SceneArt("SceneBottle", symbol: "waterbottle", size: ringDiameter * 0.87)
                    if let progress = scene.summary.feedingProgress {
                        CareFeedingRing(progress: progress, diameter: ringDiameter, strokeDiameter: artSize)
                    }
                }
                .offset(x: 5)
            }
    }

    private func sleepHeading(_ title: LocalizedStringKey, awake: Bool, artSize: CGFloat) -> some View {
        let symbol = awake ? "sun.max" : "moon"

        return Group {
            if typeSize.isAccessibilitySize {
                statusSymbol(symbol, label: title)
            } else if typeSize <= .large {
                HStack(spacing: 0) {
                    heading(title)
                        .lineLimit(awake ? 1 : nil)
                        .fixedSize(horizontal: awake, vertical: false)
                        .layoutPriority(1)
                        .zIndex(1)
                    Spacer(minLength: 0)
                    Color.clear
                        .frame(width: artSize * 0.78, height: artSize * 0.82)
                        .overlay(alignment: .bottomTrailing) {
                            sleepArt(awake: awake, diameter: artSize)
                                .offset(x: 9, y: 3)
                        }
                }
            } else {
                heading(title)
                    .lineLimit(awake ? 1 : nil)
            }
        }
    }

    private func sleepArt(awake: Bool, diameter: CGFloat, scenic: Bool = false) -> some View {
        let name = awake ? "SceneSun" : "SceneMoon"
        let symbol = awake ? "sun.max" : "moon.stars"
        let width = diameter * (scenic ? 1.82 : 1.32)
        let height = diameter * 1.08
        let objectX = width * (scenic ? 0.49 : 0.61)

        return Color.clear
            .frame(width: width, height: height)
            .overlay {
                if renderingMode == .fullColor {
                    ZStack {
                        // The visible bounds of the sun and moon occupy roughly 74% and 85% of their PNG widths.
                        SceneArt(name, symbol: symbol, size: diameter / (awake ? 0.74 : 0.85))
                            .mask {
                                if awake {
                                    // The three lower rays fade out below .61 of the PNG, so the disk sinks
                                    // into the cloud bank instead of showing yellow dots behind it.
                                    LinearGradient(stops: [.init(color: .white, location: 0),
                                                           .init(color: .white, location: 0.61),
                                                           .init(color: .clear, location: 0.64)],
                                                   startPoint: .top, endPoint: .bottom)
                                } else {
                                    // The crescent keeps its full original silhouette.
                                    Color.white
                                }
                            }
                            .position(x: objectX, y: diameter * 0.5)
                        if scenic, !awake {
                            SceneArt("SceneStars", symbol: "sparkles", size: diameter * 0.45)
                                .position(x: width * 0.73, y: diameter * 0.24)
                        }
                        sleepCloud(awake: awake, diameter: diameter, centerX: width * (scenic ? 0.49 : 0.52))
                    }
                } else {
                    SceneArt(name, symbol: symbol, size: scenic ? diameter * 0.68 : diameter * 0.64)
                        .widgetAccentable()
                }
            }
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }

    /// Bank under the sun or moon: two feathered crests of the front texture's cool end, at
    /// different heights so the middle stays filled and the crescent tip stays clear.
    private func sleepCloud(awake: Bool, diameter: CGFloat, centerX: CGFloat) -> some View {
        let textureWidth = diameter * (awake ? 3.6 : 2.75)
        let boxHeight = textureWidth * 3 / 8
        // The crest tip sits at x .10 and y .67 of the box; the mirrored copy puts it at .90.
        let crest = CareCloud(name: "SceneCloudFront", width: textureWidth)
            .scaleEffect(x: -1)
            .mask {
                LinearGradient(stops: [.init(color: .clear, location: 0.02),
                                       .init(color: .white, location: 0.09),
                                       .init(color: .white, location: 0.21),
                                       .init(color: .clear, location: 0.33)],
                               startPoint: .leading, endPoint: .trailing)
            }
            .mask {
                LinearGradient(stops: [.init(color: .white, location: 0.87),
                                       .init(color: .clear, location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }

        return ZStack {
            crest
                .position(x: centerX - diameter * 0.15 + textureWidth * 0.4,
                          y: diameter * (awake ? 0.56 : 0.79) - boxHeight * 0.17)
            crest
                .scaleEffect(x: -1)
                .position(x: centerX + diameter * 0.23 - textureWidth * 0.4,
                          y: diameter * (awake ? 0.62 : 0.84) - boxHeight * 0.17)
        }
    }

    private func emptyStatus(_ title: LocalizedStringKey, symbol: String, art: String, size: CGFloat,
                             enlargedArtSize: CGFloat? = nil) -> some View
    {
        HStack(spacing: 4) {
            if typeSize.isAccessibilitySize {
                statusSymbol(symbol, label: title)
                Text("—").accessibilityHidden(true)
            } else {
                heading(title)
                if showsArt {
                    Spacer(minLength: 0)
                    if let enlargedArtSize, typeSize <= .large {
                        // Bleed the enlarged art past the caption slot instead of squeezing the heading.
                        Color.clear
                            .frame(width: size, height: size)
                            .overlay { SceneArt(art, symbol: symbol, size: enlargedArtSize) }
                    } else {
                        SceneArt(art, symbol: symbol, size: size)
                    }
                }
            }
        }
    }

    private func statusSymbol(_ symbol: String, label: LocalizedStringKey) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 19, weight: .medium))
            .accessibilityLabel(Text(label))
    }

    private func heading(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font((typeSize >= .accessibility3 ? Font.caption2 : .subheadline).weight(.semibold))
            .foregroundStyle(renderingMode == .fullColor ? SceneColor.text : .primary)
    }

    private func heading(verbatim title: String) -> some View {
        Text(verbatim: title)
            .font((typeSize >= .accessibility3 ? Font.caption2 : .subheadline).weight(.semibold))
            .foregroundStyle(renderingMode == .fullColor ? SceneColor.text : .primary)
    }

    private func note(_ text: Text) -> some View {
        text.font(.footnote.weight(.medium))
            .foregroundStyle(renderingMode == .fullColor ? SceneColor.secondary : .primary)
    }

    private func metric(_ text: Text, size: CGFloat, tint: Color) -> some View {
        text.font(.system(size: size, weight: .bold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(renderingMode == .fullColor ? tint : .primary)
    }

    /// From XXLarge the unit words in «1 ч 24 мин» no longer fit the Small column.
    private var showsCompactClocks: Bool {
        typeSize >= .xxLarge
    }

    /// Compact system hours and minutes («1:24») that keep counting without a font shrink.
    private func compactTime(_ start: Date) -> Text {
        Text(.durationOffset(to: start),
             format: Duration.TimeFormatStyle(pattern: .hourMinute(padHourToLength: 1, roundSeconds: .towardZero)))
    }

    @ViewBuilder private func sessionClock(_ start: Date, size: CGFloat? = nil, narrow: Bool = false) -> some View {
        if showsCompactClocks {
            clock(compactTime(start), size: size ?? timerSize, tint: SceneColor.text)
                .accessibilityLabel(careSessionTimer(start))
        } else {
            clock(careSessionTimer(start), size: size ?? timerSize, tint: SceneColor.text, compact: narrow)
        }
    }

    private func sleepElapsedClock(_ start: Date) -> some View {
        // Leave headroom for the next hour while the live text advances beyond this timeline entry.
        let compact = typeSize >= .xLarge || scene.entry.date.timeIntervalSince(start) >= 9.5 * 3600
        return clock(compact ? compactTime(start) : careElapsedTimer(start),
                     size: wakeDurationSize, tint: SceneColor.text, compact: compact)
            .accessibilityLabel(careElapsedTimer(start))
    }

    private func elapsedClock(_ start: Date, tint: Color) -> some View {
        clock(showsCompactClocks ? compactTime(start) : careElapsedTimer(start), size: durationSize, tint: tint)
    }

    private func clock(_ value: Text, size: CGFloat, tint: Color, compact: Bool = false) -> some View {
        // Rounded has no compressed width, so the compact clock switches to SF Pro Compressed.
        let font = compact || showsCompactClocks
            ? Font.system(size: size, weight: .bold, design: .default).width(.compressed)
            : Font.system(size: size, weight: .bold, design: .rounded)

        return CareClock(value: value, font: font)
            .foregroundStyle(renderingMode == .fullColor ? tint : .primary)
    }

    private func recordedTime(_ date: Date) -> Text {
        if calendar.isDate(date, inSameDayAs: scene.entry.date) {
            return Text("в \(date, format: .dateTime.hour().minute())")
        }

        return Text(date, format: .dateTime.day().month(.abbreviated).hour().minute())
    }
}

private struct SmallControlSurface<Outline: InsettableShape>: ViewModifier {
    let fullColor: Bool
    let fill: Color
    let shape: Outline

    func body(content: Content) -> some View {
        if fullColor {
            content.sceneControlSurface(fill: fill, shape: shape)
        } else {
            content.background { shape.strokeBorder(.primary.opacity(0.4)) }
        }
    }
}
