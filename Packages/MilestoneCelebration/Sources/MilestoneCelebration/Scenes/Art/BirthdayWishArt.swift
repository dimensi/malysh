import SwiftUI

/// Positions include the transparent margins of the original 1080 × 1920 composition.
struct BirthdayWishArt: View {
    let time: Double
    let seed: UInt64
    let intensity: Double
    let reduced: Bool
    let assets: CelebrationAssets
    var interactiveWish = false

    private var elapsed: Double {
        time - CelebrationCue.birthdayCandleOutTime
    }

    /// Whole poses share a fixed canvas. Derive the frame from film time so seeking and replay agree.
    private var liftFrame: Int? {
        guard !reduced, (0.22 ..< 0.76).contains(elapsed) else { return nil }
        let count = CelebrationAssets.pawLiftFrames.count
        return min(count - 1, Int((elapsed - 0.22) / 0.54 * Double(count)))
    }

    private var pose: String {
        if time <= BirthdayBeat.wishTime {
            return "bear_waiting"
        }
        if time < BirthdayBeat.wishTime + 0.42 {
            return "bear_inhale"
        }
        if time < BirthdayBeat.wishTime + 0.66 {
            return "bear_eyes_closed"
        }
        if elapsed < 0.22 {
            return "bear_blowing"
        }
        if let liftFrame {
            let frame = CelebrationAssets.pawLiftFrames[liftFrame]
            if assets.image("Birthday/\(frame)") != nil {
                return frame
            }
        }
        return "bear_celebrating"
    }

    var body: some View {
        GeometryReader { proxy in
            let scale = min(proxy.size.width / 1080, proxy.size.height / 1920)
            let caption = ZStack {
                Text("Первый день рождения", bundle: .module).hidden()
                Text(elapsed < 0 ? "Загадай желание" : "Первый день рождения", bundle: .module)
            }
            .font(.system(.title2, design: .serif).weight(.semibold))
            .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .vertical) {
                VStack(spacing: 0) {
                    Color.clear.frame(height: 1590 * scale)
                    caption.frame(width: 900 * scale).frame(minHeight: 216 * scale)
                    Color.clear.frame(height: 114 * scale)
                }
                .background { fittedArt(scale, width: proxy.size.width) }
                VStack(spacing: 0) {
                    GeometryReader { available in
                        fittedArt(min(scale, available.size.height / 1920), width: proxy.size.width)
                            .position(x: available.size.width / 2, y: available.size.height / 2)
                    }
                    caption.padding(.horizontal, 12)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }

    private func fittedArt(_ scale: CGFloat, width: CGFloat) -> some View {
        artwork
            .frame(width: 1080, height: 1920)
            .clipped()
            .scaleEffect(scale)
            .frame(width: width, height: 1920 * scale)
            .background {
                if let image = assets.image("Birthday/background"), let shade = assets.image("Birthday/foreground") {
                    Image(uiImage: image).resizable()
                        .blur(radius: 12, opaque: true)
                        .overlay { Image(uiImage: shade).resizable() }
                        .mask(LinearGradient(stops: [
                            .init(color: .clear, location: 0), .init(color: .white, location: 0.15),
                            .init(color: .white, location: 0.92), .init(color: .clear, location: 1),
                        ], startPoint: .top, endPoint: .bottom))
                }
            }
            .accessibilityHidden(true)
    }

    private var artwork: some View {
        ZStack(alignment: .topLeading) {
            backdrop("background")
            layer("balloon_left", 0, 310, 197, 432).blur(radius: 5)
            layer("balloon_left", 791, 159, 201, 441).blur(radius: 5)
            layer("balloon_right", 913, 324, 167, 366.4).blur(radius: 5)
            layer("garland", 0, 0, 1080, 211).blur(radius: 2.6)
            layer("cake_shadow", 0, 1298, 1080, 280)
            if !reduced, elapsed >= 0 {
                ParticleLayer(mode: .fireworks, time: elapsed, seed: seed, intensity: intensity, tint: .purple)
                    .frame(width: 1080, height: 1420)
                ParticleLayer(mode: .confetti, time: elapsed, seed: seed, intensity: intensity, tint: .purple)
                    .frame(width: 1080, height: 1920)
                    .mask(LinearGradient(colors: [.white, .clear, .clear, .clear, .white],
                                         startPoint: .leading, endPoint: .trailing))
            }
            bear
            layer("cake", 48, 901, 984, 656)
            if elapsed < 0.22 || (liftFrame == 0 && pose != "bear_celebrating") {
                layer("paw_shadow", 0, 939, 1080, 128)
                    .opacity(1 - Motion.smooth(0.22, 0.38, elapsed))
                bear.frame(width: 1080, height: 1920, alignment: .topLeading)
                    .mask(Path { path in
                        path.addRect(CGRect(x: 140, y: 933, width: 284, height: 133))
                        path.addRect(CGRect(x: 681, y: 933, width: 259, height: 133))
                    })
            }
            layer("candle_shadow", 435, 1030, 210, 50)
            layer("candle_1", 475, 837, 130, 229.667)
            candleEffects
            backdrop("foreground")
        }
    }

    private func backdrop(_ name: String) -> some View {
        let fade = Gradient(stops: [
            .init(color: .clear, location: 0), .init(color: .white, location: 0.055),
            .init(color: .white, location: 0.935), .init(color: .clear, location: 1),
        ])
        return layer(name, 0, 0, 1080, 1920)
            .mask(LinearGradient(gradient: fade, startPoint: .leading, endPoint: .trailing))
            .mask(LinearGradient(gradient: fade, startPoint: .top, endPoint: .bottom))
    }

    @ViewBuilder
    private func layer(_ name: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> some View {
        if let image = assets.image("Birthday/\(name)") {
            Image(uiImage: image).resizable()
                .frame(width: width, height: height)
                .offset(x: x, y: y)
        }
    }

    private var bear: some View {
        layer(pose, 34.4, 233, 1011.2, 808.96)
    }

    @ViewBuilder
    private var candleEffects: some View {
        if time >= CelebrationCue.birthdayCandleIgniteTime, elapsed < 0 {
            let breath = reduced ? 0 : Motion.smooth(-0.24, 0, elapsed)
            let light = Motion.smooth(
                CelebrationCue.birthdayCandleIgniteTime, CelebrationCue.birthdayCandleIgniteTime + 0.18, time
            ) * (1 - Motion.smooth(-0.13, 0, elapsed))
            Circle().fill(.radialGradient(colors: [.orange.opacity(0.78), .clear], center: .center,
                                          startRadius: 0, endRadius: 300))
                .frame(width: 600, height: 600)
                .position(x: 551, y: 845)
                .blendMode(.screen)
                .opacity(light)
            let activeClock = interactiveWish && !reduced && time == BirthdayBeat.wishTime
            TimelineView(.animation(
                minimumInterval: 1 / 24,
                paused: !activeClock
            )) { clock in
                let phaseTime = activeClock ? clock.date.timeIntervalSinceReferenceDate : time
                let flicker = reduced ? 0 : sin(phaseTime * 14)
                Path { path in
                    path.move(to: CGPoint(x: 16, y: 0))
                    path.addCurve(
                        to: CGPoint(x: 16, y: 69),
                        control1: CGPoint(x: 18, y: 18),
                        control2: CGPoint(x: 52, y: 64)
                    )
                    path.addCurve(
                        to: CGPoint(x: 16, y: 0),
                        control1: CGPoint(x: -16, y: 67),
                        control2: CGPoint(x: 8, y: 20)
                    )
                }
                .fill(.linearGradient(colors: [.orange, .yellow, .white], startPoint: .top, endPoint: .bottom))
                .frame(width: 32, height: 69)
                .shadow(color: .yellow, radius: 14)
                .scaleEffect(y: (1 + 0.055 * flicker) * (1 - 0.85 * breath), anchor: .bottom)
                .rotationEffect(.degrees(flicker * 4 + breath * 76), anchor: .bottom)
                .position(x: 551, y: 810.5)
            }
            .opacity(light)
        } else if !reduced, elapsed >= 0, elapsed < 2.6 {
            if elapsed < 1.45 {
                Path { path in
                    path.move(to: CGPoint(x: 551, y: 845))
                    path.addCurve(to: CGPoint(x: 815, y: 712), control1: CGPoint(x: 570, y: 768),
                                  control2: CGPoint(x: 758, y: 854))
                }
                .trim(from: Motion.smooth(0.32, 1.45, elapsed), to: Motion.smooth(0, 0.94, elapsed))
                .stroke(.white.opacity(0.72 * (1 - elapsed / 1.45)), lineWidth: 5)
                .blur(radius: 3 + elapsed * 5)
            }
            goldenSparks(elapsed: elapsed)
        }
    }

    /// The extinguished wick dissolves its smoke into golden sparks before the fireworks bloom.
    private func goldenSparks(elapsed: Double) -> some View {
        Canvas { context, _ in
            let start = Motion.smooth(0.15, 0.55, elapsed)
            let fade = 1 - Motion.smooth(1.4, 2.6, elapsed)
            guard start > 0, fade > 0 else { return }
            for index in 0 ..< 22 {
                let seed = UInt64(index + 1) &* 0x9E37_79B9_7F4A_7C15
                var random = SeededRandom(seed: seed)
                let angle = random.unit() * 2 * .pi
                let spread = 32 + random.unit() * 64
                let life = 0.9 + random.unit() * 1.1
                let age = elapsed - 0.18 - random.unit() * 0.35
                guard age > 0, age < life else { continue }
                let progress = age / life
                // Carry the sparks past the cheek before they rise.
                let rise = Motion.smooth(0.4, 1, progress)
                let x = 568 + progress * (375 + cos(angle) * spread)
                let y = 815 - 175 * rise + sin(angle) * spread * progress * 0.55
                let radius = 2.4 - Double(progress) * 1.5
                let glow = CGRect(x: x - radius * 3, y: y - radius * 3, width: radius * 6, height: radius * 6)
                let alpha = (1 - progress) * start * fade
                context.fill(Path(ellipseIn: glow), with: .radialGradient(
                    Gradient(colors: [Color(red: 1, green: 0.82, blue: 0.35).opacity(alpha * 0.65), .clear]),
                    center: CGPoint(x: x, y: y), startRadius: 0, endRadius: radius * 3
                ))
                let core = CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)
                context.fill(Path(ellipseIn: core), with: .color(.white.opacity(alpha)))
            }
        }
        .frame(width: 1080, height: 1920)
        .allowsHitTesting(false)
    }
}
