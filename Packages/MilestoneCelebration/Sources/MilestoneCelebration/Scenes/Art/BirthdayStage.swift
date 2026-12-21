import SwiftUI

enum BirthdayBeat {
    case intro, week, month(Int), collect, cake, stats, finale

    static let cakeTime = 22.0
    static let statisticsTime = 28.0
    static let circleEnd = 21.4

    static func monthTime(_ month: Int) -> Double {
        5 + Double(month)
    }

    static func blendDuration(reduced: Bool) -> Double {
        reduced ? 0.7 : 0.30
    }

    static func sequence(reduced: Bool) -> [(time: Double, beat: Self)] {
        let opening: [(Double, Self)] = [(0, .intro), (3, .week)]
        let memories: [(Double, Self)] = reduced ? [] : (1 ... 12).map { (monthTime($0), .month($0)) }

        return opening + memories
            + [(reduced ? 6 : 18, .collect), (cakeTime, .cake), (statisticsTime, .stats), (34, .finale)]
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

    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let artSize = max(0, min(size.width - 40, size.height * 0.56))
            ZStack {
                if !cakeOnly {
                    ParticleLayer(mode: .stars, time: reduceMotion ? 0 : time * 0.42, seed: seed,
                                  intensity: intensity * (reduceMotion ? 0.20 : 0.68), tint: .purple)
                }
                if !reduceMotion, time >= CelebrationCue.birthdayCandleOutTime, time < BirthdayBeat.statisticsTime {
                    ParticleLayer(mode: .fireworks, time: time - CelebrationCue.birthdayCandleOutTime, seed: seed,
                                  intensity: intensity, tint: .purple)
                }

                if cakeOnly {
                    content(height: size.height) { cake(artSize) }
                } else {
                    sequence(artSize: artSize, height: size.height)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped()
        }
        .foregroundStyle(.white)
        .multilineTextAlignment(.center)
    }

    private func sequence(artSize: CGFloat, height: CGFloat) -> some View {
        let beats = BirthdayBeat.sequence(reduced: reduceMotion)
        let index = beats.lastIndex { time >= $0.0 } ?? 0
        let elapsed = time - beats[index].0
        let blend = index == 0 ? 1 : Motion.smooth(0, BirthdayBeat.blendDuration(reduced: reduceMotion), elapsed)

        return ZStack {
            if index > 0, blend < 1 {
                panel(beats[index - 1].1, artSize: artSize, height: height)
                    .opacity(1 - blend)
                    .accessibilityHidden(blend >= 0.5)
                    .allowsHitTesting(blend < 0.5)
            }
            panel(beats[index].1, artSize: artSize, height: height)
                .opacity(blend)
                .accessibilityHidden(blend < 0.5)
                .allowsHitTesting(blend >= 0.5)
        }
    }

    @ViewBuilder
    private func panel(_ beat: BirthdayBeat, artSize: CGFloat, height: CGFloat) -> some View {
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
                    framedPhoto(newborn, size: artSize * 0.88, elapsed: time - 3, angle: -4)
                        .overlay(alignment: .bottomTrailing) {
                            HeroArt(kind: "week01", assets: assets)
                                .frame(width: artSize * 0.40, height: artSize * 0.40)
                                .offset(x: artSize * 0.06, y: artSize * 0.06)
                        }
                        .frame(height: artSize)
                } else {
                    HeroArt(kind: "week01", assets: assets).frame(width: artSize, height: artSize)
                }
                Text("Первая неделя").font(.system(.title, design: .serif).weight(.semibold))
            }
        case let .month(month):
            let kind = monthArtKey(month)
            content(height: height) {
                let elapsed = time - BirthdayBeat.monthTime(month)
                if let photo = photos?.months[month] {
                    framedPhoto(photo, size: artSize * 0.91, elapsed: elapsed * 3,
                                angle: month.isMultiple(of: 2) ? 3 : -3)
                        .overlay(alignment: .bottomTrailing) {
                            medallion(month: month, size: artSize * 0.26, usePhoto: false)
                                .offset(x: artSize * 0.04, y: artSize * 0.04)
                        }
                        .frame(height: artSize)
                } else {
                    HeroArt(kind: kind, assets: assets, peekabooProgress: elapsed)
                        .frame(width: artSize, height: artSize)
                }
                Text(CelebrationTheme(kind: kind, name: payload.babyName).title)
                    .font(.system(.title, design: .serif).weight(.semibold))
            }
        case .collect:
            content(height: height) {
                ring(size: artSize, progress: reduceMotion ? 1 : Motion.smooth(18, BirthdayBeat.circleEnd, time))
                Text("Двенадцать маленьких глав")
                    .font(.system(.title, design: .serif).weight(.semibold))
            }
        case .cake:
            content(height: height) { cake(artSize) }
        case .stats:
            content(height: height) { statistics }
        case .finale:
            content(height: height) {
                if let photos {
                    let side = artSize * 0.43
                    let layout = dynamicType.isAccessibilitySize
                        ? AnyLayout(VStackLayout(spacing: 12))
                        : AnyLayout(HStackLayout(alignment: .top, spacing: artSize * 0.05))
                    layout {
                        let last = photos.first === photos.last ? nil : photos.last
                        finaleMemory(photos.first, kind: "week01", caption: "Тогда", size: side, angle: -5)
                        finaleMemory(last, kind: "month12", caption: "Сейчас", size: side, angle: 5)
                    }
                    .padding(.bottom, 4)
                } else {
                    ring(size: artSize * 0.77, progress: 1)
                }
                if payload.livedDays > 0 {
                    Text(daysTogether).font(.system(.title, design: .serif).weight(.semibold))
                        .foregroundStyle(celebrationGold)
                }
                Group {
                    if let photos {
                        Text(verbatim: photos.finale)
                            .frame(maxWidth: 450)
                    } else {
                        Text("Когда-то ты целиком помещался у нас на руках. А теперь в тебе помещается целый мир.")
                    }
                }
                .font(.body)
                .foregroundStyle(.white.opacity(0.9))
                Text(greeting)
                    .font(.system(.title2, design: .serif).weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
            }
        }
    }

    private func framedPhoto(_ image: CGImage, size: CGFloat, elapsed: Double, angle: Double) -> some View {
        let drift = reduceMotion ? 0 : Motion.smooth(0, 3, elapsed)
        let border = size * 0.035
        let shape = RoundedRectangle(cornerRadius: size * 0.055)

        return Image(decorative: image, scale: 1)
            .resizable()
            .scaledToFill()
            .frame(width: size, height: size)
            .scaleEffect(1 + 0.07 * drift)
            .clipShape(shape)
            .padding(border)
            .background(.white, in: RoundedRectangle(cornerRadius: size * 0.075))
            .shadow(color: .black.opacity(0.32), radius: 12, y: 6)
            .rotationEffect(.degrees(reduceMotion ? 0 : angle * (1 - 0.32 * drift)))
            .accessibilityHidden(true)
    }

    private func finaleMemory(
        _ photo: CGImage?, kind: String, caption: LocalizedStringKey, size: CGFloat, angle: Double
    ) -> some View {
        VStack(spacing: 8) {
            Group {
                if let photo {
                    framedPhoto(photo, size: size, elapsed: time - 34, angle: angle)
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

    private var greeting: LocalizedStringKey {
        let name = payload.babyName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "С первым днём рождения!" : "С первым днём рождения, \(name)!"
    }

    private var daysTogether: LocalizedStringKey {
        let days = payload.livedDays
        if (11 ... 14).contains(days % 100) {
            return "\(days) дней вместе"
        }
        switch days % 10 {
        case 1: return "\(days) день вместе"
        case 2 ... 4: return "\(days) дня вместе"
        default: return "\(days) дней вместе"
        }
    }

    private func content(height: CGFloat, @ViewBuilder _ body: () -> some View) -> some View {
        ScrollView {
            VStack(spacing: 14, content: body)
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: height)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.hidden)
    }

    private func ring(size: CGFloat, progress: Double) -> some View {
        ZStack {
            Circle().strokeBorder(celebrationGold.opacity(0.24), lineWidth: 1).padding(size * 0.105)
            Circle().strokeBorder(.white.opacity(0.12), style: StrokeStyle(lineWidth: 1, dash: [2, 5]))
                .padding(size * 0.14)
            if photos == nil, let photo = assets.image("Shared/familyPhoto") {
                Image(uiImage: photo).resizable().scaledToFill()
                    .frame(width: size * 0.44, height: size * 0.44)
                    .clipShape(Circle())
                    .overlay { Circle().strokeBorder(celebrationGold.opacity(0.7), lineWidth: 1.5) }
            } else {
                BalloonArt(digits: "1", shine: 0, assets: assets)
                    .frame(width: size * 0.29, height: size * 0.42)
            }
            ForEach(1 ... 12, id: \.self) { month in
                let phase = Motion.smooth(0, 1, progress * 13 - Double(month - 1))
                let angle = Double(month - 1) * .pi / 6 - .pi / 2
                let radius = size * (0.61 - 0.21 * phase)
                medallion(month: month, size: size * 0.188)
                    .opacity(phase)
                    .scaleEffect(0.85 + 0.15 * phase)
                    .position(x: size / 2 + cos(angle) * radius, y: size / 2 + sin(angle) * radius)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func medallion(month: Int, size: CGFloat, usePhoto: Bool = true) -> some View {
        let kind = monthArtKey(month)
        return ZStack {
            Circle().fill(.radialGradient(
                colors: [Color(red: 0.46, green: 0.32, blue: 0.65), Color(red: 0.17, green: 0.10, blue: 0.32)],
                center: .topLeading, startRadius: 0, endRadius: size
            ))
            if usePhoto, let photo = photos?.months[month] {
                Image(decorative: photo, scale: 1).resizable().scaledToFill()
            } else if let image = assets.image("\(kind)/thumbnail") {
                Image(uiImage: image).resizable().scaledToFill()
            } else if assets.image("\(kind)/hero") != nil || month == 9 && assets.image("month09/hide") != nil {
                HeroArt(kind: kind, assets: assets)
            } else {
                TeddyArt(kind: kind, medallion: month >= 7)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay { Circle().strokeBorder(celebrationGold.opacity(0.67), lineWidth: 1) }
    }

    private var statistics: some View {
        VStack(spacing: 12) {
            Text("Наш первый год")
                .font(.system(.largeTitle, design: .serif).weight(.semibold))
                .accessibilityAddTraits(.isHeader)

            if payload.livedDays > 0 {
                Text(daysTogether)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(celebrationGold)
            }
            if let stats = payload.yearlyStatistics {
                if stats.feedings > 0 {
                    statistic("Кормления", stats.feedings.formatted(), asset: "bottle_mini")
                }
                if stats.sleepSeconds > 0 {
                    statistic(
                        "Часы сна",
                        (stats.sleepSeconds / 3600).formatted(.number.precision(.fractionLength(0 ... 1))),
                        asset: "moon_mini"
                    )
                }
                if stats.diapers > 0 {
                    statistic("Подгузники", stats.diapers.formatted(), asset: "diaper")
                }
                if let weight = stats.weightGrams {
                    statistic(
                        "Изменение веса, г",
                        weight.formatted(.number.sign(strategy: .always()).precision(.fractionLength(0)))
                    )
                }
                if let height = stats.heightCM {
                    statistic(
                        "Изменение роста, см",
                        height.formatted(.number.sign(strategy: .always()).precision(.fractionLength(0 ... 1)))
                    )
                }
                if stats.feedings == 0, stats.sleepSeconds == 0, stats.diapers == 0,
                   stats.weightGrams == nil, stats.heightCM == nil
                {
                    Text("Самое важное не измерить цифрами.").font(.body)
                }
            } else {
                Text("Самое важное не измерить цифрами.").font(.body)
            }
        }
    }

    private func statistic(_ title: LocalizedStringKey, _ value: String, asset: String? = nil) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                if let asset, let image = assets.image("Shared/\(asset)") {
                    Image(uiImage: image).resizable().scaledToFit().frame(width: 28, height: 28)
                        .accessibilityHidden(true)
                }
                Text(title).fixedSize()
                Spacer(minLength: 8)
                Text(value).fontWeight(.semibold).fixedSize()
            }
            VStack(spacing: 4) {
                Text(title)
                Text(value).fontWeight(.semibold)
            }
        }
        .font(.body)
        .padding(.vertical, 9)
        .padding(.horizontal, 14)
        .frame(maxWidth: 405)
        .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 18))
        .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(.white.opacity(0.16)) }
        .accessibilityElement(children: .combine)
    }

    private func cake(_ artSize: CGFloat) -> some View {
        let title: LocalizedStringKey = time < 25 ? "Загадай желание" : "Первый день рождения"
        return VStack(spacing: 12) {
            BirthdayCakeArt(time: time, reduceMotion: reduceMotion, assets: assets)
                .frame(width: artSize, height: artSize * 1.08)
            Text(title)
                .font(.system(.title2, design: .serif).weight(.semibold))
        }
    }
}
