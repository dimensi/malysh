import SwiftUI

struct ExperienceColumns {
    let width: CGFloat
    let progress: CGFloat

    init(width: CGFloat, time: Double, reduced: Bool) {
        self.width = width
        progress = reduced ? (time >= 6.55 ? 1 : 0) : Motion.smooth(6.55, 7.53, time)
    }

    var paneWidth: CGFloat {
        width / 2 - 36
    }

    var heroX: CGFloat {
        width / 4 + 6
    }

    var resultsX: CGFloat {
        width / 2 + (width / 2 - heroX) * progress
    }

    var resultsWidth: CGFloat {
        490 + (min(490, paneWidth) - 490) * progress
    }

    func awardLift(height: CGFloat, rowsHeight: CGFloat, dayClearance: CGFloat) -> CGFloat {
        max(0, (height - rowsHeight - dayClearance - 55) / 2) * progress
    }
}

struct ExperienceAwardBounds: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? {
        nil
    }

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct ExperienceStage<Backdrop: View>: View {
    let payload: MilestoneCelebrationPayload
    let time: Double
    let seed: UInt64
    let intensity: Double
    let reduceMotion: Bool
    let effect: CelebrationEffect?
    let assets: CelebrationAssets
    private let contentWidth: CGFloat?
    private let columns: ExperienceColumns?
    private let backdrop: (CGFloat, CGPoint?) -> Backdrop

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var iconSize = 36
    @ScaledMetric(relativeTo: .title) private var numberSize = 26
    @ScaledMetric(relativeTo: .title3) private var unitSize = 18
    @ScaledMetric(relativeTo: .title) private var daySize = 28
    @ScaledMetric(relativeTo: .subheadline) private var captionClearance = 11.0
    @ScaledMetric(relativeTo: .title) private var dayLabelClearance = 18.0
    private let cardSpacing: CGFloat = 4
    private let cardVerticalInset: CGFloat = 4

    init(
        payload: MilestoneCelebrationPayload, time: Double, seed: UInt64, intensity: Double,
        reduceMotion: Bool, effect: CelebrationEffect?, assets: CelebrationAssets,
        contentWidth: CGFloat? = nil, columns: ExperienceColumns? = nil,
        @ViewBuilder backdrop: @escaping (CGFloat, CGPoint?) -> Backdrop = { _, _ in EmptyView() }
    ) {
        self.payload = payload
        self.time = time
        self.seed = seed
        self.intensity = intensity
        self.reduceMotion = reduceMotion
        self.effect = effect
        self.assets = assets
        self.contentWidth = contentWidth
        self.columns = columns
        self.backdrop = backdrop
    }

    private var quiet: Bool {
        reduceMotion || systemReduceMotion
    }

    private var visibleItems: [ExperienceItem] {
        ExperienceItem.allCases.filter { $0.value(in: ExperienceValues(payload.totals)) > 0 }
    }

    nonisolated static func particleCount(
        payload: MilestoneCelebrationPayload, time: Double, seed: UInt64, intensity: Double, effect: CelebrationEffect?
    ) -> Int where Backdrop == EmptyView {
        ExperienceEnergy(payload: payload, time: time, seed: seed, intensity: intensity, effect: effect).particleCount
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            if effect != nil {
                track()
            } else if typeSize.isAccessibilitySize {
                ZStack {
                    backdrop(size.height * 0.45, nil)
                    accessibleLayout(size: size)
                }
            } else {
                let lift = Motion.smooth(6.65, 7.18, time)
                let centerY = trackY(in: size)
                let resultsX = columns?.resultsX ?? size.width / 2
                let width = columns?.resultsWidth ?? min((contentWidth ?? size.width) * 0.88, 490)
                let caption = periodCaption == nil ? 0 : captionClearance
                let dayClearance = max(45, size.height * 0.09) + caption
                let awardLift = columns?.awardLift(height: size.height, rowsHeight: layoutOffset,
                                                   dayClearance: dayClearance) ?? 0
                let shiftY = (columns.map { (size.height - layoutOffset - 27 - centerY) * $0.progress } ?? 0)
                    - awardLift
                let cardsTop = centerY + shiftY + 25 - lift * 8
                let dayY = centerY - dayClearance + shiftY
                let heroHeight = dayY - dayLabelClearance - caption
                let origin = columns.map { _ in CGPoint(x: size.width / 2, y: centerY) }
                let keepsake = columns.map { _ in CGPoint(x: resultsX, y: centerY + shiftY - 9) }
                ZStack(alignment: .top) {
                    backdrop(heroHeight, origin)
                    track(keepsake: keepsake, keepsakeWidth: width)
                    dayLabel
                        .frame(width: width)
                        .position(x: resultsX, y: dayY)
                    ScrollView {
                        cards
                            .padding(.horizontal, columns == nil ? 1 : 0)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(width: width, height: size.height - cardsTop)
                    .position(x: resultsX, y: (cardsTop + size.height) / 2)
                    if columns != nil {
                        let footerTop = size.height - awardLift
                        let headerBottom = heroHeight - 12
                        Color.clear
                            .frame(width: width, height: footerTop - headerBottom)
                            .anchorPreference(key: ExperienceAwardBounds.self, value: .bounds) { $0 }
                            .position(x: resultsX, y: (footerTop + headerBottom) / 2)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            }
        }
        .foregroundStyle(.white)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(effect == nil ? accessibilitySummary : "")
        .accessibilityHidden(effect != nil)
    }

    private func track(keepsake: CGPoint? = nil, keepsakeWidth: CGFloat? = nil) -> some View {
        let images = Dictionary(uniqueKeysWithValues: ExperienceItem.allCases.compactMap { item in
            assets.image(item.asset).map { (item, $0) }
        })

        return ExperienceTrack(
            days: payload.totalDays, time: time, seed: seed, quiet: quiet, effect: effect,
            energy: ExperienceEnergy(
                payload: payload,
                time: time,
                seed: seed,
                intensity: quiet ? 0 : intensity,
                effect: effect
            ),
            images: images,
            verticalOffset: layoutOffset,
            barWidth: columns == nil ? contentWidth.map { min($0 * 0.88, 490) } : 490,
            keepsakeCenter: keepsake, keepsakeWidth: keepsakeWidth
        )
    }

    private var layoutOffset: CGFloat {
        CGFloat(visibleItems.count) * (iconSize + 2 * cardVerticalInset)
            + CGFloat(max(0, visibleItems.count - 1)) * cardSpacing
    }

    private func trackY(in size: CGSize) -> CGFloat {
        ExperienceTrack.centerY(size.height, rowsHeight: layoutOffset)
    }

    private var daysTogether: Int {
        payload.kind == "month12" || payload.kind == "year01" ? payload.livedDays : payload.totalDays
    }

    private var periodCaption: String? {
        guard daysTogether != payload.totalDays, !visibleItems.isEmpty else { return nil }

        return CelebrationLocalization.string(LocalizedStringResource(
            "Статистика за \(payload.totalDays) дней", locale: .current, bundle: .module
        ))
    }

    private func accessibleLayout(size: CGSize) -> some View {
        ScrollView {
            VStack(spacing: 14) {
                dayLabel
                if time < ExperienceProgress.burstEnd {
                    ProgressView(value: ExperienceProgress.days(at: time, total: payload.totalDays),
                                 total: Double(max(1, payload.totalDays)))
                        .tint(.yellow)
                } else if time >= 7.4 {
                    ProgressView(value: 1.0)
                        .tint(.yellow)
                        .opacity(Motion.smooth(7.4, 8, time))
                }
                cards
            }
            .frame(maxWidth: 490)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity)
        }
        .frame(height: size.height * 0.55)
        .padding(.top, size.height * 0.45)
    }

    private var dayLabel: some View {
        let day = Int(ExperienceProgress.days(at: time, total: payload.totalDays))
        // Keep the label clear while the bear rises through its position.
        let crossing = Motion.smooth(6.18, 6.30, time) * (1 - Motion.smooth(7.7, 8.0, time))

        return VStack(spacing: 1) {
            Text(time >= ExperienceProgress.full ? together(daysTogether) : inProgress(day))
                .font(.system(size: daySize, weight: .bold))
            if time >= ExperienceProgress.full, let periodCaption {
                Text(periodCaption).font(.subheadline.weight(.semibold))
            }
        }
        .monospacedDigit()
        .multilineTextAlignment(.center)
        .shadow(color: .black.opacity(0.35), radius: 3, y: 2)
        .opacity(Motion.smooth(0.15, 0.55, time) * (quiet ? 1 : 1 - crossing))
    }

    private var cards: some View {
        let values = ExperienceProgress.metrics(payload, at: time)
        return VStack(spacing: cardSpacing) {
            ForEach(Array(visibleItems.enumerated()), id: \.element) { index, item in
                let delay = Double(index) * 0.15
                let inAlpha = Motion.smooth(delay, delay + 0.34, time)
                let outAlpha = 1 - Motion.smooth(6.28 + delay * 0.35, 6.66 + delay * 0.35, time)
                let returnAlpha = Motion.smooth(7 + delay, 7.52 + delay, time)
                let alpha = quiet ? inAlpha : inAlpha * max(outAlpha, returnAlpha)
                let shift = quiet ? 0 : (1 - alpha) * 7
                card(item, values: values)
                    .opacity(alpha)
                    .offset(y: shift)
            }
        }
    }

    private func card(_ item: ExperienceItem, values: ExperienceValues) -> some View {
        let phrase = metric(item, values: values, final: time >= ExperienceProgress.full)
        let numberFont = Font.system(size: numberSize, weight: .bold)
        let unitFont = Font.system(size: unitSize, weight: .semibold)
        let styled = ExperienceMetricText.styled(phrase, numberFont: numberFont, unitFont: unitFont)
        let parts = ExperienceMetricText.parts(phrase)
        return HStack(spacing: 10) {
            ExperienceIcon(item: item, image: assets.image(item.miniAsset))
                .frame(width: iconSize, height: iconSize)
                .accessibilityHidden(true)
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 1) {
                    Text(parts.number).font(numberFont).monospacedDigit()
                    Text(parts.unit).font(unitFont)
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    Text(styled)
                        .monospacedDigit()
                        .fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(parts.number).font(numberFont).monospacedDigit()
                        Text(parts.unit).font(.caption.weight(.semibold))
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, cardVerticalInset)
        .background {
            let glass = RoundedRectangle(cornerRadius: 19)
            glass.fill(.black.opacity(0.17))
            glass.fill(.linearGradient(
                colors: [.white.opacity(0.19), .white.opacity(0.07)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ))
            glass.strokeBorder(.white.opacity(0.28), lineWidth: 1)
        }
    }

    private var accessibilitySummary: String {
        let final = ExperienceValues(payload.totals)
        let lines = visibleItems.map { item in
            if item == .moon {
                let style = Duration.UnitsFormatStyle(
                    allowedUnits: [.hours, .minutes, .seconds], width: .wide,
                    fractionalPart: final.sleepSeconds == final.sleepSeconds.rounded(.down)
                        ? .hide : .show(length: 3)
                )
                let duration = Duration.seconds(final.sleepSeconds).formatted(style)
                return CelebrationLocalization.string(LocalizedStringResource(
                    "\(duration) сна", locale: .current, bundle: .module
                ))
            }
            return String(metric(item, values: final, final: true).characters)
        }

        return ([together(daysTogether), periodCaption].compactMap(\.self) + lines).joined(separator: ", ")
    }

    private func together(_ days: Int) -> String {
        CelebrationLocalization.string(LocalizedStringResource(
            "\(days) дней вместе", locale: .current, bundle: .module
        ))
    }

    private func inProgress(_ day: Int) -> String {
        let dayText = day.formatted(.number)
        return CelebrationLocalization.string(LocalizedStringResource(
            "\(dayText) из \(payload.totalDays) дней", locale: .current, bundle: .module
        ))
    }

    private func metric(_ item: ExperienceItem, values: ExperienceValues, final: Bool) -> AttributedString {
        switch item {
        case .bottle:
            let count = final ? payload.totals.feedings : Int(values.feedings)
            return CelebrationLocalization.attributed(LocalizedStringResource(
                "\(count) кормлений", locale: .current, bundle: .module
            ))
        case .moon:
            let minutes = Int(values.sleepSeconds / 60)
            let hours = minutes / 60
            let remainder = minutes % 60
            if final, remainder == 0, hours > 0 {
                return CelebrationLocalization.attributed(LocalizedStringResource(
                    "\(hours) часов сна", locale: .current, bundle: .module
                ))
            }
            if hours > 0 {
                return CelebrationLocalization.attributed(LocalizedStringResource(
                    "\(hours) ч \(remainder) мин сна", locale: .current, bundle: .module
                ))
            }
            return CelebrationLocalization.attributed(LocalizedStringResource(
                "\(remainder) мин сна", locale: .current, bundle: .module
            ))
        case .diaper:
            let count = final ? payload.totals.diapers : Int(values.diapers)
            return CelebrationLocalization.attributed(LocalizedStringResource(
                "\(count) подгузников", locale: .current, bundle: .module
            ))
        }
    }
}

private enum ExperienceMetricText {
    static func styled(_ phrase: AttributedString, numberFont: Font, unitFont: Font) -> AttributedString {
        let runs = phrase.runs.map { run in
            (AttributedString(phrase[run.range]), run.replacementIndex)
        }
        var result = AttributedString()
        for (slice, index) in runs {
            var styled = slice
            styled.font = index == 1 ? numberFont : unitFont
            result.append(styled)
        }
        return result
    }

    static func parts(_ phrase: AttributedString) -> (number: String, unit: String) {
        var number = ""
        var unit = ""
        for run in phrase.runs {
            let text = String(phrase.characters[run.range])
            if run.replacementIndex == 1 {
                number += text
            } else {
                unit += text
            }
        }
        return (number, unit.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

#Preview("Month one · charged") {
    let day = CelebrationMetrics(feedings: 9, sleepSeconds: 52200, diapers: 7)
    let payload = MilestoneCelebrationPayload(
        kind: "month01", babyName: "Андрей", period: "01.10 — 01.11",
        totalDays: 31, livedDays: 31, daily: Array(repeating: day, count: 31),
        totals: CelebrationMetrics(feedings: 279, sleepSeconds: 1_618_200, diapers: 217)
    )
    ExperienceStage(
        payload: payload,
        time: 6.05,
        seed: 31,
        intensity: 1,
        reduceMotion: false,
        effect: nil,
        assets: CelebrationAssets()
    )
    .background(.linearGradient(colors: [.indigo, .purple], startPoint: .top, endPoint: .bottom))
}
