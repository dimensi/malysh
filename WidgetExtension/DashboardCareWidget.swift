import SwiftUI
import UIKit
import WidgetKit

struct DashboardCareWidget: View {
    private struct RecentAppearance {
        let symbol: String
        let title: String
        let detail: String?
        let color: Color
    }

    let scene: WidgetScene

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    @ScaledMetric(relativeTo: .title3) private var titleSize = 21.0
    @ScaledMetric(relativeTo: .largeTitle) private var clockSize = 22.0
    @ScaledMetric(relativeTo: .subheadline) private var labelSize = 15.0
    @ScaledMetric(relativeTo: .largeTitle) private var headerNameSize = 20.0
    @ScaledMetric(relativeTo: .largeTitle) private var headerDetailSize = 14.0

    private var fullColor: Bool {
        renderingMode == .fullColor
    }

    private var activeCount: Int {
        (scene.breast == nil ? 0 : 1) + (scene.sleep == nil ? 0 : 1)
    }

    private var today: URL {
        WidgetRoute(.today, babyID: scene.babyID).url
    }

    private var extraLarge: Bool {
        [.systemExtraLarge, .systemExtraLargePortrait].contains(family)
    }

    var body: some View {
        Group {
            if extraLarge {
                extraLargeBoard
            } else {
                largeBoard
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(fullColor ? SceneColor.text : .primary)
    }

    private var largeBoard: some View {
        GeometryReader { geometry in
            let compact = geometry.size.height < 354
            let inset = compact ? 11 : AppDesign.Spacing.actionInset
            let showIcons = !typeSize.isAccessibilitySize && geometry.size.width >= 321
            let activeGap = fullColor && activeCount == 2 ? AppDesign.Spacing.related : 0
            VStack(spacing: 0) {
                header(size: activeCount == 0 ? 50 : (compact ? 42 : AppDesign.Metrics.minimumTouch))
                if geometry.size.height >= 324, typeSize < .xxxLarge {
                    Link(destination: today) {
                        DayDialView(scene: scene)
                            .frame(maxWidth: .infinity)
                            .frame(height: compact ? 116 : 124)
                            .contentShape(Rectangle())
                    }
                    .accessibilityHint("Открыть дневник")
                    .invalidatableContent()
                    .padding(.top, compact ? 0 : 2)
                    .padding(.bottom, (compact ? 6 : AppDesign.Spacing.group) - activeGap)
                } else {
                    Spacer(minLength: 4)
                }

                if let breast = scene.breast {
                    activeRow(breast, height: compact ? 44 : 48, showIcon: showIcons)
                        .overlay(alignment: .bottom) {
                            if !fullColor, scene.sleep != nil {
                                divider
                            }
                        }
                        .padding(.bottom, activeGap)
                }
                if let sleep = scene.sleep {
                    activeRow(sleep, height: compact ? 44 : 48, showIcon: showIcons)
                }
                if activeCount == 2 {
                    diaperActions.padding(.top, AppDesign.Spacing.related)
                } else {
                    quickActions(availableWidth: geometry.size.width - inset * 2)
                        .padding(.top, activeCount == 1 && !compact ? 4 : 0)
                    Spacer(minLength: compact ? 0 : 2)
                    recentEvents(limit: 2 - activeCount)
                }
                Spacer(minLength: 0)
            }
            .padding(inset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private var extraLargeBoard: some View {
        GeometryReader { geometry in
            let horizontal: CGFloat = 18
            // Five points keep both history rows inside a 334 × 550 widget with the 44 pt header.
            let vertical: CGFloat = 5
            let portrait = typeSize.isAccessibilitySize || geometry.size.height > geometry.size.width
            let shortAccessibility = typeSize.isAccessibilitySize && geometry.size.width > geometry.size.height
            let size = CGSize(width: geometry.size.width - horizontal * 2,
                              height: geometry.size.height - vertical * 2)
            Group {
                if shortAccessibility {
                    extraLargeAccessibilityContent(inset: horizontal)
                } else if typeSize.isAccessibilitySize {
                    VStack(spacing: AppDesign.Spacing.related) {
                        extraLargeHeader
                            .padding(.horizontal, horizontal)
                        extraLargeAccessibilityContent(inset: horizontal)
                    }
                } else if portrait {
                    extraLargeStack(size: size, inset: horizontal)
                } else {
                    extraLargeColumns(size: size)
                }
            }
            .padding(.horizontal, portrait ? 0 : horizontal)
            .padding(.vertical, vertical)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private var extraLargeHeader: some View {
        Link(destination: today) {
            Group {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                        extraLargeHeaderName
                        extraLargeHeaderSecondary
                    }
                } else {
                    ViewThatFits(in: .horizontal) {
                        extraLargeHeaderRow(includeAge: true)
                        extraLargeHeaderRow(includeAge: false)
                    }
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        .accessibilityLabel(extraLargeHeaderAccessibilityLabel)
        .accessibilityAddTraits(.isHeader)
        .accessibilityHint("Открыть дневник")
        .privacySensitive()
    }

    private var extraLargeHeaderName: some View {
        Text(scene.snapshot.babyName ?? String(localized: "Малыш"))
            .font(.system(size: headerNameSize, weight: .bold, design: .rounded))
    }

    private func extraLargeHeaderAge(_ age: String) -> some View {
        Text(verbatim: age)
            .font(.system(size: headerDetailSize, weight: .medium))
            .foregroundStyle(fullColor ? SceneColor.secondary : .secondary)
    }

    private func extraLargeHeaderDate(shorter: Bool = false) -> some View {
        Group {
            if shorter {
                Text(scene.entry.date, format: .dateTime.day())
            } else {
                Text(scene.entry.date, format: .dateTime.day().month())
            }
        }
        .font(.system(size: headerDetailSize, weight: .medium))
        .foregroundStyle(fullColor ? SceneColor.secondary : .secondary)
        .monospacedDigit()
    }

    /// The single row gives the name priority: a long name drops the age before the fixed date.
    private func extraLargeHeaderRow(includeAge: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AppDesign.Spacing.group) {
            extraLargeHeaderName
            if includeAge, let age = scene.age {
                extraLargeHeaderAge(age)
            }
            Spacer(minLength: AppDesign.Spacing.group)
            extraLargeHeaderDate()
                .fixedSize()
        }
    }

    private var extraLargeHeaderSecondary: some View {
        ViewThatFits(in: .horizontal) {
            extraLargeHeaderSecondaryRow(shorterDate: false)
            extraLargeHeaderSecondaryRow(shorterDate: true)
        }
    }

    private func extraLargeHeaderSecondaryRow(shorterDate: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AppDesign.Spacing.group) {
            if let age = scene.age {
                extraLargeHeaderAge(age)
            }
            Spacer(minLength: AppDesign.Spacing.group)
            extraLargeHeaderDate(shorter: shorterDate)
                .fixedSize()
        }
    }

    /// The spoken label always keeps the age and the full date, even when the layout hides the age.
    private var extraLargeHeaderAccessibilityLabel: Text {
        let name = scene.snapshot.babyName ?? String(localized: "Малыш")
        let date = Text(scene.entry.date, format: .dateTime.day().month())
        if let age = scene.age {
            return Text("\(name), \(age), \(date)")
        }
        return Text("\(name), \(date)")
    }

    /// The «Сейчас» block keeps the full widget width, so its clouds reach the edges.
    private func extraLargeStack(size: CGSize, inset: CGFloat) -> some View {
        let gap = AppDesign.Spacing.related
        let headerHeight = AppDesign.Metrics.minimumTouch
        let actionsHeight: CGFloat = 110
        let base = size.height - headerHeight - actionsHeight - gap * 3
        let rows = extraLargeHistoryRows(space: base - 300 - gap, maximum: 2)
        let share = base - (rows > 0 ? historyHeight(rows) + gap : 0)
        let statusHeight = max(0, min(185, share * 0.5))
        let dayHeight = max(0, min(185, share - statusHeight))
        let blocks = headerHeight + statusHeight + dayHeight + actionsHeight
            + (rows > 0 ? historyHeight(rows) : 0)
        let gapCount = CGFloat(rows > 0 ? 4 : 3)
        let spacing = max(gap, (size.height - blocks) / gapCount)

        return VStack(spacing: spacing) {
            extraLargeHeader
                .padding(.horizontal, inset)
            CurrentCareWidget(scene: scene, dashboard: true)
                .frame(height: statusHeight)
            DayDialView(scene: scene, dashboard: true)
                .frame(height: dayHeight)
                .padding(.horizontal, inset)
            if rows > 0 {
                recentEvents(limit: rows, wetTitle: String(localized: "Мокрый подгузник"))
                    .padding(.horizontal, inset)
            }
            DashboardActions(scene: scene)
                .frame(height: actionsHeight)
                .padding(.horizontal, inset)
        }
    }

    /// An accessibility extra-large widget keeps one column without history: the
    /// status takes two fifths of the space above the actions. The short wide layout
    /// omits the header; the tall layout places it above this content.
    private func extraLargeAccessibilityContent(inset: CGFloat) -> some View {
        let gap = AppDesign.Spacing.related

        return VStack(spacing: gap) {
            GeometryReader { board in
                let available = board.size.height - gap
                VStack(spacing: gap) {
                    CurrentCareWidget(scene: scene, dashboard: true)
                        .frame(height: available * 2 / 5)
                    Link(destination: today) {
                        DayDialView(scene: scene, dashboard: true)
                            .contentShape(Rectangle())
                    }
                    .accessibilityHint("Открыть дневник")
                    .invalidatableContent()
                    .padding(.horizontal, inset)
                }
            }
            DashboardActions(scene: scene)
                .padding(.horizontal, inset)
        }
    }

    private func extraLargeColumns(size: CGSize) -> some View {
        let gap = AppDesign.Spacing.group
        let actionsHeight: CGFloat = 110
        let baseHeight = size.height - AppDesign.Metrics.minimumTouch - gap
        let rows = extraLargeHistoryRows(space: baseHeight - 160 - gap, maximum: 2)
        let statusHeight = max(0, min(190, baseHeight - actionsHeight - gap))

        return VStack(spacing: gap) {
            extraLargeHeader
            HStack(alignment: .top, spacing: gap) {
                VStack(spacing: gap) {
                    DayDialView(scene: scene, dashboard: true)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if rows > 0 {
                        recentEvents(limit: rows, wetTitle: String(localized: "Мокрый подгузник"))
                    }
                }
                .frame(maxWidth: .infinity)

                VStack(spacing: gap) {
                    CurrentCareWidget(scene: scene, dashboard: true)
                        .frame(height: statusHeight)
                    DashboardActions(scene: scene)
                        .frame(height: actionsHeight)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
    }

    private func extraLargeHistoryRows(space: CGFloat, maximum: Int) -> Int {
        guard !typeSize.isAccessibilitySize else { return 0 }
        let count = min(maximum, scene.summary.recentEvents.count)
        if count >= 2, historyHeight(2) <= space {
            return 2
        }
        return count >= 1 && historyHeight(1) <= space ? 1 : 0
    }

    private func historyHeight(_ rows: Int) -> CGFloat {
        rows <= 1 ? AppDesign.Metrics.minimumTouch : CGFloat(rows) * 34 + 1
    }

    private func header(size: CGFloat) -> some View {
        let idle = activeCount == 0
        let inlineAge = idle && !typeSize.isAccessibilitySize ? scene.age : nil
        let name = Text(scene.snapshot.babyName ?? String(localized: "Малыш"))
            .font(.system(size: titleSize, weight: .bold, design: .rounded))
            .accessibilityAddTraits(.isHeader)

        return Link(destination: today) {
            HStack(spacing: AppDesign.Spacing.cardContent) {
                if !typeSize.isAccessibilitySize {
                    avatar(size: size)
                        .accessibilityHidden(true)
                }
                Group {
                    if let inlineAge {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline, spacing: AppDesign.Spacing.group) {
                                name.fixedSize()
                                Spacer(minLength: 0)
                                headerAge(inlineAge).fixedSize()
                            }
                            VStack(alignment: .leading, spacing: 1) {
                                name
                                headerAge(inlineAge)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 1) {
                            name
                            if let age = scene.age, idle || !typeSize.isAccessibilitySize {
                                headerAge(age)
                            }
                        }
                    }
                }
                .lineLimit(1)
                .accessibilityElement(children: .combine)
                if inlineAge == nil {
                    Spacer(minLength: 0)
                }
            }
            .padding(.vertical, max(0, (AppDesign.Metrics.minimumTouch - size) / 2))
            .frame(minHeight: AppDesign.Metrics.minimumTouch)
            .contentShape(Rectangle())
        }
        .accessibilityHint("Открыть дневник")
        .privacySensitive()
    }

    private func headerAge(_ age: String) -> some View {
        Text(verbatim: age)
            .font(.footnote.weight(.medium))
            .foregroundStyle(fullColor ? SceneColor.secondary : .secondary)
    }

    private func avatar(size: CGFloat) -> some View {
        Group {
            if let data = scene.snapshot.avatarJPEG, let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .widgetAccentedRenderingMode(.desaturated)
                    .scaledToFill()
            } else {
                Image("BabyBear")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .padding(3)
                    .background(fullColor ? SceneColor.switchFill : .primary.opacity(0.16))
            }
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
        .overlay {
            if fullColor {
                Circle().strokeBorder(SceneColor.tick, lineWidth: 1)
            }
        }
    }

    private func activeRow(_ event: WidgetActiveEvent, height: CGFloat, showIcon: Bool) -> some View {
        let feeding = event.kind == .breast
        let title = feeding
            ? (event.side == .left ? String(localized: "Левая") : String(localized: "Правая"))
            : String(localized: "Спит")
        let spokenTitle = feeding
            ? (event.side == .left
                ? String(localized: "Кормление, левая грудь")
                : String(localized: "Кормление, правая грудь"))
            : String(localized: "Спит")
        let clock = WidgetSceneTimer(start: event.start, size: clockSize, label: spokenTitle)
        return HStack(spacing: AppDesign.Spacing.related) {
            Group {
                if typeSize.isAccessibilitySize {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            activeMark(feeding: feeding, side: event.side)
                            clock
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            activeMark(feeding: feeding, side: event.side)
                            clock
                        }
                    }
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: AppDesign.Spacing.related) {
                            HStack(spacing: AppDesign.Spacing.related) {
                                if showIcon {
                                    SceneArt(feeding ? "SceneHeart" : "SceneMoonMini",
                                             symbol: feeding ? "heart" : "moon.stars", size: 28)
                                }
                                Text(verbatim: title)
                                    .font(.system(size: labelSize, weight: .semibold))
                            }
                            .lineLimit(1)
                            .fixedSize()
                            .frame(minWidth: showIcon ? 86 : 0, alignment: .leading)
                            .accessibilityHidden(true)
                            clock
                        }
                        VStack(alignment: .leading, spacing: 0) {
                            Text(verbatim: title)
                                .font(.subheadline.weight(.semibold))
                                .accessibilityHidden(true)
                            clock
                        }
                        .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .invalidatableContent()

            // The visible circles already leave 8 pt between marks on adjacent 44 pt targets.
            HStack(spacing: 0) {
                if feeding {
                    SceneCircle(.switchSide, scene: scene, diameter: 36)
                }
                SceneCircle(feeding ? .finishFeed : .sleep, scene: scene, diameter: 36)
            }
        }
        .padding(.horizontal, fullColor && !typeSize.isAccessibilitySize ? 2 : 0)
        .frame(minHeight: height)
        .background {
            if fullColor {
                Color.clear.sceneControlSurface(
                    fill: (feeding ? SceneColor.feeding : SceneColor.sleep).opacity(0.10),
                    shape: RoundedRectangle(cornerRadius: AppDesign.Radius.card)
                )
            }
        }
    }

    /// At accessibility sizes the side word gives way to its icon and letter so the clock keeps the width.
    private func activeMark(feeding: Bool, side: BreastSide) -> some View {
        HStack(spacing: 4) {
            Image(systemName: feeding ? "heart" : "moon.stars")
            if feeding {
                Text(verbatim: side == .left ? String(localized: "Л") : String(localized: "П"))
            }
        }
        .font(.system(size: 19, weight: .semibold))
        .fixedSize()
        .accessibilityHidden(true)
    }

    private func quickActions(availableWidth: CGFloat) -> some View {
        let width = (availableWidth - 8 * CGFloat(3 - activeCount)) / CGFloat(4 - activeCount)
        return HStack(spacing: 8) {
            if scene.breast == nil {
                quickAction(.feed, art: "SceneBottleMini", symbol: "waterbottle", width: width)
            }
            quickAction(.wet, art: "SceneDiaper", symbol: "drop", width: width)
            quickAction(.stool, art: "SceneStool", symbol: "circle.hexagongrid", width: width)
            if scene.sleep == nil {
                quickAction(.sleep, art: "SceneMoonMini", symbol: "moon.stars", width: width)
            }
        }
    }

    private func quickAction(_ action: SceneAction, art: String, symbol: String, width: CGFloat) -> some View {
        SceneButton(action, scene: scene) {
            HStack(spacing: 4) {
                if typeSize.isAccessibilitySize {
                    Image(systemName: symbol)
                        .font(.system(size: 24, weight: .semibold))
                        .widgetAccentable()
                } else {
                    SceneArt(art, symbol: symbol, size: min(42, width - 24))
                }
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(fullColor ? SceneColor.plusInk : .primary)
                    .frame(width: 20, height: 20)
                    .background {
                        if fullColor {
                            Circle().fill(SceneColor.plusFill)
                        } else {
                            Circle().strokeBorder(.primary.opacity(0.45))
                        }
                    }
            }
            .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
    }

    private var diaperActions: some View {
        HStack(spacing: AppDesign.Spacing.group) {
            diaperAction(.wet, title: String(localized: "Мокрый"), symbol: "drop", fill: SceneColor.wetFill,
                         ink: SceneColor.wet)
            diaperAction(.stool, title: String(localized: "Стул"), symbol: "circle.hexagongrid",
                         fill: SceneColor.stoolFill, ink: SceneColor.stool)
        }
    }

    private func diaperAction(_ action: SceneAction, title: String, symbol: String, fill: Color,
                              ink: Color) -> some View
    {
        SceneButton(action, scene: scene) {
            HStack(spacing: 6) {
                if typeSize.isAccessibilitySize {
                    Image(systemName: symbol)
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(fullColor ? ink : .primary)
                        .widgetAccentable()
                } else {
                    Image(systemName: "plus")
                        .foregroundStyle(fullColor ? ink : .primary)
                    Text(verbatim: title)
                }
            }
            .font(.subheadline.weight(.semibold))
            .frame(minWidth: AppDesign.Metrics.minimumTouch, maxWidth: .infinity,
                   minHeight: AppDesign.Metrics.minimumTouch)
            .background {
                if fullColor {
                    Color.clear.sceneControlSurface(fill: fill, shape: Capsule())
                } else {
                    Capsule().strokeBorder(.primary.opacity(0.45))
                }
            }
            .contentShape(Capsule())
        }
    }

    private func recentEvents(limit: Int, wetTitle: String = String(localized: "Мокрый")) -> some View {
        let events = scene.summary.recentEvents.prefix(limit)
        return Link(destination: WidgetRoute(.history, babyID: scene.babyID).url) {
            VStack(spacing: 0) {
                divider
                if typeSize >= .xxxLarge || events.isEmpty {
                    Text(typeSize >= .xxxLarge ? "История" : "Событий ещё нет")
                        .font(.footnote)
                        .foregroundStyle(fullColor ? SceneColor.secondary : .secondary)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                } else {
                    ForEach(events) { event in
                        recentRow(event, height: events.count == 1 ? 44 : 34, wetTitle: wetTitle)
                        divider
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .accessibilityHint("Открыть историю")
        .invalidatableContent()
    }

    private func recentRow(_ event: WidgetSnapshotEvent, height: CGFloat, wetTitle: String) -> some View {
        let appearance = recentAppearance(event, wetTitle: wetTitle)
        let date = Calendar.current.isDate(event.start, inSameDayAs: scene.entry.date)
            ? event.start.formatted(date: .omitted, time: .shortened)
            : event.start.formatted(.dateTime.day().month(.twoDigits))

        return HStack(spacing: 6) {
            Image(systemName: appearance.symbol)
                .foregroundStyle(fullColor ? appearance.color : .primary)
                .frame(width: 18)
                .widgetAccentable()
                .accessibilityHidden(true)
            Text(verbatim: appearance.title)
            if let detail = appearance.detail {
                Text(verbatim: detail)
                    .foregroundStyle(fullColor ? SceneColor.secondary : .secondary)
            }
            Spacer(minLength: 4)
            Text(verbatim: date)
                .foregroundStyle(fullColor ? SceneColor.secondary : .secondary)
                .monospacedDigit()
                .fixedSize()
        }
        .font(.footnote)
        .lineLimit(1)
        .frame(minHeight: height)
        .accessibilityElement(children: .combine)
    }

    private func recentAppearance(_ event: WidgetSnapshotEvent, wetTitle: String) -> RecentAppearance {
        switch event.kind {
        case .bottle:
            return RecentAppearance(symbol: "waterbottle", title: String(localized: "Кормление"),
                                    detail: String(localized: "\(event.volumeML) мл"),
                                    color: SceneColor.feeding)
        case .breast:
            return RecentAppearance(symbol: "heart", title: String(localized: "Кормление"),
                                    detail: event.side.map {
                                        $0 == .left ? String(localized: "С левой") : String(localized: "С правой")
                                    },
                                    color: SceneColor.feeding)
        case .diaper:
            let diaperTitle: String = switch event.diaperType {
            case .wet: wetTitle
            case .dirty: String(localized: "Стул")
            case .mixed: String(localized: "Смешанный")
            }
            return RecentAppearance(
                symbol: event.diaperType == .dirty ? "circle.hexagongrid" : "drop",
                title: diaperTitle,
                detail: nil,
                color: event.diaperType == .dirty ? SceneColor.stool : SceneColor.wet
            )
        case .sleep:
            return RecentAppearance(symbol: "moon.stars", title: String(localized: "Сон"), detail: nil,
                                    color: SceneColor.sleep)
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(fullColor ? SceneColor.divider : .primary.opacity(0.24))
            .frame(height: 0.5)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}
