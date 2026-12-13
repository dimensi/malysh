import SwiftUI
import WidgetKit

struct QuickCareWidget: View {
    let scene: WidgetScene

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.widgetRenderingMode) private var renderingMode
    @ScaledMetric(relativeTo: .callout) private var valueSize = 16.0
    @ScaledMetric(relativeTo: .subheadline) private var sideSize = 15.0
    // Both live clocks share one ramp in columns and condensed; the breast clock keeps a slightly larger base.
    @ScaledMetric(relativeTo: .largeTitle) private var breastTimerSize = 18.0
    @ScaledMetric(relativeTo: .largeTitle) private var sleepTimerSize = 16.0

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height
            let compact = height < 158
            if width < 321 || typeSize >= .xxLarge {
                condensed
                    .padding(.horizontal, 11)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                columns(width: width, compact: compact)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .foregroundStyle(renderingMode == .fullColor ? SceneColor.text : .primary)
    }

    private func columns(width: CGFloat, compact: Bool) -> some View {
        let hasBreast = scene.breast != nil
        let inset: CGFloat = hasBreast || compact ? 11 : 16
        let inner = width - inset * 2
        let breastWidth = hasBreast ? 101 + (width - 321) * 5 / 17 : inner / 4
        let sleepWidth = hasBreast ? 78 + (width - 321) * 4 / 17 : inner / 4
        let diaperWidth = (inner - breastWidth - sleepWidth) / 2
        let artSize: CGFloat = compact ? 42 : 46

        return HStack(spacing: 0) {
            Group {
                if let breast = scene.breast {
                    VStack(spacing: 5) {
                        breastHeading(breast)
                            .frame(height: artSize, alignment: .bottom)
                            .accessibilityHidden(true)
                        WidgetSceneTimer(start: breast.start, size: breastTimerSize,
                                         label: breastLabel(breast), alignment: .center)
                            .frame(minHeight: 28)
                        breastControls()
                    }
                } else {
                    column(("SceneBottleMini", "waterbottle"), action: .feed, artSize: artSize) {
                        lastTime(scene.summary.lastFeeding?.end, label: "Последнее кормление")
                    }
                }
            }
            .frame(width: breastWidth)
            .overlay(alignment: .trailing) { divider }

            column(("SceneDiaper", "drop"), action: .wet, artSize: artSize) {
                lastTime(scene.summary.lastWetDiaper?.start, label: "Последний мокрый подгузник")
            }
            .frame(width: diaperWidth)
            .overlay(alignment: .trailing) { divider }

            column(("SceneStool", "circle.hexagongrid"), action: .stool, artSize: artSize) {
                lastTime(scene.summary.lastStool?.start, label: "Последний стул")
            }
            .frame(width: diaperWidth)
            .overlay(alignment: .trailing) { divider }

            column(("SceneMoonMini", "moon.stars"), action: .sleep, artSize: artSize) {
                if let sleep = scene.sleep {
                    WidgetSceneTimer(start: sleep.start, size: sleepTimerSize, label: "Спит",
                                     alignment: .center, fontWidth: .condensed)
                } else {
                    lastTime(scene.summary.lastSleep?.end, label: "Последний сон закончился")
                }
            }
            .frame(width: sleepWidth)
        }
        .padding(.horizontal, inset)
    }

    private func column(
        _ art: (name: String, symbol: String), action: SceneAction, artSize: CGFloat,
        @ViewBuilder value: () -> some View
    ) -> some View {
        VStack(spacing: 5) {
            SceneArt(art.name, symbol: art.symbol, size: artSize)
                .accessibilityHidden(true)
            value()
                .frame(minHeight: 28)
            SceneCircle(action, scene: scene)
        }
    }

    private var condensed: some View {
        VStack(spacing: 8) {
            if let breast = scene.breast {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        breastHeading(breast)
                            .accessibilityHidden(true)
                        WidgetSceneTimer(start: breast.start, size: breastTimerSize, label: breastLabel(breast))
                    }
                    Spacer(minLength: 0)
                    breastControls()
                }
                HStack(spacing: 8) {
                    compactWet
                    compactStool
                    compactSleep
                }
            } else {
                HStack(spacing: 8) {
                    compactAction(.feed, symbol: "waterbottle")
                    compactWet
                }
                HStack(spacing: 8) {
                    compactStool
                    compactSleep
                }
            }
        }
    }

    @ViewBuilder private var compactSleep: some View {
        if let sleep = scene.sleep {
            HStack(spacing: 4) {
                WidgetSceneTimer(start: sleep.start, size: sleepTimerSize, label: "Спит",
                                 alignment: .center, fontWidth: .condensed)
                SceneCircle(.sleep, scene: scene)
            }
            .layoutPriority(1)
        } else {
            compactAction(.sleep, symbol: "moon.stars")
        }
    }

    private var compactWet: some View {
        compactAction(.wet, symbol: "drop", title: "Мокрый", art: "SceneDrop")
    }

    private var compactStool: some View {
        compactAction(.stool, symbol: "circle.hexagongrid", title: "Стул", art: "SceneStool")
    }

    private func compactAction(_ action: SceneAction, symbol: String, title: LocalizedStringKey? = nil,
                               art: String? = nil) -> some View
    {
        SceneButton(action, scene: scene) {
            ViewThatFits(in: .horizontal) {
                if let title {
                    Text(title)
                        .font(.system(size: sideSize, weight: .semibold))
                        .fixedSize()
                        .padding(.horizontal, 8)
                }
                if let art, renderingMode == .fullColor {
                    SceneArt(art, symbol: symbol, size: 28)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: 24, weight: .semibold))
                        .widgetAccentable()
                }
            }
            .accessibilityHidden(true)
            .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
            .background {
                Capsule().strokeBorder(.primary.opacity(0.24))
            }
            .contentShape(Capsule())
        }
    }

    private func breastHeading(_ event: WidgetActiveEvent) -> some View {
        HStack(spacing: 4) {
            if !typeSize.isAccessibilitySize {
                SceneArt("SceneHeart", symbol: "heart", size: 25)
                    .accessibilityHidden(true)
            }
            Text(event.side == .left ? "Левая" : "Правая")
                .font(.system(size: sideSize, weight: .semibold))
                .lineLimit(1)
        }
        .invalidatableContent()
    }

    private func breastControls() -> some View {
        HStack(spacing: 8) {
            SceneCircle(.switchSide, scene: scene)
            SceneCircle(.finishFeed, scene: scene)
        }
    }

    private func breastLabel(_ event: WidgetActiveEvent) -> String {
        event.side == .left ? "Кормление, левая грудь" : "Кормление, правая грудь"
    }

    private func lastTime(_ date: Date?, label: String) -> some View {
        Group {
            if let date {
                Text(date, format: Calendar.current.isDate(date, inSameDayAs: scene.entry.date)
                    ? .dateTime.hour().minute() : .dateTime.day().month(.twoDigits))
                    .accessibilityValue(Text(date, format: .dateTime.day().month().hour().minute()))
            } else {
                Text("—").accessibilityValue("Нет записей")
            }
        }
        .font(.system(size: valueSize, weight: .semibold, design: .rounded))
        .monospacedDigit()
        .lineLimit(1)
        .accessibilityLabel(Text(verbatim: label))
        .invalidatableContent()
    }

    private var divider: some View {
        Rectangle()
            .fill(renderingMode == .fullColor ? SceneColor.divider : .primary.opacity(0.24))
            .frame(width: 0.5)
            .padding(.vertical, 2)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}

struct DashboardActions: View {
    private static let artSize: CGFloat = 34
    private static let diameter: CGFloat = 44
    private static let gap: CGFloat = 8

    let scene: WidgetScene

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.widgetRenderingMode) private var renderingMode
    @ScaledMetric(relativeTo: .largeTitle) private var captionSize = 12.5

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                columns(captions: false)
            } else {
                // Captions never truncate: when the row can't keep its words, it drops them as a whole.
                ViewThatFits(in: [.horizontal, .vertical]) {
                    columns(captions: true)
                    columns(captions: false)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .foregroundStyle(renderingMode == .fullColor ? SceneColor.text : .primary)
    }

    private func columns(captions: Bool) -> some View {
        HStack(spacing: Self.gap) {
            if let breast = scene.breast {
                column("SceneHeart", symbol: "heart",
                       caption: breast.side == .left ? "Левая" : "Правая", captions: captions)
                {
                    if breast.pending != true {
                        SceneCircle(.switchSide, scene: scene, diameter: Self.diameter)
                    }
                    SceneCircle(.finishFeed, scene: scene, diameter: Self.diameter)
                }
                .layoutPriority(1)
            } else {
                column("SceneBottleMini", symbol: "waterbottle", caption: "Кормление", captions: captions) {
                    SceneCircle(.feed, scene: scene, diameter: Self.diameter)
                }
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
            }

            column("SceneDiaper", symbol: "drop", caption: "Мокрый", captions: captions) {
                SceneCircle(.wet, scene: scene, diameter: Self.diameter)
            }
            .frame(maxWidth: .infinity)

            column("SceneStool", symbol: "circle.hexagongrid", caption: "Стул", captions: captions) {
                SceneCircle(.stool, scene: scene, diameter: Self.diameter)
            }
            .frame(maxWidth: .infinity)

            column("SceneMoonMini", symbol: "moon.stars", caption: "Сон", captions: captions) {
                SceneCircle(.sleep, scene: scene, diameter: Self.diameter)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func column(_ art: String, symbol: String, caption: String, captions: Bool,
                        @ViewBuilder controls: () -> some View) -> some View
    {
        VStack(spacing: 6) {
            SceneArt(art, symbol: symbol, size: Self.artSize)
            if captions {
                Text(verbatim: caption)
                    .font(.system(size: captionSize, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize()
                    .accessibilityHidden(true)
            }
            HStack(spacing: Self.gap) {
                controls()
            }
            .frame(minHeight: AppDesign.Metrics.minimumTouch)
        }
    }
}

struct WidgetSceneTimer: View {
    let start: Date
    let size: CGFloat
    let label: String
    var alignment: TextAlignment = .leading
    var fontWidth: Font.Width = .standard

    var body: some View {
        Text(verbatim: "88:88:88")
            .hidden()
            .accessibilityHidden(true)
            .overlay {
                Text(start, style: .timer)
                    .multilineTextAlignment(alignment)
                    .accessibilityLabel(Text(verbatim: label))
                    .accessibilityValue(Text(start, style: .timer))
                    .invalidatableContent()
            }
            .font(font)
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }

    /// Rounded has no narrower widths, so a condensed clock uses SF Pro, as in the other widgets.
    private var font: Font {
        let base = Font.system(size: size, weight: .bold,
                               design: fontWidth == .standard ? .rounded : .default)
        return fontWidth == .standard ? base : base.width(fontWidth)
    }
}
