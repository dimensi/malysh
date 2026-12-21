import Foundation
import SwiftUI

enum BirthdayBeat {
    case intro, week, month(Int), collect, stats, cake, finale

    static let introTime = 0.0
    static let weekTime = 2.0
    static let monthsStart = 4.0
    static let monthsDuration = 20.0
    static let collectTime = 24.0
    static let statisticsTime = 28.0
    static let cakeTime = 34.0
    static let wishTime = 36.4
    static let finaleTime = 41.0
    static let finaleThenTime = 41.2
    static let finaleNowTime = 42.7
    static let finaleGreetingTime = 44.0
    static let circleEnd = 27.4
    static let outroTime = 49.0

    static func monthTime(_ month: Int) -> Double {
        monthsStart + Double(month - 1) * monthsDuration / 12
    }

    static func blendDuration(reduced: Bool) -> Double {
        reduced ? 0.7 : 0.30
    }

    static func sequence(reduced: Bool) -> [(time: Double, beat: Self)] {
        let opening: [(Double, Self)] = [(introTime, .intro), (weekTime, .week)]
        let memories: [(Double, Self)] = reduced ? [] : (1 ... 12).map { (monthTime($0), .month($0)) }

        return opening + memories
            + [(reduced ? 4.0 : collectTime, .collect), (statisticsTime, .stats), (cakeTime, .cake),
               (finaleTime, .finale)]
    }
}

struct BirthdayStage: View {
    let payload: MilestoneCelebrationPayload
    let time: Double
    let seed: UInt64
    let intensity: Double
    let reduceMotion: Bool
    let assets: CelebrationAssets
    let cakeOnly: Bool
    let photos: CelebrationPhotos?
    var fixedLayout = false
    var interactiveWish = false

    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let wide = size.width >= 652 && size.width > size.height
            let artSize = max(0, wide
                ? min(size.width * 0.5, size.height * 0.72)
                : min(size.width - 40, size.height * 0.56))
            ZStack {
                if !cakeOnly {
                    ParticleLayer(mode: .stars, time: reduceMotion ? 0 : time * 0.42, seed: seed,
                                  intensity: intensity * (reduceMotion ? 0.20 : 0.68), tint: .purple)
                }
                if !assets.hasBirthdayLayers, !reduceMotion, time >= CelebrationCue.birthdayCandleOutTime,
                   time < BirthdayBeat.finaleTime
                {
                    ParticleLayer(mode: .fireworks, time: time - CelebrationCue.birthdayCandleOutTime, seed: seed,
                                  intensity: intensity, tint: .purple)
                }

                if cakeOnly {
                    cakePanel(artSize, height: size.height)
                } else {
                    sequence(artSize: artSize, width: size.width, height: size.height)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped()
        }
        .foregroundStyle(.white)
        .multilineTextAlignment(.center)
    }

    private func sequence(artSize: CGFloat, width: CGFloat, height: CGFloat) -> some View {
        let beats = BirthdayBeat.sequence(reduced: reduceMotion)
        let index = beats.lastIndex { time >= $0.0 } ?? 0
        let elapsed = time - beats[index].0
        let blend = index == 0 ? 1 : Motion.smooth(0, BirthdayBeat.blendDuration(reduced: reduceMotion), elapsed)

        return ZStack {
            if index > 0, blend < 1 {
                panel(beats[index - 1].1, artSize: artSize, width: width, height: height)
                    .opacity(1 - blend)
                    .accessibilityHidden(blend >= 0.5)
                    .allowsHitTesting(blend < 0.5)
            }
            panel(beats[index].1, artSize: artSize, width: width, height: height)
                .opacity(blend)
                .accessibilityHidden(blend < 0.5)
                .allowsHitTesting(blend >= 0.5)
        }
    }

    @ViewBuilder
    private func panel(_ beat: BirthdayBeat, artSize: CGFloat, width: CGFloat, height: CGFloat) -> some View {
        switch beat {
        case .intro:
            content(height: height) {
                Image(systemName: "sparkles")
                    .font(.title)
                    .foregroundStyle(celebrationGold)
                    .accessibilityHidden(true)
                Text("Кажется, это было совсем недавно…")
                    .font(.system(.largeTitle, design: .serif).weight(.semibold))
            }
        case .week:
            content(height: height) {
                if let newborn = photos?.newborn {
                    framedPhoto(newborn, size: artSize * 0.88, elapsed: time - BirthdayBeat.weekTime, angle: -4)
                        .overlay(alignment: .bottomTrailing) {
                            teddySticker(kind: "week01", size: artSize * 0.40, angle: 8)
                                .offset(x: artSize * 0.04, y: artSize * 0.04)
                        }
                        .frame(height: artSize)
                } else {
                    HeroArt(kind: "week01", assets: assets, cloudWidth: width, showsCloudLayers: false)
                        .frame(width: artSize, height: artSize)
                }
                Text("Первая неделя").font(.system(.title, design: .serif).weight(.semibold))
            }
        case let .month(month):
            let kind = monthArtKey(month)
            content(height: height) {
                let elapsed = time - BirthdayBeat.monthTime(month)
                if let photo = photos?.months[month] {
                    framedPhoto(photo, size: artSize * 0.91, elapsed: elapsed * 2.6,
                                angle: month.isMultiple(of: 2) ? 3 : -3)
                        .overlay(alignment: .bottomTrailing) {
                            teddySticker(kind: kind, size: artSize * 0.40,
                                         angle: month.isMultiple(of: 2) ? 9 : -8)
                                .offset(x: artSize * 0.04, y: artSize * 0.04)
                        }
                        .frame(height: artSize)
                } else {
                    HeroArt(
                        kind: kind, assets: assets, peekabooProgress: elapsed,
                        motionTime: reduceMotion ? nil : elapsed, reduceMotion: reduceMotion,
                        cloudWidth: width, showsCloudLayers: false
                    )
                    .frame(width: artSize, height: artSize)
                }
                Text(CelebrationTheme(kind: kind, name: payload.babyName).title)
                    .font(.system(.title, design: .serif).weight(.semibold))
            }
        case .collect:
            content(height: height) {
                constellation(size: artSize, progress: reduceMotion ? 1 : Motion.smooth(
                    BirthdayBeat.collectTime, BirthdayBeat.circleEnd, time
                ))
                Text("Двенадцать маленьких глав")
                    .font(.system(.title, design: .serif).weight(.semibold))
            }
        case .cake:
            cakePanel(artSize, height: height)
        case .stats:
            content(height: height) { facts }
        case .finale:
            let thenOpacity = finaleReveal(BirthdayBeat.finaleThenTime, 0.55)
            let nowOpacity = finaleReveal(BirthdayBeat.finaleNowTime, 0.55)
            let greetingOpacity = finaleReveal(BirthdayBeat.finaleGreetingTime, 0.65)
            content(height: height) {
                Text("А ведь совсем недавно…")
                    .font(.system(.title, design: .serif).weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                if let photos {
                    let side = artSize * 0.43
                    let layout = dynamicType.isAccessibilitySize
                        ? AnyLayout(VStackLayout(spacing: 12))
                        : AnyLayout(HStackLayout(alignment: .top, spacing: artSize * 0.05))
                    layout {
                        let last = photos.first === photos.last ? nil : photos.last
                        finaleMemory(
                            photos.first, kind: "week01", caption: "Тогда", size: side, angle: -5,
                            elapsed: time - BirthdayBeat.finaleThenTime
                        )
                        .opacity(thenOpacity)
                        .accessibilityHidden(thenOpacity < 0.5)
                        finaleMemory(
                            last, kind: "month12", caption: "Сейчас", size: side, angle: 5,
                            elapsed: time - BirthdayBeat.finaleNowTime
                        )
                        .opacity(nowOpacity)
                        .accessibilityHidden(nowOpacity < 0.5)
                    }
                    .padding(.bottom, 4)
                } else {
                    constellation(size: artSize * 0.77, progress: 1)
                        .opacity(thenOpacity)
                        .accessibilityHidden(thenOpacity < 0.5)
                }
                VStack(spacing: 10) {
                    if payload.livedDays > 0 {
                        Text(daysTogether).font(.system(.title, design: .serif).weight(.semibold))
                            .foregroundStyle(celebrationGold)
                    }
                    Text(verbatim: finaleMessage)
                        .font(.body)
                        .foregroundStyle(.white.opacity(0.9))
                    Text(greeting)
                        .font(.system(.title2, design: .serif).weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                }
                .opacity(greetingOpacity)
                .accessibilityHidden(greetingOpacity < 0.5)
            }
        }
    }

    private func framedPhoto(_ image: CGImage, size: CGFloat, elapsed: Double, angle: Double) -> some View {
        let drift = reduceMotion ? 0 : Motion.smooth(0, 4.5, elapsed)
        let border = size * 0.035
        let shape = RoundedRectangle(cornerRadius: size * 0.055)

        return Image(decorative: image, scale: 1)
            .resizable()
            .scaledToFill()
            .frame(width: size, height: size)
            .scaleEffect(1 + 0.07 * drift)
            .offset(x: reduceMotion ? 0 : -(drift - 0.5) * size * 0.025,
                    y: reduceMotion ? 0 : (drift - 0.5) * size * 0.018)
            .clipShape(shape)
            .padding(border)
            .background(.white, in: RoundedRectangle(cornerRadius: size * 0.075))
            .shadow(color: .black.opacity(0.32), radius: 12, y: 6)
            .rotationEffect(.degrees(reduceMotion ? 0 : angle * (1 - 0.32 * drift)))
            .accessibilityHidden(true)
    }

    private func finaleReveal(_ start: Double, _ duration: Double) -> Double {
        reduceMotion ? (time >= start ? 1 : 0) : Motion.smooth(start, start + duration, time)
    }

    private func finaleMemory(
        _ photo: CGImage?, kind: String, caption: LocalizedStringKey, size: CGFloat, angle: Double,
        elapsed: Double
    ) -> some View {
        VStack(spacing: 8) {
            Group {
                if let photo {
                    framedPhoto(photo, size: size, elapsed: elapsed, angle: angle)
                } else {
                    HeroArt(kind: kind, assets: assets)
                        .frame(width: size, height: size)
                        .accessibilityHidden(true)
                }
            }
            .frame(height: size * 1.13)
            Text(caption)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(celebrationGold)
        }
    }

    private var finaleMessage: String {
        let custom = photos?.finale.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return custom.isEmpty ? String(localized: "Целый год твоих улыбок, открытий и наших первых разов.") : custom
    }

    private var greeting: LocalizedStringKey {
        let name = payload.babyName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "С первым днём рождения! ❤️" : "С первым днём рождения, \(name)! ❤️"
    }

    private var daysTogether: LocalizedStringKey {
        "\(payload.livedDays) дней вместе"
    }

    @ViewBuilder
    private func content(height: CGFloat, @ViewBuilder _ body: () -> some View) -> some View {
        if fixedLayout {
            VStack(spacing: 14, content: body)
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: height)
        } else {
            ScrollView {
                VStack(spacing: 14, content: body)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, minHeight: height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.hidden)
        }
    }

    private func teddySticker(kind: String, size: CGFloat, angle: Double) -> some View {
        Group {
            if let image = assets.image("\(kind)/hero") {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .shadow(color: .white.opacity(0.95), radius: 2)
                    .shadow(color: .white, radius: 0, x: 2, y: 0)
                    .shadow(color: .white, radius: 0, x: -2, y: 0)
                    .shadow(color: .white, radius: 0, x: 0, y: 2)
                    .shadow(color: .white, radius: 0, x: 0, y: -2)
            } else if let thumbnail = assets.image("\(kind)/thumbnail") {
                Image(uiImage: thumbnail).resizable().scaledToFit()
            } else {
                TeddyArt(kind: kind, medallion: false)
            }
        }
        .frame(width: size, height: size)
        .rotationEffect(.degrees(angle))
        .accessibilityHidden(true)
    }

    private func constellation(size: CGFloat, progress: Double) -> some View {
        ZStack {
            Circle()
                .trim(from: 0, to: progress)
                .stroke(celebrationGold.opacity(0.9), style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
                .frame(width: size * 0.46, height: size * 0.46)
                .rotationEffect(.degrees(-90))

            BalloonArt(digits: "1", shine: 0, assets: assets)
                .frame(width: size * 0.23, height: size * 0.34)
                .opacity(Motion.smooth(0, 1, progress))

            ForEach(1 ... 12, id: \.self) { month in
                let phase = Motion.smooth(0, 1, progress * 13 - Double(month - 1))
                let angle = Double(month - 1) * .pi / 6 - .pi / 2
                let radius = size * (month.isMultiple(of: 2) ? 0.40 : 0.29)
                constellationCard(month: month, size: size * 0.19)
                    .opacity(phase)
                    .scaleEffect(0.85 + 0.15 * phase)
                    .rotationEffect(.degrees(month.isMultiple(of: 2) ? -4 : 4))
                    .position(x: size / 2 + cos(angle) * radius, y: size / 2 + sin(angle) * radius)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func constellationCard(month: Int, size: CGFloat) -> some View {
        let kind = monthArtKey(month)
        return Group {
            if let photo = photos?.months[month] {
                Image(decorative: photo, scale: 1)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.08))
                    .padding(size * 0.055)
                    .background(.white, in: RoundedRectangle(cornerRadius: size * 0.11))
                    .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
            } else if let image = assets.image("\(kind)/thumbnail") {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.16))
                    .shadow(color: .white.opacity(0.9), radius: 2)
            } else {
                HeroArt(kind: kind, assets: assets)
                    .frame(width: size, height: size)
            }
        }
    }

    private var facts: some View {
        VStack(spacing: 14) {
            Text("Наш первый год")
                .font(.system(.largeTitle, design: .serif).weight(.semibold))
                .accessibilityAddTraits(.isHeader)

            if payload.livedDays > 0 {
                Text(daysTogether)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(celebrationGold)
            }
            if let stats = payload.yearlyStatistics {
                let lines = warmFacts(stats)
                if lines.isEmpty {
                    Text("Самое важное не измерить цифрами.").font(.body)
                } else {
                    VStack(spacing: 10) {
                        ForEach(lines, id: \.self) { line in
                            Text(line)
                                .font(.body)
                                .foregroundStyle(.white.opacity(0.92))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.horizontal, 8)
                }
            } else {
                Text("Самое важное не измерить цифрами.").font(.body)
            }
        }
    }

    private func warmFacts(_ stats: CelebrationMetrics) -> [String] {
        BirthdayFacts.lines(for: stats)
    }

    @ViewBuilder
    private func cakePanel(_ artSize: CGFloat, height: CGFloat) -> some View {
        if assets.hasBirthdayLayers {
            BirthdayWishArt(time: time, seed: seed, intensity: intensity, reduced: reduceMotion, assets: assets,
                            interactiveWish: interactiveWish)
        } else {
            content(height: height) { cake(artSize) }
        }
    }

    private func cake(_ artSize: CGFloat) -> some View {
        let title: LocalizedStringKey = time < BirthdayBeat.wishTime ? "Загадай желание" : "Первый день рождения"
        return VStack(spacing: 12) {
            BirthdayCakeArt(time: time, reduceMotion: reduceMotion, assets: assets)
                .frame(width: artSize, height: artSize * 1.08)
            Text(title)
                .font(.system(.title2, design: .serif).weight(.semibold))
        }
    }
}

enum BirthdayFacts {
    static func lines(for stats: CelebrationMetrics, locale: Locale = .current) -> [String] {
        var lines: [String] = []
        if stats.feedings > 0 {
            lines.append(localizedPlural(
                key: "\(stats.feedings) тёплых кормлений",
                fallback: "\(stats.feedings) \(plural(stats.feedings, "тёплое кормление", "тёплых кормления", "тёплых кормлений"))",
                locale: locale
            ))
        }
        if stats.sleepSeconds > 0 {
            let hours = Int((stats.sleepSeconds / 3600).rounded())
            if hours > 0 {
                lines.append(localizedPlural(
                    key: "\(hours) часов сладких снов",
                    fallback: "\(hours) \(plural(hours, "час сладких снов", "часа сладких снов", "часов сладких снов"))",
                    locale: locale
                ))
            }
        }
        if let grams = stats.weightGrams, grams > 0 {
            let kilograms = rounded(grams / 1000, fractionDigits: 1)
            if kilograms > 0 {
                let kilogramsText = number(kilograms, fractionDigits: 1, locale: locale)
                lines.append(String(localized: "На \(kilogramsText) кг больше счастья", locale: locale))
            }
        }
        if let height = stats.heightCM, height > 0 {
            let centimeters = rounded(height, fractionDigits: 1)
            if centimeters > 0 {
                let centimetersText = number(centimeters, fractionDigits: 1, locale: locale)
                lines.append(String(localized: "На \(centimetersText) см ближе к звёздам", locale: locale))
            }
        }
        return lines
    }

    private static func localizedPlural(
        key: String.LocalizationValue, fallback: String, locale: Locale
    ) -> String {
        guard hasCatalog else { return fallback }
        return String(localized: key, locale: locale)
    }

    private static var hasCatalog: Bool {
        String(localized: "app.name") != "app.name"
    }

    static func plural(_ value: Int, _ one: String, _ few: String, _ many: String) -> String {
        let mod100 = abs(value) % 100
        if (11 ... 14).contains(mod100) {
            return many
        }
        return switch abs(value) % 10 {
        case 1: one
        case 2 ... 4: few
        default: many
        }
    }

    private static func rounded(_ value: Double, fractionDigits: Int) -> Double {
        let scale = pow(10.0, Double(fractionDigits))
        return (value * scale).rounded() / scale
    }

    private static func number(_ value: Double, fractionDigits: Int, locale: Locale) -> String {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = fractionDigits
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }
}
