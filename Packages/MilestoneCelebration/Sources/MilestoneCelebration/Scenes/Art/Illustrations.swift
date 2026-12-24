import SwiftUI

func monthArtKey(_ month: Int) -> String {
    "month\(month < 10 ? "0" : "")\(month)"
}

enum HeroRole {
    case standard, hero, peekabooHero, wand, rattle, rollHero, spoon
    case m7ShadowBear, m7ShadowTower, m7BlockMint, m7ShadowJoint, m7BlockLilac, m7ShadowPaw, m7Hero
    case m8ShadowBear, m8ShadowBall, m8Hero, m8Ball
    case m11ShadowBear, m11ShadowCart, m11Hero
    case m12ShadowBand, m12Crown, m12Hero
}

struct HeroProp {
    let key: String
    let width: CGFloat
    let x: CGFloat
    let y: CGFloat
    let angle: Double
    let role: HeroRole

    init(
        _ key: String, _ width: CGFloat, _ x: CGFloat, _ y: CGFloat,
        _ angle: Double = 0, _ role: HeroRole = .standard
    ) {
        self.key = key
        self.width = width
        self.x = x
        self.y = y
        self.angle = angle
        self.role = role
    }
}

func heroProps(_ kind: String) -> [HeroProp] {
    switch kind {
    case "week01":
        [
            .init("Shared/moon_sleep", 86, 360, 87, 10),
            .init("Shared/stars", 48, 75, 102),
            .init("Shared/star", 20, 271, 56),
            .init("Shared/star", 26, 420, 186),
            .init("Shared/star", 15, 283, 105),
            .init("Shared/star", 15, 280, 129),
            .init("Shared/cloud", 210, 174, 252),
            .init("Shared/cloud", 180, 310, 266),
            .init("week01/hero", 321, 238, 178, 0, .hero),
            .init("Shared/cloud", 100, 220, 302),
            .init("Shared/cloud_back", 480, 240, 310),
            .init("week01/foreground", 480, 240, 310),
        ]
    case "month01":
        [
            .init("Shared/wand", 80, 360, 92, 18, .wand),
            .init("month01/hero", 270, 230, 200, 0, .hero),
            .init("Shared/bottle", 90, 78, 115),
            .init("Shared/bottle", 76, 384, 272),
            .init("Shared/diaper", 82, 426, 177, -15),
            .init("Shared/moon", 74, 65, 238),
            .init("Shared/star", 18, 144, 79),
            .init("Shared/star", 16, 33, 162),
            .init("Shared/star", 22, 430, 239),
            .init("Shared/star", 15, 329, 323),
            .init("Shared/star", 14, 119, 278),
            .init("Shared/cloud_back", 480, 240, 310),
            .init("month01/foreground", 480, 240, 310),
        ]
    case "month02":
        [
            .init("Shared/heart", 68, 82, 93, -20),
            .init("Shared/heart", 48, 371, 67, 15),
            .init("Shared/heart", 72, 403, 219, 20),
            .init("Shared/heart", 44, 97, 259, -10),
            .init("Shared/star", 19, 54, 178),
            .init("Shared/star", 17, 365, 304),
            .init("Shared/star", 16, 428, 122),
            .init("month02/hero", 290, 234, 187, 0, .hero),
            .init("Shared/cloud_back", 480, 240, 310),
            .init("month02/foreground", 480, 240, 310),
        ]
    case "month03":
        [
            .init("month03/cloud_back", 480, 240, 310),
            .init("Shared/cloud", 198, 177, 290),
            .init("Shared/cloud", 179, 303, 292),
            .init("month03/hero", 314, 228, 178, 0, .hero),
            .init("Shared/star", 66, 408, 76, 10),
            .init("Shared/stars", 47, 86, 108),
            .init("Shared/star", 20, 43, 216),
            .init("Shared/star", 16, 201, 55),
            .init("Shared/star", 24, 422, 236),
            .init("month03/foreground", 480, 240, 310),
        ]
    case "month04":
        [
            .init("month04/cloud_back", 480, 240, 310),
            .init("Shared/cloud", 242, 207, 305),
            .init("month04/hero", 300, 207, 181, 0, .hero),
            .init("Shared/rattle", 72, 374, 90, 26, .rattle),
            .init("Shared/stars", 48, 56, 86),
            .init("Shared/star", 26, 50, 210),
            .init("Shared/star", 19, 423, 162),
            .init("Shared/heart", 49, 385, 246, 12),
            .init("month04/foreground", 480, 240, 310),
        ]
    case "month05":
        [
            .init("Shared/cloud_back", 480, 240, 310),
            .init("month05/mat", 391, 240, 254),
            .init("month05/hero", 310, 240, 191, 0, .rollHero),
            .init("Shared/heart", 49, 361, 71, 16),
            .init("Shared/stars", 56, 64, 151),
            .init("Shared/star", 26, 407, 186),
            .init("Shared/star", 18, 233, 53),
            .init("month05/foreground", 480, 240, 310),
        ]
    case "month06":
        [
            .init("Shared/cloud_back", 480, 240, 310),
            .init("Shared/balloon_gold", 69, 57, 101, -16),
            .init("Shared/balloon_lilac", 57, 103, 70, 9),
            .init("Shared/balloon_lilac", 59, 427, 66, 15),
            .init("Shared/ribbon_lilac", 24, 44, 232, 15),
            .init("Shared/ribbon_gold", 89, 397, 285, -30),
            .init("Shared/stars", 48, 342, 49),
            .init("Shared/star", 21, 78, 293),
            .init("Shared/star", 18, 441, 224),
            .init("Shared/cloud", 208, 231, 320),
            .init("month06/hero", 322, 229, 177, 0, .hero),
            .init("month06/spoon", 111, 303, 158, 19, .spoon),
            .init("month06/grip", 40, 316, 159),
            .init("month06/bowl", 99, 232, 309),
            .init("month06/foreground", 480, 240, 310),
        ]
    case "month07":
        [
            .init("Shared/cloud_back", 480, 240, 310),
            .init("month05/mat", 353, 223, 298),
            .init("month07/shadow_bear", 320, 240, 298, 0, .m7ShadowBear),
            .init("month07/shadow_tower", 128, 132, 308, 0, .m7ShadowTower),
            .init("month07/block_mint", 84, 126, 279, 0, .m7BlockMint),
            .init("month07/shadow_joint", 84, 126, 279, 0, .m7ShadowJoint),
            .init("month07/block_lilac", 84, 126, 220, 0, .m7BlockLilac),
            .init("month07/shadow_paw", 84, 126, 220, 0, .m7ShadowPaw),
            .init("month07/hero", 291, 242, 172, 0, .m7Hero),
            .init("Shared/stars", 54, 89, 92),
            .init("Shared/star", 29, 391, 107),
            .init("Shared/heart", 38, 408, 212, 16),
            .init("month07/foreground", 480, 240, 310),
        ]
    case "month08":
        [
            .init("Shared/cloud_back", 480, 240, 310),
            .init("month05/mat", 465, 240, 294),
            .init("month08/shadow_bear", 366, 199, 289, 0, .m8ShadowBear),
            .init("month08/shadow_ball", 112, 390, 307, 0, .m8ShadowBall),
            .init("month08/hero", 325, 198, 178, 0, .m8Hero),
            .init("month08/ball", 95, 388, 264, 0, .m8Ball),
            .init("Shared/stars", 52, 74, 86),
            .init("Shared/star", 26, 395, 119),
            .init("Shared/star", 18, 368, 144),
            .init("Shared/heart", 38, 158, 45, -11),
            .init("month08/foreground", 480, 240, 310),
        ]
    case "month09":
        [
            .init("Shared/cloud_back", 480, 240, 310),
            .init("Shared/cloud", 270, 240, 296),
            .init("month09/hero", 297, 240, 175, 0, .peekabooHero),
            .init("Shared/stars", 50, 84, 106),
            .init("Shared/heart", 37, 393, 84, 14),
            .init("Shared/star", 24, 416, 217),
            .init("Shared/star", 19, 64, 201),
            .init("month09/foreground", 480, 240, 310),
        ]
    case "month10":
        [
            .init("Shared/cloud_back", 480, 240, 310),
            .init("month05/mat", 364, 238, 315),
            .init("month10/hero", 312, 240, 176, 0, .hero),
            .init("Shared/moon", 68, 80, 98, -16),
            .init("Shared/stars", 42, 139, 48),
            .init("Shared/star", 20, 47, 167),
            .init("Shared/star", 25, 401, 157),
            .init("Shared/heart", 46, 393, 92, 16),
            .init("month10/foreground", 480, 240, 310),
        ]
    case "month11":
        [
            .init("Shared/cloud_back", 480, 240, 310),
            .init("month05/mat", 390, 238, 305),
            .init("month11/shadow_bear", 196, 162, 302, 0, .m11ShadowBear),
            .init("month11/shadow_cart", 212, 301, 304, 0, .m11ShadowCart),
            .init("month11/hero", 320, 231, 170, 0, .m11Hero),
            .init("Shared/star", 43, 358, 86, 12),
            .init("Shared/star", 24, 398, 54, 14),
            .init("Shared/star", 16, 423, 29),
            .init("Shared/heart", 37, 72, 194, -18),
            .init("Shared/stars", 38, 76, 66),
            .init("month11/foreground", 480, 240, 310),
        ]
    case "month12":
        [
            .init("Shared/cloud_back", 480, 240, 310),
            .init("month12/bunting", 165, 94, 35, 4),
            .init("month12/bunting", 165, 386, 35, -4),
            .init("Shared/balloon_lilac", 59, 47, 132, -12),
            .init("Shared/balloon_gold", 51, 91, 108, 8),
            .init("Shared/balloon_gold", 62, 433, 134, 12),
            .init("Shared/balloon_lilac", 47, 390, 96, -9),
            .init("Shared/stars", 44, 75, 209),
            .init("Shared/star", 21, 445, 201),
            .init("month12/podium", 444, 240, 318),
            .init("month12/shadow_feet", 176, 240, 302),
            .init("month12/hero", 266, 240, 180, 0, .m12Hero),
            .init("month12/shadow_band", 112, 234, 74, -5, .m12ShadowBand),
            .init("month12/crown", 117, 233, 49, -5, .m12Crown),
            .init("month12/shadow_box", 117, 117, 301),
            .init("month12/gift", 98, 116, 262),
            .init("month12/shadow_base", 144, 365, 299),
            .init("month12/cake", 94, 365, 259),
            .init("Shared/candle", 10, 365, 199),
            .init("month12/foreground", 480, 240, 310),
        ]
    default:
        []
    }
}

struct HeroArt: View {
    let kind: String
    let assets: CelebrationAssets
    var peekabooProgress: Double?
    var motionTime: Double?
    var reduceMotion = false
    var cloudWidth: CGFloat?
    var showsCloudLayers = true

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            if let heroKey = selectedHeroKey() {
                composition(in: size, heroKey: heroKey)
            } else {
                let side = min(size.width, size.height)
                TeddyArt(kind: kind)
                    .frame(width: side * 0.73, height: side * 0.73)
                    .position(x: size.width / 2, y: size.height / 2)
            }
        }
        .accessibilityHidden(true)
    }

    private func selectedHeroKey() -> String? {
        let revealedKey = "\(kind)/hero"
        guard kind == "month09", assets.image("month09/hide") != nil else {
            return assets.image(revealedKey) != nil ? revealedKey : nil
        }

        // Swap complete poses instead of overlapping two faces during the reveal.
        if (peekabooProgress ?? 1) < 0.43 {
            return "month09/hide"
        }
        return assets.image(revealedKey) != nil ? revealedKey : "month09/hide"
    }

    private func composition(in size: CGSize, heroKey: String) -> some View {
        let unit = min(size.width / 480, size.height / 400)
        let origin = CGPoint(
            x: (size.width - 480 * unit) / 2,
            y: (size.height - 400 * unit) / 2
        )
        let animated = motionTime != nil && !reduceMotion
        let time = animated ? max(0, motionTime ?? 0) : 0
        let props = heroProps(kind).filter { showsCloudLayers || !isCloudLayer($0.key) }
        let showFlame = kind == "month12" && assets.image("Shared/candle") != nil
        let items = props.flatMap { prop -> [HeroProp?] in
            showFlame && prop.key == "Shared/candle" ? [prop, nil] : [prop]
        }
        return ZStack(alignment: .topLeading) {
            ForEach(items.indices, id: \.self) { index in
                if let prop = items[index] {
                    let key = prop.role == .peekabooHero ? heroKey : prop.key
                    if let image = assets.image(key) {
                        if isCloudLayer(prop.key) {
                            cloudLayer(
                                image: image, prop: prop, origin: origin, unit: unit,
                                targetWidth: cloudWidth
                            )
                        } else {
                            let transform = resolve(prop, animated: animated, time: time)
                            let width = prop.width * unit
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFit()
                                .frame(
                                    width: width,
                                    height: width * image.size.height / max(image.size.width, 1)
                                )
                                .rotationEffect(.degrees(transform.angle))
                                .position(
                                    x: origin.x + CGFloat(transform.x) * unit,
                                    y: origin.y + CGFloat(transform.y) * unit
                                )
                                .opacity(transform.opacity)
                        }
                    }
                } else {
                    candleFlame(origin: origin, unit: unit, animated: animated, time: time)
                }
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private func isCloudLayer(_ key: String) -> Bool {
        key.hasSuffix("/foreground") || key.hasSuffix("/cloud_back")
    }

    @ViewBuilder
    private func cloudLayer(
        image: UIImage, prop: HeroProp, origin: CGPoint, unit: CGFloat, targetWidth: CGFloat?
    ) -> some View {
        let tileWidth = prop.width * unit
        let tileHeight = tileWidth * image.size.height / max(image.size.width, 1)
        let centerX = origin.x + prop.x * unit
        let centerY = origin.y + prop.y * unit
        Group {
            if let targetWidth, targetWidth > tileWidth + 0.5 {
                let copies = max(1, Int(ceil((targetWidth - tileWidth) / (2 * tileWidth))))
                let span = CGFloat(2 * copies + 1) * tileWidth
                ZStack {
                    ForEach(-copies ... copies, id: \.self) { index in
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(width: tileWidth, height: tileHeight)
                            .scaleEffect(x: index.isMultiple(of: 2) ? 1 : -1, y: 1)
                            .offset(x: CGFloat(index) * tileWidth)
                    }
                }
                .frame(width: span, height: tileHeight)
            } else {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: tileWidth, height: tileHeight)
            }
        }
        .mask {
            LinearGradient(
                stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black, location: 0.56),
                    .init(color: .black.opacity(0.55), location: 0.78),
                    .init(color: .clear, location: 0.97),
                    .init(color: .clear, location: 1),
                ],
                startPoint: .top, endPoint: .bottom
            )
        }
        .position(x: centerX, y: centerY)
    }

    private func resolve(_ prop: HeroProp, animated: Bool, time t: Double) -> HeroLayerTransform {
        let base = HeroLayerTransform(
            x: Double(prop.x), y: Double(prop.y), angle: prop.angle, opacity: 1
        )
        guard animated else { return base }
        switch prop.role {
        case .standard, .hero, .peekabooHero, .m7Hero:
            return base
        case .wand:
            let settle = Motion.smooth(0.10, 0.90, t)
            let wave = sin(max(0, t - 0.15) * 5.2) * 4.5
                * Motion.smooth(0.10, 0.30, t) * (1 - Motion.smooth(0.70, 1.15, t))
            let delta = -8 * (1 - settle) + wave
            return rotate(prop, by: delta, around: CGPoint(x: 338, y: 144), base: base)
        case .rattle:
            let approach = 1 - Motion.smooth(0.08, 0.78, t)
            return HeroLayerTransform(
                x: base.x + 16 * approach,
                y: base.y - 7 * approach,
                angle: base.angle + 10 * approach,
                opacity: 1
            )
        case .rollHero:
            let window = Motion.smooth(0.04, 0.22, t) * (1 - Motion.smooth(0.78, 1.15, t))
            let rock = sin(max(0, t - 0.04) * 4.6) * 4.2 * window
            return rotate(prop, by: rock, around: CGPoint(x: 240, y: 318), base: base)
        case .spoon:
            let settle = Motion.smooth(0.10, 0.82, t)
            let nudge = sin(max(0, t - 0.10) * 4.0) * 2.5
                * Motion.smooth(0.10, 0.30, t) * (1 - Motion.smooth(0.60, 0.85, t))
            let delta = -7 * (1 - settle) + nudge
            return rotate(prop, by: delta, around: CGPoint(x: 318, y: 163), base: base)
        case .m7ShadowBear:
            let shift = 8 * (1 - Motion.smooth(0.08, 0.46, t))
            return HeroLayerTransform(
                x: base.x + shift, y: base.y, angle: base.angle, opacity: 1
            )
        case .m7ShadowTower:
            return HeroLayerTransform(
                x: base.x, y: base.y, angle: base.angle,
                opacity: Motion.smooth(0.10, 0.48, t)
            )
        case .m7BlockMint:
            let drop = 26 * (1 - easeOut(t / 0.44))
            return HeroLayerTransform(
                x: base.x, y: base.y - drop, angle: base.angle, opacity: 1
            )
        case .m7ShadowJoint:
            return HeroLayerTransform(
                x: base.x, y: base.y, angle: base.angle,
                opacity: Motion.smooth(0.74, 0.94, t)
            )
        case .m7BlockLilac:
            let drop = 24 * (1 - easeOut((t - 0.40) / 0.42))
            return HeroLayerTransform(
                x: base.x, y: base.y - drop, angle: base.angle, opacity: 1
            )
        case .m7ShadowPaw:
            let drop = 24 * (1 - easeOut((t - 0.40) / 0.42))
            return HeroLayerTransform(
                x: base.x, y: base.y - drop, angle: base.angle,
                opacity: Motion.smooth(0.74, 0.94, t)
            )
        case .m8ShadowBear:
            let shift = -6 * (1 - Motion.smooth(0.08, 0.90, t))
            return HeroLayerTransform(
                x: base.x + shift, y: base.y, angle: base.angle, opacity: 1
            )
        case .m8ShadowBall:
            let ballX = 388 - 78 * (1 - Motion.smooth(0.10, 0.90, t))
            return HeroLayerTransform(
                x: base.x + (ballX - 388), y: base.y, angle: base.angle, opacity: 1
            )
        case .m8Hero:
            let shift = -6 * (1 - Motion.smooth(0.08, 0.90, t))
            return HeroLayerTransform(
                x: base.x + shift, y: base.y, angle: base.angle, opacity: 1
            )
        case .m8Ball:
            let ballX = 388 - 78 * (1 - Motion.smooth(0.10, 0.90, t))
            let rotation = (ballX - 388) / 47.5 * 180 / .pi
            return HeroLayerTransform(
                x: ballX, y: base.y, angle: base.angle + rotation, opacity: 1
            )
        case .m11ShadowBear, .m11ShadowCart:
            let shift = -30 * (1 - Motion.smooth(0.10, 0.92, t))
            return HeroLayerTransform(
                x: base.x + shift, y: base.y, angle: base.angle, opacity: 1
            )
        case .m11Hero:
            let move = Motion.smooth(0.10, 0.92, t)
            let step = Motion.unit((t - 0.10) / 0.82)
            let bob = -2.0 * sin(.pi * step)
            return HeroLayerTransform(
                x: base.x - 30 * (1 - move), y: base.y + bob,
                angle: base.angle, opacity: 1
            )
        case .m12Hero, .m12Crown, .m12ShadowBand:
            let hop = sin(.pi * Motion.unit((t - 0.06) / 0.78))
            return HeroLayerTransform(
                x: base.x, y: base.y - 2.6 * hop, angle: base.angle, opacity: 1
            )
        }
    }

    private func rotate(
        _ prop: HeroProp, by delta: Double, around pivot: CGPoint, base: HeroLayerTransform
    ) -> HeroLayerTransform {
        let radians = delta * .pi / 180
        let dx = Double(prop.x - pivot.x)
        let dy = Double(prop.y - pivot.y)
        return HeroLayerTransform(
            x: Double(pivot.x) + dx * cos(radians) - dy * sin(radians),
            y: Double(pivot.y) + dx * sin(radians) + dy * cos(radians),
            angle: base.angle + delta,
            opacity: base.opacity
        )
    }

    private func easeOut(_ value: Double) -> Double {
        let clamped = Motion.unit(value)
        return 1 - (1 - clamped) * (1 - clamped)
    }

    private func candleFlame(origin: CGPoint, unit: CGFloat, animated: Bool, time: Double) -> some View {
        let width = 10 * unit
        let height = 15 * unit
        let flicker = animated ? sin(time * 17) : 0
        let path = Path { path in
            path.move(to: CGPoint(x: width * 0.5, y: 0))
            path.addCurve(
                to: CGPoint(x: width * 0.5, y: height),
                control1: CGPoint(x: width * 0.5, y: height * 0.4),
                control2: CGPoint(x: width * 1.5, y: height * 0.93)
            )
            path.addQuadCurve(
                to: CGPoint(x: width * 0.5, y: 0),
                control: CGPoint(x: -width * 0.4, y: height * 0.93)
            )
        }
        return path
            .fill(LinearGradient(
                colors: [.orange, celebrationGold, .white],
                startPoint: .top, endPoint: .bottom
            ))
            .frame(width: width, height: height)
            .shadow(color: .orange, radius: 5 * unit)
            .scaleEffect(x: 1, y: 1 + 0.05 * flicker, anchor: .bottom)
            .rotationEffect(.degrees(3 * flicker), anchor: .bottom)
            .position(x: origin.x + 365 * unit, y: origin.y + (176 - 7.5) * unit)
    }
}

private struct HeroLayerTransform {
    let x: Double
    let y: Double
    let angle: Double
    let opacity: Double
}

let celebrationGold = Color(red: 1, green: 0.81, blue: 0.44)

struct BalloonArt: View {
    let digits: String
    let shine: Double
    let assets: CelebrationAssets

    var body: some View {
        GeometryReader { geometry in
            let digitImages = digits.compactMap { digit -> (Character, UIImage?)? in
                guard digit.isNumber else { return nil }

                return (digit, assets.image("Shared/balloon_\(digit)"))
            }
            let ratios = digitImages.map { digit, image in
                image.map { $0.size.width / $0.size.height } ?? (digit == "1" ? 0.55 : 0.71)
            }
            let gap: CGFloat = 0.025
            let widthRatio = ratios.reduce(0, +) + CGFloat(max(0, ratios.count - 1)) * gap
            let height = min(geometry.size.height, geometry.size.width / max(widthRatio, 0.01))
            HStack(spacing: gap * height) {
                ForEach(digitImages.indices, id: \.self) { index in
                    let (digit, image) = digitImages[index]
                    let width = height * ratios[index]
                    digitFace(digit, image: image, height: height)
                        .frame(width: width, height: height)
                        .overlay {
                            LinearGradient(
                                stops: [
                                    .init(color: .clear, location: 0.29),
                                    .init(color: Color.white.opacity(0.45), location: 0.47),
                                    .init(color: .white.opacity(0.9), location: 0.52),
                                    .init(color: .clear, location: 0.73),
                                ],
                                startPoint: .leading, endPoint: .trailing
                            )
                            .rotationEffect(.degrees(26))
                            .offset(x: (shine * 2.8 - 1.4) * width)
                            .mask { digitFace(digit, image: image, height: height) }
                            .blendMode(.screen)
                        }
                }
            }
            .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func digitFace(_ digit: Character, image: UIImage?, height: CGFloat) -> some View {
        if let image {
            Image(uiImage: image).resizable().scaledToFit()
        } else {
            let glyph = Text(String(digit)).font(.system(size: height * 0.99, weight: .black, design: .rounded))
                .fixedSize()
            let foil = LinearGradient(stops: [
                .init(color: Color(red: 0.67, green: 0.32, blue: 0.05), location: 0),
                .init(color: .yellow, location: 0.22),
                .init(color: Color(red: 1, green: 0.97, blue: 0.78), location: 0.36),
                .init(color: Color(red: 0.91, green: 0.59, blue: 0.19), location: 0.48),
                .init(color: Color(red: 0.67, green: 0.35, blue: 0.08), location: 0.69),
                .init(color: celebrationGold, location: 0.83),
                .init(color: Color(red: 0.56, green: 0.25, blue: 0.05), location: 1),
            ], startPoint: .topLeading, endPoint: .bottomTrailing)
            glyph.foregroundStyle(foil)
                .shadow(color: Color(red: 1, green: 0.89, blue: 0.56), radius: height * 0.008, x: -1, y: -1)
                .shadow(color: Color(red: 0.48, green: 0.22, blue: 0.04), radius: height * 0.014, x: 1, y: 2)
        }
    }
}

struct TrumpetArt: View {
    let assets: CelebrationAssets

    var body: some View {
        Group {
            if let image = assets.image("Shared/trumpet") {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Canvas { context, size in
                    let side = min(size.width / 100, size.height / 135)
                    var context = context
                    context.translateBy(x: (size.width - side * 100) / 2, y: (size.height - side * 135) / 2)
                    context.scaleBy(x: side, y: side)
                    let horn = Path { path in
                        path.move(to: CGPoint(x: 15, y: 83))
                        path.addQuadCurve(to: CGPoint(x: 66, y: 14), control: CGPoint(x: 60, y: 39))
                        path.addLine(to: CGPoint(x: 93, y: 46))
                        path.addQuadCurve(to: CGPoint(x: 21, y: 89), control: CGPoint(x: 63, y: 49))
                        path.closeSubpath()
                    }
                    context.fill(horn, with: .linearGradient(
                        Gradient(colors: [.brown, .yellow, celebrationGold, .brown]),
                        startPoint: CGPoint(x: 34, y: 38), endPoint: CGPoint(x: 65, y: 75)
                    ))
                    var bell = context
                    bell.translateBy(x: 81, y: 29)
                    bell.rotate(by: .degrees(-38))
                    let rim = Path(ellipseIn: CGRect(x: -11, y: -23, width: 22, height: 46))
                    bell.fill(rim, with: .linearGradient(
                        Gradient(colors: [celebrationGold, .brown, .orange]),
                        startPoint: CGPoint(x: -10, y: -18), endPoint: CGPoint(x: 10, y: 16)
                    ))
                    bell.stroke(rim, with: .color(celebrationGold), lineWidth: 2.5)
                    context.fill(
                        Path(ellipseIn: CGRect(x: 10, y: 78, width: 15, height: 15)),
                        with: .color(celebrationGold)
                    )
                    for direction in [-1.0, 1.0] {
                        var ribbon = context
                        ribbon.translateBy(x: 42, y: 64)
                        ribbon.scaleBy(x: direction, y: 1)
                        let tail = Path { path in
                            path.move(to: .zero)
                            path.addCurve(
                                to: CGPoint(x: 13, y: 63),
                                control1: CGPoint(x: 48, y: 18),
                                control2: CGPoint(x: -2, y: 38)
                            )
                            path.addCurve(to: .zero, control1: CGPoint(x: -17, y: 44), control2: CGPoint(x: 24, y: 23))
                        }
                        ribbon.fill(tail, with: .linearGradient(
                            Gradient(colors: [.purple, .purple.opacity(0.4), .white]),
                            startPoint: .zero, endPoint: CGPoint(x: 16, y: 64)
                        ))
                    }
                    context.fill(Path(ellipseIn: CGRect(x: 35, y: 58, width: 15, height: 14)), with: .color(.purple))
                }
            }
        }
        .accessibilityHidden(true)
    }
}
