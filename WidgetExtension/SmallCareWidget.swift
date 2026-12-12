import SwiftUI
import WidgetKit

struct SmallCareWidget: View {
    let scene: WidgetScene

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.calendar) private var calendar
    @ScaledMetric(relativeTo: .title) private var timerSize = 25.0
    @ScaledMetric(relativeTo: .title2) private var durationSize = 22.0
    @ScaledMetric(relativeTo: .title) private var countSize = 34.0

    private var showsArt: Bool {
        typeSize <= .xLarge
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let diameter: CGFloat = size.height >= 158 ? 48 : 44
            let inset: CGFloat = size.width >= 158 ? 14 : 11

            ZStack(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 6) {
                    status(artSize: min(36, size.height * 0.22))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        .padding(.horizontal, inset)
                        .accessibilityElement(children: .combine)
                        .invalidatableContent()
                    actions(diameter: diameter)
                }
                .padding(.vertical, 11)
                .padding(.top, 3)
            }
            .frame(width: size.width, height: size.height)
            .clipped()
        }
    }

    private func status(artSize: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            switch scene.surface {
            case .sleep:
                sleepStatus(artSize: artSize)
            case .diaper:
                diaperStatus(artSize: artSize)
            default:
                feedingStatus(artSize: artSize)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func feedingStatus(artSize: CGFloat) -> some View {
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
                    if showsArt {
                        bottle(size: artSize)
                    }
                }
            }
            elapsedClock(last.end, tint: SceneColor.feeding)
                .accessibilityLabel(Text("После кормления: \(careElapsedTimer(last.end)), \(recordedTime(last.end))"))
        } else {
            emptyStatus("Нет кормлений", symbol: "waterbottle", art: "SceneBottle", size: artSize)
        }
    }

    @ViewBuilder private func sleepStatus(artSize: CGFloat) -> some View {
        if let sleep = scene.sleep {
            sleepHeading("Спит", awake: false, artSize: artSize)
            sessionClock(sleep.start)
        } else if let last = scene.summary.lastSleep {
            sleepHeading("Бодрствует", awake: true, artSize: artSize)
            elapsedClock(last.end, tint: SceneColor.text)
                .accessibilityLabel(careElapsedTimer(last.end))
        } else {
            emptyStatus("Сон не записан", symbol: "moon", art: "SceneMoon", size: artSize)
        }
    }

    private func diaperStatus(artSize: CGFloat) -> some View {
        let count = scene.summary.wetDiapers
        let singular = count % 10 == 1 && count % 100 != 11

        return VStack(alignment: .leading, spacing: 2) {
            ViewThatFits(in: .horizontal) {
                if showsArt, count < 10 {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        diaperCount(count, singular: singular)
                        SceneArt("SceneDiaper", symbol: "drop", size: artSize)
                            .padding(.leading, 4)
                    }
                    .fixedSize()
                }
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    diaperCount(count, singular: singular)
                }
                .fixedSize()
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

    @ViewBuilder private func diaperCount(_ count: Int, singular: Bool) -> some View {
        metric(Text("\(count)"), size: countSize, tint: SceneColor.wet)
        if typeSize.isAccessibilitySize {
            statusSymbol("drop", label: "Мокрые подгузники")
        } else {
            heading(singular ? "мокрый" : "мокрых").fixedSize()
        }
    }

    @ViewBuilder private func actions(diameter: CGFloat) -> some View {
        switch scene.surface {
        case .sleep:
            sleepButton(diameter: diameter)
                .padding(.horizontal, 11)
        case .diaper:
            HStack(spacing: 0) {
                diaperButton(.wet, name: "SceneDrop", symbol: "drop", fill: SceneColor.wetFill, diameter: diameter)
                    .frame(maxWidth: .infinity)
                diaperButton(.stool, name: "SceneStool", symbol: "circle.hexagongrid", fill: SceneColor.stoolFill,
                             diameter: diameter)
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
            .background {
                if renderingMode == .fullColor {
                    Capsule().fill(SceneColor.sleepFill)
                } else {
                    Capsule().strokeBorder(.primary.opacity(0.4))
                }
            }
            .contentShape(Capsule())
        }
    }

    private func diaperButton(_ action: SceneAction, name: String, symbol: String, fill: Color, diameter: CGFloat)
        -> some View
    {
        SceneButton(action, scene: scene) {
            HStack(alignment: .center, spacing: 0) {
                SceneArt(name, symbol: symbol, size: 24)
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
            }
            .frame(width: diameter, height: diameter)
            .foregroundStyle(renderingMode == .fullColor ? SceneColor.text : .primary)
            .background {
                if renderingMode == .fullColor {
                    Circle().fill(fill)
                } else {
                    Circle().strokeBorder(.primary.opacity(0.4))
                }
            }
            .contentShape(Circle())
        }
    }

    private func bottle(size: CGFloat) -> some View {
        ZStack {
            SceneArt("SceneBottle", symbol: "waterbottle", size: size * 0.87)
            if let progress = scene.summary.feedingProgress {
                CareFeedingRing(progress: progress, diameter: size)
            }
        }
        .frame(width: size, height: size)
    }

    private func sleepHeading(_ title: LocalizedStringKey, awake: Bool, artSize: CGFloat) -> some View {
        let symbol = awake ? "sun.max" : "moon"

        return HStack(spacing: 4) {
            if typeSize.isAccessibilitySize {
                statusSymbol(symbol, label: title)
            } else {
                heading(title).fixedSize(horizontal: true, vertical: false)
                if showsArt {
                    Spacer(minLength: 0)
                    ZStack {
                        SceneArt(awake ? "SceneSun" : "SceneMoon", symbol: symbol, size: awake ? artSize - 5 : artSize)
                        if renderingMode == .fullColor, !awake {
                            let width = artSize * 5
                            CareCloud(name: "SceneCloudFront", width: width)
                                .position(x: artSize * 0.52 - width * 0.36, y: artSize * 0.94 - width * 3 / 16)
                                .mask {
                                    RadialGradient(colors: [.white, .clear], center: .bottom,
                                                   startRadius: 2, endRadius: artSize * 0.42)
                                }
                                .accessibilityHidden(true)
                        }
                    }
                    .frame(width: awake ? artSize - 5 : artSize, height: artSize)
                }
            }
        }
    }

    private func emptyStatus(_ title: LocalizedStringKey, symbol: String, art: String, size: CGFloat) -> some View {
        HStack(spacing: 4) {
            if typeSize.isAccessibilitySize {
                statusSymbol(symbol, label: title)
                Text("—").accessibilityHidden(true)
            } else {
                heading(title)
                if showsArt {
                    Spacer(minLength: 0)
                    SceneArt(art, symbol: symbol, size: size)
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

    @ViewBuilder private func sessionClock(_ start: Date) -> some View {
        if showsCompactClocks {
            clock(compactTime(start), size: timerSize, tint: SceneColor.text)
                .accessibilityLabel(careSessionTimer(start))
        } else {
            clock(careSessionTimer(start), size: timerSize, tint: SceneColor.text)
        }
    }

    private func elapsedClock(_ start: Date, tint: Color) -> some View {
        clock(showsCompactClocks ? compactTime(start) : careElapsedTimer(start), size: durationSize, tint: tint)
    }

    private func clock(_ value: Text, size: CGFloat, tint: Color) -> some View {
        // Rounded has no compressed width, so the compact clock switches to SF Pro Compressed.
        let font = showsCompactClocks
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
