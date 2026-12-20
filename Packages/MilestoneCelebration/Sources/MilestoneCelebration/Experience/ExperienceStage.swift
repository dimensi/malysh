import SwiftUI

struct ExperienceStage<Backdrop: View>: View {
    let payload: MilestoneCelebrationPayload
    let time: Double
    let seed: UInt64
    let intensity: Double
    let reduceMotion: Bool
    let effect: CelebrationEffect?
    let assets: CelebrationAssets
    private let backdrop: (CGFloat) -> Backdrop

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var iconSize = 36
    @ScaledMetric(relativeTo: .title) private var numberSize = 26
    @ScaledMetric(relativeTo: .title) private var daySize = 28
    @ScaledMetric(relativeTo: .title3) private var unitSize = 18
    @ScaledMetric(relativeTo: .subheadline) private var captionClearance = 11.0
    @ScaledMetric(relativeTo: .title) private var dayLabelClearance = 18.0
    private let cardSpacing: CGFloat = 4
    private let cardVerticalInset: CGFloat = 4

    init(
        payload: MilestoneCelebrationPayload, time: Double, seed: UInt64, intensity: Double,
        reduceMotion: Bool, effect: CelebrationEffect?, assets: CelebrationAssets,
        @ViewBuilder backdrop: @escaping (CGFloat) -> Backdrop = { _ in EmptyView() }
    ) {
        self.payload = payload
        self.time = time
        self.seed = seed
        self.intensity = intensity
        self.reduceMotion = reduceMotion
        self.effect = effect
        self.assets = assets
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
                track
            } else if typeSize.isAccessibilitySize {
                ZStack {
                    backdrop(size.height * 0.45)
                    accessibleLayout(size: size)
                }
            } else {
                let lift = Motion.smooth(6.65, 7.18, time)
                let cardsTop = trackY(in: size) + 25 - lift * 8
                let dayY = dayY(in: size)
                let heroHeight = dayY - dayLabelClearance - (periodCaption == nil ? 0 : captionClearance)
                ZStack(alignment: .top) {
                    backdrop(heroHeight)
                    track
                    dayLabel
                        .position(x: size.width / 2, y: dayY)
                    ScrollView {
                        cards
                            .padding(.horizontal, 1)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(width: min(size.width * 0.88, 490), height: size.height - cardsTop)
                    .position(x: size.width / 2, y: (cardsTop + size.height) / 2)
                }
            }
        }
        .foregroundStyle(.white)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(effect == nil ? accessibilitySummary : "")
        .accessibilityHidden(effect != nil)
    }

    private var track: some View {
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
            verticalOffset: layoutOffset
        )
    }

    private var layoutOffset: CGFloat {
        CGFloat(visibleItems.count) * (iconSize + 2 * cardVerticalInset)
            + CGFloat(max(0, visibleItems.count - 1)) * cardSpacing
    }

    private func trackY(in size: CGSize) -> CGFloat {
        ExperienceTrack.centerY(size.height, rowsHeight: layoutOffset)
    }

    private func dayY(in size: CGSize) -> CGFloat {
        trackY(in: size) - max(45, size.height * 0.09) - (periodCaption == nil ? 0 : captionClearance)
    }

    private var daysTogether: Int {
        payload.kind == "month12" || payload.kind == "year01" ? payload.livedDays : payload.totalDays
    }

    private var periodCaption: String? {
        guard daysTogether != payload.totalDays, !visibleItems.isEmpty else { return nil }

        let days = payload.totalDays
        let unit = plural(days, String(localized: "день"), String(localized: "дня"), String(localized: "дней"))
        return String(localized: "Статистика за \(number(days)) \(unit)")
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
        let parts = metric(item, values: values, final: time >= ExperienceProgress.full)
        return HStack(spacing: 10) {
            ExperienceIcon(item: item, image: assets.image(item.miniAsset))
                .frame(width: iconSize, height: iconSize)
                .accessibilityHidden(true)
            let value = Text(parts.value).font(.system(size: numberSize, weight: .bold)).monospacedDigit()
            let unit = Text(parts.unit).font(.system(size: unitSize, weight: .semibold))
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 1) {
                    value
                    unit
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    Text("\(value) \(unit)")
                        .fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 0) {
                        value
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
                ).locale(Locale(identifier: "ru_RU"))
                return String(localized: "\(Duration.seconds(final.sleepSeconds).formatted(style)) сна")
            }
            let parts = metric(item, values: final, final: true)
            return "\(parts.value) \(parts.unit)"
        }

        return ([together(daysTogether), periodCaption].compactMap(\.self) + lines).joined(separator: ", ")
    }

    private func number(_ n: Int) -> String {
        n.formatted(.number.locale(Locale(identifier: "ru_RU")))
    }

    private func plural(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
        if 11 ... 14 ~= n % 100 {
            return many
        }
        switch n % 10 {
        case 1: return one
        case 2 ... 4: return few
        default: return many
        }
    }

    private func together(_ days: Int) -> String {
        let unit = plural(days, String(localized: "день"), String(localized: "дня"), String(localized: "дней"))
        return String(localized: "\(number(days)) \(unit) вместе")
    }

    private func inProgress(_ day: Int) -> String {
        let total = number(payload.totalDays)
        let unit = plural(
            payload.totalDays,
            String(localized: "дня"),
            String(localized: "дней"),
            String(localized: "дней")
        )
        return String(localized: "\(number(day)) из \(total) \(unit)")
    }

    private func metric(
        _ item: ExperienceItem, values: ExperienceValues, final: Bool
    ) -> (value: String, unit: String) {
        switch item {
        case .bottle:
            let count = final ? payload.totals.feedings : Int(values.feedings)
            return (
                number(count),
                plural(
                    count,
                    String(localized: "кормление"),
                    String(localized: "кормления"),
                    String(localized: "кормлений")
                )
            )
        case .moon:
            let minutes = Int(values.sleepSeconds / 60)
            let hours = minutes / 60
            let remainder = minutes % 60
            if final, remainder == 0, hours > 0 {
                let hoursUnit = plural(
                    hours,
                    String(localized: "час"),
                    String(localized: "часа"),
                    String(localized: "часов")
                )
                return (number(hours), String(localized: "\(hoursUnit) сна"))
            }
            if hours > 0 {
                return (number(hours), String(localized: "ч \(number(remainder)) мин сна"))
            }
            return (number(remainder), String(localized: "мин сна"))
        case .diaper:
            let count = final ? payload.totals.diapers : Int(values.diapers)
            return (
                number(count),
                plural(
                    count,
                    String(localized: "подгузник"),
                    String(localized: "подгузника"),
                    String(localized: "подгузников")
                )
            )
        }
    }
}

#Preview("Month one · charged") {
    let day = CelebrationMetrics(feedings: 9, sleepSeconds: 52200, diapers: 7)
    let payload = MilestoneCelebrationPayload(
        kind: "month01", babyName: "Андрей", period: "Первый месяц",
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
    .environment(\.locale, Locale(identifier: "ru"))
}
